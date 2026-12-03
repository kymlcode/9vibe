import XCTest
@testable import VibeApp
import VibeProtocol
import VibeTransport
import VibeTransportTesting

@MainActor
final class Stage7Tests: XCTestCase {
    private func makeSession(wire: FakeWire) async throws -> HostSession {
        let profile = HostProfile(
            id: UUID(),
            name: "Stage 7 Mac",
            serverURL: URL(string: "http://127.0.0.1:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let session = HostSession(profile: profile, deviceId: "ios-s7-app", secrets: secrets, makeWire: { _ in wire })
        await session.connect()
        return session
    }

    func testHostSessionTracksLiveAgentStatusesAndAutoClearsDoneOnly() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions":
                return [[
                    ["id": "t-work", "name": "Claude", "agent": "claude"],
                    ["id": "t-block", "name": "Codex", "agent": "codex"],
                    ["id": "t-done", "name": "Antigravity", "agent": "antigravity"],
                ]]
            case "getWorkspaces":
                return [[]]
            default:
                return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        XCTAssertEqual(wire.emitted("getStatusState").count, 1, "Connect hydrates agent statuses via getStatusState")

        wire.deliver("statusState", [[
            "t-work": ["state": "working", "tool": "claude"],
            "t-block": ["state": "blocked", "tool": "codex"],
            "t-done": ["state": "done", "tool": "antigravity"],
        ]])
        XCTAssertEqual(session.agentStatus(for: "t-work")?.state, .working)
        XCTAssertEqual(session.agentStatus(for: "t-block")?.state, .blocked)
        XCTAssertEqual(session.agentStatus(for: "t-done")?.state, .done)
        let counts = session.agentActivityCounts
        XCTAssertEqual(counts.working, 1)
        XCTAssertEqual(counts.blocked, 1)
        XCTAssertEqual(counts.done, 1)

        // Focusing / clearing a working or blocked session must NOT clear it.
        session.clearDoneStatus(for: "t-work")
        session.clearDoneStatus(for: "t-block")
        XCTAssertEqual(session.agentStatus(for: "t-work")?.state, .working)
        XCTAssertEqual(session.agentStatus(for: "t-block")?.state, .blocked)
        XCTAssertTrue(wire.emitted("clearStatus").isEmpty)

        // Clearing a done session flips it to idle locally and emits `clearStatus` to the host.
        session.clearDoneStatus(for: "t-done")
        XCTAssertEqual(session.agentStatus(for: "t-done")?.state, .idle)
        XCTAssertEqual(wire.emitted("clearStatus").last?.first as? String, "t-done")
        XCTAssertEqual(session.agentActivityCounts.done, 0)

        // Live statusChange transitions working -> done, then remote statusCleared resets done -> idle.
        wire.deliver("statusChange", [["sessionId": "t-work", "state": "done", "tool": "claude"]])
        XCTAssertEqual(session.agentStatus(for: "t-work")?.state, .done)
        wire.deliver("statusCleared", ["t-work"])
        XCTAssertEqual(session.agentStatus(for: "t-work")?.state, .idle)
    }

    func testHostSessionClipboardSyncRespectsOptInToggleAndPreventsEchoLoop() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            if event == "getSessions" || event == "getWorkspaces" { return [[]] }
            return [["success": true]]
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        var autoSync = false
        var localWrites: [String] = []
        session.isClipboardAutoSyncEnabled = { autoSync }
        session.writeLocalClipboard = { localWrites.append($0) }

        // Opt-in OFF: records lastRemoteClipboardText for manual pull, never touches local pasteboard.
        wire.deliver("clipboard:sync", [["text": "mac-secret-1", "origin": "host"]])
        XCTAssertEqual(session.lastRemoteClipboardText, "mac-secret-1")
        XCTAssertTrue(localWrites.isEmpty)

        // Opt-in ON: mirrors new host clipboard text locally once and suppresses duplicates/echoes.
        autoSync = true
        wire.deliver("clipboard:sync", [["text": "mac-copy-2", "origin": "host"]])
        XCTAssertEqual(localWrites, ["mac-copy-2"])
        wire.deliver("clipboard:sync", [["text": "mac-copy-2", "origin": "host"]])
        XCTAssertEqual(localWrites, ["mac-copy-2"], "duplicate poll must not re-write pasteboard")

        // Respect-gate push skips text that just arrived from host (no echo loop!).
        try session.pushClipboardToHost("mac-copy-2", respectGate: true)
        XCTAssertTrue(wire.emitted("clipboard:set").isEmpty)

        // Fresh local text pushes to host and updates gate so host poll echo does not rewrite local pasteboard.
        try session.pushClipboardToHost("iphone-snippet", respectGate: true)
        let pushed = wire.emitted("clipboard:set").last?.first as? [String: Any]
        XCTAssertEqual(pushed?["text"] as? String, "iphone-snippet")
        wire.deliver("clipboard:sync", [["text": "iphone-snippet", "origin": "host"]])
        XCTAssertEqual(localWrites, ["mac-copy-2"], "echo of our own push must not trigger local write")
    }

    func testTerminalPaneAttachFileResumeTUIAndGlobalSearch() async throws {
        let wire = FakeWire.admitting()
        var attachedFilename: String?
        wire.ackReply = { event, items in
            switch event {
            case "getSessions":
                return [[["id": "t-1", "name": "Agent", "agent": "claude"]]]
            case "getWorkspaces":
                return [[]]
            case "clipboard-attach":
                attachedFilename = (items.first as? [String: Any])?["filename"] as? String
                return [["success": true]]
            case "searchAgentSessions":
                return [[
                    "success": true,
                    "truncated": false,
                    "sessions": [[
                        "agent": "codex",
                        "sessionId": "c-99",
                        "title": "Stage 7 search hit",
                        "cwd": "/repo/app",
                        "resume": "codex resume c-99",
                    ]],
                ]]
            default:
                return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let pane = session.pane(UUID(), preferring: "t-1")
        wire.deliver("statusChange", [["sessionId": "t-1", "state": "done", "tool": "claude"]])
        XCTAssertEqual(session.agentStatus(for: "t-1")?.state, .done)

        try await pane.attachFile(filename: "ui.png", mimeType: "image/png", data: Data([1, 2, 3, 4]))
        XCTAssertEqual(attachedFilename, "ui.png")
        XCTAssertEqual(session.agentStatus(for: "t-1")?.state, .idle, "attaching a file clears done status")

        XCTAssertTrue(pane.resumeTUI())
        let resumeEv = wire.emitted("session-resume").last?.first as? [String: Any]
        XCTAssertEqual(resumeEv?["sessionId"] as? String, "t-1")

        let searchResult = try await session.searchAgentSessions(query: "Stage 7")
        XCTAssertEqual(searchResult.sessions.count, 1)
        XCTAssertEqual(searchResult.sessions.first?.title, "Stage 7 search hit")
    }
}
