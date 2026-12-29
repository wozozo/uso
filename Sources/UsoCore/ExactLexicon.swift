import Foundation

// Read the sorted MTSMDICT v2 tables from the pinned Mitsume model without
// allocating a second in-memory copy of its two million readings.
package struct ExactLexicon {
    private let data: Data
    private let readings, surfaces, entries: Int
    private let starts, items, offsets, readingBlob, surfaceBlob, end: Int

    package init(url: URL) throws {
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        guard bytes.count >= 64, bytes.starts(with: "MTSMDICT".utf8), bytes.uint(8) == 2 else {
            throw Failure("Unsupported Mitsume dictionary")
        }
        data = bytes
        readings = bytes.uint(20)
        surfaces = bytes.uint(24)
        entries = bytes.uint(28)
        starts = 64 + 4 * (readings + 1)
        items = starts + 4 * (2 * readings + 1)
        offsets = items + 8 * entries
        readingBlob = offsets + 4 * (surfaces + 1)
        surfaceBlob = readingBlob + (bytes.uint(32) + 3) / 4 * 4
        end = surfaceBlob + bytes.uint(36)
        guard end <= bytes.count else { throw Failure("Truncated Mitsume dictionary") }
    }

    private func slice(_ index: Int, table: Int, blob: Int, bound: Int) -> Data? {
        let offset = table + index * 4
        let lower = blob + data.uint(offset)
        let upper = blob + data.uint(offset + 4)
        guard lower <= upper, upper <= bound else { return nil }
        return data[lower..<upper]
    }

    package func lookup(_ reading: String) -> [String] {
        let key = reading.utf8
        var low = 0, high = readings
        while low < high {
            let mid = (low + high) / 2
            guard let value = slice(mid, table: 64, blob: readingBlob, bound: surfaceBlob) else { return [] }
            if value.elementsEqual(key) {
                let first = data.uint(starts + mid * 4)
                let last = data.uint(starts + (mid + 1) * 4)
                guard first <= last, last <= entries else { return [] }
                return (first..<last).compactMap { i in
                    let id = data.uint(items + i * 8)
                    guard id < surfaces, let bytes = slice(id, table: offsets, blob: surfaceBlob, bound: end)
                    else { return nil }
                    return String(data: bytes, encoding: .utf8)
                }
            }
            if value.lexicographicallyPrecedes(key) { low = mid + 1 } else { high = mid }
        }
        return []
    }
}

private extension Data {
    func uint(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
}
