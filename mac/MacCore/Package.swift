// swift-tools-version: 5.9
import PackageDescription

// The logic of the 9Vibe Mac app that needs no UI: finding Node and the host, the host's environment, its local API,
// the port probe and the QR code. Tested with `swift test` on macOS; the app target only draws it.
let package = Package(
    name: "MacCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MacCore", targets: ["MacCore"])],
    targets: [
        .target(name: "MacCore", resources: [.process("ThemeResources")]),
        .testTarget(name: "MacCoreTests", dependencies: ["MacCore"]),
    ]
)
