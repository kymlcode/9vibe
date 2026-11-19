import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// `download:ack`: the phone tells the host how far it has received so the host keeps only one window on the way.
/// Why: socket and relay buffers hide megabytes, and everything in them sits in front of answers and pings; on a slow link
/// the phone timed out waiting for a reply ("the computer did not answer in time").
@MainActor
final class FileDownloadFlowTests: XCTestCase {
    typealias A = DownloadAssemblerTests
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)
    let id: UInt32 = 41
    let step = FileDownloadSession.ackStep
    let size = 3 * FileDownloadSession.ackStep + 5_000

    func host(flow: Bool, size: Int) async throws -> (HostConnection, FakeWire, RemoteFiles) {
        let wire = FakeWire.admitting()
        let id = Int(self.id)
        wire.ackReply = { event, _ in
            guard event == "download:start" else { return nil }
            var reply: [String: Any] = ["success": true, "downloadId": id, "size": size, "fileName": "f.bin"]
            if flow { reply["flow"] = true }
            return [reply]
        }
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (conn, wire, RemoteFiles(connection: { conn }))
    }

    func settle() async { for _ in 0..<8 { await Task.yield() } }
    func piece(_ offset: Int, _ length: Int) -> [Any] { [A.frame(id, UInt32(offset), [UInt8](repeating: 9, count: length))] }
    func acks(_ wire: FakeWire) -> [(id: Int, offset: Int)] {
        wire.emitted("download:ack").compactMap { items in
            guard let d = items.first as? [String: Any], let i = d["downloadId"] as? Int, let o = d["offset"] as? Int else { return nil }
            return (i, o)
        }
    }

    func testTheRequestAsksForFlowControl() async throws {
        let (_, wire, rf) = try await host(flow: true, size: size)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        let request = try XCTUnwrap(wire.emitted("download:start").first?.first as? [String: Any])
        XCTAssertEqual(request["flow"] as? Bool, true)
        task.cancel()
    }

    func testAnOlderHostThatDoesNotAnswerWithFlowIsNeverSentAcknowledgements() async throws {
        let (_, wire, rf) = try await host(flow: false, size: size)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        var offset = 0
        while offset < size { let n = min(32 * 1024, size - offset); wire.deliver("file-bin", piece(offset, n)); offset += n }
        _ = try? await task.value
        XCTAssertTrue(acks(wire).isEmpty, "an unknown event to an old host is noise: \(acks(wire))")
    }

    func testAnAcknowledgementGoesOutPerStepOfContiguousBytes() async throws {
        let (_, wire, rf) = try await host(flow: true, size: size)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0, step / 2))
        XCTAssertTrue(acks(wire).isEmpty, "half a step: nothing yet")
        wire.deliver("file-bin", piece(step / 2, step / 2))
        XCTAssertEqual(acks(wire).map(\.offset), [step])
        XCTAssertEqual(acks(wire).first?.id, Int(id))
        wire.deliver("file-bin", piece(step, step))
        wire.deliver("file-bin", piece(2 * step, step))
        XCTAssertEqual(acks(wire).map(\.offset), [step, 2 * step, 3 * step], "monotonic, one per step")
        task.cancel()
    }

    func testOutOfOrderFramesNeverAcknowledgeBytesBehindAGap() async throws {
        let (_, wire, rf) = try await host(flow: true, size: size)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(step / 2, step / 2))              // the second half first
        wire.deliver("file-bin", piece(step, step))                      // and the next step
        XCTAssertTrue(acks(wire).isEmpty, "the start is missing: nothing is contiguous, so nothing may be acknowledged: \(acks(wire))")
        wire.deliver("file-bin", piece(0, step / 2))                     // the gap closes: everything up to 2 * step is in
        XCTAssertEqual(acks(wire).map(\.offset), [2 * step])
        task.cancel()
    }

    func testNothingIsAcknowledgedAfterTheDownloadEnded() async throws {
        let (_, wire, rf) = try await host(flow: true, size: size)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0, step))
        task.cancel()
        _ = try? await task.value
        let before = acks(wire).count
        wire.deliver("file-bin", piece(step, step))                      // frames still on the way
        await settle()
        XCTAssertEqual(acks(wire).count, before, "no acknowledgement for a download that is over")
    }

    func testTheLastBytesNeedNoAcknowledgementBecauseTheHostIsDone() async throws {
        let (_, wire, rf) = try await host(flow: true, size: step + 10)
        let task = Task { try await rf.download("/f", stallTimeout: 60) }
        await settle()
        wire.deliver("file-bin", piece(0, step))
        wire.deliver("file-bin", piece(step, 10))
        wire.deliver("download:done", [["downloadId": Int(id)]])
        _ = try? await task.value
        XCTAssertEqual(acks(wire).map(\.offset), [step], "one for the first step; the tail completes the file and is not acknowledged")
    }
}
