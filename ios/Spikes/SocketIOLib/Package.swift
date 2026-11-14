// swift-tools-version: 5.10
import PackageDescription

// SPIKE, not product code: does the off-the-shelf Swift Socket.IO client interoperate with our host?
// Versions are pinned exactly; the result decides whether VibeTransport builds on it or on URLSession.
let package = Package(
    name: "SocketIOLibSpike",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [
        .package(url: "https://github.com/socketio/socket.io-client-swift", exact: "16.1.1"),
        .package(path: "../../VibeProtocol"),
    ],
    targets: [
        .executableTarget(
            name: "sio-spike",
            dependencies: [
                .product(name: "SocketIO", package: "socket.io-client-swift"),
                .product(name: "VibeProtocol", package: "VibeProtocol"),
            ]
        ),
    ]
)
