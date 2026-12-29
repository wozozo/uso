import Foundation

enum Nagamochi {
    static func supports(_ reading: String) -> Bool {
        (8...64).contains(reading.count) &&
            reading.allSatisfy { ("ぁ"..."ゖ").contains($0) || "ー、。".contains($0) }
    }

    // Require an existing candidate for this reading, after applying exclusions.
    static func promote(_ suggestion: String?, in words: inout [String]) {
        guard let suggestion, let index = words.firstIndex(of: suggestion), index > 1 else { return }
        words.remove(at: index)
        words.insert(suggestion, at: 1)
    }

    // No text in arguments, files or logs. A single request fits in the pipe
    // before launch, so cancellation cannot leave a writer on a broken pipe.
    static func suggest(_ reading: String, context: String) async -> String? {
        guard supports(reading), let kana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) else { return nil }
        let left = String(context.suffix(24))
        guard left.unicodeScalars.allSatisfy({ !$0.properties.isNoncharacterCodePoint &&
            $0.properties.generalCategory != .privateUse && $0.properties.generalCategory != .control }) else { return nil }
        let prompt = (left.isEmpty ? "" : "\u{ee02}" + left) + "\u{ee00}" + kana + "\u{ee01}"
        guard prompt.utf8.count <= 512, !Task.isCancelled else { return nil }
        #if EVALUATION
        let resources = base
        #else
        guard let resources = Bundle.main.resourceURL else { return nil }
        #endif
        let process = Process()
        process.executableURL = resources.deletingLastPathComponent().appendingPathComponent("Helpers/UsoNagamochi")
        process.arguments = [resources.appendingPathComponent("stage2.gguf").path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let (events, completion) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            completion.yield(child.terminationStatus)
            completion.finish()
        }
        do {
            try input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try input.fileHandleForWriting.close()
            try Task.checkCancellation()
            try process.run()
        } catch { return nil }

        let timeout = Task {
            try await Task.sleep(for: .milliseconds(1500))
            if process.isRunning { process.terminate() }
        }
        defer {
            timeout.cancel()
            if process.isRunning { process.terminate() }
        }
        for await status in events {
            guard status == 0, !Task.isCancelled,
                  let data = try? output.fileHandleForReading.readToEnd(),
                  let word = String(data: data, encoding: .utf8), !word.isEmpty else { return nil }
            return word
        }
        return nil
    }
}
