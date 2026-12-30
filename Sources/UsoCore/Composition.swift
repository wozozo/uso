import Foundation

package struct Romaji: Sendable {
    private static let doubledConsonants = "bcdfghjklmpqrstvwxyz"
    private static let digits = "0123456789"
    private let table: [String: String]
    private let longest: Int
    private let spellings: [Character: String]

    package init(url: URL) throws {
        var entries = [String: String]()
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2 else { throw Failure("Invalid romaji table") }
            entries[String(fields[0])] = String(fields[1])
        }
        guard let length = entries.keys.map(\.count).max() else { throw Failure("Empty romaji table") }
        longest = length
        table = entries
        var reverse = [Character: String]()
        // Prefer an alphabetic spelling for reconstructed kana: n' disables typo suggestions.
        for (keys, kana) in entries where kana.count == 1 && keys.allSatisfy(\.isLetter) {
            let character = kana[kana.startIndex]
            if let old = reverse[character], (old.count, old) <= (keys.count, keys) { continue }
            reverse[character] = keys
        }
        spellings = reverse
    }

    func render(_ raw: String, final: Bool, acronyms: Set<Int> = []) -> String {
        // Keep acronyms such as API intact, but allow an initial capital in Kyou.
        guard raw.utf8.contains(where: { (65...90).contains($0) }) else {
            return renderKana(raw, final: final)
        }
        var start = raw.startIndex
        var result = ""
        for (index, range) in raw.ranges(of: /[A-Z]+/).enumerated() {
            guard raw[range].count >= 2 || acronyms.contains(index) else { continue }
            result += renderKana(String(raw[start..<range.lowerBound]).lowercased(), final: true)
            result += raw[range]
            start = range.upperBound
        }
        return result + renderKana(String(raw[start...]).lowercased(), final: final)
    }

    // Keep the original spelling wherever possible. The last kana can share
    // keys with its neighbour (kya → きゃ) or depend on lookahead (gakk → がっk).
    func deletingLast(_ raw: String, final: Bool, acronyms: inout Set<Int>) -> String {
        let target = render(raw, final: final, acronyms: acronyms).dropLast()
        // Track uppercase runs by ordinal, not by key offset.
        // A lone initial stays literal only if it belonged to an acronym.
        if let last = raw.last, last.isASCII && last.isUppercase {
            let runs = raw.ranges(of: /[A-Z]+/)
            if let range = runs.last {
                if raw[range].count == 2 { acronyms.insert(runs.count - 1) }
                if raw[range].count == 1 { acronyms.remove(runs.count - 1) }
            }
        }
        var keys = raw
        while !keys.isEmpty {
            keys.removeLast()
            let prefix = render(keys, final: final, acronyms: acronyms)
            guard target.hasPrefix(prefix) else {
                // Each shorter run of doubled consonants ends in the same
                // pending letter. Skip those retries on key repeat.
                if let last = keys.last, last == prefix.last, Self.doubledConsonants.contains(last) {
                    while keys.dropLast().last == last { keys.removeLast() }
                }
                continue
            }
            if target == prefix { return keys }
            // Re-encode only the part that no longer has a complete spelling.
            let suffix = target.dropFirst(prefix.count)
            let repaired = keys + suffix.map { spellings[$0] ?? String($0) }.joined()
            // A pending consonant may absorb the new spelling. In that case
            // keep the kana literal, as for text reopened for reconversion.
            if render(repaired, final: final, acronyms: acronyms) == target {
                return repaired
            }
            return keys + suffix
        }
        return ""
    }

    private func renderKana(_ raw: String, final: Bool) -> String {
        var keys = raw[...]
        var text = ""
        var previous: Character?
        while let first = keys.first {
            let next = keys.dropFirst().first
            // Decimals, separators and dates: 3.5, 1,000, 2026-12-30, 10/3.
            if ".,-/".contains(first), let previous, let next, Self.digits.contains(previous), Self.digits.contains(next) {
                text.append(keys.removeFirst())
                continue
            }
            defer { previous = first }
            // As in Mozc, ww doubles a consonant only once a kana follows: wwa, but kusawww.
            if first == "w", next == "w" {
                let run = keys.prefix { $0 == "w" }.count
                let doubles = keys.dropFirst(run).first.map { "aiueohy".contains($0) } ?? false
                text += doubles ? String(repeating: "w", count: run - 2) + "っ" : String(repeating: "w", count: run)
                keys.removeFirst(doubles ? run - 1 : run)
                continue
            }
            if keys.hasPrefix("tch") {
                text += "っ"
                keys.removeFirst()
                continue
            }
            if first == next && Self.doubledConsonants.contains(first) {
                text += "っ"
                keys.removeFirst()
                continue
            }
            var prefix = keys.prefix(longest)
            while !prefix.isEmpty && table[String(prefix)] == nil { prefix.removeLast() }
            if let kana = table[String(prefix)] {
                text += kana
                keys.removeFirst(prefix.count)
            } else if first == "n" && (next == nil ? final : next != "y") {
                text += "ん"
                keys.removeFirst()
            } else {
                text.append(keys.removeFirst())
            }
        }
        return text
    }
}

package struct Composition: Sendable {
    private let romaji: Romaji
    package typealias Selection = (reading: String, text: String, typo: Bool, context: String, edit: String?)
    private var selected = false
    private var typoCandidate: String?
    private var typoEdit: String?
    private var currentSelections: [Selection] {
        if !clauses.isEmpty {
            var left = prefix
            return clauses.compactMap { clause in
                defer { left += clause.text }
                return clause.selected ? (clause.reading, clause.text, false, left, nil) : nil
            }
        }
        guard selected, converting else { return [] }
        return [(reading, activeText, activeText == typoCandidate, prefix, activeText == typoCandidate ? typoEdit : nil)]
    }
    package var selections: [Selection] { segments.flatMap(\.selections) + currentSelections }

    private struct Segment {
        let raw: String
        let ascii: Bool
        let display: String
        let acronyms: Set<Int>
        var selections: [Selection] = []
    }
    private var segments: [Segment] = []
    private var raw = ""
    private var acronyms = Set<Int>()

    private var clauses: [Clause] = []
    private var focus = 0
    package enum Form { case hiragana, katakana, halfKatakana, fullRoman, roman }
    private var manual: String?
    package var hasManualForm: Bool { manual != nil }
    package var canCancelConversion: Bool { converting || hasManualForm || live != nil }
    private var live: (reading: String, text: String, corrected: Bool)?
    private var rejected = false
    package var corrected: Bool { live?.corrected == true }
    private static let keyboard: [Character: (row: Int, x: Int)] = {
        var keys: [Character: (Int, Int)] = [:]
        for (row, letters) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            for (column, letter) in letters.enumerated() {
                keys[letter] = (row, column * 4 + [0, 1, 3][row])
            }
        }
        return keys
    }()

    package private(set) var revision: UInt64 = 0
    private var wholeReading: String { ascii ? raw : romaji.render(raw, final: true, acronyms: acronyms) }
    package var reusableReading: String? {
        guard segments.isEmpty, !ascii, !raw.isEmpty, raw.utf16.count <= 256 else { return nil }
        let value = wholeReading
        return value.contains(where: { $0.isASCII }) ? nil : value
    }
    package var reading: String { clauses.isEmpty ? wholeReading : clauses[focus].reading }
    package var clauseRange: NSRange? {
        guard !clauses.isEmpty else { return nil }
        let start = clauses.prefix(focus).reduce(prefix.utf16.count) { $0 + $1.text.utf16.count }
        return NSRange(location: start, length: activeText.utf16.count)
    }
    package var editingText: String { clauses.isEmpty ? current(final: true) : activeText }
    package var typedKeys: String? {
        guard !ascii, clauses.isEmpty, (3...64).contains(raw.utf8.count),
              raw.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return raw
    }
    private var activeText: String { manual ?? candidates[index] }
    package var liveReading: String? {
        guard !ascii, !hasManualForm, !converting, !raw.isEmpty else { return nil }
        var text = romaji.render(raw, final: false, acronyms: acronyms)
        // Keep the existing preview until the next key resolves n.
        guard text.last != "n" else { return nil }
        // current(final:) appends the unfinished romaji to the converted prefix.
        while let last = text.last, last.isASCII && last.isLowercase { text.removeLast() }
        guard text.count >= 2, text.contains(where: { ("ぁ"..."ゖ").contains($0) }) else { return nil }
        return text
    }

    // The displayed preview covers only an earlier part of the reading.
    package var staleReading: String? {
        guard let live, !live.corrected else { return nil }
        var text = wholeReading
        while let last = text.last, last.isASCII && last.isLowercase { text.removeLast() }
        return text == live.reading ? nil : text
    }

    package mutating func refresh(_ text: String, for reading: String) {
        guard staleReading == reading else { return }
        live = (reading, text, false)
    }

    package mutating func preview(_ text: String, revision: UInt64, corrected: Bool = false) {
        guard self.revision == revision, !text.isEmpty, !hasManualForm, !converting, !ascii else { return }
        if corrected {
            guard !rejected, typedKeys != nil else { return }
            live = (reading, text, true)
        } else if let reading = liveReading {
            live = (reading, text, false)
        }
    }

    package private(set) var ascii = false
    package var direct: Bool { ascii && isEmpty }
    package var prefix: String { segments.map(\.display).joined() }
    private func current(final: Bool) -> String {
        if !clauses.isEmpty {
            return clauses.enumerated().map { $0 == focus ? activeText : $1.text }.joined()
        }
        if let manual { return manual }
        if converting { return candidates[index] }
        if ascii { return raw }
        let kana = romaji.render(raw, final: final, acronyms: acronyms)
        if let live, kana.hasPrefix(live.reading) {
            let suffix = kana.dropFirst(live.reading.count)
            // Keep the preview while typing, but don't commit 仁保ん or 仁保んで.
            if final, !live.corrected {
                if suffix.first == "ん" { return kana }
                if suffix.last == "ん",
                   romaji.render(raw, final: false, acronyms: acronyms).last == "n" { return kana }
            }
            return live.text + suffix
        }
        return kana
    }

    package mutating func switchMode(ascii: Bool) {
        guard self.ascii != ascii else { return }
        if !raw.isEmpty {
            segments.append(Segment(raw: raw, ascii: self.ascii, display: current(final: true), acronyms: acronyms, selections: currentSelections))
            raw = ""
            acronyms.removeAll()
            clauses.removeAll()
            candidates = []
            index = 0
        }
        revision += 1
        live = nil
        rejected = false
        manual = nil
        self.ascii = ascii
    }

    package static let pageSize = 8

    package func candidateIndex(number: Int) -> Int? {
        guard (1...Self.pageSize).contains(number) else { return nil }
        let absolute = index - index % Self.pageSize + number - 1
        return candidates.indices.contains(absolute) ? absolute : nil
    }

    package private(set) var candidates: [String] = []
    package private(set) var index = 0
    package var isEmpty: Bool { raw.isEmpty && segments.isEmpty }
    package var converting: Bool { !candidates.isEmpty }
    package var marked: String { prefix + current(final: false) }

    package init(romaji: Romaji) { self.romaji = romaji }

    package mutating func append(_ text: String) {
        revision += 1
        raw += text
        if corrected { live = nil }
    }

    package mutating func apply(_ form: Form) {
        guard !ascii, !raw.isEmpty else { return }
        revision += 1
        live = nil
        candidates.removeAll()
        index = 0
        if !clauses.isEmpty { clauses[focus].selected = false }
        switch form {
        case .hiragana: manual = reading
        case .katakana, .halfKatakana:
            let kana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
            manual = form == .katakana ? kana : kana.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? kana
        case .fullRoman, .roman:
            let roman = clauses.count <= 1 && raw.allSatisfy(\.isASCII)
                ? raw : reading.applyingTransform(.latinToHiragana, reverse: true) ?? reading
            manual = form == .roman ? roman : roman.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? roman
        }
    }

    package mutating func convert(blocked: Set<String> = [], typo: String? = nil, edit: String? = nil, using lookup: (String) -> [String]) {
        guard !ascii, !raw.isEmpty, !converting else { return }
        revision += 1
        live = nil
        manual = nil
        let reading = self.reading
        let katakana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
        selected = false
        typoCandidate = typo
        typoEdit = edit
        let words = lookup(reading)
        var seen = blocked
        for word in words.prefix(5) + [reading, katakana] + words.dropFirst(5)
            where !word.isEmpty && seen.insert(word).inserted {
            candidates.append(word)
        }
        if candidates.isEmpty { candidates = [reading] }
    }

    package enum ClauseEdit { case previous, next, shrink, expand }

    package mutating func applyNative(_ snapshot: Mitsume.Snapshot, preferences: Preferences, context: String = "") -> Bool {
        guard snapshot.focusedReading != nil,
              snapshot.clauses.allSatisfy({ $0.count == 2 && !$0[0].isEmpty && !$0[1].isEmpty }),
              snapshot.clauses.map({ $0[0] }).joined() == wholeReading else { return false }

        // Keep manual forms and selections only when the exact reading span survives.
        var old = [Int: Clause]()
        var offset = 0
        if !clauses.isEmpty { clauses[focus].text = activeText }
        for clause in clauses {
            old[offset] = clause
            offset += clause.reading.count
        }
        offset = 0
        clauses = snapshot.clauses.map { pair in
            defer { offset += pair[0].count }
            if let prior = old[offset], prior.reading == pair[0] { return prior }
            let text = preferences.blocked[pair[0]]?.contains(pair[1]) == true ? pair[0] : pair[1]
            return Clause(reading: pair[0], text: text)
        }
        focus = snapshot.focus
        let preserved = clauses[focus].text
        let left = context + prefix + clauses.prefix(focus).map(\.text).joined()
        let words = preferences.rank(snapshot.words, for: reading, context: left)
        candidates.removeAll()
        index = 0
        convert(blocked: preferences.blocked[reading] ?? []) { _ in [preserved] + words }
        clauses[focus].text = activeText
        return true
    }

    package mutating func editClause(_ edit: ClauseEdit, blocked: [String: Set<String>] = [:], using lookup: (String, String) -> [String]) {
        guard !ascii, !raw.isEmpty else { return }
        if clauses.isEmpty {
            let value = current(final: true)
            clauses = Clause.split(value, reading: wholeReading)
            focus = 0
        } else {
            clauses[focus].text = activeText
        }
        let next = focus + 1
        var resized = false
        switch edit {
        case .previous: focus = max(0, focus - 1)
        case .next: focus = min(next, clauses.count - 1)
        case .shrink where reading.count > 1:
            let last = clauses[focus].reading.removeLast()
            if next == clauses.count { clauses.append(Clause(reading: "", text: "")) }
            clauses[next].reading = String(last) + clauses[next].reading
            clauses[next].selected = false
            resized = true
        case .expand where next < clauses.count:
            let first = clauses[next].reading.removeFirst()
            clauses[focus].reading.append(first)
            if clauses[next].reading.isEmpty { clauses.remove(at: next) }
            else {
                clauses[next].selected = false
            }
            resized = true
        default: break
        }
        if resized { clauses[focus].selected = false }
        let preserved = resized ? [] : [clauses[focus].text]
        candidates.removeAll()
        index = 0
        let left = clauses.prefix(focus).map(\.text).joined()
        convert(blocked: blocked[reading] ?? []) { preserved + lookup($0, left) }
        if resized && next < clauses.count {
            let right = clauses[next].reading
            clauses[next].text = lookup(right, left + activeText).first ?? right
        }
    }

    package mutating func select(_ position: Int) {
        guard converting else { return }
        revision += 1
        index = (position + candidates.count) % candidates.count
        selected = true
        if !clauses.isEmpty {
            clauses[focus].text = activeText
            clauses[focus].selected = true
        }
    }

    package mutating func cancel() {
        revision += 1
        clauses.removeAll()
        if hasManualForm { manual = nil; return }
        if live != nil {
            if corrected { rejected = true }
            live = nil
            return
        }
        if converting {
            candidates.removeAll()
            index = 0
        } else {
            clear()
        }
    }

    package mutating func backspace() {
        if converting || hasManualForm { cancel(); return }
        revision += 1
        live = nil
        if raw.isEmpty, let previous = segments.popLast() {
            var capitals = previous.acronyms
            let keys = previous.ascii ? String(previous.raw.dropLast()) :
                romaji.deletingLast(previous.raw, final: true, acronyms: &capitals)
            if !keys.isEmpty {
                let display = previous.ascii ? keys : romaji.render(keys, final: true, acronyms: capitals)
                segments.append(Segment(raw: keys, ascii: previous.ascii, display: display, acronyms: capitals))
            }
        } else if !raw.isEmpty {
            if ascii {
                raw.removeLast()
            } else {
                raw = romaji.deletingLast(raw, final: false, acronyms: &acronyms)
            }
            if raw.isEmpty { rejected = false }
        }
    }

    package mutating func clear() {
        let next = revision + 1
        let mode = ascii
        self = Composition(romaji: romaji)
        revision = next
        ascii = mode
    }

    package mutating func commit() -> String {
        let value = prefix + current(final: true)
        clear()
        return value
    }
}

extension Composition {
    package struct Repair: Sendable {
        package let reading: String
        // A recorded key edit influences future suggestions but never triggers automatic replacement.
        package let edit: String?
    }

    package func repair(engine: Mitsume, context: String = "", preference: (String) -> Int) -> Repair? {
        guard !ascii, !rejected, !hasManualForm, !converting, let raw = typedKeys,
              raw.allSatisfy(\.isLowercase), let last = raw.last, last != raw.dropLast().last,
              !raw.contains(/([a-mo-z])\1\1/) else { return nil }
        let original = wholeReading
        // Both misspellings are also dictionary readings. Keep the exception
        // narrow rather than relaxing protection for all short, valid words.
        for suffix in ["deu", "dedu"] where raw.hasSuffix(suffix) {
            let prefix = romaji.render(String(raw.dropLast(suffix.count)), final: true)
            if prefix + romaji.render(suffix, final: true) == original, !prefix.contains(where: \.isASCII) {
                return Repair(reading: prefix + "です", edit: nil)
            }
        }
        guard engine.wordCost(original) == nil else { return nil }
        let keys = Array(raw)
        let marker = original.firstIndex(where: \.isASCII) ?? original.firstIndex(of: "っ")
        let prefix = marker.map { String(original[..<$0]) }
        let position = prefix.flatMap { before in
            keys.indices.first { romaji.render(String(keys.prefix($0)), final: true) == before }
        }
        // Clean kana require a whole-word match. Do not search arbitrary
        // substrings of valid sentences, names or short verbs.
        guard position != nil || (original.count >= 4 && keys.count <= 20) else { return nil }
        let complete = "aiueon".contains(last)
        var options = [String: (rank: Int, score: Int, edit: String?)]()
        var costs = [String: Int]()
        func lookup(_ word: String) -> Int? {
            if let cached = costs[word] { return cached == Int.max ? nil : cached }
            let value = engine.wordCost(word)
            costs[word] = value ?? Int.max
            return value
        }
        func offer(_ range: Range<Int>, _ replacement: String) {
            var changed = keys
            changed.replaceSubrange(range, with: replacement)
            let reading = romaji.render(String(changed), final: true)
            guard reading != original, !reading.contains(where: \.isASCII) else { return }
            let edit = String(keys[range]) + "→" + replacement
            let splitDouble = range.isEmpty && range.lowerBound > 0 && range.lowerBound < keys.count &&
                keys[range.lowerBound - 1] == keys[range.lowerBound]
            // Prefer restoring a missing vowel or retaining both transposed keys.
            let fillsGap = range.isEmpty && position == range.lowerBound - 1 && "aiueo".contains(replacement)
            let bonus = (range.count == 2 || splitDouble || fillsGap ? 2500 : 0) + preference(edit)
            func record(_ rank: Int, _ value: Int) {
                let score = value - bonus
                if let old = options[reading], (old.rank, old.score) <= (rank, score) { return }
                let learnable = complete && rank <= 1 && !splitDouble && (prefix == nil || fillsGap || range.count == 2)
                options[reading] = (rank, score, learnable ? nil : edit)
            }
            if reading.count >= 3, let value = lookup(reading) {
                record(0, value)
                return
            }
            guard complete, let prefix else { return }
            // Locate the corrected word by dictionary coverage around the edit.
            // A boundary can occur anywhere, including inside a run of romaji.
            let kana = Array(reading)
            let pivot = min(prefix.count, kana.count)
            guard kana.count >= 4 else { return }
            for split in 2...(kana.count - 2) {
                if let left = lookup(String(kana[..<split])), let right = lookup(String(kana[split...])) {
                    record(1, left + right)
                }
            }
            for start in max(0, pivot - 8)...pivot {
                let end = min(kana.count, start + 9)
                let first = max(start + 3, pivot + 1)
                guard first <= end else { continue }
                for stop in first...end {
                    if let value = lookup(String(kana[start..<stop])) {
                        record(2 + kana.count - (stop - start), value)
                    }
                }
            }
        }
        for i in keys.indices where position.map({ abs(i - $0) <= 2 }) ?? true {
            if i + 1 < keys.count { offer(i..<(i + 2), String(keys[i...(i + 1)].reversed())) }
            offer(i..<(i + 1), "")
            guard let key = Self.keyboard[keys[i]] else { continue }
            for (letter, other) in Self.keyboard {
                if abs(key.row - other.row) <= 1 && abs(key.x - other.x) <= 4 && letter != keys[i] {
                    offer(i..<(i + 1), String(letter))
                }
                offer(i..<i, String(letter))
            }
        }
        if !complete {
            for vowel in "aiueo" { offer(keys.count..<keys.count, String(vowel)) }
        }
        let sorted = options.sorted { ($0.value.rank, $0.value.score, $0.key) < ($1.value.rank, $1.value.score, $1.key) }
        guard let best = sorted.first else { return nil }
        // Dictionary costs only shortlist plausible edits. Compare full phrases
        // in context, including the unchanged reading when it is valid kana.
        var readings = sorted.prefix(3).filter { $0.value.rank <= max(1, best.value.rank) }.map(\.key)
        let validKana = !original.contains(where: \.isASCII)
        if validKana { readings.insert(original, at: 0) }
        // A valid kana sequence (especially a real っ) needs stronger evidence
        // than an unfinished roman syllable before we offer a replacement.
        let selected = readings.count == 1 ? best.key :
            engine.resolve(readings, context: context, margin: validKana ? 4 : 0)?.reading
        guard let selected, let match = options[selected] else { return nil }
        return Repair(reading: selected, edit: match.edit)
    }
}
