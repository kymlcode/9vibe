import XCTest
import VibeTransport
import VibeTransportTesting
@testable import VibeConversation

/// A computer whose connection can be exchanged, as the apps do after every reconnect.
@MainActor
private final class FakeComputer: ConversationHost {
    let computerID = UUID()
    let computerName = "Mac"
    var liveConnection: HostConnection?
    var wire = FakeWire()
    var isConnected = false
    var summaries: [String: TerminalSession.Summary] = [:]
    var typed: [String] = []
    var attached: [String] = []
    var answer: (String, [String: Any]) -> [String: Any]? = { _, _ in ["ok": true, "success": true] }
    private(set) lazy var ai = RemoteAI(connection: { [weak self] in self?.liveConnection })

    init(agent: String?) { summaries["t"] = .init(id: "t", name: "Task", cwd: "/repo", agent: agent) }

    func connect() async throws {
        wire = .admitting()
        wire.ackReply = { [unowned self] event, items in self.answer(event, items.first as? [String: Any] ?? [:]).map { [$0] } }
        let connection = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://10.0.0.2:2308")!), identity: DeviceIdentity(deviceId: "d"),
            credentials: .init(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire
        )
        try await connection.open(timeout: 2)
        liveConnection = connection
        isConnected = true
    }

    func drop() {
        isConnected = false
        wire.drop()
        liveConnection = nil
    }

    func agentStatus(for terminalID: String?) -> TerminalSession.AgentStatus? { nil }
    func summary(for terminalID: String?) -> TerminalSession.Summary? { terminalID.flatMap { summaries[$0] } }
    func transcript(for terminalID: String, maxItems: Int, beforeIndex: Int?) async throws -> TerminalSession.SessionTranscript {
        guard let liveConnection else { throw HostError.notAdmitted }
        return try await TerminalSession.attach(to: terminalID, on: liveConnection).fetchTranscript(maxItems: maxItems, beforeIndex: beforeIndex)
    }
    func setSessionMode(_ terminalID: String, mode: String) async throws {
        guard let liveConnection else { throw HostError.notAdmitted }
        try await TerminalSession.setSessionMode(on: liveConnection, sessionId: terminalID, mode: mode)
    }
    func applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: [String]?) { summaries[sessionId]?.agent = agent }
    func sendInput(_ text: String, to terminalID: String) throws { typed.append(text) }
    func attachFile(filename: String, mimeType: String, data: Data, to terminalID: String) async throws { attached.append(filename) }
    func retry() async {}
}

@MainActor
final class ConversationModelTests: XCTestCase {
    private typealias Event = [String: Any]

    private func event(_ seq: Int, _ name: String, _ data: [String: Any] = [:]) -> Event { ["seq": seq, "event": name, "data": data] }
    private func turn(_ n: Int) -> [Event] {
        [event(3 * n - 2, "user_message", ["text": "question \(n)"]), event(3 * n - 1, "delta", ["text": "answer \(n)"]), event(3 * n, "turn_complete")]
    }
    private func log(_ events: [Event], running: Bool = false, hasMore: Bool = false, epoch: Int = 1, permission: [String: Any]? = nil) -> [String: Any] {
        var session: [String: Any] = ["events": events, "isTurnRunning": running, "elapsedMs": 5000, "hasMore": hasMore,
                                      "fromSeq": events.first?["seq"] as? Int ?? 0, "epoch": epoch]
        session["activePermission"] = permission
        return ["ok": true, "engine": "claude", "session": session]
    }
    private func deliver(_ host: FakeComputer, _ event: Event) {
        var wire = event
        wire["sessionId"] = "t"
        wire["epoch"] = 1
        host.wire.deliver("ai:event", [wire])
    }
    private func until(_ what: String, _ check: () -> Bool, line: UInt = #line) async {
        for _ in 0..<600 where !check() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(check(), what, line: line)
    }

    private func structured(_ events: [Event], running: Bool = false, style: ConversationStyle = .phone) async throws -> (FakeComputer, ConversationModel) {
        let host = FakeComputer(agent: "claude-ui")
        let first = log(events, running: running)
        host.answer = { name, _ in name == "ai:create" ? first : ["ok": true] }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: style)
        let attached = await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertTrue(attached)
        return (host, model)
    }

    // MARK: reconnecting

    func testLiveMessagesGoOnAfterAReconnect() async throws {
        let (host, model) = try await structured(turn(1))
        model.startLive()
        defer { model.stopLive() }
        host.drop()
        let missed = log(turn(1) + turn(2))
        host.answer = { name, _ in name == "ai:create" ? missed : ["ok": true] }
        try await host.connect()
        await until("what was said without a connection is read") { model.items.last?.text == "answer 2" }
        deliver(host, event(7, "user_message", ["text": "question 3"]))
        deliver(host, event(8, "delta", ["text": "answer 3"]))
        XCTAssertEqual(model.items.suffix(2).map(\.text), ["question 3", "answer 3"])
    }

    func testAConversationThatWasHiddenReadsWhatItMissed() async throws {
        let (host, model) = try await structured(turn(1))
        // The host still names the terminal's own agent; the session was made from here.
        await model.attachStructuredAI(forceModeSwitch: true)
        host.summaries["t"]?.agent = "claude"
        model.startLive()
        model.stopLive()
        deliver(host, event(4, "user_message", ["text": "not heard"]))
        XCTAssertEqual(model.items.count, 2)
        let missed = log(turn(1) + turn(2))
        host.answer = { name, _ in name == "ai:create" ? missed : ["ok": true] }
        model.startLive()
        defer { model.stopLive() }
        await until("read again") { model.items.last?.text == "answer 2" }
    }

    func testOlderMessagesStayOnlyWhenTheyMeetTheNewWindow() async throws {
        let (host, model) = try await structured(turn(1) + turn(2))
        // The new window goes on where the old one ends.
        var next = log(turn(3), hasMore: true)
        host.answer = { name, _ in name == "ai:create" ? next : ["ok": false, "error": "no"] }
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertEqual(model.items.filter { $0.role == .user }.map(\.text), ["question 1", "question 2", "question 3"])
        XCTAssertFalse(model.hasMoreHistory)
        // Turn 4 is in neither: what is older is loaded on demand instead of leaving a hole nobody sees.
        next = log(turn(5), hasMore: true)
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertEqual(model.items.map(\.text), ["question 5", "answer 5"])
        XCTAssertTrue(model.hasMoreHistory)
        // The host numbered its log anew: the same numbers mean something else.
        next = log(turn(6), hasMore: true, epoch: 2)
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertEqual(model.items.map(\.text), ["question 6", "answer 6"])
    }

    // MARK: old events and the running turn

    func testEarlierTurnsDoNotEndTheRunningOne() async throws {
        let host = FakeComputer(agent: "claude-ui")
        let now = log(turn(1) + [event(4, "user_message", ["text": "question 2"]), event(5, "permission_resolved")],
                      running: true, permission: ["requestId": "p1", "toolName": "Bash"])
        host.answer = { name, _ in name == "ai:create" ? now : ["ok": true] }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .desktop)
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertTrue(model.isTurnRunning)
        XCTAssertEqual(model.turnStartedAt?.timeIntervalSinceNow ?? 0, -5, accuracy: 1)
        XCTAssertEqual(model.activePermission?.requestId, "p1")
        deliver(host, event(6, "turn_complete"))
        XCTAssertFalse(model.isTurnRunning)
        XCTAssertNil(model.activePermission)
    }

    func testAHostThatReadsItsLogAnewStartsNoTurn() async throws {
        let (host, model) = try await structured(turn(1))
        deliver(host, ["event": "conversation_reset", "data": ["hasMore": false, "fromSeq": 1, "isTurnRunning": false]])
        XCTAssertTrue(model.timelineEntries.isEmpty)
        // A log made from a transcript has no "turn_complete".
        deliver(host, event(1, "user_message", ["text": "question 1", "replay": true]))
        deliver(host, event(2, "delta", ["text": "answer 1", "replay": true]))
        deliver(host, event(3, "error", ["message": "an old one", "replay": true]))
        XCTAssertEqual(model.items.map(\.text), ["question 1", "answer 1", "an old one"])
        XCTAssertFalse(model.isTurnRunning)
        XCTAssertNil(model.lastError)
        deliver(host, event(4, "user_message", ["text": "question 2"]))
        XCTAssertTrue(model.isTurnRunning)
    }

    // MARK: sending

    func testTheWaitingMessageGoesWhenTheAgentHasItAlsoWithACitation() async throws {
        let (host, model) = try await structured(turn(1))
        let sent = ChatCitation.composePrompt(citations: [ChatCitation(entryID: "m1", quotedText: "answer 1")], body: "why?")
        try await model.sendPrompt(sent, displayText: "why?")
        XCTAssertEqual(model.pendingPrompts, ["why?"])
        XCTAssertTrue(model.isTurnRunning)
        deliver(host, event(4, "user_message", ["text": sent]))
        XCTAssertEqual(model.pendingPrompts, [], "not twice on screen until the turn ends")
        XCTAssertEqual(host.wire.emitted("ai:prompt").count, 1)
    }

    func testARefusedSecondMessageDoesNotEndTheTurn() async throws {
        let (host, model) = try await structured(turn(1) + [event(4, "user_message", ["text": "question 2"])], running: true)
        host.answer = { name, _ in name == "ai:prompt" ? ["ok": false, "error": "busy"] : ["ok": true] }
        do {
            try await model.sendPrompt("and this")
            XCTFail("the host refused it")
        } catch {}
        XCTAssertEqual(model.pendingPrompts, [])
        XCTAssertTrue(model.isTurnRunning)
    }

    func testWhatNoStructuredSessionTakesGoesToTheTerminalWithItsFiles() async throws {
        let host = FakeComputer(agent: "claude")
        host.answer = { name, _ in name == "setSessionMode" ? ["success": false, "error": "in use"] : ["success": true, "ok": true] }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        try await model.sendPrompt("look", attachments: [.init(filename: "a.png", mimeType: "image/png", data: Data([1]))])
        await until("typed") { host.typed == ["look", "\r"] }
        XCTAssertEqual(host.attached, ["a.png"])
        XCTAssertFalse(model.isTurnRunning)
    }

    func testWithoutAConnectionNothingIsSentAndNothingWaits() async throws {
        let (host, model) = try await structured(turn(1))
        host.drop()
        do {
            try await model.sendPrompt("hello")
            XCTFail("not sent")
        } catch {}
        XCTAssertEqual(model.pendingPrompts, [])
        XCTAssertFalse(model.isTurnRunning)
        try await model.sendPrompt("/status")
        XCTAssertEqual(model.allItems.last?.title, "/status")
    }

    func testAMessageSentWhileTheSessionIsOpeningNeverReachesTheShell() async throws {
        let host = FakeComputer(agent: "claude-ui")
        let first = log(turn(1))
        host.answer = { name, _ in name == "ai:create" ? first : ["ok": true] }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        host.wire.holdAcks = true
        let opening = Task { await model.attachStructuredAI(forceModeSwitch: false) }
        await until("asked") { host.wire.emitted("ai:create").count == 1 }
        let sending = Task { try await model.sendPrompt("delete the old files") }
        await until("sent") { host.wire.emitted("ai:prompt").count == 1 }
        host.wire.holdAcks = false
        host.wire.releaseHeldAcks(Array(0..<host.wire.heldAckCount))
        _ = await opening.value
        try await sending.value
        XCTAssertEqual(host.typed, [])
        XCTAssertEqual(model.items.map(\.text), ["question 1", "answer 1"])
        XCTAssertEqual(model.pendingPrompts, ["delete the old files"])
        XCTAssertTrue(model.isTurnRunning, "the answer was made before the message came")
    }

    func testWhenTheTurnEndsWhileAMessageFailsItStaysEnded() async throws {
        let (host, model) = try await structured(turn(1) + [event(4, "user_message", ["text": "question 2"])], running: true)
        host.answer = { name, _ in name == "ai:prompt" ? ["ok": false, "error": "busy"] : ["ok": true] }
        host.wire.holdAcks = true
        let sending = Task { try await model.sendPrompt("and this") }
        await until("sent") { host.wire.emitted("ai:prompt").count == 1 }
        deliver(host, event(5, "turn_complete"))
        host.wire.holdAcks = false
        host.wire.releaseHeldAcks(Array(0..<host.wire.heldAckCount))
        _ = await sending.result
        XCTAssertFalse(model.isTurnRunning)
    }

    func testARefusedMessageDoesNotWaitForever() async throws {
        let (host, model) = try await structured(turn(1))
        try await model.sendPrompt("hi")
        deliver(host, event(4, "prompt_refused", ["text": "hi", "reason": "not now"]))
        XCTAssertEqual(model.pendingPrompts, [])
        XCTAssertEqual(model.lastError, "not now")
    }

    func testAMessageBehindTheRunningTurnStaysWhenTheHostReadsItsLogAnew() async throws {
        let (host, model) = try await structured(turn(1) + [event(4, "user_message", ["text": "question 2"])], running: true)
        try await model.sendPrompt("and this")
        try await model.sendPrompt("/status")
        deliver(host, ["event": "conversation_reset", "data": ["fromSeq": 1, "epoch": 2, "isTurnRunning": true, "queue": [["text": "and this"]]]])
        XCTAssertEqual(model.pendingPrompts, ["and this"])
        XCTAssertEqual(model.allItems.last?.title, "/status")
        // `/clear`, from any device.
        deliver(host, ["event": "conversation_reset", "data": ["fromSeq": 0, "epoch": 3, "isTurnRunning": false]])
        XCTAssertEqual(model.pendingPrompts, [])
        XCTAssertTrue(model.allItems.isEmpty)
    }

    // MARK: opening

    func testAConversationOpenedBeforeTheConnectionReadsTheLogAndThenFollows() async throws {
        let host = FakeComputer(agent: "claude-ui")
        let first = log(turn(1))
        host.answer = { name, _ in name == "ai:create" ? first : ["ok": true] }
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        model.startLive()
        defer { model.stopLive() }
        try await Task.sleep(nanoseconds: 50_000_000)
        try await host.connect()
        await until("read") { model.items.last?.text == "answer 1" }
        XCTAssertTrue(model.isStructuredAI)
        deliver(host, event(4, "user_message", ["text": "question 2"]))
        deliver(host, event(5, "permission_request", ["requestId": "p1", "toolName": "Bash"]))
        XCTAssertEqual(model.items.last?.text, "question 2")
        try model.answer(.deny)
        await until("answered") { host.wire.emitted("ai:permission").count == 1 }
        XCTAssertEqual((host.wire.emitted("ai:permission").first?.first as? Event)?["behavior"] as? String, "deny")
        XCTAssertEqual(host.typed, [])
    }

    func testWhatIsSaidWhileTheLogIsReadIsNeitherLostNorDoubled() async throws {
        let (host, model) = try await structured(turn(1))
        let log2 = log(turn(1) + [event(4, "user_message", ["text": "question 2"]), event(5, "delta", ["text": "one "])], running: true, epoch: 2)
        host.answer = { name, _ in name == "ai:create" ? log2 : ["ok": true] }
        func say(_ epoch: Int, _ event: Event) {
            host.wire.deliver("ai:event", [event.merging(["sessionId": "t", "epoch": epoch]) { $1 }])
        }
        host.wire.holdAcks = true
        let reading = Task { await model.attachStructuredAI(forceModeSwitch: false) }
        await until("asked") { host.wire.emitted("ai:create").count == 2 }
        // The host tells everybody that it read its log anew, then answers.
        say(2, ["event": "conversation_reset", "data": ["fromSeq": 1, "epoch": 2, "isTurnRunning": true, "queue": [Any]()]])
        say(2, event(1, "user_message", ["text": "question 1", "replay": true]))
        say(2, event(5, "delta", ["text": "one ", "replay": true]))
        say(2, event(6, "delta", ["text": "two "]))
        XCTAssertEqual(model.items.count, 2, "the conversation on screen stays until the answer is there")
        host.wire.holdAcks = false
        host.wire.releaseHeldAcks(Array(0..<host.wire.heldAckCount))
        say(2, event(7, "delta", ["text": "three"]))
        _ = await reading.value
        XCTAssertEqual(model.items.map(\.text), ["question 1", "answer 1", "question 2", "one two three"])
        XCTAssertTrue(model.isTurnRunning)
    }

    func testARefusedSessionIsNotAskedForEveryTwoSeconds() async throws {
        let host = FakeComputer(agent: "claude-ui")
        host.answer = { name, _ in name == "ai:create" ? ["ok": false, "error": "no"] : ["success": true] }
        try await host.connect()
        var style = ConversationStyle.phone
        style.atRest = 0.1
        let model = ConversationModel(session: host, terminalID: "t", style: style)
        model.startLive()
        defer { model.stopLive() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(host.wire.emitted("ai:create").count, 1)
    }

    func testAHiddenConversationDoesNotListenEvenWhenItWasStillOpening() async throws {
        let host = FakeComputer(agent: "claude-ui")
        let first = log(turn(1))
        host.answer = { name, _ in name == "ai:create" ? first : ["ok": true] }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        host.wire.holdAcks = true
        model.startLive()
        await until("asked") { host.wire.emitted("ai:create").count == 1 }
        model.stopLive()
        host.wire.holdAcks = false
        host.wire.releaseHeldAcks(Array(0..<host.wire.heldAckCount))
        await until("read") { model.items.count == 2 }
        await model.refreshModelCatalog()
        deliver(host, event(4, "user_message", ["text": "not heard"]))
        XCTAssertEqual(model.items.count, 2)
        let missed = log(turn(1) + turn(2))
        host.answer = { name, _ in name == "ai:create" ? missed : ["ok": true] }
        model.startLive()
        defer { model.stopLive() }
        await until("read again") { model.items.last?.text == "answer 2" }
    }

    // MARK: the chosen model

    func testOldEventsDoNotChangeTheChosenModelOrProvider() async throws {
        let old = [event(1, "provider_switched", ["toEngine": "claude", "model": "opus"]), event(2, "options_changed", ["model": "haiku"])]
        let (host, model) = try await structured(old + [event(3, "user_message", ["text": "question 1"])])
        try await model.switchModel("sonnet")
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertEqual(model.activeModel, "sonnet")
        let again = log(old)
        host.answer = { name, _ in
            switch name {
            case "ai:switchProvider": return ["ok": true, "engine": "codex", "lazy": true, "model": "gpt", "session": [String: Any]()]
            case "ai:create": return again
            default: return ["ok": true]
            }
        }
        try await model.switchProvider("codex", model: "gpt")
        await model.attachStructuredAI(forceModeSwitch: false)
        try await model.sendPrompt("go on")
        let sent = host.wire.emitted("ai:prompt").last?.first as? Event
        XCTAssertEqual(sent?["engine"] as? String, "codex")
        XCTAssertEqual(sent?["model"] as? String, "gpt")
    }

    func testAnOlderAnswerDoesNotUndoAChangeOfProvider() async throws {
        let (host, model) = try await structured(turn(1))
        var late = log(turn(1))
        late["modelOptions"] = [["id": "opus", "label": "Opus"]]
        host.answer = { name, _ in
            name == "ai:switchProvider"
                ? ["ok": true, "engine": "codex", "lazy": true, "model": "gpt", "modelOptions": [["id": "gpt", "label": "GPT"]], "session": [String: Any]()]
                : name == "ai:create" ? late : ["ok": true]
        }
        host.wire.holdAcks = true
        let reading = Task { await model.attachStructuredAI(forceModeSwitch: false) }
        await until("asked") { host.wire.emitted("ai:create").count == 2 }
        let switching = Task { try await model.switchProvider("codex", model: "gpt") }
        await until("chosen") { host.wire.heldAckCount == 2 }
        host.wire.holdAcks = false
        host.wire.releaseHeldAcks([1])
        try await switching.value
        host.wire.releaseHeldAcks([0])
        _ = await reading.value
        XCTAssertEqual(model.modelOptions.map(\.id), ["gpt"])
        XCTAssertEqual(model.engineId, "codex")
    }

    // MARK: earlier messages

    func testWhatWasSaidBeforeTheFirstLiveEventCanBeLoaded() async throws {
        let host = FakeComputer(agent: "claude")
        host.answer = { name, _ in name == "getSessionTranscript" ? ["success": true, "items": [Any]()] : ["ok": true, "success": true, "activeEngine": "claude"] }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        await model.refreshModelCatalog()
        try await model.sendPrompt("question 5")
        for e in turn(5) { deliver(host, e) }
        let next = log(turn(6), hasMore: true)
        host.answer = { name, _ in name == "ai:create" ? next : ["ok": false, "error": "not now"] }
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertEqual(model.items.map(\.text), ["question 5", "answer 5", "question 6", "answer 6"])
        XCTAssertTrue(model.hasMoreHistory)
    }

    func testEarlierMessagesOfAStructuredSession() async throws {
        let host = FakeComputer(agent: "claude-ui")
        let newest = log((13...14).flatMap(turn), running: true, hasMore: true)
        host.answer = { [unowned self] name, request in
            switch name {
            case "ai:create": return newest
            case "aiHistory":
                let before = request["before"] as? Int ?? 0
                let last = (before - 1) / 3
                return ["ok": true, "events": turn(last), "hasMore": last > 1, "epoch": 1]
            default: return ["ok": true]
            }
        }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        await model.attachStructuredAI(forceModeSwitch: false)
        XCTAssertEqual(model.items.first?.text, "question 9", "two turns are too few to open with; four more parts are read")
        XCTAssertTrue(model.hasMoreHistory)
        let newestID = model.items.last?.id
        await model.loadEarlierHistory()
        await model.loadEarlierHistory()
        XCTAssertEqual(model.items.first?.text, "question 1")
        XCTAssertEqual(model.items.last?.id, newestID, "a row stays the same row")
        XCTAssertFalse(model.hasMoreHistory)
        XCTAssertTrue(model.isTurnRunning, "old turns that are read later do not end this one")
    }

    func testAFailedReadOfEarlierMessagesCanBeTriedAgain() async throws {
        let host = FakeComputer(agent: "claude")
        var answers = true
        host.answer = { name, request in
            guard name == "getSessionTranscript" else { return ["success": true] }
            guard answers else { return nil }
            let count = min(request["maxItems"] as? Int ?? 0, 900)
            return ["success": true, "source": "transcript", "totalCount": 900, "truncated": count < 900,
                    "items": (0..<count).map { ["role": $0 % 2 == 0 ? "user" : "assistant", "text": "row \(900 - count + $0)"] }]
        }
        try await host.connect()
        let model = ConversationModel(session: host, terminalID: "t", style: .phone)
        await model.refresh()
        XCTAssertEqual(model.items.first?.text, "row 300")
        answers = false
        await model.loadEarlierHistory()
        XCTAssertNotNil(model.historyLoadError)
        XCTAssertEqual(model.itemLimit, ConversationModel.baseItemLimit)
        XCTAssertTrue(model.hasMoreHistory)
        answers = true
        await model.loadEarlierHistory()
        XCTAssertEqual(model.items.first?.text, "row 0")
        XCTAssertNil(model.historyLoadError)
        XCTAssertFalse(model.hasMoreHistory)
    }

    // MARK: the two styles

    func testOnlyTheDesktopFollowsTheTerminalAndShowsWorkLogs() async throws {
        for style in [ConversationStyle.desktop, .phone] {
            let host = FakeComputer(agent: "claude")
            let rows: [[String: Any]] = [["role": "user", "text": "go"], ["role": "thinking", "text": "hm"], ["role": "tool", "title": "Read", "text": "a"],
                                         ["role": "tool", "title": "Edit", "text": "a"], ["role": "assistant", "text": "done"]]
            host.answer = { name, _ in
                name == "getSessionTranscript" ? ["success": true, "source": "transcript", "totalCount": rows.count, "items": rows] : ["success": true]
            }
            try await host.connect()
            let model = ConversationModel(session: host, terminalID: "t", style: style)
            model.startLive()
            defer { model.stopLive() }
            await until("read") { model.items.count == 5 }
            XCTAssertEqual(model.timelineEntries.count, style.followsTerminalOutput ? 3 : 4)
            let reads = host.wire.emitted("getSessionTranscript").count
            host.wire.deliver("output", [["sessionId": "t", "data": "x"]])
            try await Task.sleep(nanoseconds: 600_000_000)
            XCTAssertEqual(host.wire.emitted("getSessionTranscript").count - reads, style.followsTerminalOutput ? 1 : 0)
        }
    }
}
