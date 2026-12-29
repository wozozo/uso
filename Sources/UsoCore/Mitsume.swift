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

    package func resetLive() { mitsume_ggml_reset_live(runtime) }

    package func convert(_ reading: String, context: String = "", live: Bool = false, limit: UInt32 = 5) throws -> [String] {
        var list = MitsumeGgmlCandidateList()
        let status = live
            ? mitsume_ggml_convert_live(runtime, context, reading, limit, &list)
            : mitsume_ggml_convert(runtime, context, reading, limit, &list)
        guard status == 0 else { throw Failure("Conversion failed (\(status))") }
        defer { mitsume_ggml_candidate_list_free(&list) }
        return UnsafeBufferPointer(start: list.items, count: list.count).map { String(cString: $0.text) }
    }

    private func decode<T: Decodable>(_ pointer: UnsafeMutablePointer<CChar>?) -> T? {
        guard let pointer else { return nil }
        defer { uso_free_string(pointer) }
        return try? JSONDecoder().decode(T.self, from: Data(bytes: pointer, count: strlen(pointer)))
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
