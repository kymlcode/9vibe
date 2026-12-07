import XCTest
@testable import VibeTransport
@testable import VibeConversation

/// The pieces of an answer are put together once complete; the timeline made from them must be exactly the same.
@MainActor
final class EventCompactionTests: XCTestCase {
    private func ev(_ seq: Int?, _ name: String, _ text: String? = nil) -> RemoteAI.WireEvent {
        var data: [String: Any] = [:]
        if let text { data["text"] = text }
        return .init(sessionId: "t", event: name, data: data, seq: seq, epoch: 1, timestamp: seq.map { Double($0) * 1000 })
    }

    private func model() -> ConversationModel { ConversationModel(session: OfflineComputer(), terminalID: "t", style: .desktop) }

    private func items(_ events: [RemoteAI.WireEvent]) -> [TerminalSession.TranscriptItem] {
        let m = model()
        m.structuredEvents = events
        m.rebuildFromStructuredEvents()
        return m.items
    }

    private func window(_ events: [RemoteAI.WireEvent], from: Int) -> RemoteAI.CreateResult {
        .init(sessionId: "t", engine: "claude", cwd: nil, model: "", effort: "", permissionMode: nil, isTurnRunning: true,
              elapsedMs: 0, lastTurnMs: nil, modelOptions: [], events: events, hasMore: from > 1, fromSeq: from, epoch: 1,
              activePermission: nil, agentsUsed: [], switched: false, lazy: false, hasPendingHandoff: false)
    }

    func testPiecesPutTogetherMakeTheSameItems() {
        var seq = 0
        var events: [RemoteAI.WireEvent] = []
        for n in 1...3 { events += LongConversationTests.turn(n, seq: &seq) }
        events.append(ev(seq + 1, "user_message", "and now?"))
        seq += 1
        for (name, text) in [("delta", ""), ("delta", "a"), ("delta", ""), ("delta", "b"), ("thinking", "t1"), ("thinking", "t2")] {
            seq += 1
            events.append(ev(seq, name, text))
        }
        events.append(ev(nil, "delta", "without a number"))
        for text in ["c", "d"] {
            seq += 1
            events.append(ev(seq, "delta", text))
        }

        let compacted = EventCompaction.compact(events)
        XCTAssertEqual(items(compacted), items(events))
        XCTAssertLessThan(compacted.count, events.count / 5)
        XCTAssertEqual(compacted.last?.throughSeq, seq)
        XCTAssertEqual(compacted.last?.seq, seq - 1, "a run keeps the first piece's number, which the item's id comes from")
        // Again, and in two halves put together again: the same.
        XCTAssertEqual(EventCompaction.compact(compacted).count, compacted.count)
        let half = events.count / 2
        let halves = EventCompaction.compact(Array(events[..<half])) + EventCompaction.compact(Array(events[half...]))
        XCTAssertEqual(items(EventCompaction.compact(halves)), items(events))
        XCTAssertEqual(items(halves), items(events))
    }

    func testALongConversationKeepsFewEventsAndShowsTheSame() {
        let m = model()
        var seq = 0
        for n in 1...50 {
            for e in LongConversationTests.turn(n, seq: &seq) { m.applyStructuredEvent(e) }
        }
        // A turn: the question, its thinking, 12 tool events, its answer, its end (it came as 154 events).
        XCTAssertEqual(m.structuredEvents.count, 50 * 16)
        let shownItems = m.items
        let shown = m.timelineEntries
        m.rebuildFromStructuredEvents()
        XCTAssertEqual(m.items, shownItems)
        XCTAssertEqual(m.timelineEntries, shown)
    }

    func testAWindowFromTheComputerIsPutTogetherAndMeetsTheOlderPart() {
        var seq = 0
        var log: [RemoteAI.WireEvent] = []
        for n in 1...2 { log += LongConversationTests.turn(n, seq: &seq) }
        log.append(ev(seq + 1, "user_message", "third"))
        seq += 1
        for i in 0..<30 {
            seq += 1
            log.append(ev(seq, "delta", "w\(i) "))
        }
        let firstOfSecond = log.first { $0.event == "user_message" && $0.data["text"] as? String != nil && $0.seq! > 1 }!.seq!

        // The newest part, in the middle of an answer: the ended turn is put together, the running one stays as it came.
        let m = model()
        m.adoptStructuredWindow(window(log.filter { $0.seq! >= firstOfSecond }, from: firstOfSecond), keepingOlder: false)
        XCTAssertEqual(m.structuredEvents.count, 16 + 1 + 30)
        m.rebuildFromStructuredEvents()
        let answer = m.items.last?.text
        // A piece told again is neither kept nor added to the answer on screen.
        let count = m.structuredEvents.count
        m.applyStructuredEvent(ev(seq - 3, "delta", "w27 "))
        XCTAssertEqual(m.structuredEvents.count, count)
        XCTAssertEqual(m.items.last?.text, answer, "shown once")
        m.applyStructuredEvent(ev(seq + 1, "delta", "w30 "))
        XCTAssertEqual(m.structuredEvents.count, count + 1)
        XCTAssertEqual(m.items.last?.text, (answer ?? "") + "w30 ")

        // Reconnected while that turn still runs: the new window starts inside it, and the part before meets it.
        let shown = log.filter { $0.seq! >= firstOfSecond }
        let r = model()
        r.adoptStructuredWindow(window(shown, from: firstOfSecond), keepingOlder: false)
        let again = seq - 10
        r.adoptStructuredWindow(window(log.filter { $0.seq! >= again }, from: again), keepingOlder: true)
        XCTAssertEqual(r.structuredEvents.first?.seq, firstOfSecond, "the older part is kept")
        r.rebuildFromStructuredEvents()
        XCTAssertEqual(r.items, items(shown))

        // Older events that end right before the new window are kept with it.
        let older = EventCompaction.compact(log.filter { $0.seq! < firstOfSecond })
        let meets = model()
        meets.structuredEvents = older
        meets.adoptStructuredWindow(window(log.filter { $0.seq! >= firstOfSecond }, from: firstOfSecond), keepingOlder: true)
        meets.rebuildFromStructuredEvents()
        XCTAssertEqual(meets.items, items(log))

        // A window that starts inside a put-together run: the older part would show those pieces twice, so it is let go.
        let cut = seq - 10
        let straddles = model()
        straddles.structuredEvents = EventCompaction.compact(log)
        straddles.adoptStructuredWindow(window(log.filter { $0.seq! >= cut }, from: cut), keepingOlder: true)
        XCTAssertEqual(straddles.structuredEvents.first?.seq, cut)
        straddles.rebuildFromStructuredEvents()
        XCTAssertEqual(straddles.items.last?.text, (19..<30).map { "w\($0) " }.joined())
    }

    /// The run starts right before the new window: the older part ends by its first number but holds pieces of the window.
    func testARunRightBeforeTheWindowIsNotShownTwice() {
        let log = [ev(1, "user_message", "q"), ev(2, "delta", "a"), ev(3, "delta", "b"), ev(4, "delta", "c")]
        let m = model()
        m.structuredEvents = EventCompaction.compact(log)
        XCTAssertEqual(m.structuredEvents.count, 2)
        m.adoptStructuredWindow(window(Array(log[2...]), from: 3), keepingOlder: true)
        m.rebuildFromStructuredEvents()
        XCTAssertEqual(m.items.map(\.text), ["bc"])
    }
}
