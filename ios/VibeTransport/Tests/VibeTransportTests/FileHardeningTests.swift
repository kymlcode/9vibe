import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// Numbers and events from the computer are untrusted: a JSON number can be 1e300, and the host sends events nobody asked for.
@MainActor
final class FileHardeningTests: XCTestCase {
    typealias A = DownloadAssemblerTests
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)
    let id: UInt32 = 41
    let content: [UInt8] = (0..<30).map { UInt8($0 * 3 % 251) }

    func admitted(_ given: FakeWire? = nil) async throws -> (HostConnection, FakeWire) {
        let wire = given ?? FakeWire.admitting()
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (conn, wire)
    }

    func ack(_ size: Any, id: Any? = nil) -> [Any] { [["success": true, "downloadId": id ?? Int(self.id), "size": size, "fileName": "f"] as [String: Any]] }
    func settle() async { for _ in 0..<8 { await Task.yield() } }

    enum Outcome { case done(RemoteFiles.Download), failed(Error), waiting }
    final class Box { var result: Outcome? }
    func outcome(of task: Task<RemoteFiles.Download, Error>, within seconds: Double) async -> Outcome {
        let box = Box()
        let watcher = Task { do { box.result = .done(try await task.value) } catch { box.result = .failed(error) } }
        let end = Date().addingTimeInterval(seconds)
        while box.result == nil, Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        defer { task.cancel(); watcher.cancel() }
        return box.result ?? .waiting
    }

    // MARK: numbers

    func testNumbersOutsideTheRangeOfIntAreNoNumbers() {
        let huge: [Any] = [1e300, -1e300, 9_223_372_036_854_775_808.0, -9_223_372_036_854_777_856.0, Double.infinity, -Double.infinity, Double.nan, 1.8e19]
        for v in huge { XCTAssertNil(RemoteFiles.int(v), "\(v)") }
        XCTAssertEqual(RemoteFiles.int(9_007_199_254_740_992.0), 9_007_199_254_740_992)
        XCTAssertEqual(RemoteFiles.int(-9_223_372_036_854_775_808.0), Int.min, "exactly Int.min fits")
        XCTAssertEqual(RemoteFiles.int(70_000.0), 70_000)
        XCTAssertEqual(RemoteFiles.int(12.9), 12, "a fraction is cut toward zero")
        XCTAssertEqual(RemoteFiles.int(Int.max), Int.max)
        XCTAssertNil(RemoteFiles.int("12"))
        XCTAssertNil(RemoteFiles.int(NSNull()))
        XCTAssertNil(RemoteFiles.int(nil))
        for v in [Double.nan, .infinity, -.infinity] { XCTAssertNil(RemoteFiles.double(v), "\(v)") }
        XCTAssertEqual(RemoteFiles.double(1.5), 1.5)
        XCTAssertEqual(RemoteFiles.double(3), 3)
    }

    func testAListingWithAbsurdNumbersIsShownNotCrashed() async throws {
        let rows: [[String: Any]] = [
            ["name": "a", "path": "/a", "type": "file", "size": 1e300, "modified": 1e300],
            ["name": "b", "path": "/b", "type": "file", "size": 9_223_372_036_854_775_808.0, "modified": -1e300],
            ["name": "c", "path": "/c", "type": "file", "size": -5, "modified": Double.nan],
            ["name": "d", "path": "/d", "type": "file", "size": 12, "modified": 1_700_000_000_000.0],
        ]
        let listing: [String: Any] = ["success": true, "currentPath": "/", "parentPath": "/", "truncated": false, "files": rows]
        let wire = FakeWire.admitting()
        wire.ackReply = { _, _ in [listing] }
        let (conn, _) = try await admitted(wire)
        let l = try await RemoteFiles(connection: { conn }).list()
        XCTAssertEqual(l.entries.map(\.name), ["a", "b", "c", "d"])
        XCTAssertEqual(l.entries.map(\.size), [nil, nil, nil, 12], "no size means never read or downloaded")
        XCTAssertEqual(l.entries.map { $0.modified != nil }, [false, false, false, true])
        XCTAssertEqual(l.entries.map(\.canDownload), [false, false, false, true])
    }

    func testAnAbsurdSizeInTheStartAnswerIsABadReplyAndTheHostIsToldToStop() async throws {
        for size: Any in [1e300, 9_223_372_036_854_775_808.0, Double.nan, "12", -5] {
            let wire = FakeWire.admitting()
            wire.ackReply = { [self] _, _ in ack(size) }
            let (conn, _) = try await admitted(wire)
            let task = Task { try await RemoteFiles(connection: { conn }).download("/f") }
            guard case .failed(let e) = await outcome(of: task, within: 2) else { XCTFail("must fail for \(size)"); continue }
            if case HostError.badReply = e {} else { XCTFail("\(e) for \(size)") }
            XCTAssertEqual(wire.emitted("download:cancel").count, 1, "\(size)")
        }
    }

    func testAnAbsurdDownloadIdInTheStartAnswerIsABadReply() async throws {
        for badId: Any in [1e300, 9_223_372_036_854_775_808.0, Double.nan, 4_294_967_296, -1] {
            let wire = FakeWire.admitting()
            wire.ackReply = { [self] _, _ in ack(10, id: badId) }
            let (conn, _) = try await admitted(wire)
            let task = Task { try await RemoteFiles(connection: { conn }).download("/f") }
            guard case .failed(let e) = await outcome(of: task, within: 2) else { XCTFail("must fail for \(badId)"); continue }
            if case HostError.badReply = e {} else { XCTFail("\(e) for \(badId)") }
        }
    }

    func testAbsurdIdsInDoneAndErrorEventsAreIgnored() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] _, _ in ack(30) }
        let (conn, _) = try await admitted(wire)
        wire.holdAcks = true
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f", stallTimeout: 5) }
        await settle()
        // Before the answer (id unknown) and after it: nothing here may crash or end the download.
        func storm() {
            for v: Any in [1e300, -1e300, 9_223_372_036_854_775_808.0, Double.nan, Double.infinity, 4_294_967_296, -1] {
                wire.deliver("download:done", [["downloadId": v]])
                wire.deliver("download:error", [["downloadId": v, "error": "boom"]])
            }
        }
        storm()
        wire.releaseHeldAcks([0])
        await settle()
        storm()
        wire.deliver("file-bin", [A.frame(id, 0, content)])
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertEqual(Array(d.data), content)
    }

    // MARK: listeners

    func testAFinishedTransferLeavesNoListenersBehind() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in event == "download:start" ? ack(30) : nil }
        let (conn, _) = try await admitted(wire)
        let baseline = conn.listenerCount
        // Success.
        let ok = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        await settle()
        XCTAssertGreaterThan(conn.listenerCount, baseline, "listening while the transfer runs")
        wire.deliver("file-bin", [A.frame(id, 0, content)])
        _ = await outcome(of: ok, within: 2)
        XCTAssertEqual(conn.listenerCount, baseline, "success")
        // Host error.
        let failing = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        await settle()
        wire.deliver("download:error", [["downloadId": Int(id), "error": "EIO"]])
        _ = await outcome(of: failing, within: 2)
        XCTAssertEqual(conn.listenerCount, baseline, "host error")
        // Cancel.
        let cancelled = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        await settle()
        cancelled.cancel()
        _ = await outcome(of: cancelled, within: 2)
        XCTAssertEqual(conn.listenerCount, baseline, "cancel")
        // Refused answer.
        wire.ackReply = { _, _ in [["success": false, "error": "Access denied"] as [String: Any]] }
        let refused = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        _ = await outcome(of: refused, within: 2)
        XCTAssertEqual(conn.listenerCount, baseline, "refusal")
        // A drop.
        wire.ackReply = { [self] event, _ in event == "download:start" ? ack(30) : nil }
        let dropped = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        await settle()
        wire.drop()
        _ = await outcome(of: dropped, within: 2)
        XCTAssertEqual(conn.listenerCount, 0, "after a drop nothing is left, close listeners included")
    }

    // MARK: before the answer

    func testAnErrorForOurOwnIdThatComesBeforeTheAnswerEndsTheDownload() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            wire.deliver("download:error", [["downloadId": Int(id), "error": "EIO: i/o error, read"]])
            return ack(30)
        }
        let (conn, _) = try await admitted(wire)
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f", stallTimeout: 30) }
        guard case .failed(let e) = await outcome(of: task, within: 2) else { return XCTFail("the early error was lost") }
        XCTAssertEqual(e as? RemoteFiles.FileError, .host("EIO: i/o error, read"))
    }

    func testAnEarlyDoneForAnotherIdDoesNotCountForOurs() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            wire.deliver("download:done", [["downloadId": 99]])
            wire.deliver("download:error", [["downloadId": 99, "error": "not ours"]])
            wire.deliver("file-bin", [A.frame(id, 0, Array(content[0..<10]))])
            return ack(30)
        }
        let (conn, _) = try await admitted(wire)
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f", stallTimeout: 0.5) }
        guard case .failed(let e) = await outcome(of: task, within: 3) else { return XCTFail("must not finish with 10 of 30 bytes") }
        XCTAssertEqual(e as? RemoteFiles.FileError, .stalled, "another id's done must not start the give-up clock early, nor its error end ours")
    }

    func testTinyEarlyFramesAreBoundedByCountNotJustBytes() async throws {
        let wire = FakeWire.admitting()
        let size = 400
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            for i in 0..<size { wire.deliver("file-bin", [A.frame(id, UInt32(i), [UInt8(i % 251)])]) }      // 400 one-byte frames
            return ack(size)
        }
        let (conn, _) = try await admitted(wire)
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f", stallTimeout: 0.4) }
        guard case .failed(let e) = await outcome(of: task, within: 3) else { return XCTFail("only \(FileDownloadSession.earlyFrameLimit) of the frames may be kept") }
        XCTAssertEqual(e as? RemoteFiles.FileError, .stalled)
        XCTAssertEqual(FileDownloadSession.earlyFrameLimit, 128)
    }

    func testMalformedFramesBeforeTheAnswerDoNotUseUpTheBuffer() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            for _ in 0..<500 { wire.deliver("file-bin", [Data([1, 2, 3])]) }                   // shorter than a header
            for _ in 0..<500 { wire.deliver("file-bin", [A.frame(id, 0, [])]) }                // a header and nothing else
            wire.deliver("file-bin", [A.frame(id, 0, content)])
            return ack(30)
        }
        let (conn, _) = try await admitted(wire)
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("the real frame was crowded out by junk") }
        XCTAssertEqual(Array(d.data), content)
    }

    func testFramesOfADownloadWeStoppedAreNotKeptForTheNext() async throws {
        let wire = FakeWire.admitting()
        var next: UInt32 = 41
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            let mine = next
            next += 1
            if mine == 42 {
                // The first download (41) was cancelled; its frames are still arriving when the second one starts.
                for i in 0..<300 { wire.deliver("file-bin", [A.frame(41, UInt32(i), [1])]) }
                wire.deliver("file-bin", [A.frame(42, 0, content)])
            }
            return ack(30, id: Int(mine))
        }
        let (conn, _) = try await admitted(wire)
        let first = Task { try await RemoteFiles(connection: { conn }).download("/first") }
        await settle()
        first.cancel()
        _ = await outcome(of: first, within: 2)
        XCTAssertEqual(wire.emitted("download:cancel").count, 1)
        let second = Task { try await RemoteFiles(connection: { conn }).download("/second") }
        guard case .done(let d) = await outcome(of: second, within: 3) else { return XCTFail("the stale frames took the buffer") }
        XCTAssertEqual(Array(d.data), content)
    }

    // MARK: opening a file (what the screen's Cancel and leaving do)

    func fileHost(_ files: [String: Data], delayLastFrame: Bool = false) async throws -> (RemoteFiles, FakeWire, HostConnection) {
        let wire = FakeWire.admitting()
        var next: UInt32 = 10
        wire.ackReply = { [self] event, items in
            let path = ((items.first as? [String: Any])?["filePath"] as? String) ?? ""
            guard let bytes = files[path] else { return [["success": false, "error": "Not found"] as [String: Any]] }
            switch event {
            case "readFile":
                if bytes.count > 65_536 { return [["success": true, "content": "", "streamInstead": true, "size": bytes.count] as [String: Any]] }
                return [["success": true, "content": String(decoding: bytes, as: UTF8.self)] as [String: Any]]
            case "download:start":
                next += 1
                var offset = 0
                while offset < bytes.count {
                    let end = min(offset + 1000, bytes.count)
                    wire.deliver("file-bin", [A.frame(next, UInt32(offset), Array(bytes[offset..<end]))])
                    offset = end
                }
                return [["success": true, "downloadId": Int(next), "size": bytes.count, "fileName": (path as NSString).lastPathComponent] as [String: Any]]
            default: return nil
            }
        }
        let (conn, _) = try await admitted(wire)
        return (RemoteFiles(connection: { conn }), wire, conn)
    }

    func entry(_ name: String, size: Int, kind: RemoteFiles.Kind = .file) -> RemoteFiles.Entry { .init(name: name, path: "/\(name)", kind: kind, size: size, modified: nil) }

    func pngData(_ w: Int, _ h: Int) throws -> Data { try RemoteImageTests.encode(RemoteImageTests.bitmap(w, h), as: .png) }

    func isCancelled(_ o: RemoteFiles.Opened) -> Bool { if case .cancelled = o { return true } else { return false } }

    func testACancelTapAfterTheLastFrameStillEndsInCancelled() async throws {
        // The download completes at once, the picture is then decoded off the main thread, which ignores cancellation:
        // the work finishes as "loaded", yet the person had pressed Cancel.
        let bytes = try pngData(64, 48)
        let (rf, _, _) = try await fileHost(["/p.png": bytes])
        let control = RemoteFiles.OpenControl()
        let task = Task { await rf.open(self.entry("p.png", size: bytes.count), control: control) }
        control.cancel()                                  // the tap lands before the work has reported back
        let result = await task.value
        XCTAssertTrue(isCancelled(result), "\(result)")
    }

    func testACancelTapThatRacesAFailureStillEndsInCancelled() async throws {
        let (rf, wire, _) = try await fileHost([:])
        wire.ackReply = { event, _ in event == "download:start" ? [["success": false, "error": "Access denied"] as [String: Any]] : nil }
        let control = RemoteFiles.OpenControl()
        let task = Task { await rf.open(self.entry("x.log", size: 500_000), control: control) }
        control.cancel()
        let result = await task.value
        XCTAssertTrue(isCancelled(result), "the person asked to stop: a failure that arrives at the same moment is not shown")
    }

    func testWithoutACancelTheResultIsTheResult() async throws {
        let bytes = try pngData(64, 48)
        let (rf, _, _) = try await fileHost(["/p.png": bytes, "/big.log": Data(repeating: 0x61, count: 70_000)])
        let control = RemoteFiles.OpenControl()
        let image = await rf.open(entry("p.png", size: bytes.count), control: control)
        guard case .image(let img) = image else { return XCTFail("\(image)") }
        XCTAssertEqual(img.width, 64)
        let text = await rf.open(entry("big.log", size: 70_000), control: control)
        guard case .text(let t) = text else { return XCTFail("\(text)") }
        XCTAssertEqual(t.totalBytes, 70_000)
        XCTAssertFalse(control.leftScreen)
    }

    func testLeavingTheScreenIsDistinctFromCancel() {
        let a = RemoteFiles.OpenControl()
        a.cancel()
        XCTAssertFalse(a.leftScreen, "a Cancel tap is an answer the screen must show")
        a.leave()
        XCTAssertTrue(a.leftScreen, "leaving wins: nobody is looking any more")
        let b = RemoteFiles.OpenControl()
        b.leave(); b.cancel()
        XCTAssertTrue(b.leftScreen)
    }

    func testCancellingTheTaskOfAnOpenIsCancelledAndTellsTheComputer() async throws {
        let (rf, wire, _) = try await fileHost([:])
        wire.ackReply = { event, _ in event == "download:start" ? [["success": true, "downloadId": 77, "size": 500_000, "fileName": "x.log"] as [String: Any]] : nil }
        let task = Task { await rf.open(self.entry("x.log", size: 500_000)) }
        await settle()
        wire.deliver("file-bin", [A.frame(77, 0, [UInt8](repeating: 0x61, count: 1000))])
        task.cancel()
        let result = await task.value
        XCTAssertTrue(isCancelled(result), "\(result)")
        XCTAssertEqual(wire.emitted("download:cancel").count, 1)
    }

    func testASmallFileThatGrewPastTheHostsReadLimitIsDownloaded() async throws {
        // The listing said 100 bytes; readFile now answers "File too large" (over 1 MiB): that is not the answer for the
        // person, the download is.
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in
            switch event {
            case "readFile": return [["success": false, "error": "File too large (1.5MB). Max 1.0MB"] as [String: Any]]
            case "download:start":
                wire.deliver("file-bin", [A.frame(id, 0, Array(String(repeating: "a", count: 30).utf8))])
                return ack(30)
            default: return nil
            }
        }
        let (conn, _) = try await admitted(wire)
        let result = await RemoteFiles(connection: { conn }).open(entry("grew.log", size: 100))
        guard case .text(let t) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(t.totalBytes, 30)
        XCTAssertEqual(wire.emitted("download:start").count, 1)
    }

    func testAFileTooLargeEvenForADownloadSaysSoWithTheRealSize() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "readFile": return [["success": false, "error": "File too large (30MB). Max 1.0MB"] as [String: Any]]
            case "download:start": return [["success": true, "downloadId": 5, "size": 30_000_000, "fileName": "x"] as [String: Any]]
            default: return nil
            }
        }
        let (conn, _) = try await admitted(wire)
        let result = await RemoteFiles(connection: { conn }).open(entry("grew.log", size: 100))
        guard case .unavailable(.tooLarge(let bytes)) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(bytes, 30_000_000, "a message with the real size, not 'files up to 25 MB can be opened' for a file that is 100 bytes long")
    }

    func testImagesPipesFoldersAndArchivesAreNotReadAsText() async throws {
        let (rf, wire, _) = try await fileHost([:])
        for (e, expected) in [(RemoteFiles.Entry(name: "random", path: "/dev/random", kind: .file, size: nil, modified: nil), RemoteFiles.Unavailable.notAFile),
                              (RemoteFiles.Entry(name: "dir", path: "/dir", kind: .folder, size: nil, modified: nil), .binary),
                              (entry("a.zip", size: 10, kind: .binary), .binary),
                              (entry("scan.png", size: RemoteFiles.downloadLimit + 1), .tooLarge(bytes: RemoteFiles.downloadLimit + 1)),
                              (entry("dump.log", size: 30_000_000), .tooLarge(bytes: 30_000_000))] {
            let r = await rf.open(e)
            guard case .unavailable(let why) = r else { XCTFail("\(e.name): \(r)"); continue }
            XCTAssertEqual(why, expected, e.name)
        }
        XCTAssertTrue(wire.emitted("download:start").isEmpty && wire.emitted("readFile").isEmpty)
    }

    // MARK: text pieces

    func joined(_ pieces: [RemoteFiles.TextPiece]) -> String { pieces.map { $0.text + ($0.endsLine ? "\n" : "") }.joined() }

    func testPiecesGiveTheTextBackExactlyAndStayBounded() {
        let samples: [String] = [
            "", "\n", "a", "a\n", "\n\na\n\n", (0..<1000).map { "line \($0) 世界" }.joined(separator: "\n"),
            String(repeating: "x", count: 10_000), String(repeating: "x", count: 8_000), String(repeating: "x", count: 8_001),
            String(repeating: "x", count: 100) + "\n" + String(repeating: "y", count: 20_000) + "\nend",
            String(repeating: "😀", count: 9_000) + "\n" + String(repeating: "e\u{301}", count: 5_000),
            String(repeating: "ab\n", count: 5_000),
        ]
        for text in samples {
            for (maxLines, maxChars) in [(200, 8000), (3, 10), (1, 1), (50, 7)] {
                let pieces = RemoteFiles.textPieces(of: text, maxLines: maxLines, maxChars: maxChars)
                XCTAssertEqual(joined(pieces), text, "lines \(maxLines), chars \(maxChars), text of \(text.count) characters")
                for p in pieces {
                    XCTAssertLessThanOrEqual(p.text.count, maxChars, "a piece over the bound")
                    XCTAssertLessThanOrEqual(p.text.split(separator: "\n", omittingEmptySubsequences: false).count, maxLines)
                }
            }
        }
    }

    func testAHalfMegabyteLineIsManyPiecesNotOne() {
        let text = String(repeating: "x", count: 512 * 1024)
        let pieces = RemoteFiles.textPieces(of: text)
        XCTAssertGreaterThan(pieces.count, 60)
        XCTAssertLessThanOrEqual(pieces.map(\.text.count).max() ?? 0, 8000)
        XCTAssertEqual(joined(pieces), text)
        XCTAssertEqual(RemoteFiles.textPieces(of: "").count, 1, "an empty text is one empty piece")
        XCTAssertEqual(RemoteFiles.textPieces(of: (0..<1000).map { "l\($0)" }.joined(separator: "\n"), maxLines: 200).count, 5)
    }

    // MARK: pictures

    func test16BitPicturesAreHeldAs8Bit() throws {
        var px = [UInt16](repeating: 0x8000, count: 200 * 100 * 4)
        let ctx = CGContext(data: &px, width: 200, height: 100, bitsPerComponent: 16, bytesPerRow: 200 * 8, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        let source = try XCTUnwrap(ctx?.makeImage())
        XCTAssertEqual(source.bitsPerComponent, 16)
        let png = try RemoteImageTests.encode(source, as: .png)
        let img = try RemoteImage.decode(png)
        XCTAssertEqual(img.cgImage.bitsPerComponent, 8, "a 16-bit bitmap is twice the memory for nothing the screen can show")
        XCTAssertEqual(img.width, 200)
        XCTAssertEqual(RemoteImage.maxPixelCount, 40_000_000)
        // Deeper than 8 bits: half the pixel allowance (the decode peaks at about twice the memory).
        XCTAssertThrowsError(try RemoteImage.decode(png, maxPixelCount: 39_999)) { XCTAssertEqual($0 as? RemoteImage.DecodeError, .tooManyPixels(width: 200, height: 100)) }
        XCTAssertNoThrow(try RemoteImage.decode(png, maxPixelCount: 40_000))
        let eight = try RemoteImageTests.encode(RemoteImageTests.bitmap(200, 100), as: .png)
        XCTAssertNoThrow(try RemoteImage.decode(eight, maxPixelCount: 20_000), "an 8-bit source of the same size passes at half the count")
    }
}
