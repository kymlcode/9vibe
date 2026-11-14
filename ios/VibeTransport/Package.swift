// swift-tools-version: 5.10
import PackageDescription

// Network layer of the 9Vibe iOS client: connection + admission handshake, terminal sessions.
//
// socket.io-client-swift is pinned EXACTLY and only imported by SocketIOWire.swift. Everything else talks to the
// small `WireSocket` protocol, so the library can be replaced (own URLSession implementation, a fork, or a
// different relay transport) without touching UI code. Why it was chosen and what its risks are:
// docs/transport-decision.md.
let package = Package(
    name: "VibeTransport",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "VibeTransport", targets: ["VibeTransport"]),
    ],
    dependencies: [
        .package(url: "https://github.com/socketio/socket.io-client-swift", exact: "16.1.1"),
        .package(path: "../VibeProtocol"),
    ],
    targets: [
        .target(
            name: "VibeTransport",
            dependencies: [
                .product(name: "SocketIO", package: "socket.io-client-swift"),
                .product(name: "VibeProtocol", package: "VibeProtocol"),
            ]
        ),
        .testTarget(name: "VibeTransportTests", dependencies: ["VibeTransport"]),
    ]
)
