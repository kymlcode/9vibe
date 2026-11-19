// swift-tools-version: 5.10
import PackageDescription

// The workspace layout for the 9Vibe iOS app: which blocks a computer's workspace has, how they are tiled or floated,
// and the file format they are saved in. Pure Swift, no network, no UI, so all of it is tested with `swift test`.
// Design: ../../docs/workspace-design.md.
let package = Package(
    name: "VibeWorkspace",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "VibeWorkspace", targets: ["VibeWorkspace"]),
    ],
    targets: [
        .target(name: "VibeWorkspace"),
        .testTarget(name: "VibeWorkspaceTests", dependencies: ["VibeWorkspace"]),
    ]
)
