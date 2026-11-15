import VibeProtocol
import VibeTransport
import VibeTransportTesting
import XCTest
@testable import VibeApp

/// FilesModel against a scripted host: what the screen shows when answers arrive late, out of order, or not at all.
@MainActor
final class FilesModelTests: XCTestCase {
    func listing(_ path: String, parent: String = "/", names: [String] = []) -> [String: Any] {
        ["success": true, "currentPath": path, "parentPath": parent, "truncated": false,
         "files": names.map { ["name": $0, "path": "\(path)/\($0)", "type": "file", "size": 5, "modified": 1_700_000_000_000] as [String: Any] }]
    }

    func model(_ reply: @escaping (String, [Any]) -> [Any]?) async throws -> (FilesModel, FakeWire, HostConnection) {
        let wire = FakeWire.admitting()
        wire.ackReply = reply
        let conn = HostConnection(endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!), identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (FilesModel(files: RemoteFiles(connection: { conn })), wire, conn)
    }

    func loaded(_ m: FilesModel) -> RemoteFiles.Listing? { if case .loaded(let l) = m.folder { return l } else { return nil } }

    /// Let queued main-actor work run (the fake delivers answers from a Task).
    func settle() async { for _ in 0..<5 { await Task.yield() } }

    func testAnOlderAnswerThatArrivesLateIsDropped() async throws {
        var calls = 0
        let (m, wire, _) = try await model { event, items in
            calls += 1
            let path = ((items.first as? [String: Any])?["dirPath"] as? String) ?? "/home"
            return [self.listing(path, names: [path.replacingOccurrences(of: "/", with: "")])]
        }
        wire.holdAcks = true
        // Tap folder A, then folder B before A has answered.
        let a = Task { await m.open("/a") }
        await settle()
        let b = Task { await m.open("/b") }
        await settle()
        XCTAssertEqual(wire.heldAckCount, 2)
        wire.releaseHeldAcks([1, 0])           // B answers first, then A, which is stale by now
        await a.value; await b.value
        XCTAssertEqual(loaded(m)?.path, "/b", "the screen shows the folder the user asked for last")
        XCTAssertEqual(loaded(m)?.entries.map(\.name), ["b"])
    }

    func testAnswersInOrderAlsoEndOnTheLastFolder() async throws {
        let (m, wire, _) = try await model { _, items in [self.listing(((items.first as? [String: Any])?["dirPath"] as? String) ?? "/home")] }
        wire.holdAcks = true
        let a = Task { await m.open("/a") }; await settle()
        let b = Task { await m.open("/b") }; await settle()
        wire.releaseHeldAcks([0, 1])
        await a.value; await b.value
        XCTAssertEqual(loaded(m)?.path, "/b")
    }

    func testReloadKeepsWhatIsOnScreenUntilTheAnswerArrives() async throws {
        var version = 1
        let (m, wire, _) = try await model { _, _ in [self.listing("/home", names: ["v\(version)"])] }
        await m.open(nil)
        XCTAssertEqual(loaded(m)?.entries.map(\.name), ["v1"])
        version = 2
        wire.holdAcks = true
        let reload = Task { await m.reload() }
        await settle()
        XCTAssertEqual(loaded(m)?.entries.map(\.name), ["v1"], "no spinner flash over a folder that is already showing")
        wire.releaseHeldAcks([0]); await reload.value
        XCTAssertEqual(loaded(m)?.entries.map(\.name), ["v2"])
    }

    func testANewFolderShowsTheSpinnerNotTheOldFolder() async throws {
        let (m, wire, _) = try await model { _, items in [self.listing(((items.first as? [String: Any])?["dirPath"] as? String) ?? "/home")] }
        await m.open("/a")
        wire.holdAcks = true
        let next = Task { await m.open("/b") }
        await settle()
        XCTAssertEqual(m.folder, .loading, "another folder must not be shown under the new folder's name")
        wire.releaseHeldAcks([0]); await next.value
        XCTAssertEqual(loaded(m)?.path, "/b")
    }

    func testUpGoesToTheListingsParentAndStopsAtTheTop() async throws {
        let (m, wire, _) = try await model { _, items in
            let path = ((items.first as? [String: Any])?["dirPath"] as? String) ?? "/h/me"
            return [self.listing(path, parent: path == "/" ? "/" : "/")]
        }
        await m.open("/h")
        await m.up()
        XCTAssertEqual(loaded(m)?.path, "/")
        let before = wire.emitted("getFiles").count
        await m.up()
        XCTAssertEqual(wire.emitted("getFiles").count, before, "at the top there is nowhere to go and nothing is asked")
    }

    func testFailuresBecomeMessagesNotCrashes() async throws {
        let cases: [(String, FilesModel.Failure)] = [
            ("Access denied", .accessDenied), ("Directory not found", .notFound), ("ENOENT: boom", .host("ENOENT: boom")),
        ]
        for (text, expected) in cases {
            let (m, _, _) = try await model { _, _ in [["success": false, "error": text] as [String: Any]] }
            await m.open(nil)
            XCTAssertEqual(m.folder, .failed(expected), text)
        }
        let (m, _, _) = try await model { _, _ in nil }
        await m.open(nil)                       // no answer at all
        if case .failed = m.folder {} else { XCTFail("a host that never answers is a failure, not an endless spinner: \(m.folder)") }
        let gone = FilesModel(files: RemoteFiles(connection: { nil }))
        await gone.open(nil)
        XCTAssertEqual(gone.folder, .failed(.notConnected))
    }

    func testAFolderThatCannotBeOpenedLeavesThePersonWhereTheyWere() async throws {
        let (m, wire, _) = try await model { _, items in
            let path = ((items.first as? [String: Any])?["dirPath"] as? String) ?? "/home"
            return path == "/home/.ssh" ? [["success": false, "error": "Access denied"] as [String: Any]] : [self.listing(path, parent: "/", names: ["x"])]
        }
        await m.open("/home")
        await m.open("/home/.ssh")
        XCTAssertEqual(loaded(m)?.path, "/home", "still showing the folder that worked, not an error screen with no way out")
        XCTAssertEqual(m.notice, .accessDenied)
        await m.reload()
        XCTAssertEqual(wire.emitted("getFiles").last.flatMap { ($0.first as? [String: Any])?["dirPath"] as? String }, "/home",
                       "refresh reloads the folder on screen, not the one that was refused")
        XCTAssertNil(m.notice, "a later success clears the notice")
    }

    func testAnOlderFailureThatArrivesLateIsDropped() async throws {
        let (m, wire, _) = try await model { _, items in
            let path = ((items.first as? [String: Any])?["dirPath"] as? String) ?? "/home"
            return path == "/bad" ? [["success": false, "error": "Access denied"] as [String: Any]] : [self.listing(path, names: ["ok"])]
        }
        await m.open("/home")
        wire.holdAcks = true
        let bad = Task { await m.open("/bad") }; await settle()
        let good = Task { await m.open("/good") }; await settle()
        wire.releaseHeldAcks([1, 0])           // /good answers, then the refusal for /bad, which is stale by then
        await bad.value; await good.value
        XCTAssertEqual(loaded(m)?.path, "/good")
        XCTAssertNil(m.notice, "no alert from a folder the person has already moved on from")
    }

    func testHiddenFilesSwitchDoesNotClaimAStateThatFailedToLoad() async throws {
        var offline = false
        let (m, _, _) = try await model { _, _ in offline ? [["success": false, "error": "Directory not found"] as [String: Any]] : [self.listing("/home", names: ["a"])] }
        await m.open(nil)
        XCTAssertFalse(m.showHidden)
        offline = true
        await m.toggleHidden()
        XCTAssertFalse(m.showHidden, "the list on screen is still the one without hidden files, so the switch stays off")
        XCTAssertEqual(m.notice, .notFound)
        offline = false
        await m.toggleHidden()
        XCTAssertTrue(m.showHidden)
    }

    func testAPipeIsNeverRead() async throws {
        let (m, wire, _) = try await model { _, _ in nil }
        let pipe = RemoteFiles.Entry(name: "random", path: "/dev/random", kind: .file, size: nil, modified: nil)
        let state = await m.readText(pipe)
        XCTAssertEqual(state, .unavailable(.notAFile))
        XCTAssertTrue(wire.emitted("readFile").isEmpty, "a read of a pipe or device never ends and blocks the computer's host")
    }

    func testTheFirstLoadFailingHasNothingToFallBackTo() async throws {
        let (m, _, _) = try await model { _, _ in [["success": false, "error": "Access denied"] as [String: Any]] }
        await m.open(nil)
        XCTAssertEqual(m.folder, .failed(.accessDenied))
        XCTAssertNil(m.notice)
    }

    func testToggleHiddenAsksAgainWithTheFlag() async throws {
        let (m, wire, _) = try await model { _, _ in [self.listing("/home")] }
        await m.open(nil)
        await m.toggleHidden()
        let flags = wire.emitted("getFiles").compactMap { ($0.first as? [String: Any])?["showHidden"] as? Bool }
        XCTAssertEqual(flags, [false, true])
    }

    func testAFileThatCannotBeShownAsksNothing() async throws {
        let (m, wire, _) = try await model { _, _ in nil }
        let big = RemoteFiles.Entry(name: "big.log", path: "/big.log", kind: .file, size: 70_000, modified: nil)
        let zip = RemoteFiles.Entry(name: "a.zip", path: "/a.zip", kind: .binary, size: 10, modified: nil)
        let bigState = await m.readText(big), zipState = await m.readText(zip)
        XCTAssertEqual(bigState, .unavailable(.tooLarge(bytes: 70_000)))
        XCTAssertEqual(zipState, .unavailable(.binary))
        XCTAssertTrue(wire.emitted("readFile").isEmpty, "no round trip for a file that can only fail")
    }

    func testReadingMapsTheHostsAnswers() async throws {
        let (m, _, _) = try await model { event, items in
            let path = ((items.first as? [String: Any])?["filePath"] as? String) ?? ""
            switch path {
            case "/ok.txt": return [["success": true, "content": "hello"] as [String: Any]]
            case "/png.txt": return [["success": true, "content": "\u{0}\u{0}\u{0}"] as [String: Any]]
            case "/denied.txt": return [["success": false, "error": "Access denied"] as [String: Any]]
            default: return nil
            }
        }
        func entry(_ n: String) -> RemoteFiles.Entry { .init(name: n, path: "/\(n)", kind: .file, size: 3, modified: nil) }
        let ok = await m.readText(entry("ok.txt")), png = await m.readText(entry("png.txt")), denied = await m.readText(entry("denied.txt"))
        XCTAssertEqual(ok, .loaded("hello"))
        XCTAssertEqual(png, .unavailable(.binary), "content that is not text, behind a text-looking name")
        XCTAssertEqual(denied, .failed(.accessDenied))
    }
}
