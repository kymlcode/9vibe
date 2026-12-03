// swift-tools-version: 5.9
import PackageDescription

// The macOS screen streamer the host starts for a remote desktop viewer that can decode video (shared/protocol.md 11a-2).
// Captures with ScreenCaptureKit, encodes with VideoToolbox, writes finished wire packets to stdout. No third-party code.
let package = Package(
    name: "desktop-stream",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "desktop-stream", targets: ["desktop-stream"]),
        // For mac/App, which builds the program as its own signed target and ships it in Contents/Helpers.
        .library(name: "DesktopStreamCore", targets: ["DesktopStreamCore"]),
    ],
    targets: [
        .target(name: "DesktopStreamCore"),
        .executableTarget(name: "desktop-stream", dependencies: ["DesktopStreamCore"]),
        .testTarget(name: "DesktopStreamCoreTests", dependencies: ["DesktopStreamCore"]),
    ]
)
