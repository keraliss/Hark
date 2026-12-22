// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Hark",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "HarkCore"),
        .executableTarget(name: "Hark", dependencies: ["HarkCore"]),
        .testTarget(name: "HarkCoreTests", dependencies: ["HarkCore", "Hark"]),
    ],
    swiftLanguageModes: [.v5]
)
