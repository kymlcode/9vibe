// swift-tools-version: 5.10
import PackageDescription

// One conversation with an agent, for the iOS and the Mac app: reading and paging it, the live events, sending, stopping,
// approving, switching models and providers, going back to an earlier message. No UI. The app that shows it brings the
// connection (`ConversationHost`) and says how it wants it (`ConversationStyle`).
let package = Package(
    name: "VibeConversation",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "VibeConversation", targets: ["VibeConversation"]),
    ],
    dependencies: [
        .package(path: "../VibeTransport"),
    ],
    targets: [
        .target(name: "VibeConversation", dependencies: [.product(name: "VibeTransport", package: "VibeTransport")]),
        .testTarget(
            name: "VibeConversationTests",
            dependencies: ["VibeConversation", .product(name: "VibeTransportTesting", package: "VibeTransport")]
        ),
    ]
)
