// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AgentDeck",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .executableTarget(name: "AgentDeck", dependencies: ["CSQLite"], path: "Sources/AgentDeck"),
        .testTarget(name: "CodexScannerTests", dependencies: ["AgentDeck", "CSQLite"], path: "Tests/CodexScannerTests")
    ]
)
