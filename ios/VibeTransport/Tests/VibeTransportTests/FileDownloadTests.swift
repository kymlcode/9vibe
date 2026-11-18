import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// The assembler (pure) and `RemoteFiles.download` against a scripted host. Whether these shapes are the real ones is
/// checked by `LiveHostTests.testDownloadingFilesAgainstTheRealHost`.
final class DownloadAssemblerTests: XCTestCase {
    static func frame(_ id: UInt32, _ offset: UInt32, _ payload: [UInt8]) -> Data {
        var d = Data()
        for v in [id, offset] { d.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)]) }
        d.append(contentsOf: payload)
        return d
    }

    func assembler(size: Int, id: UInt32 = 7, limit: Int = 1_000_000) throws -> DownloadAssembler { try DownloadAssembler(id: id, size: size, limit: limit) }
    let bytes: [UInt8] = (0..<10).map { UInt8($0 + 1) }

    func testInOrderFramesCompleteTheFile() throws {
        var a = try assembler(size: 10)
        XCTAssertEqual(try a.accept(Self.frame(7, 0, Array(bytes[0..<4]))), .accepted(newBytes: 4))
        XCTAssertFalse(a.isComplete)
        XCTAssertEqual(try a.accept(Self.frame(7, 4, Array(bytes[4..<10]))), .accepted(newBytes: 6))
        XCTAssertTrue(a.isComplete)
        XCTAssertEqual(Array(a.bytes), bytes)
    }

    func testReversedFramesCompleteTheFileOnlyWhenEveryByteIsThere() throws {
        var a = try assembler(size: 10)
        _ = try a.accept(Self.frame(7, 7, Array(bytes[7..<10])))
        _ = try a.accept(Self.frame(7, 3, Array(bytes[3..<7])))
        XCTAssertFalse(a.isComplete, "bytes 0..<3 are still missing")
        XCTAssertEqual(a.received, 7)
        _ = try a.accept(Self.frame(7, 0, Array(bytes[0..<3])))
        XCTAssertTrue(a.isComplete)
        XCTAssertEqual(Array(a.bytes), bytes)
    }

    func testADuplicateFrameChangesNothingAndIsNotCountedTwice() throws {
        var a = try assembler(size: 10)
        let first = Self.frame(7, 0, Array(bytes[0..<5]))
        XCTAssertEqual(try a.accept(first), .accepted(newBytes: 5))
        XCTAssertEqual(try a.accept(first), .ignored)
        XCTAssertEqual(a.received, 5, "five bytes held, not ten: a repeat must not complete the file early")
        XCTAssertFalse(a.isComplete)
        _ = try a.accept(Self.frame(7, 5, Array(bytes[5..<10])))
        XCTAssertTrue(a.isComplete)
        XCTAssertEqual(try a.accept(first), .ignored, "a late repeat after completion is harmless")
        XCTAssertEqual(Array(a.bytes), bytes)
    }

    func testOverlapKeepsTheFirstBytesAndCountsOnlyTheNewOnes() throws {
        var a = try assembler(size: 10)
        _ = try a.accept(Self.frame(7, 2, [3, 4, 5, 6]))
        // Overlaps 4..<6 with DIFFERENT bytes: the bytes already held must win, the new ones (0..<2, 6..<8) are taken.
        XCTAssertEqual(try a.accept(Self.frame(7, 0, [1, 2, 99, 99, 99, 99, 7, 8])), .accepted(newBytes: 4))
        XCTAssertEqual(a.received, 8)
        _ = try a.accept(Self.frame(7, 8, [9, 10]))
        XCTAssertEqual(Array(a.bytes), bytes)
    }

    func testFramesForOtherIdsOrWithoutAHeaderOrPayloadAreIgnored() throws {
        var a = try assembler(size: 10)
        XCTAssertEqual(try a.accept(Self.frame(8, 0, bytes)), .ignored, "another transfer's frame")
        XCTAssertEqual(try a.accept(Data([1, 2, 3])), .ignored, "shorter than a header")
        XCTAssertEqual(try a.accept(Data()), .ignored)
        XCTAssertEqual(try a.accept(Self.frame(7, 0, [])), .ignored, "a header with no payload")
        XCTAssertEqual(try a.accept(Self.frame(7, 0xFFFF_FFFF, [])), .ignored)
        XCTAssertEqual(a.received, 0)
    }

    func testHostileOffsetsAndLengthsWriteNothingOutsideTheFile() throws {
        var a = try assembler(size: 10)
        // Starting at or past the end: ignored (no throw, no write, no bytes counted).
        for (offset, payload) in [(UInt32(10), [UInt8(1)]), (11, [1]), (0xFFFF_FFFF, [1, 2, 3]), (0xFFFF_FFFE, [1]), (0x8000_0000, [1])] {
            XCTAssertEqual(try a.accept(Self.frame(7, offset, payload)), .ignored, "offset \(offset)")
        }
        XCTAssertEqual(a.received, 0)
        XCTAssertEqual(Array(a.bytes), [UInt8](repeating: 0, count: 10), "nothing was written, inside the buffer or beyond it")
        XCTAssertEqual(a.bytes.count, 10)
        // Starting inside and ending past it (the file grew while it was sent): only the part inside is kept.
        XCTAssertEqual(try a.accept(Self.frame(7, 8, [1, 2, 3, 4, 5])), .accepted(newBytes: 2))
        XCTAssertEqual(try a.accept(Self.frame(7, 0, [UInt8](repeating: 9, count: 11))), .accepted(newBytes: 8), "11 bytes at 0: the first 8 are new, byte 10 is cut")
        XCTAssertTrue(a.isComplete)
        XCTAssertEqual(Array(a.bytes), [9, 9, 9, 9, 9, 9, 9, 9, 1, 2], "the bytes already held (8, 9) were not overwritten")
        XCTAssertEqual(a.bytes.count, 10)
    }

    func testAnEmptyFileIsCompleteAtOnceAndAcceptsNoBytes() throws {
        var a = try assembler(size: 0)
        XCTAssertTrue(a.isComplete)
        XCTAssertEqual(a.bytes, Data())
        XCTAssertEqual(try a.accept(Self.frame(7, 0, [1])), .ignored)
        XCTAssertEqual(a.bytes, Data())
    }

    func testTheSizeIsCheckedAgainstTheLimitBeforeAnythingIsAllocated() {
        XCTAssertThrowsError(try DownloadAssembler(id: 1, size: 101, limit: 100)) { XCTAssertEqual($0 as? DownloadAssembler.Violation, .badSize(101)) }
        XCTAssertThrowsError(try DownloadAssembler(id: 1, size: -1, limit: 100))
        XCTAssertThrowsError(try DownloadAssembler(id: 1, size: Int.max, limit: RemoteFiles.downloadLimit)) { XCTAssertEqual($0 as? DownloadAssembler.Violation, .badSize(Int.max)) }
        XCTAssertNoThrow(try DownloadAssembler(id: 1, size: 100, limit: 100))
    }

    func testEndlessSeparatePiecesAreRefusedNotTracked() throws {
        var a = try assembler(size: 40_000)
        var refused = false
        for i in 0..<20_000 {
            do { _ = try a.accept(Self.frame(7, UInt32(i * 2), [1])) }      // every other byte: every frame is a new, separate piece
            catch { XCTAssertEqual(error as? DownloadAssembler.Violation, .tooFragmented); refused = true; break }
        }
        XCTAssertTrue(refused)
        XCTAssertLessThanOrEqual(a.received, DownloadAssembler.maxRanges)
    }

    func testAFrameThatIsASliceOfALargerBufferIsParsedFromItsOwnStart() throws {
        let wrapped = Data([0xAA, 0xBB]) + Self.frame(7, 2, [3, 4])
        let slice = wrapped.dropFirst(2)                       // startIndex is 2, not 0
        var a = try assembler(size: 4)
        XCTAssertEqual(try a.accept(slice), .accepted(newBytes: 2))
        _ = try a.accept(Self.frame(7, 0, [1, 2]))
        XCTAssertEqual(Array(a.bytes), [1, 2, 3, 4])
    }

    func testHeaderIsLittleEndian() {
        let f = Data([0x01, 0x02, 0x03, 0x04, 0x10, 0x00, 0x00, 0x00, 0xEE])
        let p = DownloadAssembler.parse(f)
        XCTAssertEqual(p?.id, 0x0403_0201)
        XCTAssertEqual(p?.offset, 16)
        XCTAssertEqual(Array(p?.payload ?? Data()), [0xEE])
    }
}

@MainActor
final class FileDownloadTests: XCTestCase {
    typealias A = DownloadAssemblerTests
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)
    let id: UInt32 = 41

    func admitted(_ reply: @escaping (String, [Any]) -> [Any]?) async throws -> (HostConnection, FakeWire) {
        let wire = FakeWire.admitting()
        wire.ackReply = reply
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (conn, wire)
    }

    func ack(size: Int?, id: UInt32? = nil, name: String = "f.bin") -> [Any] {
        [["success": true, "downloadId": Int(id ?? self.id), "size": size as Any? ?? NSNull(), "fileName": name] as [String: Any]]
    }

    /// A host that answers `download:start` with `ack` and does nothing else; the test plays the frames.
    func host(size: Int?, name: String = "f.bin") async throws -> (HostConnection, FakeWire, RemoteFiles) {
        let (conn, wire) = try await admitted { [self] event, _ in event == "download:start" ? ack(size: size, name: name) : nil }
        return (conn, wire, RemoteFiles(connection: { conn }))
    }

    func settle() async { for _ in 0..<8 { await Task.yield() } }

    let content: [UInt8] = (0..<30).map { UInt8($0 * 3 % 251) }
    func piece(_ range: Range<Int>, id: UInt32? = nil) -> [Any] { [A.frame(id ?? self.id, UInt32(range.lowerBound), Array(content[range]))] }

    /// Outcome of a download within `seconds`; a broken implementation must FAIL here, not hang the suite.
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

    func expectFailure<E: Equatable>(_ task: Task<RemoteFiles.Download, Error>, _ expected: E, within seconds: Double = 3,
                                     file: StaticString = #filePath, line: UInt = #line) async {
        switch await outcome(of: task, within: seconds) {
        case .failed(let e): XCTAssertEqual(e as? E, expected, "\(e)", file: file, line: line)
        case .done: XCTFail("must not succeed", file: file, line: line)
        case .waiting: XCTFail("still waiting after \(seconds) s", file: file, line: line)
        }
    }

    func cancels(_ wire: FakeWire) -> [Int] { wire.emitted("download:cancel").compactMap { ($0.first as? [String: Any])?["downloadId"] as? Int } }

    // MARK: the normal path

    func testFramesInOrderGiveTheFileAndProgress() async throws {
        let (_, wire, rf) = try await host(size: 30, name: "log.txt")
        var seen: [(Int, Int)] = []
        let task = Task { try await rf.download("/log.txt", onProgress: { seen.append(($0, $1)) }) }
        await settle()
        let request = try XCTUnwrap(wire.emitted("download:start").first?.first as? [String: Any])
        XCTAssertEqual(request["filePath"] as? String, "/log.txt")
        for r in [0..<10, 10..<20] { wire.deliver("file-bin", piece(r)) }
        XCTAssertEqual(seen.last?.0, 20)
        wire.deliver("file-bin", piece(20..<30))
        wire.deliver("download:done", [["downloadId": Int(id)]])
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertEqual(Array(d.data), content)
        XCTAssertEqual(d.fileName, "log.txt")
        XCTAssertEqual(d.path, "/log.txt")
        XCTAssertEqual(seen.map(\.0), [10, 20], "progress while receiving; the finished file is the result itself")
        XCTAssertTrue(seen.allSatisfy { $0.1 == 30 })
        XCTAssertEqual(cancels(wire), [Int(id)], "the last byte is in but the host has not said done: the file may still be growing, so it is told to stop")
    }

    func testReversedFramesGiveTheSameFile() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f") }
        await settle()
        for r in [20..<30, 10..<20, 0..<10] { wire.deliver("file-bin", piece(r)) }
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertEqual(Array(d.data), content)
    }

    func testDuplicatedFramesDoNotFinishTheFileEarly() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f", stallTimeout: 5) }
        await settle()
        for _ in 0..<5 { wire.deliver("file-bin", piece(0..<10)) }          // 50 bytes "received", 10 of them real
        guard case .waiting = await outcome(of: Task { try await task.value }, within: 0.3) else { return XCTFail("finished on repeated bytes") }
        wire.deliver("file-bin", piece(10..<30))
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertEqual(Array(d.data), content)
    }

    func testFramesAndDoneThatArriveBeforeTheAnswerAreNotLost() async throws {
        // A small file can be sent entirely in the time it takes the task that asked to see the answer.
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            wire.deliver("file-bin", piece(0..<30))
            wire.deliver("download:done", [["downloadId": Int(id)]])
            return ack(size: 30)
        }
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("frames that came before the answer were dropped") }
        XCTAssertEqual(Array(d.data), content)
    }

    func testEarlyFramesOfAnotherIdAreNotUsed() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [self] event, _ in
            guard event == "download:start" else { return nil }
            wire.deliver("file-bin", piece(0..<30, id: 99))              // someone else's transfer, before our id is known
            wire.deliver("file-bin", piece(0..<30))
            return ack(size: 30)
        }
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        let task = Task { try await RemoteFiles(connection: { conn }).download("/f") }
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertEqual(Array(d.data), content)
    }

    func testAnEmptyFileNeedsNoFrames() async throws {
        let (_, wire, rf) = try await host(size: 0, name: "empty")
        let d = try await rf.download("/empty")
        XCTAssertEqual(d.data, Data())
        XCTAssertEqual(d.fileName, "empty")
        XCTAssertEqual(cancels(wire), [Int(id)], "a size-0 \"file\" can be a pseudo-file that never ends: stop it")
    }

    func testFramesForAnotherIdAndJunkAreIgnored() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f") }
        await settle()
        wire.deliver("file-bin", piece(0..<30, id: 99))                  // another transfer
        wire.deliver("file-bin", ["a string, not bytes"])
        wire.deliver("file-bin", [])
        wire.deliver("file-bin", [Data([1, 2, 3])])
        wire.deliver("download:done", [["downloadId": 99]])
        wire.deliver("download:error", [["downloadId": 99, "error": "not ours"]])
        wire.deliver("download:done", ["junk"])
        guard case .waiting = await outcome(of: Task { try await task.value }, within: 0.2) else { return XCTFail("something not ours ended the download") }
        wire.deliver("file-bin", piece(0..<30))
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertEqual(Array(d.data), content)
    }

    func testTwoDownloadsInARowEachGetTheirOwnFile() async throws {
        let wire = FakeWire.admitting()
        var next: UInt32 = 50
        wire.ackReply = { [self] event, items in
            guard event == "download:start" else { return nil }
            next += 1
            let name = (items.first as? [String: Any])?["filePath"] as? String ?? ""
            let body = Array(name.utf8)
            wire.deliver("file-bin", [A.frame(next, 0, body)])
            return ack(size: body.count, id: next, name: name)
        }
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        let rf = RemoteFiles(connection: { conn })
        let one = try await rf.download("/first")
        let two = try await rf.download("/second-file")
        XCTAssertEqual(String(decoding: one.data, as: UTF8.self), "/first")
        XCTAssertEqual(String(decoding: two.data, as: UTF8.self), "/second-file")
    }

    // MARK: failures

    func testSilenceEndsTheDownloadAndTheHostIsToldToStop() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let started = Date()
        let task = Task { try await rf.download("/f", stallTimeout: 0.3) }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        wire.deliver("file-bin", piece(20..<30))                         // 10..<20 never comes
        await expectFailure(task, RemoteFiles.FileError.stalled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
        XCTAssertEqual(cancels(wire), [Int(id)], "the computer is told to stop sending")
    }

    func testDoneWithBytesMissingFailsSoonerThanTheStallTimeout() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let started = Date()
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        wire.deliver("download:done", [["downloadId": Int(id)]])
        await expectFailure(task, RemoteFiles.FileError.incomplete, within: 5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "not the 60 s stall timeout")
    }

    func testAFileThatGrewWhileSendingStillFinishesWithTheDeclaredBytes() async throws {
        // The host declares stat.size, then reads the file to its end: the last frame can run past the size.
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f") }
        await settle()
        wire.deliver("file-bin", piece(0..<20))
        wire.deliver("file-bin", [A.frame(id, 20, Array(content[20..<30]) + [0xEE, 0xEE, 0xEE])])      // 3 bytes too many
        guard case .done(let d) = await outcome(of: task, within: 3) else { return XCTFail("a growing file must not fail the download") }
        XCTAssertEqual(Array(d.data), content, "exactly the declared bytes")
        XCTAssertEqual(cancels(wire), [Int(id)], "and the host is told to stop streaming the growth")
    }

    func testFramesAfterTheEndAreIgnoredAndAreNotActivity() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let box = Box()
        let task = Task { do { box.result = .done(try await rf.download("/f", stallTimeout: 0.4)) } catch { box.result = .failed(error) } }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        // Frames wholly past the declared size keep coming for 1.6 s, four times the stall timeout: they must neither be
        // kept nor keep the transfer alive, so it has ended (stalled) by the time they stop.
        let end = Date().addingTimeInterval(1.6)
        while Date() < end {
            wire.deliver("file-bin", [A.frame(id, 30, [1, 2, 3])])
            wire.deliver("file-bin", [A.frame(id, 0xFFFF_FFFF, [1, 2, 3, 4])])
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .failed(let e)? = box.result else { task.cancel(); return XCTFail("still running after 1.6 s of frames past the end: they counted as activity (\(String(describing: box.result)))") }
        XCTAssertEqual(e as? RemoteFiles.FileError, .stalled)
    }

    func testDoneBeforeTheLastByteMeansNoCancelAfterwards() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f") }
        await settle()
        wire.deliver("file-bin", piece(0..<20))
        wire.deliver("download:done", [["downloadId": Int(id)]])
        wire.deliver("file-bin", piece(20..<30))
        guard case .done = await outcome(of: task, within: 3) else { return XCTFail("did not finish") }
        XCTAssertTrue(cancels(wire).isEmpty, "the host said it was finished: nothing to stop")
    }

    func testEndlessSeparatePiecesEndTheDownload() async throws {
        let (_, wire, rf) = try await host(size: 40_000)
        let task = Task { try await rf.download("/f", stallTimeout: 30) }
        await settle()
        for i in 0..<5000 { wire.deliver("file-bin", [A.frame(id, UInt32(i * 2), [1])]) }       // every other byte
        guard case .failed(let e) = await outcome(of: task, within: 5) else { return XCTFail("a flood of separate pieces must end the download") }
        XCTAssertEqual(e as? RemoteFiles.FileError, .badTransfer("tooFragmented"))
        XCTAssertEqual(cancels(wire), [Int(id)])
    }

    func testTheLinkDroppingMidTransferFailsAtOnce() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        wire.drop()
        switch await outcome(of: task, within: 2) {
        case .failed(let e as HostError): if case .connectionLost = e {} else { XCTFail("\(e)") }
        case .failed(let e): XCTFail("\(e)")
        case .done: XCTFail("a dropped link cannot succeed")
        case .waiting: XCTFail("still waiting 2 s after the link dropped (the stall timeout was 60 s)")
        }
    }

    func testClosingTheConnectionMidTransferFailsAtOnce() async throws {
        let (conn, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        conn.close()
        guard case .failed(let e as HostError) = await outcome(of: task, within: 2), case .connectionLost = e else { return XCTFail("closing must end the download") }
    }

    func testTheLinkDroppingBeforeTheAnswerFailsAtOnce() async throws {
        let (_, wire, rf) = try await host(size: 30)
        wire.holdAcks = true
        let task = Task { try await rf.download("/f") }
        await settle()
        wire.drop()
        guard case .failed(let e as HostError) = await outcome(of: task, within: 2), case .connectionLost = e else { return XCTFail("must fail at once") }
        wire.releaseHeldAcks([0])                                        // the late answer is harmless
        await settle()
    }

    func testCancellingStopsTheTransferAndTellsTheHost() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        task.cancel()
        guard case .failed(let e) = await outcome(of: task, within: 2) else { return XCTFail("cancel must end the download") }
        XCTAssertTrue(e is CancellationError, "\(e)")
        XCTAssertEqual(cancels(wire), [Int(id)])
        wire.deliver("file-bin", piece(10..<30))                         // frames still in flight are harmless
        wire.deliver("download:done", [["downloadId": Int(id)]])
        await settle()
        XCTAssertEqual(cancels(wire).count, 1, "told once")
    }

    func testCancellingBeforeTheAnswerStopsTheHostWhenTheAnswerComes() async throws {
        let (_, wire, rf) = try await host(size: 30)
        wire.holdAcks = true
        let task = Task { try await rf.download("/f") }
        await settle()
        task.cancel()
        guard case .failed(let e) = await outcome(of: task, within: 2) else { return XCTFail("cancel must end the download") }
        XCTAssertTrue(e is CancellationError)
        XCTAssertTrue(cancels(wire).isEmpty, "no id yet")
        wire.releaseHeldAcks([0])
        await settle()
        XCTAssertEqual(cancels(wire), [Int(id)], "the host had already started sending: it is told as soon as the id is known")
    }

    func testACancelledTaskNeverStartsTheRequest() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task<RemoteFiles.Download, Error> {
            await Task.yield()
            return try await rf.download("/f")
        }
        task.cancel()
        _ = await task.result
        await settle()
        XCTAssertTrue(wire.emitted("download:start").isEmpty, "a task that is already cancelled asks the computer for nothing")
    }

    func testAFileOverThePhonesLimitIsRefusedWhateverTheHostSays() async throws {
        let (_, wire, rf) = try await host(size: 30_000_000)           // the host would allow it (its own cap is 50 MiB)
        do { _ = try await rf.download("/big"); XCTFail("must refuse") }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, .tooLarge(bytes: 30_000_000)) }
        XCTAssertEqual(cancels(wire), [Int(id)], "and the host is told not to send it")
        XCTAssertEqual(RemoteFiles.downloadLimit, 25 * 1024 * 1024)
    }

    func testTheLimitCannotBeRaisedAboveTheHardCap() async throws {
        let (_, _, rf) = try await host(size: RemoteFiles.downloadLimit + 1)
        do { _ = try await rf.download("/big", limit: Int.max, stallTimeout: 1, onProgress: nil); XCTFail("must refuse") }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, .tooLarge(bytes: RemoteFiles.downloadLimit + 1)) }
        let (_, _, rf2) = try await host(size: 101)
        do { _ = try await rf2.download("/f", limit: 100, stallTimeout: 1, onProgress: nil); XCTFail("must refuse") }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, .tooLarge(bytes: 101)) }
    }

    func testAFolderIsRefusedAndTheHostIsToldBeforeItZipsIt() async throws {
        let (_, wire, rf) = try await host(size: nil, name: "dir.zip")
        do { _ = try await rf.download("/dir"); XCTFail("must refuse") }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, .notAFile) }
        XCTAssertEqual(cancels(wire), [Int(id)], "the host starts zipping as soon as it answers; stop it")
    }

    func testHostRefusalsMapToTheirCases() async throws {
        let table: [(String, RemoteFiles.FileError)] = [
            ("Access denied", .accessDenied), ("Not found", .notFound), ("Not a file", .notAFile),
            ("File too large (max 52428800 bytes)", .tooLarge(bytes: nil)), ("Folder too large (1 bytes). Max 2.", .host("Folder too large (1 bytes). Max 2.")),
            ("EACCES: permission denied, open '/x'", .accessDenied),
        ]
        for (text, expected) in table {
            let (conn, _) = try await admitted { _, _ in [["success": false, "error": text] as [String: Any]] }
            do { _ = try await RemoteFiles(connection: { conn }).download("/x"); XCTFail("must throw for \(text)") }
            catch { XCTAssertEqual(error as? RemoteFiles.FileError, expected, text) }
        }
    }

    func testAHostErrorMidTransferEndsItWithTheHostsMessage() async throws {
        let (_, wire, rf) = try await host(size: 30)
        let task = Task { try await rf.download("/f") }
        await settle()
        wire.deliver("file-bin", piece(0..<10))
        wire.deliver("download:error", [["downloadId": Int(id), "error": "EIO: i/o error, read"]])
        await expectFailure(task, RemoteFiles.FileError.host("EIO: i/o error, read"))
        XCTAssertTrue(cancels(wire).isEmpty, "the host stopped by itself")
    }

    func testMalformedAnswersAreBadRepliesNotCrashes() async throws {
        let bad: [[Any]] = [[NSNull()], [], [["success": true] as [String: Any]], [["success": true, "downloadId": "x", "size": 1] as [String: Any]],
                            [["success": true, "downloadId": 5_000_000_000, "size": 1] as [String: Any]], [["success": true, "downloadId": -1, "size": 1] as [String: Any]],
                            [["success": true, "downloadId": 1, "size": -5] as [String: Any]]]
        for reply in bad {
            let (conn, _) = try await admitted { _, _ in reply }
            let task = Task { try await RemoteFiles(connection: { conn }).download("/f") }
            guard case .failed(let e) = await outcome(of: task, within: 2) else { XCTFail("must fail: \(reply)"); continue }
            switch e {
            case let h as HostError: if case .badReply = h {} else { XCTFail("\(h) for \(reply)") }
            case let f as RemoteFiles.FileError: XCTAssertEqual(f, .host(""), "\(reply)")
            default: XCTFail("\(e) for \(reply)")
            }
        }
    }

    func testNoAnswerIsATimeoutAndNoConnectionIsNotConnected() async throws {
        let (conn, _) = try await admitted { _, _ in nil }
        // The wire reports "no ack" after its own short delay, whatever the request's timeout.
        do { _ = try await RemoteFiles(connection: { conn }).download("/f"); XCTFail() } catch { XCTAssertEqual(error as? HostError, .timeout) }
        do { _ = try await RemoteFiles(connection: { nil }).download("/f"); XCTFail() } catch { XCTAssertEqual(error as? RemoteFiles.FileError, .notConnected) }
    }

    func testEveryDownloadUsesTheCurrentConnection() async throws {
        let (a, wireA) = try await admitted { [self] _, _ in ack(size: 0) }
        let (b, wireB) = try await admitted { [self] _, _ in ack(size: 0) }
        var current: HostConnection? = a
        let rf = RemoteFiles(connection: { current })
        _ = try await rf.download("/x")
        current = b
        _ = try await rf.download("/x")
        XCTAssertEqual(wireA.emitted("download:start").count, 1)
        XCTAssertEqual(wireB.emitted("download:start").count, 1)
    }

    // MARK: entries

    func testWhichEntriesCanBeDownloadedOrAreImages() {
        func e(_ name: String, _ kind: RemoteFiles.Kind = .file, _ size: Int? = 10) -> RemoteFiles.Entry { .init(name: name, path: "/\(name)", kind: kind, size: size, modified: nil) }
        XCTAssertTrue(e("a.log", .file, 70_000).canDownload)
        XCTAssertTrue(e("a.log", .file, RemoteFiles.downloadLimit).canDownload)
        XCTAssertFalse(e("a.log", .file, RemoteFiles.downloadLimit + 1).canDownload)
        XCTAssertFalse(e("a.zip", .binary, 10).canDownload)
        XCTAssertFalse(e("dir", .folder, nil).canDownload)
        XCTAssertFalse(e("random", .file, nil).canDownload, "a pipe or a device has no size and is never downloaded")
        for name in ["a.png", "A.PNG", "x.JpEg", "p.gif", "i.heic", "i.HEIF", "w.webp", "b.bmp", "t.tiff", "t.tif", "v.avif", "photo.2024.jpg"] { XCTAssertTrue(e(name).isImage, name) }
        for name in ["a.svg", "png", "notes.txt", "a.png.txt", ".png", "a.pdf"] { XCTAssertFalse(e(name).isImage, name) }
    }
}

final class RemoteTextTests: XCTestCase {
    func testShortTextIsKeptWhole() throws {
        let p = try RemoteFiles.textPreview(Data("héllo\n世界".utf8))
        XCTAssertEqual(p.text, "héllo\n世界")
        XCTAssertFalse(p.isTruncated)
        XCTAssertEqual(p.totalBytes, "héllo\n世界".utf8.count)
    }

    func testALongFileIsCutAtTheLimitAndSaysSo() throws {
        let p = try RemoteFiles.textPreview(Data(repeating: 0x61, count: 1000), limit: 100)
        XCTAssertEqual(p.text.count, 100)
        XCTAssertEqual(p.shownBytes, 100)
        XCTAssertEqual(p.totalBytes, 1000)
        XCTAssertTrue(p.isTruncated)
    }

    func testACutInsideACharacterDoesNotLeaveABrokenOne() throws {
        let data = Data(("ab" + String(repeating: "世", count: 20)).utf8)      // 2 + 60 bytes
        for limit in 3...12 {
            let p = try RemoteFiles.textPreview(data, limit: limit)
            XCTAssertFalse(p.text.contains("\u{FFFD}"), "limit \(limit): \(p.text.debugDescription)")
            XCTAssertLessThanOrEqual(p.shownBytes, limit)
            XCTAssertGreaterThan(p.shownBytes, limit - 3)
        }
        let emoji = Data(("a" + String(repeating: "😀", count: 10)).utf8)       // 4-byte characters
        for limit in 2...10 { XCTAssertFalse(try RemoteFiles.textPreview(emoji, limit: limit).text.contains("\u{FFFD}"), "limit \(limit)") }
        XCTAssertEqual(try RemoteFiles.textPreview(emoji, limit: 5).text, "a😀")
    }

    func testBadBytesBecomeReplacementCharactersNotAFailure() throws {
        var d = Data("start of a log line ".utf8)
        d.append(contentsOf: [0xFF, 0xFE])
        d.append(contentsOf: Array(" and more text after the bad bytes, enough to stay under five percent".utf8))
        let p = try RemoteFiles.textPreview(d)
        XCTAssertTrue(p.text.contains("\u{FFFD}"))
        XCTAssertTrue(p.text.hasPrefix("start of a log line"))
    }

    func testBinaryContentIsRefused() {
        XCTAssertThrowsError(try RemoteFiles.textPreview(Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0x0D]))) { XCTAssertEqual($0 as? RemoteFiles.FileError, .binary) }
        XCTAssertThrowsError(try RemoteFiles.textPreview(Data((0..<200).map { UInt8(0x80 + $0 % 100) }))) { XCTAssertEqual($0 as? RemoteFiles.FileError, .binary) }
    }

    func testAnEmptyFileIsEmptyText() throws {
        let p = try RemoteFiles.textPreview(Data())
        XCTAssertEqual(p.text, "")
        XCTAssertFalse(p.isTruncated)
    }

    func testASliceOfLargerDataIsHandled() throws {
        let whole = Data("xxxxhello".utf8)
        XCTAssertEqual(try RemoteFiles.textPreview(whole.dropFirst(4)).text, "hello")
    }
}
