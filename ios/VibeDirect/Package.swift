// swift-tools-version: 5.10
import PackageDescription

// The direct connection between this device and the computer (docs/transport-decision.md, shared/protocol.md section 1b).
// The only package that knows the WebRTC library. Kept apart from VibeTransport so that the Mac app does not carry it.
let package = Package(
    name: "VibeDirect",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "VibeDirect", targets: ["VibeDirect"])],
    dependencies: [
        // Google's WebRTC, built as a binary by stasel/WebRTC (the download is pinned by its checksum in that tag).
        .package(url: "https://github.com/stasel/WebRTC", exact: "158.0.0"),
        .package(path: "../VibeTransport"),
    ],
    targets: [
        .target(name: "VibeDirect", dependencies: [
            .product(name: "WebRTC", package: "WebRTC"),
            .product(name: "VibeTransport", package: "VibeTransport"),
        ]),
        .testTarget(name: "VibeDirectTests", dependencies: ["VibeDirect"]),
    ]
)
