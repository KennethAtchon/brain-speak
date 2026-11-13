// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BrainSpeak",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "BrainSpeak", path: "Sources/BrainSpeak")
    ]
)
