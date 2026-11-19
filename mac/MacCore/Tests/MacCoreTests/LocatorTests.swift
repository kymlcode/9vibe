import Foundation
import XCTest
@testable import MacCore

final class NodeVersionTests: XCTestCase {
    func testParsesWithAndWithoutTheV() {
        XCTAssertEqual(NodeVersion.parse("v22.14.0"), NodeVersion(major: 22, minor: 14, patch: 0))
        XCTAssertEqual(NodeVersion.parse("26.13.1\n"), NodeVersion(major: 26, minor: 13, patch: 1))
    }

    func testRefusesAnythingThatIsNotThreeNumbers() {
        for bad in ["", "v22", "v22.14", "22.14.0.1", "v22.x.0", "node v22.14.0", "v-1.0.0", "22..0"] {
            XCTAssertNil(NodeVersion.parse(bad), bad)
        }
    }

    func testTheMinimumIsExactlyTwentyTwoFourteen() {
        XCTAssertFalse(NodeVersion(major: 22, minor: 13, patch: 99).isSupported)
        XCTAssertTrue(NodeVersion(major: 22, minor: 14, patch: 0).isSupported)
        XCTAssertFalse(NodeVersion(major: 20, minor: 99, patch: 0).isSupported)
        XCTAssertTrue(NodeVersion(major: 26, minor: 0, patch: 0).isSupported)
    }

    func testVersionsOrderNumericallyNotAsText() {
        XCTAssertGreaterThan(NodeVersion.parse("v22.14.0")!, NodeVersion.parse("v22.9.9")!)
        XCTAssertGreaterThan(NodeVersion.parse("v100.0.0")!, NodeVersion.parse("v22.0.0")!)
    }
}

final class NodeLocatorTests: XCTestCase {
    var home = ""

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "maccore-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    @discardableResult
    func fakeNode(_ rel: String) throws -> String {
        let path = "\(home)/\(rel)"
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return path
    }

    func testTakesTheFirstCandidateThatIsNewEnough() throws {
        let old = try fakeNode("a/bin/node"), new = try fakeNode("b/bin/node")
        let versions = [old: "v20.1.0", new: "v24.0.0"]
        let found = NodeLocator.find(home: home, pathEnv: "\(home)/a/bin:\(home)/b/bin") { versions[$0] }
        XCTAssertEqual(found?.path, new)
        XCTAssertEqual(found?.version, NodeVersion(major: 24, minor: 0, patch: 0))
    }

    func testReturnsNilWhenNothingIsNewEnoughOrNothingAnswers() throws {
        let p = try fakeNode("a/bin/node")
        XCTAssertNil(NodeLocator.find(home: home, pathEnv: "\(home)/a/bin") { _ in "v20.0.0" })
        XCTAssertNil(NodeLocator.find(home: home, pathEnv: "\(home)/a/bin") { _ in nil })
        XCTAssertNil(NodeLocator.find(home: home, pathEnv: "\(home)/a/bin") { _ in "garbage" }, p)
    }

    func testAPathThatIsNotExecutableIsNeverAsked() throws {
        let p = "\(home)/c/bin/node"
        try FileManager.default.createDirectory(atPath: "\(home)/c/bin", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(), attributes: [.posixPermissions: 0o644])
        var asked: [String] = []
        _ = NodeLocator.find(home: home, pathEnv: "\(home)/c/bin") { asked.append($0); return "v24.0.0" }
        XCTAssertFalse(asked.contains(p))
    }

    func testNvmVersionsAreTriedNewestFirstAndDuplicatesAreDropped() throws {
        try fakeNode(".nvm/versions/node/v22.9.0/bin/node")
        try fakeNode(".nvm/versions/node/v24.1.0/bin/node")
        try fakeNode(".nvm/versions/node/v22.14.2/bin/node")
        let list = NodeLocator.candidatePaths(home: home, pathEnv: "/usr/bin:/usr/bin")
        let nvm = list.filter { $0.contains(".nvm") }
        XCTAssertEqual(nvm.map { ($0 as NSString).pathComponents.dropLast(2).last }, ["v24.1.0", "v22.14.2", "v22.9.0"])
        XCTAssertEqual(list.filter { $0 == "/usr/bin/node" }.count, 1)
    }
}

final class HostLocatorTests: XCTestCase {
    var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "maccore-host-\(UUID().uuidString)"
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func makeHost(_ at: String) throws {
        try FileManager.default.createDirectory(atPath: "\(at)/host/cli", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: "\(at)/host/cli/index.js", contents: Data())
        FileManager.default.createFile(atPath: "\(at)/host/index.js", contents: Data())
    }

    func testAFolderIsAHostOnlyWithBothEntryFiles() throws {
        try FileManager.default.createDirectory(atPath: "\(root)/host/cli", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: "\(root)/host/cli/index.js", contents: Data())
        XCTAssertFalse(HostLocator.isHostRoot(root), "the server entry is missing")
        FileManager.default.createFile(atPath: "\(root)/host/index.js", contents: Data())
        XCTAssertTrue(HostLocator.isHostRoot(root))
    }

    func testTheSavedChoiceWinsThenTheBundledCopy() throws {
        let saved = "\(root)/saved", bundled = "\(root)/res"
        try makeHost(saved); try makeHost("\(bundled)/9vibe")
        XCTAssertEqual(HostLocator.find(saved: saved, home: root, bundledResources: bundled), saved)
        XCTAssertEqual(HostLocator.find(saved: "\(root)/nope", home: root, bundledResources: bundled), "\(bundled)/9vibe")
        XCTAssertNil(HostLocator.find(saved: nil, home: root, bundledResources: nil))
    }
}
