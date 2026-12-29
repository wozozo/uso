import UsoCore
import Foundation

let usage = """
uso convert <reading> [--context <text>] [--engine mitsume-nano|mitsume-medium]
uso benchmark [--engine mitsume-nano|mitsume-medium]
"""

func run() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args == ["--help"] { print(usage); return }
    func option(_ key: String) throws -> String? {
        guard let index = args.firstIndex(of: key) else { return nil }
        guard index + 1 < args.count else { throw Failure(usage) }
        defer { args.removeSubrange(index...index + 1) }
        return args[index + 1]
    }
    let name = try option("--engine") ?? "mitsume-nano"
    let context = try option("--context")
    guard ["mitsume-nano", "mitsume-medium"].contains(name) else { throw Failure(usage) }
    let benchmark = args == ["benchmark"] && context == nil
    guard benchmark || (args.count == 2 && args[0] == "convert" && !args[1].isEmpty) else {
        throw Failure(usage)
    }

    let (engine, load) = try measure { try Mitsume(path: ".uso/models/" + name.dropFirst("mitsume-".count)) }
    print(name, String(format: "load %.2f ms", load))
    if benchmark {
        try runBenchmark(engine)
    } else {
        let (candidates, elapsed) = try measure { try engine.convert(args[1], context: context ?? "") }
        for (index, text) in candidates.enumerated() { print("\(index + 1). \(text)") }
        print(String(format: "conversion %.2f ms", elapsed))
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
