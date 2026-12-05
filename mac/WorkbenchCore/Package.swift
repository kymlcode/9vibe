// swift-tools-version: 5.10
import PackageDescription

// The logic behind the Mac workbench window (the conversation / review / remote desktop client), with no UI: computer
// profiles and their key tails, the connection to each computer (this Mac's host over loopback, or another computer
// through the backend), sidebar grouping, unified-diff parsing and review comments. It reuses the iOS client's protocol and
// transport packages unchanged, and shares the conversation itself with it (VibeConversation). Tested with `swift test` on macOS.
let package = Package(
    name: "WorkbenchCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "WorkbenchCore", targets: ["WorkbenchCore"])],
    dependencies: [
        .package(path: "../../ios/VibeTransport"),
        .package(path: "../../ios/VibeProtocol"),
        .package(path: "../../ios/VibeConversation"),
    ],
    targets: [
        .target(
            name: "WorkbenchCore",
            dependencies: [
                .product(name: "VibeTransport", package: "VibeTransport"),
                .product(name: "VibeProtocol", package: "VibeProtocol"),
                .product(name: "VibeConversation", package: "VibeConversation"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "WorkbenchCoreTests",
            dependencies: [
                "WorkbenchCore",
                .product(name: "VibeConversation", package: "VibeConversation"),
                .product(name: "VibeTransportTesting", package: "VibeTransport"),
            ]
        ),
    ]
)
