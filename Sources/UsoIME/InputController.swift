import InputMethodKit
import UsoCore
import Carbon.HIToolbox

@objc(UsoInputController)
final class InputController: IMKInputController, @unchecked Sendable {
    // IMK callbacks and preview delivery both run on the main thread.
    private var pending: Task<Void, Never>?
    private weak var activeClient: AnyObject?

    private var prefs = Preferences.load()
    private var original: NSAttributedString?
    private var lastCommit: (text: String, reading: String)?
    private var committedCaret: Int?
    private var leftContext = ""
    private var context: String { String((leftContext + state.prefix).suffix(24)) }
    private var kanaTime: TimeInterval?
    private var pendingMode: String?

    private func syncMode(_ client: IMKTextInput) {
        guard state.isEmpty, let mode = pendingMode else { return }
        pendingMode = nil
        client.selectMode(mode)
    }

    // The client may already represent a password field. Never replace its marked range.
    private func discardIfSecure() -> Bool {
        guard IsSecureEventInputEnabled() else { return false }
        lastCommit = nil
        leftContext = ""
        committedCaret = nil
        original = nil
        kanaTime = nil
        pendingMode = nil
        pending?.cancel()
        if !state.isEmpty {
            state.clear()
            MainActor.assumeIsolated { candidatePanel.hide(for: self) }
            converter.reset()
        }
        return true
    }

    private func schedulePreview() {
        pending?.cancel()
        guard prefs.live, !state.ascii, !IsSecureEventInputEnabled() else { return }
        let revision = state.revision
        let reading = state.reading
        let normal = state.liveReading
        let learned = prefs.automaticChoice(reading)
        let correction = learned == nil ? nil : state.correction(automatic: true)
        guard normal != nil || correction != nil else { return }
        let settings = prefs
        let context = self.context
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(settings.delay))
            guard !Task.isCancelled else { return }
            var text: String?
            if let correction, let learned {
                let results = await converter.live(correction, context: context)
                guard !Task.isCancelled else { return }
                if settings.rank(results, for: correction).first == learned {
                    text = learned
                }
            }
            let corrected = text != nil
            if !corrected, let normal {
                let result = await converter.live(normal, context: context)
                text = settings.rank(result, for: normal).first ?? normal
            }
            guard !Task.isCancelled, let text, let self, self.state.revision == revision,
                  !IsSecureEventInputEnabled(), let client = self.activeClient as? IMKTextInput else { return }
            self.state.preview(text, revision: revision, corrected: corrected)
            self.update(client)
        }
    }

    private func rememberSelection() {
        guard prefs.learning, !IsSecureEventInputEnabled() else { return }
        let choices = state.selections
        guard !choices.isEmpty else { return }
        prefs = Preferences.load()
        guard prefs.learning else { return }
        for choice in choices {
            prefs.learn(choice.reading, choice.text, typo: choice.typo)
        }
        prefs.save()
    }

    override func menu() -> NSMenu! {
        nonisolated(unsafe) var menu: NSMenu!
        MainActor.assumeIsolated {
            menu = NSMenu()
            menu.addItem(withTitle: "Uso 設定…", action: #selector(showPreferences(_:)), keyEquivalent: "")
        }
        return menu
    }

    override func showPreferences(_ sender: Any!) {
        MainActor.assumeIsolated { Settings.show() }
    }

    override func activateServer(_ sender: Any!) {
        prefs = Preferences.load()
        super.activateServer(sender)
    }

    // Some clients send a mode change instead of a JIS key, or deliver both.
    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        if tag == kTextServiceInputModePropertyTag, let mode = value as? String {
            switch mode {
            case "com.github.wozozo.inputmethod.Uso.Roman":
                pendingMode = nil
                switchMode(ascii: true, client: sender as? IMKTextInput)
            case "com.github.wozozo.inputmethod.Uso.Japanese":
                pendingMode = nil
                switchMode(ascii: false, client: sender as? IMKTextInput)
            default: break
            }
        }
        super.setValue(value, forTag: tag, client: sender)
    }

    private func switchMode(ascii: Bool, client: IMKTextInput?) {
        guard !discardIfSecure(), state.ascii != ascii else { return }
        pending?.cancel()
        converter.reset()
        state.switchMode(ascii: ascii)
        MainActor.assumeIsolated { candidatePanel.hide(for: self) }
        if !state.isEmpty, let client { update(client) }
    }

    private var nativeEdit: Mitsume.Edit?
    private var state = Composition(romaji: romaji) {
        didSet { if nativeEdit != nil && state.clauseRange == nil { nativeEdit = nil } }
    }
    private let replacement = NSRange(location: NSNotFound, length: 0)

    private func conversionForm(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Composition.Form? {
        switch (modifiers, Int(event.keyCode)) {
        case (.control, kVK_ANSI_J), ([], kVK_F6): return .hiragana
        case (.control, kVK_ANSI_K), ([], kVK_F7): return .katakana
        case (.control, kVK_ANSI_L), ([], kVK_F9): return .fullRoman
        case (.control, kVK_ANSI_Semicolon), ([], kVK_F8):
            return UserDefaults.standard.bool(forKey: "halfKatakana") ? .halfKatakana : .roman
        case ([.control, .shift], kVK_ANSI_Semicolon), ([], kVK_F10): return .roman
        case (.control, _) where event.charactersIgnoringModifiers == ":": return .roman
        default: return nil
        }
    }

    private func clauseEdit(_ code: Int, _ modifiers: NSEvent.ModifierFlags) -> Composition.ClauseEdit? {
        switch (modifiers, code) {
        case (.shift, kVK_LeftArrow), (.control, kVK_ANSI_I): return .shrink
        case (.shift, kVK_RightArrow), (.control, kVK_ANSI_W), (.control, kVK_ANSI_O): return .expand
        case ([], kVK_LeftArrow), (.control, kVK_ANSI_F): return .previous
        case ([], kVK_RightArrow), (.control, kVK_ANSI_B): return .next
        default: return nil
        }
    }

    private func reconvert(_ client: IMKTextInput) -> Bool {
        let selection = client.selectedRange()
        guard selection.location >= 0, selection.location < Int.max - 128, (0...128).contains(selection.length) else { return false }
        var range = selection
        if range.length == 0, let lastCommit, range.location >= lastCommit.text.utf16.count {
            let count = lastCommit.text.utf16.count
            let preceding = NSRange(location: range.location - count, length: count)
            if let before = client.attributedSubstring(from: preceding), before.length == count,
               before.string == lastCommit.text { range = preceding }
        }
        if range.length == 0 {
            let length = client.length()
            guard length != NSNotFound, length >= range.location else { return false }
            let start = max(0, range.location - 32)
            let nearby = NSRange(location: start, length: min(length, range.location + 32) - start)
            guard nearby.length > 0, let context = client.attributedSubstring(from: nearby),
                  context.length == nearby.length,
                  let word = Composition.wordRange(in: context.string, caret: range.location - start) else { return false }
            range = NSRange(location: start + word.location, length: word.length)
        }
        guard let source = client.attributedSubstring(from: range), source.length == range.length,
              source.string.range(of: #"^[\p{Han}\p{Hiragana}\p{Katakana}ー々、。]+$"#, options: .regularExpression) != nil
        else { return false }
        let reading: String
        if let lastCommit, lastCommit.text == source.string {
            reading = lastCommit.reading
        } else {
            reading = Composition.reading(for: source.string)
        }
        guard !reading.isEmpty, reading.utf16.count <= 128 else { return false }
        let words = prefs.rank(converter.candidates(reading), for: reading)
        guard NSEqualRanges(client.selectedRange(), selection),
              client.attributedSubstring(from: range)?.string == source.string else { return false }
        leftContext = ""
        committedCaret = nil
        original = source
        state.append(reading)
        state.convert(blocked: prefs.blocked[reading]?.subtracting([source.string]) ?? []) { _ in [source.string] + words }
        update(client, replacing: range)
        showPanel(client)
        return true
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, event.type == .keyDown, let client = sender as? IMKTextInput else { return false }
        if activeClient !== (sender as AnyObject) { committedCaret = nil }
        activeClient = sender as AnyObject
        if discardIfSecure() { return false }
        if state.isEmpty {
            prefs = Preferences.load()
            converter.setWords(prefs.fixed.filter { prefs.blocked[$0.key]?.contains($0.value) != true })
        }
        if state.corrected && (event.keyCode == 53 || (event.keyCode == 6 &&
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control)) {
            if let text = prefs.automaticChoice(state.reading), !IsSecureEventInputEnabled() {
                prefs.reject(state.reading, text)
                prefs.save()
            }
            state.cancel()
            update(client)
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if state.isEmpty && (!modifiers.isDisjoint(with: [.command, .control, .option]) ||
            event.characters?.first?.isASCII != true || event.characters?.first?.isWhitespace == true ||
            event.keyCode == kVK_Delete || event.keyCode == kVK_Escape) {
            committedCaret = nil
        }
        let kana = event.keyCode == kVK_JIS_Kana && modifiers.isEmpty && state.isEmpty
        let doubleKana = kana && !event.isARepeat && kanaTime.map { event.timestamp - $0 < 0.4 } == true
        kanaTime = kana && !doubleKana ? event.timestamp : nil
        if state.isEmpty && !state.ascii && (doubleKana || (event.keyCode == kVK_ANSI_R &&
            (modifiers == [.control, .shift] || modifiers == [.option, .shift]))) {
            return reconvert(client) || doubleKana
        }
        if let original, event.keyCode == kVK_Escape, modifiers.isEmpty {
            self.original = nil
            state.clear()
            converter.reset()
            MainActor.assumeIsolated { candidatePanel.hide(for: self) }
            client.insertText(original, replacementRange: replacement)
            syncMode(client)
            return true
        }
        if let edit = clauseEdit(Int(event.keyCode), modifiers), !state.ascii, !state.reading.isEmpty {
            pending?.cancel()
            let settings = prefs
            if state.clauseRange == nil {
                nativeEdit = converter.begin(state.reading, text: state.editingText, context: context, keys: state.typedKeys)
            }
            let snapshot = nativeEdit.flatMap { converter.edit($0, selected: state.editingText, action: edit) }
            if snapshot.map({ state.applyNative($0, preferences: settings) }) != true {
                nativeEdit = nil
                state.editClause(edit, blocked: settings.blocked) { settings.rank(converter.candidates($0), for: $0) }
            }
            update(client)
            showPanel(client)
            return true
        }
        if let form = conversionForm(event, modifiers: modifiers) {
            guard !state.ascii, !state.reading.isEmpty else { return !state.isEmpty }
            pending?.cancel()
            state.apply(form)
            MainActor.assumeIsolated { candidatePanel.hide(for: self) }
            update(client)
            return true
        }
        var code = Int(event.keyCode)
        var page = false
        if modifiers == .control {
            guard !state.isEmpty else { return false }
            switch code {
            case kVK_ANSI_H: code = kVK_Delete
            case kVK_Delete where state.canCancelConversion:
                code = kVK_Escape
            case kVK_ANSI_N, kVK_ANSI_X, kVK_ANSI_P, kVK_ANSI_E, kVK_ANSI_V, kVK_ANSI_R:
                guard state.converting else { return true }
                page = code == kVK_ANSI_V || code == kVK_ANSI_R
                code = [kVK_ANSI_N, kVK_ANSI_X, kVK_ANSI_V].contains(code) ? kVK_DownArrow : kVK_UpArrow
            default: return true
            }
        } else if !modifiers.isDisjoint(with: [.command, .option]) {
            if !state.isEmpty { commitComposition(client) }
            return false
        } else if modifiers.contains(.control) {
            return !state.isEmpty
        }
        pending?.cancel()
        if code == kVK_ANSI_KeypadClear {
            original = nil
            guard !state.isEmpty else { return false }
            state.clear()
            converter.reset()
            MainActor.assumeIsolated { candidatePanel.hide(for: self) }
            update(client)
            return true
        }
        if event.keyCode == kVK_JIS_Eisu || event.keyCode == kVK_JIS_Kana {
            let ascii = event.keyCode == kVK_JIS_Eisu
            if state.ascii != ascii {
                switchMode(ascii: ascii, client: client)
                // Asking IMK to change mode while marked text exists can commit it.
                pendingMode = ascii ? "com.github.wozozo.inputmethod.Uso.Roman" : "com.github.wozozo.inputmethod.Uso.Japanese"
                syncMode(client)
            }
            return true
        }
        if state.direct { return false }
        let shift = event.modifierFlags.contains(.shift)
        switch code {
        case 36, 76:
            guard !state.isEmpty else { return false }
            commitComposition(client)
            return true
        case 51, 53:
            guard !state.isEmpty else { return false }
            let wasConverting = state.converting || state.hasManualForm
            if code == 51 { state.backspace() } else { state.cancel() }
            if state.isEmpty { converter.reset() }
            if code == 51 && !state.isEmpty && !wasConverting { schedulePreview() }
            MainActor.assumeIsolated { candidatePanel.hide(for: self) }
        case 49 where state.ascii:
            state.append(" ")
        case 49, 125, 126:
            guard !state.isEmpty else { return false }
            let opening = !state.converting
            if !opening {
                let previous = code == 126 || (code == 49 && shift)
                if page || (shift && code != kVK_Space) {
                    state.select(min(state.candidates.count - 1, max(0, state.index + (previous ? -Composition.pageSize : Composition.pageSize))))
                } else {
                    state.select(state.index + (previous ? -1 : 1))
                }
            } else {
                guard code == 49, !state.reading.isEmpty else { return true }
                var typoCandidate: String?
                let reading = state.reading
                var words = converter.candidates(reading, context: context, keys: state.typedKeys)
                if state.clauseRange == nil, prefs.suggestions, let correction = state.correction, prefs.fixed[reading] == nil {
                    let alternatives = converter.candidates(correction, context: context)
                    if let suggestion = prefs.rank(alternatives, for: correction).first,
                       suggestion != reading, suggestion != words.first {
                        typoCandidate = suggestion
                        words.removeAll { $0 == suggestion }
                        words.insert(suggestion, at: min(words.count, 1))
                    }
                }
                let ranked = prefs.rank(words, for: reading)
                state.convert(blocked: prefs.blocked[reading] ?? [], typo: typoCandidate) { _ in ranked }
            }
            guard state.converting else { return true }
            update(client)
            if opening {
                showPanel(client)
            } else {
                MainActor.assumeIsolated { candidatePanel.highlight(state.index) }
            }
            return true
        default:
            guard let text = event.characters, text.count == 1, let key = text.first,
                  key.isASCII, key >= "!", key <= "~" else {
                if !state.isEmpty { commitComposition(client) }
                return false
            }
            if state.converting {
                if let number = key.wholeNumberValue, let index = state.candidateIndex(number: number) {
                    state.select(index)
                    commitComposition(client)
                    return true
                }
                commitComposition(client)
            }
            if state.hasManualForm { commitComposition(client) }
            if state.isEmpty {
                leftContext = ""
                if let committedCaret, let lastCommit,
                   client.selectedRange() == NSRange(location: committedCaret, length: 0) {
                    leftContext = String(lastCommit.text.suffix(24))
                }
                committedCaret = nil
            }
            state.append(text)
            schedulePreview()
        }
        update(client)
        return true
    }

    private func showPanel(_ client: IMKTextInput) {
        var anchor = NSRect.zero
        _ = client.attributes(forCharacterIndex: state.clauseRange?.location ?? 0, lineHeightRectangle: &anchor)
        let level = Int(client.windowLevel())
        MainActor.assumeIsolated {
            if anchor == .zero { anchor.origin = NSEvent.mouseLocation }
            candidatePanel.show(state.candidates, reading: state.reading, owner: self, anchor: anchor, level: level)
        }
    }

    private func update(_ client: IMKTextInput, replacing range: NSRange? = nil) {
        let marked = NSMutableAttributedString(string: state.marked)
        let all = NSRange(location: 0, length: marked.length)
        if let clause = state.clauseRange {
            marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: all)
            marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: clause)
        } else if state.corrected {
            marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.double.rawValue, range: all)
        }
        let caret = state.clauseRange.map { NSMaxRange($0) } ?? marked.length
        client.setMarkedText(marked, selectionRange: NSRange(location: caret, length: 0),
                             replacementRange: range ?? replacement)
        if state.isEmpty { original = nil; syncMode(client) }
    }

    func chooseCandidate(_ index: Int) {
        guard !discardIfSecure(), state.candidates.indices.contains(index), let target = activeClient as? IMKTextInput else { return }
        state.select(index)
        commitComposition(target)
    }

    override func commitComposition(_ sender: Any!) {
        guard !discardIfSecure(), !state.isEmpty, let target = (sender as? IMKTextInput) ?? client() else { return }
        pending?.cancel()
        converter.reset()
        rememberSelection()
        let reading = state.reusableReading
        let text = state.commit()
        original = nil
        lastCommit = text.utf16.count <= 128 ? reading.map { (text, $0) } : nil
        MainActor.assumeIsolated { candidatePanel.hide(for: self) }
        leftContext = ""
        committedCaret = nil
        target.insertText(text, replacementRange: replacement)
        syncMode(target)
        if lastCommit != nil, let last = text.last, !"。！？!?".contains(last), !IsSecureEventInputEnabled() {
            let caret = target.selectedRange()
            if caret.length == 0, caret.location != NSNotFound, caret.location >= text.utf16.count {
                committedCaret = caret.location
            }
        }
    }

    override func deactivateServer(_ sender: Any!) {
        pending?.cancel()
        activeClient = nil
        pendingMode = nil
        commitComposition(sender)
        lastCommit = nil
        committedCaret = nil
        leftContext = ""
        kanaTime = nil
        super.deactivateServer(sender)
    }
}
