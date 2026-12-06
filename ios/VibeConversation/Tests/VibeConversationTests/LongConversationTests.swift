import XCTest
import VibeTransport
@testable import VibeConversation

/// A computer that is never connected: the events are given to the model directly.
@MainActor
private final class OfflineComputer: ConversationHost {
    let computerID = UUID()
    let computerName = "Mac"
    /// Connected only to give transcripts: what the agent's own log says, read by polling.
    var isConnected: Bool { transcript != nil }
    var transcript: TerminalSession.SessionTranscript?
    var agent = "claude-ui"
    let liveConnection: HostConnection? = nil
    private(set) lazy var ai = RemoteAI(connection: { nil })
    func agentStatus(for terminalID: String?) -> TerminalSession.AgentStatus? { nil }
    func summary(for terminalID: String?) -> TerminalSession.Summary? { .init(id: "t", name: "Task", cwd: "/repo", agent: agent) }
    func transcript(for terminalID: String, maxItems: Int, beforeIndex: Int?) async throws -> TerminalSession.SessionTranscript {
        guard let transcript else { throw HostError.notAdmitted }
        return transcript
    }
    func setSessionMode(_ terminalID: String, mode: String) async throws {}
    func applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: [String]?) {}
    func sendInput(_ text: String, to terminalID: String) throws {}
    func attachFile(filename: String, mimeType: String, data: Data, to terminalID: String) async throws {}
    func retry() async {}
}

@MainActor
final class LongConversationTests: XCTestCase {

    /// One turn as an agent streams it: the question, thinking, a few tools, the answer in small pieces.
    static func turn(_ n: Int, seq: inout Int, deltas: Int = 120) -> [RemoteAI.WireEvent] {
        var out: [RemoteAI.WireEvent] = []
        func add(_ name: String, _ data: [String: Any]) {
            seq += 1
            out.append(.init(sessionId: "t", event: name, data: data, seq: seq, epoch: 1, timestamp: Double(seq) * 1000))
        }
        add("user_message", ["text": "Question \(n): please change the settings page so that the save button is blue"])
        for i in 0..<20 { add("thinking", ["text": "thinking \(i) about it. "]) }
        for t in 0..<6 {
            add("tool_use", ["id": "c\(n)-\(t)", "name": t % 2 == 0 ? "Read" : "Bash", "input": ["file_path": "/repo/src/file\(t).swift", "command": "ls -la"]])
            add("tool_result", ["id": "c\(n)-\(t)", "output": String(repeating: "line of output \(t)\n", count: 40)])
        }
        for i in 0..<deltas { add("delta", ["text": "word\(i) "]) }
        add("turn_complete", ["turnMs": 4000])
        return out
    }

    private func full(_ model: ConversationModel) -> [TimelineEntry] {
        switch model.style.timeline {
        case .activityFeed: TimelineEntry.buildActivityFeed(model.allItems, isTurnRunning: model.isTurnEffectivelyActive)
        case .toolGroups: TimelineEntry.build(model.allItems)
        }
    }

    private func wire(_ seq: inout Int, _ name: String, _ data: [String: Any]) -> RemoteAI.WireEvent {
        seq += 1
        return .init(sessionId: "t", event: name, data: data, seq: seq, epoch: 1, timestamp: Double(seq) * 1000)
    }

    /// Only the turn being answered is built again on each event; the timeline must be exactly what building all of it gives.
    func testTheTimelineIsTheSameAsBuildingItAllAfterEveryEvent() {
        for style in [ConversationStyle.desktop, .phone] {
            let model = ConversationModel(session: OfflineComputer(), terminalID: "t", style: style)
            var seq = 0
            func check(_ what: String, line: UInt = #line) {
                XCTAssertEqual(model.timelineEntries, full(model), "\(style.timeline): \(what)", line: line)
            }
            for n in 1...6 {
                for e in Self.turn(n, seq: &seq, deltas: 5) {
                    model.applyStructuredEvent(e)
                    check("turn \(n) \(e.event)")
                }
            }
            // A result for a call of an earlier turn changes what came before the last question.
            model.applyStructuredEvent(wire(&seq, "tool_result", ["id": "c2-1", "output": "late output", "status": "error"]))
            check("a late result of an older call")
            // A plan in an earlier answer, then the turn after it.
            model.applyStructuredEvent(wire(&seq, "user_message", ["text": "plan it"]))
            model.applyStructuredEvent(wire(&seq, "delta", ["text": "<proposed_plan>\n# Plan\n- one\n</proposed_plan>"]))
            model.applyStructuredEvent(wire(&seq, "turn_complete", [:]))
            for e in Self.turn(7, seq: &seq, deltas: 3) { model.applyStructuredEvent(e) }
            check("a plan before the last question")
            // Earlier messages loaded in front, then everything made again from the events.
            var older = 0
            let front = [wire(&older, "user_message", ["text": "very first"]), wire(&older, "tool_use", ["id": "x", "name": "Read", "input": [:]])]
            model.structuredEvents.insert(contentsOf: front.map { .init(sessionId: "t", event: $0.event, data: $0.data, seq: -100 + ($0.seq ?? 0), epoch: 1, timestamp: 1) }, at: 0)
            model.rebuildFromStructuredEvents()
            check("earlier messages in front")
            XCTAssertEqual(model.items.first?.text, "very first")
            // A turn that is stopped: its work log is not running any more.
            model.applyStructuredEvent(wire(&seq, "user_message", ["text": "again"]))
            model.applyStructuredEvent(wire(&seq, "thinking", ["text": "hm"]))
            check("running")
            model.applyStructuredEvent(wire(&seq, "stopped", [:]))
            check("stopped")
            // A tool of an earlier turn still runs when the next question comes; stopping settles it.
            model.applyStructuredEvent(wire(&seq, "user_message", ["text": "one more"]))
            model.applyStructuredEvent(wire(&seq, "tool_use", ["id": "slow", "name": "Bash", "input": ["command": "sleep 9"]]))
            model.applyStructuredEvent(wire(&seq, "user_message", ["text": "while it runs"]))
            check("a running tool before the question")
            model.applyStructuredEvent(wire(&seq, "stopped", [:]))
            check("the older running tool settled")
            // The same call told again after a newer question.
            model.applyStructuredEvent(wire(&seq, "tool_use", ["id": "slow", "name": "Bash", "input": ["command": "sleep 1"]]))
            check("an older call told again")
            // A conversation that starts over.
            model.applyStructuredEvent(.init(sessionId: "t", event: "conversation_reset", data: [:], seq: nil, epoch: 2))
            check("reset")
            for e in Self.turn(1, seq: &seq, deltas: 2) { model.applyStructuredEvent(e) }
            check("after the reset")
            XCTAssertEqual(model.items.filter { $0.role == .user }.count, 1)
        }
    }

    /// The polled transcript (the agent's own log): a read can change what came before the question without changing how
    /// many items there are, and the question itself can come back with another time.
    func testATranscriptReadThatChangesEarlierItemsIsShown() async {
        let host = OfflineComputer()
        host.agent = "claude"
        let model = ConversationModel(session: host, terminalID: "t", style: .desktop)
        func item(_ id: Int, _ role: TerminalSession.TranscriptItem.Role, _ text: String, at ts: Double, status: String? = nil) -> TerminalSession.TranscriptItem {
            .init(id: id, role: role, title: role == .tool ? "Bash" : nil, text: text, timestamp: ts, status: status)
        }
        func read(_ items: [TerminalSession.TranscriptItem]) async {
            host.transcript = .init(source: .transcript, agent: "claude", title: "Task", totalCount: items.count, truncated: false, items: items)
            await model.refresh()
        }
        let first = [item(0, .user, "q1", at: 1000), item(1, .thinking, "hm", at: 2000), item(2, .tool, "ls", at: 3000, status: "running"),
                     item(3, .user, "q2", at: 5000), item(4, .assistant, "a2", at: 6000)]
        await read(first)
        XCTAssertEqual(model.timelineEntries, full(model))
        XCTAssertEqual(model.items.count, 5)
        var second = first
        second[2] = item(2, .tool, "ls", at: 3000, status: "done")
        await read(second)
        XCTAssertEqual(model.timelineEntries, full(model), "an earlier tool finished")
        var third = second
        third[3] = item(3, .user, "q2 again", at: 900_000)
        await read(third)
        XCTAssertEqual(model.timelineEntries, full(model), "the question with another time ends the work log before it then")
        guard case .workLog(let log) = model.timelineEntries[1] else { return XCTFail("a work log") }
        XCTAssertEqual(log.endedAt, 900_000)
    }

    /// What a long conversation costs per streamed piece: about the same after 300 turns as after 10.
    func testAStreamedPieceDoesNotCostMoreInALongConversation() {
        let model = ConversationModel(session: OfflineComputer(), terminalID: "t", style: .desktop)
        var seq = 0
        let clock = ContinuousClock()
        var early = Duration.zero, late = Duration.zero
        for n in 1...300 {
            let events = Self.turn(n, seq: &seq)
            let took = clock.measure { for e in events { model.applyStructuredEvent(e) } }
            if (6...25).contains(n) { early += took }
            if (281...300).contains(n) { late += took }
        }
        XCTAssertEqual(model.timelineEntries.count, 900)
        // Building it all made the late turns about 50 times slower than the early ones; the bound leaves room for a busy machine.
        XCTAssertLessThan(late, early * 12, "early \(early), late \(late)")
    }
}
