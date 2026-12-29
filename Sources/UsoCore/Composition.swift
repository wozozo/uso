import Foundation

package struct Romaji {
    private let table: [String: String]
    private let longest: Int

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
    }

    func render(_ raw: String, final: Bool) -> String {
        // Keep acronyms such as API intact, but allow an initial capital in Kyou.
        guard raw.utf8.contains(where: { (65...90).contains($0) }) else {
            return renderKana(raw, final: final)
        }
        var start = raw.startIndex
        var result = ""
        for range in raw.ranges(of: /[A-Z]{2,}/) {
            result += renderKana(String(raw[start..<range.lowerBound]).lowercased(), final: true)
            result += raw[range]
            start = range.upperBound
        }
        return result + renderKana(String(raw[start...]).lowercased(), final: final)
    }

    private func renderKana(_ raw: String, final: Bool) -> String {
        var keys = raw[...]
        var text = ""
        while let first = keys.first {
            let next = keys.dropFirst().first
            if first == next && "bcdfghjklmpqrstvwxyz".contains(first) {
                text += "っ"
                keys.removeFirst()
                continue
            }
            // Keep konnichiha → こんにちは, but let the table consume nn before u
            // so that nnu → んう and nnnu → んぬ.
            if keys.hasPrefix("nn"), let third = keys.dropFirst(2).first, "aieoy".contains(third) {
                text += "ん"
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

package struct Composition {
    private let romaji: Romaji
    package typealias Selection = (reading: String, text: String, typo: Bool)
    private var selected = false
    private var typoCandidate: String?
    private var currentSelections: [Selection] {
        if !clauses.isEmpty {
            return clauses.compactMap { $0.selected ? ($0.reading, $0.text, false) : nil }
        }
        guard selected, converting else { return [] }
        return [(reading, activeText, activeText == typoCandidate)]
    }
    package var selections: [Selection] { segments.flatMap(\.selections) + currentSelections }

    private struct Segment {
        let raw: String
        let ascii: Bool
        let display: String
        var selections: [Selection] = []
    }
    private var segments: [Segment] = []
    private var raw = ""
    private var clauses: [Clause] = []
    private var focus = 0
    package enum Form { case hiragana, katakana, halfKatakana, fullRoman, roman }
    private var manual: String?
    package var hasManualForm: Bool { manual != nil }
    package var canCancelConversion: Bool { converting || hasManualForm || live != nil }
    private var live: (reading: String, text: String, corrected: Bool)?
    private var rejected = false
    package var corrected: Bool { live?.corrected == true }
    // Check longer phrases before their endings, e.g. a typo before a correctly typed "masu".
    private static let endings = [
        "arigatougozaimashita", "arigatougozaimasu", "ohayougozaimasu", "arigatou",
        "konnichiha", "konnitiha", "konbanha", "ohayou", "yoroshiku", "yorosiku",
        "onegaishimasu", "onegaisimasu", "onegai", "sumimasen", "gomennasai",
        "kakuninsuru", "henkansuru", "hensyuusuru", "henshuusuru", "shiteimasu",
        "shitekudasai", "sitekudasai", "kudasai", "shimashita", "simasita",
        "shimasu", "simasu", "deshita", "desita", "dekimasu", "masen", "mashita",
        "masu", "desu", "suru"
    ].sorted { $0.count > $1.count }

    package var correction: String? { correction(automatic: false) }

    package func correction(automatic: Bool) -> String? {
        guard !ascii, !rejected, clauses.isEmpty, !hasManualForm, (3...64).contains(raw.utf8.count),
              raw.allSatisfy({ ("a"..."z").contains($0) }), raw.last != raw.dropLast().last,
              !raw.contains("www") else { return nil }
        let original = wholeReading
        let keys = Array(raw)
        var best: String?
        var bestLength = 0
        for ending in Self.endings {
            let count = ending.count
            if count < bestLength { break }
            guard count <= keys.count + 1 else { continue }
            if raw.hasSuffix(ending) { return nil }
            for length in [count, count - 1, count + 1] where length <= keys.count {
                let suffix = keys.suffix(length)
                guard suffix.first == ending.first, Self.oneEdit(Array(suffix), Array(ending)) else { continue }
                // Short, fully formed words like まず and 待つ are valid input.
                let typed = String(suffix)
                if count <= 4 && !["deu", "dedu"].contains(typed) &&
                    !romaji.render(typed, final: true).contains(where: { $0.isASCII }) { continue }
                if automatic && ending.hasPrefix(typed) { return nil }
                let prefix = romaji.render(String(keys.dropLast(length)), final: true)
                guard !prefix.contains(where: { $0.isASCII }) else { continue }
                let corrected = prefix + romaji.render(ending, final: true)
                guard corrected != original else { return nil }
                if let best, best != corrected { return nil }
                best = corrected
                bestLength = count
            }
        }
        return best
    }

    private static let keyboard: [Character: (row: Int, x: Int)] = {
        var keys: [Character: (Int, Int)] = [:]
        for (row, letters) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            for (column, letter) in letters.enumerated() {
                keys[letter] = (row, column * 4 + [0, 1, 3][row])
            }
        }
        return keys
    }()

    private static func oneEdit(_ a: [Character], _ b: [Character]) -> Bool {
        let i = zip(a, b).prefix(while: { $0 == $1 }).count
        if a.count < b.count { return a[i...] == b[(i + 1)...] }
        if a.count > b.count { return a[(i + 1)...] == b[i...] }
        guard i < a.count else { return false }
        if a[(i + 1)...] == b[(i + 1)...] {
            // A vowel swap can change a valid short verb, e.g. siru → suru.
            if b.count <= 4 && "aiueo".contains(a[i]) && "aiueo".contains(b[i]) { return false }
            guard let first = keyboard[a[i]], let second = keyboard[b[i]] else { return false }
            return abs(first.row - second.row) <= 1 && abs(first.x - second.x) <= 4
        }
        return i + 1 < a.count && a[i] == b[i + 1] && a[i + 1] == b[i] && a[(i + 2)...] == b[(i + 2)...]
    }

    package private(set) var revision: UInt64 = 0
    private var wholeReading: String { ascii ? raw : romaji.render(raw, final: true) }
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
        var text = romaji.render(raw, final: false)
        // A pending n becomes ん on commit, so the preceding reading alone is unsafe.
        guard text.last != "n" else { return nil }
        // current(final:) appends the unfinished romaji to the converted prefix.
        while let last = text.last, last.isASCII && last.isLowercase { text.removeLast() }
        guard text.count >= 2, text.contains(where: { ("ぁ"..."ゖ").contains($0) }) else { return nil }
        // Keep known typos on the opt-in correction path.
        if text.contains(where: { $0.isASCII && $0.isLowercase }), correction != nil { return nil }
        return text
    }

    package mutating func preview(_ text: String, revision: UInt64, corrected: Bool = false) {
        guard self.revision == revision, !text.isEmpty, !hasManualForm, !converting, !ascii else { return }
        if corrected {
            guard correction != nil else { return }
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
        let kana = romaji.render(raw, final: final)
        if let live, kana.hasPrefix(live.reading) {
            return live.text + kana.dropFirst(live.reading.count)
        }
        return kana
    }

    package mutating func switchMode(ascii: Bool) {
        guard self.ascii != ascii else { return }
        if !raw.isEmpty {
            segments.append(Segment(raw: raw, ascii: self.ascii, display: current(final: true), selections: currentSelections))
            raw = ""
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
        if corrected || text.last == "n" || text.last == "N" {
            live = nil
        }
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

    package mutating func convert(blocked: Set<String> = [], typo: String? = nil, using lookup: (String) -> [String]) {
        guard !ascii, !raw.isEmpty, !converting else { return }
        revision += 1
        live = nil
        manual = nil
        let reading = self.reading
        let katakana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
        selected = false
        typoCandidate = typo
        var seen = blocked
        let words = lookup(reading)
        for word in words.prefix(5) + [reading, katakana] + words.dropFirst(5)
            where !word.isEmpty && seen.insert(word).inserted {
            candidates.append(word)
        }
        if candidates.isEmpty { candidates = [reading] }
    }

    package enum ClauseEdit { case previous, next, shrink, expand }

    package mutating func applyNative(_ snapshot: Mitsume.Snapshot, preferences: Preferences) -> Bool {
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
        let words = preferences.rank(snapshot.words, for: reading)
        candidates.removeAll()
        index = 0
        convert(blocked: preferences.blocked[reading] ?? []) { _ in [preserved] + words }
        clauses[focus].text = activeText
        return true
    }

    package mutating func editClause(_ edit: ClauseEdit, blocked: [String: Set<String>] = [:], using lookup: (String) -> [String]) {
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
            clauses[next].text = lookup(clauses[next].reading).first ?? clauses[next].reading
            resized = true
        case .expand where next < clauses.count:
            let first = clauses[next].reading.removeFirst()
            clauses[focus].reading.append(first)
            if clauses[next].reading.isEmpty { clauses.remove(at: next) }
            else {
                clauses[next].selected = false
                clauses[next].text = lookup(clauses[next].reading).first ?? clauses[next].reading
            }
            resized = true
        default: break
        }
        if resized { clauses[focus].selected = false }
        let preserved = resized ? [] : [clauses[focus].text]
        candidates.removeAll()
        index = 0
        convert(blocked: blocked[reading] ?? []) { preserved + lookup($0) }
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
            var keys = previous.raw
            keys.removeLast()
            if !keys.isEmpty {
                let display = previous.ascii ? keys : romaji.render(keys, final: true)
                segments.append(Segment(raw: keys, ascii: previous.ascii, display: display))
            }
        } else if !raw.isEmpty {
            raw.removeLast()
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
