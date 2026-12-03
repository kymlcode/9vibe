import Foundation
import XCTest
@testable import MacCore

final class HostEnvironmentTests: XCTestCase {
    func testTheSafetySettingsAreAlwaysSet() {
        let env = HostEnvironment.make(base: [:], home: "/Users/me")
        XCTAssertEqual(env["VIBE9_TUNNEL"], "relay")
        XCTAssertEqual(env["VIBE9_BIND_HOST"], "127.0.0.1", "nothing on the Wi-Fi may reach the host's port")
        XCTAssertEqual(env["VIBE9_AUTO_INTEGRATIONS"], "0", "never writes into other tools' configs")
        XCTAssertEqual(env["VIBE9_AUTO_UPDATE"], "0")
        XCTAssertEqual(env["VIBE9_HOME"], "/Users/me/.9vibe")
        XCTAssertEqual(env["HOME"], "/Users/me")
        XCTAssertEqual(env["VIBE9_WORKER_URL"], "https://9vibe.cc")
        XCTAssertEqual(env["VIBE9_ENV"], "development")
    }

    func testInheritedVariablesThatWouldMoveThingsOrInjectCodeAreRemoved() {
        var base = ["PATH": "/usr/bin", "KEEP": "1"]
        for key in HostEnvironment.removed { base[key] = "x" }
        base["VIBE9_AUTO_UPDATE"] = "1"
        base["VIBE9_BIND_HOST"] = "0.0.0.0"
        let env = HostEnvironment.make(base: base, home: "/Users/me")
        for key in HostEnvironment.removed { XCTAssertNil(env[key], key) }
        XCTAssertEqual(env["PATH"], "/usr/bin")
        XCTAssertEqual(env["KEEP"], "1")
        XCTAssertEqual(env["VIBE9_AUTO_UPDATE"], "0", "an inherited opt-in must not survive")
        XCTAssertEqual(env["VIBE9_BIND_HOST"], "127.0.0.1")
    }

    func testTheCaptureProgramIsTheAppsOwnAndNeverAnInheritedOne() {
        let base = ["VIBE9_DESKTOP_STREAM": "/tmp/something"]
        XCTAssertNil(HostEnvironment.make(base: base, home: "/Users/me")["VIBE9_DESKTOP_STREAM"])
        XCTAssertEqual(HostEnvironment.make(base: base, home: "/Users/me", captureProgram: "/A.app/x")["VIBE9_DESKTOP_STREAM"], "/A.app/x")
    }

    func testTheRemovedListCoversTheVariablesTheShellLauncherClears() throws {
        // shared/tools/host-real.sh `unset`s these; the app must do the same or the two launchers would differ.
        let script = try String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/tools/host-real.sh").path, encoding: .utf8)
        let line = try XCTUnwrap(script.split(separator: "\n").first { $0.hasPrefix("unset ") })
        let names = line.dropFirst("unset ".count).split(separator: " ").map(String.init)
        XCTAssertEqual(Set(names), Set(HostEnvironment.removed))
    }

    func testEnvFilesThatWouldOverrideTheSettingsAreReported() throws {
        let t = NSTemporaryDirectory() + "maccore-env-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: t) }
        try FileManager.default.createDirectory(atPath: "\(t)/home/.9vibe", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: "\(t)/repo/host", withIntermediateDirectories: true)
        XCTAssertEqual(HostEnvironment.overridingEnvFiles(home: "\(t)/home", root: "\(t)/repo"), [])
        FileManager.default.createFile(atPath: "\(t)/repo/host/.env", contents: Data())
        XCTAssertEqual(HostEnvironment.overridingEnvFiles(home: "\(t)/home", root: "\(t)/repo"), ["\(t)/repo/host/.env"])
        FileManager.default.createFile(atPath: "\(t)/home/.9vibe/.env", contents: Data())
        XCTAssertEqual(HostEnvironment.overridingEnvFiles(home: "\(t)/home", root: "\(t)/repo").count, 2)
    }
}

final class HostPreflightTests: XCTestCase {
    let node = NodeInstall(path: "/opt/homebrew/bin/node", version: NodeVersion(major: 24, minor: 0, patch: 0))
    var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "maccore-pre-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: "\(root)/host/cli", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: "\(root)/host/cli/index.js", contents: Data())
        FileManager.default.createFile(atPath: "\(root)/host/index.js", contents: Data())
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func check(listening: Bool = false, healthy: Bool = false) -> StartRefusal? {
        HostPreflight.check(node: node, root: root, home: root + "/home", portListening: listening, hostHealthy: healthy)
    }

    func testAllClearStarts() { XCTAssertNil(check()) }

    func testNoNodeNoStart() {
        XCTAssertEqual(HostPreflight.check(node: nil, root: root, home: root, portListening: false, hostHealthy: false), .nodeMissing)
    }

    func testNoHostFolderNoStart() {
        XCTAssertEqual(HostPreflight.check(node: node, root: nil, home: root, portListening: false, hostHealthy: false), .hostFolderMissing)
        XCTAssertEqual(HostPreflight.check(node: node, root: root + "/nope", home: root, portListening: false, hostHealthy: false), .hostFolderMissing)
    }

    func testAnotherProgramOnThePortIsNeverStartedOver() {
        XCTAssertEqual(check(listening: true, healthy: false), .portUsedByOtherProgram, "the host would kill it")
    }

    func testAHostThatAlreadyAnswersIsNotARefusal() {
        XCTAssertNil(check(listening: true, healthy: true), "the app attaches to it instead of starting a second one")
    }

    func testAnEnvFileThatWouldOverrideTheSettingsRefuses() throws {
        FileManager.default.createFile(atPath: "\(root)/host/.env", contents: Data())
        XCTAssertEqual(check(), .envFileWouldOverride(["\(root)/host/.env"]))
    }
}
