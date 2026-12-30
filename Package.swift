// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Hark",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "HarkCore"),
        .executableTarget(name: "Hark", dependencies: ["HarkCore", "whisper"]),
        // Official whisper.cpp build for macOS.
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
            checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"),
        .testTarget(name: "HarkCoreTests", dependencies: ["HarkCore", "Hark"]),
    ],
    swiftLanguageModes: [.v5]
)
