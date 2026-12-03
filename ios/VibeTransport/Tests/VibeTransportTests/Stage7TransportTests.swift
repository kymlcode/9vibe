import XCTest
@testable import VibeTransport
import VibeTransportTesting
import VibeProtocol

@MainActor
final class Stage7TransportTests: XCTestCase {
    private func makeAdmittedConnection(wire: FakeWire) async throws -> HostConnection {
        let conn = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!),
            identity: DeviceIdentity(deviceId: "ios-test-s7"),
            credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"),
            wire: wire
        )
        try await conn.open(timeout: 2)
        return conn
    }

    func testAgentStatusParsingAndWireEmits() async throws {
        let wire = FakeWire.admitting()
        let conn = try await makeAdmittedConnection(wire: wire)
        defer { conn.close() }

        let parsedMap = TerminalSession.parseStatusState([[
            "term-1": ["state": "working", "tool": "claude", "conversationId": "conv-a", "since": 1_700_000_000_000],
            "term-2": ["state": "blocked", "tool": "codex", "message": "Approve command?"],
            "term-3": ["tool": "antigravity"], // hookless idle entry
        ]])
        XCTAssertEqual(parsedMap.count, 3)
        XCTAssertEqual(parsedMap["term-1"]?.state, .working)
        XCTAssertEqual(parsedMap["term-1"]?.tool, "claude")
        XCTAssertEqual(parsedMap["term-1"]?.conversationId, "conv-a")
        XCTAssertEqual(parsedMap["term-2"]?.state, .blocked)
        XCTAssertEqual(parsedMap["term-2"]?.message, "Approve command?")
        XCTAssertEqual(parsedMap["term-3"]?.state, .idle)
        XCTAssertEqual(parsedMap["term-3"]?.tool, "antigravity")

        let changed = TerminalSession.parseStatusChange([[
            "sessionId": "term-1",
            "state": "done",
            "tool": "claude",
            "conversationId": "conv-a",
        ]])
        XCTAssertEqual(changed?.sessionId, "term-1")
        XCTAssertEqual(changed?.status.state, .done)
        XCTAssertEqual(changed?.status.tool, "claude")

        try TerminalSession.requestStatusState(on: conn)
        XCTAssertEqual(wire.emitted("getStatusState").count, 1)

        try TerminalSession.clearStatus(on: conn, sessionId: "term-1")
        XCTAssertEqual(wire.emitted("clearStatus").last?.first as? String, "term-1")
    }

    func testTerminalAttachmentUploadSizeGuardAndResumeTUI() async throws {
        let wire = FakeWire.admitting()
        var lastAttachPayload: [String: Any]?
        var shouldRefuse = false
        wire.ackReply = { event, items in
            if event == "clipboard-attach" {
                lastAttachPayload = items.first as? [String: Any]
                if shouldRefuse { return [["success": false, "error": "disk full"]] }
                return [["success": true]]
            }
            return [["success": true]]
        }
        let conn = try await makeAdmittedConnection(wire: wire)
        defer { conn.close() }

        let session = TerminalSession.attach(to: "term-9", on: conn)

        // Empty attachment rejected locally without hitting the wire.
        do {
            try await session.attachFile(filename: "empty.png", mimeType: "image/png", data: Data())
            XCTFail("Empty attachment must throw")
        } catch let err as TerminalSession.AttachmentError {
            XCTAssertEqual(err, .emptyData)
        }

        // Oversized attachment (>10 MB) rejected locally without allocating base64 over the wire.
        do {
            let giant = Data(repeating: 0x41, count: TerminalSession.maxAttachmentBytes + 1)
            try await session.attachFile(filename: "huge.bin", mimeType: "application/octet-stream", data: giant)
            XCTFail("Oversized attachment must throw")
        } catch let err as TerminalSession.AttachmentError {
            XCTAssertEqual(err, .tooLarge(maxBytes: TerminalSession.maxAttachmentBytes))
        }

        // Valid PNG attachment sends expected `clipboard-attach` payload.
        let sample = Data([0x89, 0x50, 0x4E, 0x47])
        try await session.attachFile(filename: "shot.png", mimeType: "image/png", data: sample)
        XCTAssertEqual(lastAttachPayload?["sessionId"] as? String, "term-9")
        XCTAssertEqual(lastAttachPayload?["filename"] as? String, "shot.png")
        XCTAssertEqual(lastAttachPayload?["type"] as? String, "image/png")
        XCTAssertEqual(lastAttachPayload?["content"] as? String, sample.base64EncodedString())

        // Host refusal surfaces as `.hostRefused`.
        shouldRefuse = true
        do {
            try await session.attachFile(filename: "shot.png", mimeType: "image/png", data: sample)
            XCTFail("Refused attachment must throw")
        } catch let err as TerminalSession.AttachmentError {
            XCTAssertEqual(err, .hostRefused("disk full"))
        }

        // `resumeTUI` emits `session-resume` with the target sessionId.
        try session.resumeTUI()
        let resumePayload = wire.emitted("session-resume").last?.first as? [String: Any]
        XCTAssertEqual(resumePayload?["sessionId"] as? String, "term-9")
    }

    func testRemoteClipboardSyncParsingPushAndEchoLoopGate() async throws {
        let wire = FakeWire.admitting()
        let conn = try await makeAdmittedConnection(wire: wire)
        defer { conn.close() }

        XCTAssertEqual(RemoteClipboard.parseSync([["text": "hello mac", "origin": "host"]]), "hello mac")
        XCTAssertNil(RemoteClipboard.parseSync([["origin": "host"]]))

        try RemoteClipboard.push("hello host", on: conn)
        let setPayload = wire.emitted("clipboard:set").last?.first as? [String: Any]
        XCTAssertEqual(setPayload?["text"] as? String, "hello host")

        XCTAssertThrowsError(try RemoteClipboard.push("", on: conn)) { err in
            XCTAssertEqual(err as? RemoteClipboard.ClipboardError, .emptyText)
        }
        let oversized = String(repeating: "x", count: RemoteClipboard.maxTextBytes + 1)
        XCTAssertThrowsError(try RemoteClipboard.push(oversized, on: conn)) { err in
            XCTAssertEqual(err as? RemoteClipboard.ClipboardError, .tooLarge(maxBytes: RemoteClipboard.maxTextBytes))
        }

        // Echo-loop gate ensures host -> phone text is never echoed back to host, and vice versa.
        var gate = ClipboardSyncGate()
        XCTAssertTrue(gate.acceptFromHost("from-mac"))
        XCTAssertFalse(gate.acceptFromHost("from-mac"), "duplicate host poll ignored")
        XCTAssertFalse(gate.shouldPushToHost("from-mac"), "host text not echoed back to host")
        XCTAssertTrue(gate.shouldPushToHost("from-iphone"))
        XCTAssertFalse(gate.acceptFromHost("from-iphone"), "echoed push from host ignored")
        gate.reset()
        XCTAssertTrue(gate.acceptFromHost("from-iphone"))
    }

    func testRemotePortDiscoverLocalSitesAndGlobalAgentSearch() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in
            switch event {
            case "getLocalSites":
                return [["sites": [
                    ["port": 5173, "protocol": "http", "url": "http://localhost:5173", "name": "vite-app", "status": 200],
                    ["port": 3000, "protocol": "http", "url": "http://localhost:3000", "name": "next-web", "status": 200],
                    ["port": 3000, "protocol": "http", "url": "http://localhost:3000", "name": "duplicate", "status": 200],
                    ["port": 80, "protocol": "http", "url": "http://localhost:80", "name": "privileged-ignored"],
                ]]]
            case "searchAgentSessions":
                let q = (items.first as? [String: Any])?["query"] as? String ?? ""
                return [[
                    "success": true,
                    "truncated": true,
                    "sessions": [
                        [
                            "agent": "claude",
                            "sessionId": "conv-42",
                            "title": "Fix \(q) scrollback",
                            "cwd": "/Users/dev/9vibe",
                            "updatedAt": 1_700_000_000_000,
                            "resume": "claude --resume conv-42",
                            "openSessionId": "term-live-1",
                        ],
                    ],
                ]]
            default:
                return [["success": true]]
            }
        }
        let conn = try await makeAdmittedConnection(wire: wire)
        defer { conn.close() }

        let ports = RemotePort(connection: { conn })
        let sites = try await ports.discoverLocalSites()
        XCTAssertEqual(sites.map(\.port), [3000, 5173], "deduplicates, filters privileged ports, and sorts ascending")
        XCTAssertEqual(sites.first?.name, "next-web")
        XCTAssertEqual(sites.last?.name, "vite-app")

        // Blank search short-circuits locally.
        let empty = try await TerminalSession.searchAgentSessions(on: conn, query: "   ")
        XCTAssertTrue(empty.sessions.isEmpty)
        XCTAssertFalse(empty.truncated)

        let found = try await TerminalSession.searchAgentSessions(on: conn, query: "terminal")
        XCTAssertTrue(found.truncated)
        XCTAssertEqual(found.sessions.count, 1)
        XCTAssertEqual(found.sessions.first?.agent, "claude")
        XCTAssertEqual(found.sessions.first?.title, "Fix terminal scrollback")
        XCTAssertEqual(found.sessions.first?.openSessionId, "term-live-1")
        XCTAssertEqual(found.sessions.first?.isLive, true)
    }
}
