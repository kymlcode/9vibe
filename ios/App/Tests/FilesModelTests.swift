import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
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

    // MARK: big files and pictures (download)

    func frame(_ id: UInt32, _ offset: Int, _ payload: Data) -> Data {
        var d = Data()
        for v in [id, UInt32(offset)] { d.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)]) }
        return d + payload
    }

    /// A host that serves `files` (path -> bytes) through `readFile` (small ones, as the real one does) and `download:start`
    /// (frames of at most 1000 bytes; the first twenty overtake the answer, the rest follow it).
    func fileHost(_ files: [String: Data], wire: FakeWire = FakeWire.admitting()) async throws -> (FilesModel, FakeWire) {
        var next: UInt32 = 10
        wire.ackReply = { event, items in
            let path = ((items.first as? [String: Any])?["filePath"] as? String) ?? ""
            guard let bytes = files[path] else { return [["success": false, "error": "Not found"] as [String: Any]] }
            switch event {
            case "readFile":
                if bytes.count > 65_536 { return [["success": true, "content": "", "streamInstead": true, "size": bytes.count] as [String: Any]] }
                return [["success": true, "content": String(decoding: bytes, as: UTF8.self)] as [String: Any]]
            case "download:start":
                next += 1
                // A few frames can overtake the answer (the order the real host's events can take); the rest follows it. The phone
                // keeps only a bounded number of frames from before the answer, so a test that sent everything first would be wrong.
                let id = next
                var pieces: [(Int, Int)] = []
                var at = 0
                while at < bytes.count { pieces.append((at, min(at + 1000, bytes.count))); at = pieces.last!.1 }
                for (from, to) in pieces.prefix(20) { wire.deliver("file-bin", [self.frame(id, from, bytes[from..<to])]) }
                let rest = Array(pieces.dropFirst(20))
                Task { @MainActor in
                    for (n, (from, to)) in rest.enumerated() {
                        if n % 25 == 0 { await Task.yield() }
                        wire.deliver("file-bin", [self.frame(id, from, bytes[from..<to])])
                    }
                }
                return [["success": true, "downloadId": Int(next), "size": bytes.count, "fileName": (path as NSString).lastPathComponent] as [String: Any]]
            default: return nil
            }
        }
        let conn = HostConnection(endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!), identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (FilesModel(files: RemoteFiles(connection: { conn })), wire)
    }

    func entry(_ name: String, size: Int, kind: RemoteFiles.Kind = .file) -> RemoteFiles.Entry { .init(name: name, path: "/\(name)", kind: kind, size: size, modified: nil) }

    func png(_ w: Int, _ h: Int) throws -> Data {
        var px = [UInt8](repeating: 200, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testABigTextFileIsDownloadedAndShownWithProgress() async throws {
        let text = String(repeating: "line of a log, with ünïcode 世界\n", count: 4000)       // ~120 KB
        let (m, wire) = try await fileHost(["/big.log": Data(text.utf8)])
        var seen: [Int] = []
        let state = await m.load(entry("big.log", size: text.utf8.count)) { received, _ in seen.append(received) }
        guard case .loaded(.text(let preview)) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(preview.text, text)
        XCTAssertFalse(preview.isTruncated)
        XCTAssertEqual(wire.emitted("readFile").count, 0, "known to be over 64 KiB: no wasted round trip")
        XCTAssertEqual(wire.emitted("download:start").count, 1)
        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(seen, seen.sorted())
    }

    func testAVeryLongTextShowsTheFirstHalfMegabyteAndSaysSo() async throws {
        let text = String(repeating: "0123456789abcdef世\n", count: 70_000)                      // ~1.3 MB
        let (m, _) = try await fileHost(["/huge.txt": Data(text.utf8)])
        let state = await m.load(entry("huge.txt", size: text.utf8.count))
        guard case .loaded(.text(let preview)) = state else { return XCTFail("\(state)") }
        XCTAssertTrue(preview.isTruncated)
        XCTAssertLessThanOrEqual(preview.shownBytes, RemoteFiles.textPreviewLimit)
        XCTAssertGreaterThan(preview.shownBytes, RemoteFiles.textPreviewLimit - 4)
        XCTAssertEqual(preview.totalBytes, text.utf8.count)
        XCTAssertFalse(preview.text.contains("\u{FFFD}"), "the cut did not land inside a character")
        XCTAssertTrue(text.hasPrefix(preview.text))
    }

    func testASmallTextFileStillUsesOneRequest() async throws {
        let (m, wire) = try await fileHost(["/a.txt": Data("hello".utf8)])
        let state = await m.load(entry("a.txt", size: 5))
        guard case .loaded(.text(let p)) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(p.text, "hello")
        XCTAssertEqual(wire.emitted("download:start").count, 0)
    }

    func testAFileThatGrewPastSixtyFourKiBSinceTheListingIsDownloaded() async throws {
        let (m, wire) = try await fileHost(["/grew.log": Data(repeating: 0x61, count: 70_000)])
        let state = await m.load(entry("grew.log", size: 100))               // the listing said 100 bytes
        guard case .loaded(.text(let p)) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(p.totalBytes, 70_000)
        XCTAssertEqual(wire.emitted("readFile").count, 1)
        XCTAssertEqual(wire.emitted("download:start").count, 1)
    }

    func testAnImageIsDownloadedAndDecoded() async throws {
        let bytes = try png(64, 48)
        let (m, wire) = try await fileHost(["/photo.PNG": bytes])
        let state = await m.load(entry("photo.PNG", size: bytes.count))
        guard case .loaded(.image(let image)) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 48)
        XCTAssertEqual(wire.emitted("readFile").count, 0, "an image is never read as text")
    }

    func testBytesThatAreNotAPictureAreAFailureNotACrash() async throws {
        let (m, _) = try await fileHost(["/fake.png": Data(repeating: 0x41, count: 2000), "/empty.png": Data()])
        let a = await m.load(entry("fake.png", size: 2000)), b = await m.load(entry("empty.png", size: 0))
        XCTAssertEqual(a, .failed(.badImage))
        XCTAssertEqual(b, .failed(.badImage))
    }

    func testAnImageOverThePhonesLimitAsksNothing() async throws {
        let (m, wire) = try await fileHost([:])
        let state = await m.load(entry("scan.png", size: RemoteFiles.downloadLimit + 1))
        XCTAssertEqual(state, .unavailable(.tooLarge(bytes: RemoteFiles.downloadLimit + 1)))
        let big = await m.load(entry("dump.log", size: 30_000_000))
        XCTAssertEqual(big, .unavailable(.tooLarge(bytes: 30_000_000)))
        XCTAssertTrue(wire.emitted("download:start").isEmpty)
        XCTAssertTrue(wire.emitted("readFile").isEmpty)
    }

    func testABigFileThatIsNotTextSaysSo() async throws {
        let (m, _) = try await fileHost(["/blob.dat": Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })])
        let state = await m.load(entry("blob.dat", size: 100_000))
        XCTAssertEqual(state, .unavailable(.binary))
    }

    func testAPipeAFolderAndAnArchiveAreNeverAskedFor() async throws {
        let (m, wire) = try await fileHost([:])
        let pipe = await m.load(.init(name: "random", path: "/dev/random", kind: .file, size: nil, modified: nil))
        let folder = await m.load(.init(name: "dir", path: "/dir", kind: .folder, size: nil, modified: nil))
        let zip = await m.load(entry("a.zip", size: 10, kind: .binary))
        XCTAssertEqual(pipe, .unavailable(.notAFile))
        XCTAssertEqual(folder, .unavailable(.binary))
        XCTAssertEqual(zip, .unavailable(.binary))
        XCTAssertTrue(wire.emitted("download:start").isEmpty && wire.emitted("readFile").isEmpty)
    }

    func testLeavingTheScreenCancelsTheDownloadAndTellsTheComputer() async throws {
        let wire = FakeWire.admitting()
        let (m, _) = try await fileHost([:], wire: wire)
        wire.ackReply = { event, _ in event == "download:start" ? [["success": true, "downloadId": 77, "size": 500_000, "fileName": "x.log"] as [String: Any]] : nil }
        let task = Task { await m.load(self.entry("x.log", size: 500_000)) }
        await settle()
        wire.deliver("file-bin", [frame(77, 0, Data(repeating: 0x61, count: 1000))])
        task.cancel()
        let state = await task.value
        for _ in 0..<20 { await Task.yield() }          // the answer may still be on its way; the host is told when its id is known
        XCTAssertEqual(state, .cancelled)
        XCTAssertEqual(wire.emitted("download:cancel").count, 1)
    }

    func testTheLinkDroppingDuringADownloadIsNotConnectedAtOnce() async throws {
        let wire = FakeWire.admitting()
        let (m, _) = try await fileHost([:], wire: wire)
        wire.ackReply = { event, _ in event == "download:start" ? [["success": true, "downloadId": 78, "size": 500_000, "fileName": "x.log"] as [String: Any]] : nil }
        let task = Task { await m.load(self.entry("x.log", size: 500_000)) }
        await settle()
        wire.drop()
        let state = await task.value
        XCTAssertEqual(state, .failed(.notConnected))
    }

    func testTransferFailuresBecomeMessages() {
        XCTAssertEqual(FilesModel.failure(for: RemoteFiles.FileError.stalled), .transferFailed)
        XCTAssertEqual(FilesModel.failure(for: RemoteFiles.FileError.incomplete), .transferFailed)
        XCTAssertEqual(FilesModel.failure(for: RemoteFiles.FileError.badTransfer("x")), .transferFailed)
    }

    func testACancelTapEndsInCancelledEvenWhenTheWorkAlreadyFinished() async throws {
        let bytes = try png(64, 48)
        let (m, _) = try await fileHost(["/p.png": bytes])
        let control = RemoteFiles.OpenControl()
        let task = Task { await m.load(self.entry("p.png", size: bytes.count), control: control) }
        control.cancel()
        let state = await task.value
        XCTAssertEqual(state, .cancelled, "the picture arrived and decoded, but the person pressed Cancel: the screen must leave the progress state")
        XCTAssertFalse(control.leftScreen, "a Cancel tap is shown (a Retry screen), unlike leaving, whose result is dropped")
    }

    func testTheOpenedResultsMapToScreenStates() {
        XCTAssertEqual(FilesModel.viewState(.unavailable(.tooLarge(bytes: 7))), .unavailable(.tooLarge(bytes: 7)))
        XCTAssertEqual(FilesModel.viewState(.unavailable(.binary)), .unavailable(.binary))
        XCTAssertEqual(FilesModel.viewState(.unavailable(.notAFile)), .unavailable(.notAFile))
        XCTAssertEqual(FilesModel.viewState(.cancelled), .cancelled)
        XCTAssertEqual(FilesModel.viewState(.failed(RemoteFiles.FileError.badImage)), .failed(.badImage))
        XCTAssertEqual(FilesModel.viewState(.failed(HostError.timeout)), .failed(.timedOut))
        XCTAssertEqual(FilesModel.viewState(.failed(RemoteFiles.FileError.accessDenied)), .failed(.accessDenied))
        let preview = RemoteFiles.TextPreview(text: "x", shownBytes: 1, totalBytes: 1)
        XCTAssertEqual(FilesModel.viewState(.text(preview)), .loaded(.text(preview)))
    }
}
