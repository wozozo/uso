import CMitsume
import Foundation

package struct Failure: Error, CustomStringConvertible {
    package let description: String
    package init(_ message: String) { description = message }
}

package final class Mitsume {
    private let runtime: OpaquePointer
    private var userWords: [String: String] = [:]

    package init(path: String) throws {
        let handle = path.withCString { directory in
            var config = MitsumeGgmlConfig(model_dir: directory, device_mode: 1, lm_quant: 3, n_threads: 0)
            return mitsume_ggml_open(&config)
        }
        guard let handle else { throw Failure("Cannot load \(path). Run make setup from the project root.") }
        runtime = handle
    }

    deinit { mitsume_ggml_close(runtime) }

    package var hasLivePrefix: Bool { uso_has_live_prefix(runtime) }

    package func resetLive() { mitsume_ggml_reset_live(runtime) }

    package func convert(_ reading: String, context: String = "", live: Bool = false, limit: UInt32 = 5) throws -> [String] {
        try scored(reading, context: context, live: live, limit: limit).words
    }

    private func scored(_ reading: String, context: String, live: Bool, limit: UInt32) throws -> (words: [String], score: Float) {
        var list = MitsumeGgmlCandidateList()
        let status = live
            ? mitsume_ggml_convert_live(runtime, context, reading, limit, &list)
            : mitsume_ggml_convert(runtime, context, reading, limit, &list)
        guard status == 0 else { throw Failure("Conversion failed (\(status))") }
        defer { mitsume_ggml_candidate_list_free(&list) }
        let items = UnsafeBufferPointer(start: list.items, count: list.count)
        var words = items.map { String(cString: $0.text) }
        guard let top = items.first else { return ([], -.infinity) }
        if let index = words.indices.prefix(12).dropFirst().first(where: {
            (!top.user || items[$0].user) && restoresOkurigana(words[$0], to: words[0], reading: reading)
        }) {
            words.insert(words.remove(at: index), at: 0)
            return (words, top.score)
        }
        // Near ties sometimes drop okurigana. Prefer the same stem with a fuller
        // kana ending only when that ending occurs verbatim in the reading.
        if words.count > 1, top.score - items[1].score <= 0.5, words[1].count > words[0].count {
            let ending = String(words[0].reversed().prefix { ("ぁ"..."ゖ").contains($0) }.reversed())
            let stem = words[0].dropLast(ending.count)
            if !ending.isEmpty, let last = stem.last, ("一"..."龯").contains(last),
               words[1].hasPrefix(stem), words[1].hasSuffix(ending),
               reading.hasSuffix(words[1].dropFirst(stem.count)) {
                words.swapAt(0, 1)
            }
        }
        return (words, top.score)
    }

    // The dictionary also lists bare kanji for inflected readings (つくる → 作).
    // Only promote an existing candidate that differs by the kana after that kanji.
    private func restoresOkurigana(_ candidate: String, to text: String, reading: String) -> Bool {
        let added = candidate.count - text.count
        guard added > 0 else { return false }
        let common = text.commonPrefix(with: candidate)
        guard let kanji = common.last, ("一"..."龯").contains(kanji) else { return false }
        let rest = candidate.dropFirst(common.count)
        let ending = rest.prefix(added)
        let prefix = common.dropLast()
        let suffix = text.dropFirst(common.count)
        // Outside a Latin prefix, require a following noun rather than
        // reinterpreting names (田中 + 学) or counters (第3巻) as verbs.
        let latin = prefix.last.map { $0.isASCII && $0.isLetter } ?? false
        let noun = suffix.first.map { ("一"..."龯").contains($0) } ?? false
        let particle = prefix.last.map { "はがをにでとも".contains($0) } ?? false
        guard latin || (noun && ending.last == "る" && (prefix.isEmpty || particle)),
              ending.allSatisfy({ ("ぁ"..."ゖ").contains($0) }), rest.dropFirst(added) == suffix,
              !["さん", "様", "君", "氏", "ちゃん", "です"].contains(where: { suffix.hasPrefix($0) }),
              let tail = readingTail(reading, after: prefix) else { return false }
        let stem = String(kanji)
        let word = stem + ending
        for range in tail.prefix(4 + added).ranges(of: String(ending)) {
            let key = String(tail[..<range.upperBound])
            let entries = lookup(key)
            // Keep common short forms such as 話 and 光.
            guard entries.prefix(4).contains(word), !entries.prefix(4).contains(stem),
                  entries.contains(stem) else { continue }
            if userWords[key] == stem { return false }
            // Check longer compounds (合言葉, 打合せ) as well as the noun
            // after the verb (作る + 画面).
            if noun {
                let compound = stem + suffix
                let following = tail[range.upperBound...]
                var standalone = false
                for end in following.indices.prefix(12) {
                    let longer = lookup(String(tail[...end]))
                    if longer.contains(where: { $0.count > 1 && compound.hasPrefix($0) }) { return false }
                    if !standalone {
                        standalone = lookup(String(following[...end])).prefix(4).contains { suffix.hasPrefix($0) }
                    }
                }
                return standalone
            }
            return true
        }
        return false
    }

    private func readingTail(_ reading: String, after prefix: Substring) -> Substring? {
        if prefix.isEmpty { return reading[...] }
        if let match = reading.range(of: prefix, options: [.anchored, .widthInsensitive]) {
            return reading[match.upperBound...]
        }
        if let particle = prefix.last, !particle.isASCII {
            guard let end = reading.indices.first(where: {
                reading[$0] == particle && lookup(String(reading[..<$0])).contains(String(prefix.dropLast()))
            }) else { return nil }
            return reading[reading.index(after: end)...]
        }
        // Match the same ASCII boundary after converted kana (わたしはIME → 私はIME).
        let ascii = prefix.filter(\.isASCII)
        if let boundary = reading.indices.lazy.filter({ reading[$0].isASCII }).prefix(ascii.count).last,
           reading[...boundary].filter(\.isASCII) == ascii {
            return reading[reading.index(after: boundary)...]
        }
        // The acronym itself may be a dictionary expansion (あいえむいー → IME).
        guard prefix == ascii, let end = reading.indices.prefix(ascii.count * 4 + 1).first(where: {
            lookup(String(reading[..<$0])).contains(ascii)
        }) else { return nil }
        return reading[end...]
    }

    package struct Result: Sendable {
        package let reading: String
        package let words: [String]
        let score: Float
    }

    package func rankedReadings(_ readings: [String], context: String, margin: Float = 0) -> [Result] {
        // Live windows score different suffixes, so compare only full conversions.
        var results = [Result]()
        for reading in readings {
            guard let result = try? scored(reading, context: context, live: false, limit: 32),
                  !result.words.isEmpty else { continue }
            let bonus = reading == readings.first ? margin : 0
            results.append(Result(reading: reading, words: result.words, score: result.score + bonus))
        }
        return results.sorted { $0.score > $1.score }
    }

    package func resolve(_ readings: [String], context: String, margin: Float = 0) -> Result? {
        rankedReadings(readings, context: context, margin: margin).first
    }

    private func decode<T: Decodable>(_ pointer: UnsafeMutablePointer<CChar>?) -> T? {
        guard let pointer else { return nil }
        defer { uso_free_string(pointer) }
        return try? JSONDecoder().decode(T.self, from: Data(bytes: pointer, count: strlen(pointer)))
    }

    package func wordCost(_ reading: String) -> Int? {
        let cost = uso_word_cost(runtime, reading)
        return cost == Int32.max ? nil : Int(cost)
    }

    package func lookup(_ reading: String) -> [String] {
        decode(uso_lookup(runtime, reading)) ?? []
    }

    package func typed(_ keys: String, reading: String, context: String = "") -> [String] {
        decode(uso_typed(runtime, context, keys, reading)) ?? []
    }

    @discardableResult
    package func setWords(_ words: [String: String]) -> Int {
        guard let data = try? JSONEncoder().encode(words) else { return -1 }
        let count = Int(uso_set_words(runtime, String(decoding: data, as: UTF8.self)))
        if count >= 0 { userWords = words }
        return count
    }

    package final class Edit {
        fileprivate let handle: OpaquePointer
        fileprivate init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { uso_end(handle) }
    }

    package struct Snapshot: Decodable {
        package let focus: Int
        let clauses: [[String]]
        package var words: [String]
        package var focusedReading: String? {
            clauses.indices.contains(focus) ? clauses[focus].first : nil
        }
    }

    package func begin(_ reading: String, text: String, context: String = "", keys: String? = nil) -> Edit? {
        uso_begin(runtime, context, reading, text, keys ?? "").map(Edit.init)
    }

    package func edit(_ session: Edit, selected: String, action: Composition.ClauseEdit) -> Snapshot? {
        let move: Int32 = action == .next ? 1 : action == .previous ? -1 : 0
        let delta: Int32 = action == .expand ? 1 : action == .shrink ? -1 : 0
        return decode(uso_edit(runtime, session.handle, selected, move, delta))
    }
}
