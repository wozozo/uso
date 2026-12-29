// swift-tools-version: 6.0
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let library = root.appendingPathComponent(".uso/native/target/release/libmitsume_ggml.a")
let package = Package(
    name: "uso",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CMitsume"),
        .target(name: "UsoCore", dependencies: ["CMitsume"], linkerSettings: [
            .unsafeFlags([library.path]), .linkedLibrary("c++"),
            .linkedFramework("Accelerate")
        ]),
        .executableTarget(name: "uso", dependencies: ["UsoCore"]),
        .executableTarget(name: "UsoIME", dependencies: ["UsoCore"]),
        .testTarget(name: "UsoCoreTests", dependencies: ["UsoCore"])
    ]
)
