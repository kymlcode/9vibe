// swift-tools-version: 5.10
import PackageDescription

// Wire-protocol layer for the 9Vibe iOS client. Pure Swift + CryptoKit, no network,
// no UI. The spec lives in ../../shared/protocol.md and the golden vectors that the
// tests check against live in ../../shared/vectors (single source of truth: tests
// read them from the repo, nothing is copied).
let package = Package(
    name: "VibeProtocol",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "VibeProtocol", targets: ["VibeProtocol"]),
        // Developer tool for interop runs against a real host (shared/tools/e2e-sandbox.mjs). Not shipped in the app.
        .executable(name: "vibe-protocol-cli", targets: ["vibe-protocol-cli"]),
    ],
    targets: [
        .target(name: "VibeProtocol"),
        .executableTarget(name: "vibe-protocol-cli", dependencies: ["VibeProtocol"]),
        .testTarget(name: "VibeProtocolTests", dependencies: ["VibeProtocol"]),
    ]
)
