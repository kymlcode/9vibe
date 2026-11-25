import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// TerminalSession against a scripted host: the parts the live tests cannot easily provoke (lost chunks, a
/// replay racing the join ack, flooding, foreground catch-up).
@MainActor
final class TerminalSessionTests: XCTestCase {
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)

    /// A host with one session `session-1`, whose live position is `peek`.
    @MainActor final class Script {
        var peek = 10
        var joinHook: (() -> Void)?
        var sessions: [[String: Any]] = [["id": "session-1", "name": "work", "cwd": "/tmp"]]
        func install(on wire: FakeWire) {
            // Strong capture on purpose: tests often drop their reference to the script and keep only the wire.
            wire.ackReply = { event, items in
                switch event {
                case "getSessions": return [self.sessions]
                case "createSession": return [["success": true, "sessionId": "session-2", "shellLabel": "zsh"] as [String: Any]]
                case "joinSession":
                    self.joinHook?()
                    return [["success": true, "name": "work", "cwd": "/tmp", "total": 100, "replaySize": 40] as [String: Any]]
                case "peekSeq": return [["seq": self.peek] as [String: Any]]
                case "deleteSession": return []
                default: return nil
                }
            }
        }
    }

    func admitted() async throws -> (HostConnection, FakeWire, Script) {
        let script = Script()
        let wire = FakeWire.admitting()
        script.install(on: wire)
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (conn, wire, script)
    }

    func chunk(_ wire: FakeWire, _ seq: Int?, _ text: String? = nil, session: String = "session-1",
               replay: Bool = false, gap: Bool = false, enc: String = "bin") {
        var d: [String: Any] = ["sessionId": session, "enc": enc]
        let payload = Data((text ?? "c\(seq ?? 0)").utf8)
        d["data"] = enc == "bin" ? payload as Any : payload.base64EncodedString() as Any
        if let seq { d["seq"] = seq }
        if replay { d["replay"] = true }
        if gap { d["gap"] = true }
        wire.deliver("output", [d])
    }

    final class Sink { var parts: [String] = []; var resets = 0; var replayParts: [String] = []
        var text: String { parts.joined() } }
    func sink(_ t: TerminalSession) -> Sink {
        let s = Sink(); t.onData = { s.parts.append(String(decoding: $0, as: UTF8.self)) }; t.onReset = { s.resets += 1 }; return s
    }

    // MARK: list / create

    func testListParsesRowsAndRejectsGarbage() async throws {
        let (conn, wire, script) = try await admitted()
        var rows = try await TerminalSession.list(on: conn)
        XCTAssertEqual(rows, [.init(id: "session-1", name: "work", cwd: "/tmp")])
        script.sessions = [["name": "no id"], ["id": "x"]]
        rows = try await TerminalSession.list(on: conn)
        XCTAssertEqual(rows.map(\.id), ["x"], "a row without an id is dropped; a missing name falls back to the id")
        XCTAssertEqual(rows.first?.name, "x")
        wire.ackReply = { _, _ in ["not an array"] }
        do { _ = try await TerminalSession.list(on: conn); XCTFail() } catch let e as HostError { if case .badReply = e {} else { XCTFail("\(e)") } }
    }

    func testCreateSendsNameAndCwdAndHandlesRefusal() async throws {
        let (conn, wire, _) = try await admitted()
        let t = try await TerminalSession.create(on: conn, name: "build", cwd: "/work")
        XCTAssertEqual(t.id, "session-2")
        let sent = try XCTUnwrap(wire.emitted("createSession").first?.first as? [String: Any])
        XCTAssertEqual(sent["name"] as? String, "build"); XCTAssertEqual(sent["cwd"] as? String, "/work")
        wire.ackReply = { _, _ in [["success": false, "error": "Access denied"] as [String: Any]] }
        do { _ = try await TerminalSession.create(on: conn, name: "x"); XCTFail() } catch let e as HostError { if case .badReply = e {} else { XCTFail("\(e)") } }
    }

    // MARK: join

    func testJoinListensBeforeAskingSoARacingReplayIsNotLost() async throws {
        let (conn, wire, script) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        script.joinHook = { [unowned self] in self.chunk(wire, 10, "SCROLLBACK", replay: true) }   // arrives BEFORE the ack
        let info = try await t.join(cols: 100, rows: 30)
        XCTAssertEqual(s.text, "SCROLLBACK")
        XCTAssertEqual(s.resets, 1, "cleared once, before the replay")
        XCTAssertEqual(info, .init(name: "work", cwd: "/tmp", total: 100, replaySize: 40))
        let sent = try XCTUnwrap(wire.emitted("joinSession").first?.first as? [String: Any])
        XCTAssertEqual(sent["cols"] as? Int, 100); XCTAssertEqual(sent["rows"] as? Int, 30)
    }

    // Old output can hold a program's query ("which terminal are you?"); the app must be able to tell replay from live.
    func testReplayedScrollbackGoesToOnReplayDataAndLiveOutputToOnData() async throws {
        let (conn, wire, script) = try await admitted()
        script.peek = 10
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        t.onReplayData = { s.replayParts.append(String(decoding: $0, as: UTF8.self)) }
        script.joinHook = { [unowned self] in self.chunk(wire, 10, "OLD\u{1B}[c", replay: true) }
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "live")
        XCTAssertEqual(s.replayParts, ["OLD\u{1B}[c"])
        XCTAssertEqual(s.text, "live", "replayed bytes are not also delivered as live output")
    }

    func testTheLivePositionAfterJoinIsTheBaseline() async throws {
        let (conn, wire, script) = try await admitted()
        script.peek = 10
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 9, "old"); chunk(wire, 10, "covered")      // already inside the replay
        chunk(wire, 11, "new")
        XCTAssertEqual(s.text, "new")
    }

    func testJoinRequestsMissingGapWhenLiveOutputAdvancedPastReplayInsteadOfDroppingIt() async throws {
        let (conn, wire, script) = try await admitted()
        script.peek = 12
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        t.onReplayData = { s.replayParts.append(String(decoding: $0, as: UTF8.self)) }
        // Replay stops at seq 10, while host live stream already advanced to seq 12 during join.
        script.joinHook = { [unowned self] in self.chunk(wire, 10, "REPLAY", replay: true) }
        try await t.join(cols: 80, rows: 24)
        let gaps = wire.emitted("requestGap").compactMap { $0.first as? [String: Any] }
        XCTAssertEqual(gaps.count, 1, "must request missing tail chunks 11...12 instead of skipping baseline forward")
        XCTAssertEqual(gaps.first?["fromSeq"] as? Int, 11)
        XCTAssertEqual(gaps.first?["toSeq"] as? Int, 12)
        chunk(wire, 11, "TURN_A", gap: true)
        chunk(wire, 12, "TURN_B", gap: true)
        XCTAssertEqual(s.text, "TURN_ATURN_B", "latest interaction turn is delivered completely with zero loss")
    }

    func testJoinFailureIsReported() async throws {
        let (conn, wire, _) = try await admitted()
        wire.ackReply = { _, _ in [["success": false, "error": "Session not found"] as [String: Any]] }
        let t = TerminalSession.attach(to: "nope", on: conn)
        do { _ = try await t.join(cols: 80, rows: 24); XCTFail() } catch let e as HostError { if case .badReply = e {} else { XCTFail("\(e)") } }
    }

    // MARK: output handling

    func testOutputIsOrderedAndALostChunkIsRequestedAndPatched() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "a"); chunk(wire, 13, "c"); chunk(wire, 14, "d")
        XCTAssertEqual(s.text, "a", "13 and 14 wait for 12")
        let asked = wire.emitted("requestGap").compactMap { $0.first as? [String: Any] }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?["fromSeq"] as? Int, 12); XCTAssertEqual(asked.first?["toSeq"] as? Int, 12)
        XCTAssertEqual(asked.first?["sessionId"] as? String, "session-1")
        chunk(wire, 12, "b", gap: true)
        XCTAssertEqual(s.text, "abcd", "the patch releases everything, in order")
    }

    func testBase64OutputIsDecoded() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "héllo", enc: "b64")
        XCTAssertEqual(s.text, "héllo")
    }

    func testOtherSessionsAndHistoryPrefixAreIgnored() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "other", session: "session-9")
        wire.deliver("output", [["sessionId": "session-1", "enc": "bin", "isHistoryPrefix": true, "data": Data("hist".utf8)]])
        chunk(wire, 11, "mine")
        XCTAssertEqual(s.text, "mine")
    }

    func testAFloodOfLaterChunksForcesARejoinAtTheCurrentSize() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        _ = sink(t)
        try await t.join(cols: 120, rows: 40)
        try t.resize(cols: 97, rows: 31)
        let joinsBefore = wire.emitted("joinSession").count
        for n in 13..<(13 + OutputSequencer.maxStashed + 2) { chunk(wire, n) }   // 11 never arrives
        for _ in 0..<100 where wire.emitted("joinSession").count == joinsBefore { try await Task.sleep(nanoseconds: 5_000_000) }
        let joins = wire.emitted("joinSession").compactMap { $0.first as? [String: Any] }
        XCTAssertEqual(joins.count, joinsBefore + 1, "exactly one re-join, not one per extra chunk")
        XCTAssertEqual(joins.last?["cols"] as? Int, 97, "the re-join keeps the real terminal size")
        XCTAssertEqual(joins.last?["rows"] as? Int, 31)
    }

    // MARK: input

    func testInputAndResizePayloads() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        try await t.join(cols: 80, rows: 24)
        try t.input("ls\n")
        try t.resize(cols: 90, rows: 30)
        let input = try XCTUnwrap(wire.emitted("input").first?.first as? [String: Any])
        XCTAssertEqual(input["sessionId"] as? String, "session-1"); XCTAssertEqual(input["data"] as? String, "ls\n")
        let resize = try XCTUnwrap(wire.emitted("resize").first?.first as? [String: Any])
        XCTAssertEqual(resize["cols"] as? Int, 90); XCTAssertEqual(resize["rows"] as? Int, 30)
    }

    func testInputAfterTheConnectionIsLostThrows() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        try await t.join(cols: 80, rows: 24)
        wire.drop()
        XCTAssertThrowsError(try t.input("x"))
    }

    // MARK: foreground catch-up

    func testCatchUpRequestsExactlyTheMissedRange() async throws {
        let (conn, wire, script) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "a")
        script.peek = 15                                   // chunks 12...15 were produced while we were suspended
        let n = try await t.catchUp()
        XCTAssertEqual(n, 4)
        let asked = try XCTUnwrap(wire.emitted("requestGap").last?.first as? [String: Any])
        XCTAssertEqual(asked["fromSeq"] as? Int, 12); XCTAssertEqual(asked["toSeq"] as? Int, 15)
        for n in 12...15 { chunk(wire, n, "\(n)", gap: true) }
        XCTAssertEqual(s.text, "a12131415")
    }

    func testCatchUpIsANoOpWhenNothingWasMissed() async throws {
        let (conn, wire, script) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11); script.peek = 11
        let n = try await t.catchUp()
        XCTAssertEqual(n, 0)
        XCTAssertTrue(wire.emitted("requestGap").isEmpty)
    }

    func testCatchUpBeforeJoinDoesNothing() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let n = try await t.catchUp()
        XCTAssertEqual(n, 0)
        XCTAssertTrue(wire.emitted("requestGap").isEmpty)
    }

    func testGapMissTriggersAutomaticRejoinToRecoverMissingTurns() async throws {
        let (conn, wire, script) = try await admitted()
        let baseAck = wire.ackReply
        wire.ackReply = { event, items in
            if event == "requestGap" { return [["hit": false] as [String: Any]] }
            return baseAck?(event, items)
        }
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 100, rows: 32)
        chunk(wire, 11, "a")
        script.peek = 25
        let joinsBefore = wire.emitted("joinSession").count
        _ = try await t.catchUp()
        for _ in 0..<100 where wire.emitted("joinSession").count == joinsBefore {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(wire.emitted("joinSession").count, joinsBefore + 1, "gap miss must trigger a clean rejoin")
        XCTAssertEqual(s.resets, 2)
    }

    func testCatchUpRejoinsWhenHostSeqCounterResets() async throws {
        let (conn, wire, script) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "before")
        script.peek = 2 // host restarted and seq reset below 11
        let joinsBefore = wire.emitted("joinSession").count
        let recovered = try await t.catchUp()
        XCTAssertEqual(recovered, 2)
        XCTAssertEqual(wire.emitted("joinSession").count, joinsBefore + 1)
        XCTAssertEqual(s.resets, 2)
    }

    func testCreateWithClaimMoveSessionAndSyncSessionHistoryPayloads() async throws {
        let (conn, wire, _) = try await admitted()
        let baseAck = wire.ackReply
        wire.ackReply = { event, items in
            if event == "moveSession" { return [["success": true] as [String: Any]] }
            if event == "syncSessionHistory" { return [["success": true, "reloaded": true] as [String: Any]] }
            return baseAck?(event, items)
        }
        let created = try await TerminalSession.create(
            on: conn, name: "Exact History Title", cwd: "/work", workspaceId: "ws-1",
            agent: "claude", claim: (agent: "claude", conversationId: "conv-42")
        )
        let createPayload = try XCTUnwrap(wire.emitted("createSession").last?.first as? [String: Any])
        let claim = try XCTUnwrap(createPayload["claim"] as? [String: Any])
        XCTAssertEqual(claim["agent"] as? String, "claude")
        XCTAssertEqual(claim["conversationId"] as? String, "conv-42")

        try await TerminalSession.moveSession(on: conn, sessionId: created.id, workspaceId: "ws-2")
        let movePayload = try XCTUnwrap(wire.emitted("moveSession").last?.first as? [String: Any])
        XCTAssertEqual(movePayload["sessionId"] as? String, created.id)
        XCTAssertEqual(movePayload["workspaceId"] as? String, "ws-2")

        let reloaded = try await created.syncSessionHistory(force: true)
        XCTAssertTrue(reloaded)
        let syncPayload = try XCTUnwrap(wire.emitted("syncSessionHistory").last?.first as? [String: Any])
        XCTAssertEqual(syncPayload["sessionId"] as? String, created.id)
        XCTAssertEqual(syncPayload["force"] as? Bool, true)
    }

    // MARK: teardown

    func testDetachStopsDeliveryAndDestroyAsksTheHostToEndTheSession() async throws {
        let (conn, wire, _) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        t.detach()
        chunk(wire, 11, "late")
        XCTAssertEqual(s.text, "")
        try await t.destroy()
        XCTAssertEqual(wire.emitted("deleteSession").first?.first as? String, "session-1")
    }

    func testUnsolicitedReplayBroadcastAfterJoinIsIgnoredAndNeverDuplicatesScrollback() async throws {
        let (conn, wire, script) = try await admitted()
        script.peek = 10
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        t.onReplayData = { s.replayParts.append(String(decoding: $0, as: UTF8.self)) }
        script.joinHook = { [unowned self] in self.chunk(wire, 10, "INITIAL", replay: true) }
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "live1")
        // Simulate another device/tab joining the same session on an older host that broadcasts `replay: true`:
        chunk(wire, 11, "DUPLICATE_256KB_REPLAY", replay: true)
        chunk(wire, 12, "live2")
        XCTAssertEqual(s.replayParts, ["INITIAL"], "unsolicited broadcast replay must be ignored")
        XCTAssertEqual(s.text, "live1live2", "live stream continues cleanly without duplication")
    }

    func testCatchUpWithCoalescedHostGapPacketDeliversExactlyOnceWithoutPyramidDuplication() async throws {
        let (conn, wire, script) = try await admitted()
        let t = TerminalSession.attach(to: "session-1", on: conn)
        let s = sink(t)
        try await t.join(cols: 80, rows: 24)
        chunk(wire, 11, "a")
        script.peek = 15
        let missed = try await t.catchUp()
        XCTAssertEqual(missed, 4)
        let gapReqsBefore = wire.emitted("requestGap").count
        // Host `seqStore.getGap(12, 15)` coalesces chunks 12..15 into a single packet with `fromSeq: 12, seq: 15, gap: true`.
        wire.deliver("output", [[
            "sessionId": "session-1",
            "enc": "bin",
            "fromSeq": 12,
            "seq": 15,
            "gap": true,
            "data": Data("12-13-14-15".utf8),
        ]])
        XCTAssertEqual(s.text, "a12-13-14-15", "coalesced catch-up gap must deliver once cleanly")
        XCTAssertEqual(wire.emitted("requestGap").count, gapReqsBefore, "must NOT re-request overlapping sub-ranges")
        chunk(wire, 16, "-16")
        XCTAssertEqual(s.text, "a12-13-14-15-16")
    }
}
