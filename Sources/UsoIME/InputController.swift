import InputMethodKit
import UsoCore
import Carbon.HIToolbox

@objc(UsoInputController)
final class InputController: IMKInputController, @unchecked Sendable {
    // IMK callbacks and preview delivery both run on the main thread.
    private var pending: Task<Void, Never>?
    private var contextCandidate: String?
    #if EVALUATION
    private var refinedRevision: UInt64?
    var previewTask: Task<Void, Never>? { pending }
    var focusLength: Int { state.clauseRange?.length ?? 0 }
    var choices: [String] { state.candidates }
    var evaluationReading: String { state.reading }
    var correctionShown: Bool { state.corrected }
    #endif
    private weak var activeClient: AnyObject?
    // Keep the original proxy alive only while it owns marked text.
    private var compositionClient: IMKTextInput?
    private let detached = NSHashTable<AnyObject>(options: [.weakMemory, .objectPointerPersonality])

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
        discardComposition()
        return true
    }

    private func discardComposition() {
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
    }

    private func attach(_ client: IMKTextInput) {
        guard activeClient !== (client as AnyObject) else { return }
        // Some clients change without a preceding deactivateServer callback.
        if !state.isEmpty, let prior = activeClient as? IMKTextInput { commitComposition(prior) }
        if let activeClient { detached.add(activeClient) }
        detached.remove(client as AnyObject)
        discardComposition()
        activeClient = client as AnyObject
    }

    private func schedulePreview() {
        pending?.cancel()
        guard prefs.live, !state.ascii, !IsSecureEventInputEnabled() else { return }
        let revision = state.revision
        let reading = state.reading
        let normal = state.liveReading
        // The model sees the completed prefix. Restore pending keys before
        // matching its decision against the composition's full readings.
        let suffix = normal.map { String(reading.dropFirst($0.count)) } ?? ""
        let readings = state.alternativeReadings.map { String($0.dropLast(suffix.count)) }
        let learned = prefs.automaticChoice(reading, context: self.context)
        guard normal != nil || learned != nil || !readings.isEmpty else { return }
        let settings = prefs
        let context = self.context
        let start = ContinuousClock.now
        let deadline = start + .milliseconds(settings.delay)
        pending = Task { @MainActor [weak self] in
            // Overlap the last part of the debounce with inference, never display early.
            let lead = min(12, settings.delay / 3)
            try? await Task.sleep(until: deadline - .milliseconds(lead), tolerance: .zero)
            guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return }
            // A trailing n must stay literal until commit. Warm only the Space
            // comparison, without applying a reading or changing marked text.
            if normal == nil, learned == nil {
                _ = await converter.live(reading, context: context, alternatives: readings, preferences: settings)
                return
            }
            var text: String?
            var resolved: String?
            if let learned, let self, self.state.revision == revision,
               let correction = await converter.learnedRepair(self.state, context: context, preferences: settings),
               !Task.isCancelled {
                let results = await converter.live(correction, context: context)
                guard !Task.isCancelled else { return }
                if settings.rank(results.words, for: correction, context: context).first == learned {
                    text = learned
                }
            }
            guard !Task.isCancelled else { return }
            let corrected = text != nil
            if !corrected, let normal {
                let result = await converter.live(normal, context: context, alternatives: readings, preferences: settings)
                if !readings.isEmpty { resolved = result.reading + suffix }
                text = settings.rank(result.words, for: result.reading, context: context).first ?? result.reading
            }
            try? await Task.sleep(until: deadline, tolerance: .zero)
            guard !Task.isCancelled, let text, let self, self.state.revision == revision,
                  !IsSecureEventInputEnabled(), let client = self.activeClient as? IMKTextInput else { return }
            #if EVALUATION
            let updateStart = now()
            #endif
            if let resolved { self.state.resolve(resolved) }
            self.state.preview(text, revision: revision, corrected: corrected)
            self.update(client)
            #if EVALUATION
            trace.times["live.update"] = now() - updateStart
            #endif
            if settings.contextSuggestions, normal == reading, Nagamochi.supports(reading),
               !text.contains(where: \.isASCII), !corrected, resolved == nil,
               self.state.defaultReading == nil, settings.fixed[reading] == nil, self.state.prefix.isEmpty {
                try? await Task.sleep(until: start + .milliseconds(300), tolerance: .zero)
                guard !Task.isCancelled, self.state.revision == revision, !IsSecureEventInputEnabled(),
                      self.activeClient === (client as AnyObject) else { return }
                let suggestion = await Nagamochi.suggest(reading, context: context)
                guard !Task.isCancelled, self.state.revision == revision, !IsSecureEventInputEnabled(),
                      self.activeClient === (client as AnyObject) else { return }
                self.contextCandidate = suggestion
            }
            #if EVALUATION
            guard let medium, resolved == nil, self.state.defaultReading == nil, !corrected,
                  let normal, normal == reading, normal.count >= 8,
                  self.state.prefix.isEmpty, !normal.contains(where: \.isASCII) else { return }
            medium.reset()
            let alternatives = await medium.live(normal, context: context)
            beforeRefinement?()
            guard !Task.isCancelled, self.state.revision == revision, !IsSecureEventInputEnabled(),
                  self.activeClient === (client as AnyObject),
                  let refined = settings.rank(alternatives.words, for: normal, context: context).first else { return }
            self.refinedRevision = revision
            if refined != text {
                self.state.preview(refined, revision: revision)
                self.update(client)
            }
            #endif
        }
    }

    private func rememberSelection() {
        guard prefs.learning, !IsSecureEventInputEnabled() else { return }
        let choices = state.selections
        guard !choices.isEmpty else { return }
        prefs = Preferences.load()
        guard prefs.learning else { return }
        for choice in choices {
            prefs.learn(choice.reading, choice.text, typo: choice.typo, context: leftContext + choice.context, edit: choice.edit)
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
        guard !discardIfSecure() else { return }
        if let client { attach(client) }
        guard state.ascii != ascii else { return }
        pending?.cancel()
        converter.reset()
        state.switchMode(ascii: ascii)
        MainActor.assumeIsolated { candidatePanel.hide(for: self) }
        if !state.isEmpty, let client { update(client) }
    }

    private var nativeEdit: Mitsume.Edit?
    private var state = Composition(romaji: romaji) {
        didSet {
            if state.revision != oldValue.revision { contextCandidate = nil }
            if state.isEmpty { compositionClient = nil }
            if nativeEdit != nil && state.clauseRange == nil { nativeEdit = nil }
        }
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
        // Context is optional. Missing text in the middle of a document is not
        // sentence-initial evidence, so skip both history lookup and learning.
        var left = ""
        if prefs.learning && range.location > 0 {
            let length = min(4, range.location)
            let preceding = NSRange(location: range.location - length, length: length)
            if let text = client.attributedSubstring(from: preceding), text.length == length {
                left = text.string
            } else {
                prefs.learning = false
            }
        }
        let words = prefs.rank(converter.candidates(reading, context: left), for: reading, context: left)
        guard !discardIfSecure(), NSEqualRanges(client.selectedRange(), selection),
              client.attributedSubstring(from: range)?.string == source.string else { return false }
        leftContext = left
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
        if discardIfSecure() { return false }
        attach(client)
        if state.isEmpty {
            prefs = Preferences.load()
            converter.setWords(prefs.fixed.filter { prefs.blocked[$0.key]?.contains($0.value) != true })
        }
        if state.corrected && (event.keyCode == 53 || (event.keyCode == 6 &&
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control)) {
            if let text = prefs.automaticChoice(state.reading, context: context), !IsSecureEventInputEnabled() {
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
            if snapshot.map({ state.applyNative($0, preferences: settings, context: leftContext) }) != true {
                nativeEdit = nil
                let base = context
                state.editClause(edit, blocked: settings.blocked) { reading, prefix in
                    let left = String((base + prefix).suffix(24))
                    return settings.rank(converter.candidates(reading, context: left), for: reading, context: left)
                }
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
                let alternatives = state.alternativeReadings
                var others = [(String, [String])]()
                if !alternatives.isEmpty {
                    let result = converter.resolve(state.reading, alternatives: alternatives, context: context, preferences: prefs)
                    state.resolve(result.reading)
                    others = result.others
                }
                let reading = state.reading
                if let fallback = state.defaultReading, !others.contains(where: { $0.0 == fallback }) {
                    let words = converter.candidates(fallback, context: context)
                    others.append((fallback, prefs.rank(words + [fallback], for: fallback, context: context)))
                }
                #if EVALUATION
                let source = refinedRevision == state.revision ? medium ?? converter : converter
                #else
                let source = converter
                #endif
                var words = source.candidates(reading, context: context, keys: state.typedKeys)
                #if EVALUATION
                let repairStart = now()
                #endif
                let suggest = state.clauseRange == nil && !state.hasManualForm &&
                    prefs.suggestions && prefs.fixed[reading] == nil
                let repair = suggest ? converter.repair(state, context: context, preferences: prefs) : nil
                #if EVALUATION
                trace.times["repair.work"] = now() - repairStart
                #endif
                if let correction = repair?.reading {
                    let alternatives = converter.candidates(correction, context: context)
                    if let suggestion = prefs.rank(alternatives, for: correction, context: context).first,
                       suggestion != reading, suggestion != words.first {
                        typoCandidate = suggestion
                        words.removeAll { $0 == suggestion }
                        words.insert(suggestion, at: min(words.count, 1))
                    }
                }
                #if EVALUATION
                trace.times["space.render"] = now()
                #endif
                var ranked = prefs.rank(words, for: reading, context: context)
                if typoCandidate == nil, others.isEmpty {
                    Nagamochi.promote(contextCandidate, in: &ranked)
                }
                state.convert(blocked: prefs.blocked[reading] ?? [], typo: typoCandidate, edit: repair?.edit,
                              alternatives: others) { _ in ranked }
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
        if !state.isEmpty { compositionClient = client }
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
        guard !discardIfSecure(), !state.isEmpty, let target = compositionClient ?? (activeClient as? IMKTextInput) else { return }
        // IMK may deliver the callback through a different proxy. Always write
        // through the marked-text owner, ignoring callbacks from known old fields.
        if let sender, detached.contains(sender as AnyObject) { return }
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
        if let sender, detached.contains(sender as AnyObject) {
            super.deactivateServer(sender)
            return
        }
        pendingMode = nil
        commitComposition(sender)
        discardComposition()
        if let activeClient { detached.add(activeClient) }
        activeClient = nil
        super.deactivateServer(sender)
    }
}
