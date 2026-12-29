import CMitsume
import Foundation

package struct Failure: Error, CustomStringConvertible {
    package let description: String
    package init(_ message: String) { description = message }
}

package final class Mitsume {
    private let runtime: OpaquePointer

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
        return Int(uso_set_words(runtime, String(decoding: data, as: UTF8.self)))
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
