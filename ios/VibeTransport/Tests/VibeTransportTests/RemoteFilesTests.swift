import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// RemoteFiles against a scripted host. What a scripted host cannot prove (that these shapes are the real ones) is
/// checked by `LiveHostTests.testFileBrowsingAgainstTheRealHost`.
@MainActor
final class RemoteFilesTests: XCTestCase {
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)

    /// A host with a fixed answer per event; every request is recorded on the wire.
    func admitted(_ reply: @escaping (String, [Any]) -> [Any]?) async throws -> (HostConnection, FakeWire) {
        let wire = FakeWire.admitting()
        wire.ackReply = reply
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (conn, wire)
    }

    func files(_ conn: HostConnection?) -> RemoteFiles { RemoteFiles(connection: { conn }) }

    static let listing: [String: Any] = [
        "success": true, "currentPath": "/home/me", "parentPath": "/home", "truncated": false,
        "files": [
            ["name": "docs", "path": "/home/me/docs", "type": "folder", "size": NSNull(), "sizeFormatted": NSNull(), "modified": 1_700_000_000_000],
            ["name": "notes.txt", "path": "/home/me/notes.txt", "type": "file", "size": 120, "sizeFormatted": "120B", "modified": 1_700_000_500_000.0],
            ["name": "a.zip", "path": "/home/me/a.zip", "type": "binary", "size": 2048, "sizeFormatted": "2.0KB", "modified": 1],
        ] as [[String: Any]],
    ]

    // MARK: request shape

    func testListingHomeSendsAnObjectWithNoPath() async throws {
        let (conn, wire) = try await admitted { _, _ in [Self.listing] }
        _ = try await files(conn).list()
        let sent = try XCTUnwrap(wire.emitted.last { $0.event == "getFiles" })
        let payload = try XCTUnwrap(sent.items.first as? [String: Any], "the host destructures an object; a bare string would list home by accident")
        XCTAssertNil(payload["dirPath"], "home is asked for by leaving the path out")
        XCTAssertEqual(payload["showHidden"] as? Bool, false)
    }

    func testListingAFolderSendsItsPathAndTheHiddenFlag() async throws {
        let (conn, wire) = try await admitted { _, _ in [Self.listing] }
        _ = try await files(conn).list("/home/me/docs", showHidden: true)
        let payload = try XCTUnwrap(wire.emitted.last { $0.event == "getFiles" }?.items.first as? [String: Any])
        XCTAssertEqual(payload["dirPath"] as? String, "/home/me/docs")
        XCTAssertEqual(payload["showHidden"] as? Bool, true)
    }

    func testReadSendsAnObjectWithFilePath() async throws {
        let (conn, wire) = try await admitted { _, _ in [["success": true, "content": "hi"] as [String: Any]] }
        let file = try await files(conn).readText("/home/me/notes.txt")
        XCTAssertEqual(file, RemoteFiles.TextFile(path: "/home/me/notes.txt", content: "hi"))
        let payload = try XCTUnwrap(wire.emitted.last { $0.event == "readFile" }?.items.first as? [String: Any])
        XCTAssertEqual(payload["filePath"] as? String, "/home/me/notes.txt")
    }

    // MARK: parsing

    func testListingIsParsedAndKeptInTheHostsOrder() async throws {
        let (conn, _) = try await admitted { _, _ in [Self.listing] }
        let l = try await files(conn).list()
        XCTAssertEqual(l.path, "/home/me")
        XCTAssertEqual(l.parent, "/home")
        XCTAssertFalse(l.isTop)
        XCTAssertFalse(l.truncated)
        XCTAssertEqual(l.entries.map(\.name), ["docs", "notes.txt", "a.zip"])
        XCTAssertEqual(l.entries.map(\.kind), [.folder, .file, .binary])
        XCTAssertNil(l.entries[0].size, "a folder has no size")
        XCTAssertEqual(l.entries[1].size, 120)
        XCTAssertEqual(l.entries[1].modified, Date(timeIntervalSince1970: 1_700_000_500), "epoch milliseconds, whether the host sent an Int or a Double")
        XCTAssertEqual(l.entries[0].modified, Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testTheTopOfTheDiskIsItsOwnParent() async throws {
        var top = Self.listing
        top["currentPath"] = "/"; top["parentPath"] = "/"; top["files"] = [] as [[String: Any]]
        let (conn, _) = try await admitted { _, _ in [top] }
        let l = try await files(conn).list("/")
        XCTAssertTrue(l.isTop)
        XCTAssertTrue(l.entries.isEmpty)
    }

    func testKindComesFromTheTypeFieldNotFromPosition() async throws {
        // A link to a folder is not sorted with the folders (the host sorts by Dirent.isDirectory), but its type says folder.
        var odd = Self.listing
        odd["files"] = [
            ["name": "a.txt", "path": "/x/a.txt", "type": "file", "size": 1, "modified": 1],
            ["name": "link-to-dir", "path": "/x/link-to-dir", "type": "folder", "size": NSNull(), "modified": 1],
        ] as [[String: Any]]
        let (conn, _) = try await admitted { _, _ in [odd] }
        let l = try await files(conn).list()
        XCTAssertEqual(l.entries.first { $0.name == "link-to-dir" }?.kind, .folder)
        XCTAssertEqual(l.entries.first { $0.name == "a.txt" }?.kind, .file)
    }

    func testTruncationIsReported() async throws {
        var t = Self.listing
        t["truncated"] = true
        let (conn, _) = try await admitted { _, _ in [t] }
        let listing = try await files(conn).list()
        XCTAssertTrue(listing.truncated)
    }

    func testEntriesWithoutNameOrPathAreSkippedNotFatal() async throws {
        var m = Self.listing
        m["files"] = [["name": "ok", "path": "/x/ok", "type": "file", "size": 1, "modified": 1], ["path": "/x/nameless"], ["name": "pathless"], ["x": 1]] as [[String: Any]]
        let (conn, _) = try await admitted { _, _ in [m] }
        let listing = try await files(conn).list()
        XCTAssertEqual(listing.entries.map(\.name), ["ok"])
    }

    func testUnknownTypeIsTreatedAsAFile() async throws {
        var m = Self.listing
        m["files"] = [["name": "pipe", "path": "/x/pipe", "type": "fifo", "size": 0, "modified": 1]] as [[String: Any]]
        let (conn, _) = try await admitted { _, _ in [m] }
        let listing = try await files(conn).list()
        XCTAssertEqual(listing.entries.first?.kind, .file)
    }

    func testPreviewIsOfferedOnlyForSmallTextFiles() {
        func e(_ kind: RemoteFiles.Kind, _ size: Int?) -> RemoteFiles.Entry { .init(name: "n", path: "/n", kind: kind, size: size, modified: nil) }
        XCTAssertTrue(e(.file, 0).canPreview, "an empty file is a file")
        XCTAssertTrue(e(.file, 65_536).canPreview)
        XCTAssertFalse(e(.file, 65_537).canPreview, "the host answers with an empty body and streamInstead above 64 KiB")
        XCTAssertFalse(e(.binary, 10).canPreview)
        XCTAssertFalse(e(.folder, nil).canPreview)
        // The host sends `size: null` for everything that is not a regular file, not only for folders: a pipe or a device is
        // type "file" with no size. Reading one never ends and blocks the host, so it must not be offered.
        XCTAssertFalse(e(.file, nil).canPreview, "a named pipe or /dev/random: type file, size null")
    }

    func testAPipeIsListedAsAFileWithNoSizeAndIsNotPreviewable() async throws {
        var m = Self.listing
        m["files"] = [["name": "random", "path": "/dev/random", "type": "file", "size": NSNull(), "sizeFormatted": NSNull(), "modified": 1]] as [[String: Any]]
        let (conn, _) = try await admitted { _, _ in [m] }
        let entry = try await files(conn).list("/dev").entries[0]
        XCTAssertEqual(entry.kind, .file)
        XCTAssertNil(entry.size)
        XCTAssertFalse(entry.canPreview)
    }

    // MARK: failures

    func testHostErrorTextsMapToTheirCases() async throws {
        let table: [(String, RemoteFiles.FileError)] = [
            ("Access denied", .accessDenied), ("Directory not found", .notFound), ("File not found", .notFound),
            ("Cannot open binary file", .binary), ("File too large (2.0MB). Max 1.0MB", .tooLarge(bytes: nil)),
            ("Not a regular file", .notAFile),
            ("EPERM: operation not permitted, scandir '/Users/x/Desktop'", .accessDenied), ("EACCES: permission denied, open '/x'", .accessDenied),
            ("ENOTDIR: not a directory, scandir '/x'", .host("ENOTDIR: not a directory, scandir '/x'")), ("", .host("")),
        ]
        for (text, expected) in table {
            let (conn, _) = try await admitted { _, _ in [["success": false, "error": text] as [String: Any]] }
            do { _ = try await files(conn).list(); XCTFail("must throw for \(text)") }
            catch { XCTAssertEqual(error as? RemoteFiles.FileError, expected, text) }
        }
    }

    func testAFileOverSixtyFourKiBIsNotAnEmptyFile() async throws {
        // The host's answer for 65537...1048576 bytes: success, content "" and streamInstead. Reading that as an empty file would be a lie.
        let (conn, _) = try await admitted { _, _ in [["success": true, "content": "", "streamInstead": true, "size": 70_000] as [String: Any]] }
        do { _ = try await files(conn).readText("/big.log"); XCTFail("must not return content") }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, .tooLarge(bytes: 70_000)) }
    }

    func testBinaryContentBehindATextNameIsRefused() async throws {
        // The host decides "binary" from the extension alone: a .png is a "file" to it and comes back as mangled text.
        let png = "\u{FFFD}PNG\r\n\u{1A}\n\u{0}\u{0}\u{0}\rIHDR\u{0}\u{0}"
        let (conn, _) = try await admitted { _, _ in [["success": true, "content": png] as [String: Any]] }
        do { _ = try await files(conn).readText("/x.png"); XCTFail("must not show a PNG as text") }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, .binary) }
        XCTAssertFalse(RemoteFiles.looksBinary(""), "an empty file is text")
        XCTAssertFalse(RemoteFiles.looksBinary("héllo 世界 ✓\n\ttabs and \u{1B}[0m escapes are fine"))
        XCTAssertFalse(RemoteFiles.looksBinary("one stray \u{FFFD} in a long enough line of ordinary text, which is just a bad byte somewhere"))
        XCTAssertTrue(RemoteFiles.looksBinary("text then a NUL \u{0} inside"))
    }

    func testAnEmptyFileIsAnEmptyString() async throws {
        let (conn, _) = try await admitted { _, _ in [["success": true, "content": ""] as [String: Any]] }
        let file = try await files(conn).readText("/empty")
        XCTAssertEqual(file.content, "")
    }

    func testMalformedRepliesAreBadRepliesNotCrashes() async throws {
        let bad: [[Any]] = [[NSNull()], [], [["success": true] as [String: Any]], [["success": true, "files": "x", "currentPath": "/", "parentPath": "/"] as [String: Any]], [["success": "yes"] as [String: Any]]]
        for reply in bad {
            let (conn, _) = try await admitted { _, _ in reply }
            do { _ = try await files(conn).list(); XCTFail("must throw: \(reply)") }
            catch let e as HostError { if case .badReply = e {} else { XCTFail("\(e) for \(reply)") } }
            catch let e as RemoteFiles.FileError { XCTAssertEqual(e, .host(""), "success:\"yes\" is not success; \(reply)") }
        }
        let (conn, _) = try await admitted { _, _ in [["success": true] as [String: Any]] }
        do { _ = try await files(conn).readText("/x"); XCTFail() } catch let e as HostError { if case .badReply = e {} else { XCTFail("\(e)") } }
    }

    func testNoAnswerIsATimeoutAndNoConnectionIsNotConnected() async throws {
        let (conn, _) = try await admitted { _, _ in nil }
        do { _ = try await files(conn).list(timeout: 1); XCTFail() } catch { XCTAssertEqual(error as? HostError, .timeout) }
        do { _ = try await files(nil).list(); XCTFail() } catch { XCTAssertEqual(error as? RemoteFiles.FileError, .notConnected) }
        do { _ = try await files(nil).readText("/x"); XCTFail() } catch { XCTAssertEqual(error as? RemoteFiles.FileError, .notConnected) }
    }

    // MARK: the link drops with a request in flight

    /// What a request does within `seconds`: its error, or "still waiting". A broken implementation must FAIL the test, not hang it.
    enum Outcome { case failed(Error), succeeded, stillWaiting }
    func outcome(of task: Task<RemoteFiles.Listing, Error>, within seconds: Double) async -> Outcome {
        let deadline = Date().addingTimeInterval(seconds)
        let box = Box()
        let watcher = Task { do { _ = try await task.value; box.result = .succeeded } catch { box.result = .failed(error) } }
        while box.result == nil, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        defer { task.cancel(); watcher.cancel() }
        return box.result ?? .stillWaiting
    }
    final class Box { var result: Outcome? }

    func testARequestInFlightFailsAtOnceWhenTheLinkDrops() async throws {
        let (conn, wire) = try await admitted { _, _ in [Self.listing] }
        wire.holdAcks = true
        let task = Task { try await self.files(conn).list(timeout: 15) }
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(wire.heldAckCount, 1)
        wire.drop()
        switch await outcome(of: task, within: 2) {
        case .failed(let e as HostError): if case .connectionLost = e {} else { XCTFail("expected connectionLost, got \(e)") }
        case .failed(let e): XCTFail("unexpected error \(e)")
        case .succeeded: XCTFail("a dropped link cannot succeed")
        case .stillWaiting: XCTFail("still waiting 2 s after the link dropped: the request would wait out its whole 15 s timeout")
        }
        wire.releaseHeldAcks([0])               // the late answer must not crash or resume twice
        for _ in 0..<5 { await Task.yield() }
    }

    func testClosingTheConnectionFailsWhatIsWaiting() async throws {
        let (conn, wire) = try await admitted { _, _ in [Self.listing] }
        wire.holdAcks = true
        let task = Task { try await self.files(conn).list(timeout: 15) }
        for _ in 0..<5 { await Task.yield() }
        conn.close()
        switch await outcome(of: task, within: 2) {
        case .failed(let e as HostError): if case .connectionLost = e {} else { XCTFail("\(e)") }
        default: XCTFail("closing the connection must fail what is waiting on it, at once")
        }
    }

    func testFinishedRequestsLeaveNothingBehind() async throws {
        let (conn, _) = try await admitted { _, _ in [Self.listing] }
        for _ in 0..<5 { _ = try await files(conn).list() }
        XCTAssertEqual(conn.pendingRequestCount, 0, "a request that was answered must not stay in the table of waiting requests")
        conn.close()
        XCTAssertEqual(conn.pendingRequestCount, 0)
    }

    func testATimedOutRequestLeavesNothingBehind() async throws {
        let (conn, _) = try await admitted { _, _ in nil }
        do { _ = try await files(conn).list(timeout: 1); XCTFail() } catch { XCTAssertEqual(error as? HostError, .timeout) }
        XCTAssertEqual(conn.pendingRequestCount, 0)
    }

    func testCloseThenALateAnswerIsIgnored() async throws {
        let (conn, wire) = try await admitted { _, _ in [Self.listing] }
        wire.holdAcks = true
        let task = Task { try await self.files(conn).list(timeout: 15) }
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(conn.pendingRequestCount, 1)
        conn.close()
        switch await outcome(of: task, within: 2) {
        case .failed(let e as HostError): if case .connectionLost = e {} else { XCTFail("\(e)") }
        default: XCTFail("close must fail what is waiting")
        }
        XCTAssertEqual(conn.pendingRequestCount, 0)
        wire.releaseHeldAcks([0])               // the host answers after we gave up: must not resume twice (that would trap)
        for _ in 0..<5 { await Task.yield() }
    }

    func testTwoRequestsOneDropBothFailAtOnceWithDifferentTimeouts() async throws {
        let (conn, wire) = try await admitted { _, _ in [Self.listing] }
        wire.holdAcks = true
        let a = Task { try await self.files(conn).list(timeout: 15) }
        let b = Task { try await self.files(conn).readText("/x", timeout: 60) }
        for _ in 0..<8 { await Task.yield() }
        XCTAssertEqual(conn.pendingRequestCount, 2)
        wire.drop()
        for task in [a, Task<RemoteFiles.Listing, Error> { _ = try await b.value; throw HostError.timeout }] {
            switch await outcome(of: task, within: 2) {
            case .failed(let e as HostError): if case .connectionLost = e {} else { XCTFail("\(e)") }
            default: XCTFail("both requests must fail at once, whatever their own timeout")
            }
        }
        XCTAssertEqual(conn.pendingRequestCount, 0)
    }

    // MARK: the connection can be replaced

    func testEveryCallUsesTheCurrentConnection() async throws {
        let (a, wireA) = try await admitted { _, _ in [Self.listing] }
        let (b, wireB) = try await admitted { _, _ in [Self.listing] }
        var current: HostConnection? = a
        let rf = RemoteFiles(connection: { current })
        _ = try await rf.list()
        current = b                       // the app reconnected: a new object replaces the old one
        _ = try await rf.list()
        current = nil                     // and between a drop and the next connect there is none
        do { _ = try await rf.list(); XCTFail() } catch { XCTAssertEqual(error as? RemoteFiles.FileError, .notConnected) }
        XCTAssertEqual(wireA.emitted.filter { $0.event == "getFiles" }.count, 1)
        XCTAssertEqual(wireB.emitted.filter { $0.event == "getFiles" }.count, 1, "the second call went to the new connection, not the stale one")
    }

    // MARK: Stage 5 file write, create, rename, delete

    func testChildPathAndParentPathRejectTraversalAndJoinCleanly() {
        XCTAssertEqual(RemoteFiles.childPath(in: "/Users/me/work", named: "app.swift"), "/Users/me/work/app.swift")
        XCTAssertEqual(RemoteFiles.childPath(in: "/", named: "tmp"), "/tmp")
        XCTAssertEqual(RemoteFiles.childPath(in: "C:\\Users\\me", named: "notes.txt"), "C:\\Users\\me\\notes.txt")
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: ""))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: "   "))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: "."))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: ".."))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: "../secret"))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: "a/b"))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: "a\\b"))
        XCTAssertNil(RemoteFiles.childPath(in: "/Users/me", named: "a\u{0}b"))
        XCTAssertEqual(RemoteFiles.parentPath(of: "/Users/me/work/a.txt"), "/Users/me/work")
        XCTAssertEqual(RemoteFiles.parentPath(of: "/file"), "/")
    }

    func testWriteCreateRenameDeleteSendExpectedEventsAndMapErrors() async throws {
        var calls: [(String, [String: Any])] = []
        let (conn, _) = try await admitted { event, payload in
            let dict = (payload.first as? [String: Any]) ?? [:]
            calls.append((event, dict))
            if event == "createItem", (dict["itemPath"] as? String)?.hasSuffix("dup.txt") == true {
                return [["success": false, "error": "Item already exists"] as [String: Any]]
            }
            return [["success": true] as [String: Any]]
        }
        let rf = files(conn)
        try await rf.createItem(at: "/work/new.txt", isFolder: false)
        try await rf.createItem(at: "/work/sub", isFolder: true)
        try await rf.writeText("/work/new.txt", content: "hello stage 5")
        try await rf.renameItem(from: "/work/new.txt", to: "/work/renamed.txt")
        try await rf.deleteItem(at: "/work/renamed.txt")

        XCTAssertEqual(calls.map(\.0), ["createItem", "createItem", "writeFile", "renameItem", "deleteItem"])
        XCTAssertEqual(calls[0].1["type"] as? String, "file")
        XCTAssertEqual(calls[1].1["type"] as? String, "folder")
        XCTAssertEqual(calls[2].1["content"] as? String, "hello stage 5")
        XCTAssertEqual(calls[3].1["oldPath"] as? String, "/work/new.txt")
        XCTAssertEqual(calls[3].1["newPath"] as? String, "/work/renamed.txt")
        XCTAssertEqual(calls[4].1["itemPath"] as? String, "/work/renamed.txt")

        do {
            try await rf.createItem(at: "/work/dup.txt", isFolder: false)
            XCTFail("expected alreadyExists")
        } catch {
            XCTAssertEqual(error as? RemoteFiles.FileError, .alreadyExists)
        }

        let oversized = String(repeating: "a", count: RemoteFiles.writeLimit + 1)
        do {
            try await rf.writeText("/work/big.txt", content: oversized)
            XCTFail("expected tooLarge")
        } catch let RemoteFiles.FileError.tooLarge(bytes) {
            XCTAssertEqual(bytes, RemoteFiles.writeLimit + 1)
        }
    }
}
