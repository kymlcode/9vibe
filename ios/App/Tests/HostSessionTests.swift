import VibeProtocol
import VibeTransport
import VibeTransportTesting
import XCTest
@testable import VibeApp

/// HostSession: what the app does about connect, approval, reconnect and foreground, against a scripted host.
@MainActor
final class HostSessionTests: XCTestCase {
    let profile = HostProfile(id: UUID(), name: "Mac", serverURL: URL(string: "http://10.0.0.2:2308")!,
                              apiKeyHead: "sk-abcd1234-qrstuvwx", hostX25519: nil, addedAt: Date())
    // An unreachable host never answers, so every attempt waits the whole openTimeout; keep it short or the tests crawl.
    // Approval tests that need a longer wait drive the scripted host themselves rather than relying on this value.
    let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02, 0.02, 0.02])

    final class Sink: TerminalSink {
        var fed = Data(); var resets = 0
        func feed(_ data: Data) { fed.append(data) }
        var replayed = Data()
        func feedReplay(_ data: Data) { fed.append(data); replayed.append(data) }
        func reset() { resets += 1 }
        var text: String { String(decoding: fed, as: UTF8.self) }
    }

    /// A scripted host with one terminal, whose connections can be made to drop. `wires` collects every connection
    /// the app opened, in order.
    @MainActor final class World {
        var wires: [FakeWire] = []
        var sessions: [[String: Any]] = [["id": "session-1", "name": "work"]]
        var peek = 5
        var admit = true
        var failConnect = false
        func make() -> FakeWire {
            let w = FakeWire()
            w.refuseConnect = failConnect
            w.onEmit = { [unowned w] e, _ in
                guard e == "device:clientReady" else { return }
                if self.admit { w.deliver("terminal:ready"); w.deliver("device:approved") } else { w.deliver("device:pendingApproval") }
            }
            w.ackReply = { [self] e, items in
                switch e {
                case "getSessions": return [sessions]
                case "createSession":
                    let id = "session-\(sessions.count + 1)"
                    sessions.append(["id": id, "name": "t"])
                    return [["success": true, "sessionId": id] as [String: Any]]
                case "joinSession": return [["success": true, "name": "work", "total": 0, "replaySize": 0] as [String: Any]]
                case "peekSeq": return [["seq": peek] as [String: Any]]
                case "deleteSession":
                    if let id = items.first as? String { sessions.removeAll { $0["id"] as? String == id } }
                    return []
                default: return nil
                }
            }
            wires.append(w)
            return w
        }
    }

    func make(_ world: World, secrets: SecretStore? = nil) -> (HostSession, InMemorySecretStore) {
        let store = (secrets as? InMemorySecretStore) ?? InMemorySecretStore()
        if store.items[profile.secretAccount] == nil, secrets == nil { try? store.set("mnpqrstu", for: profile.secretAccount) }
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: store, makeWire: { _ in world.make() }, timing: fast)
        return (s, store)
    }

    func until(_ seconds: Double = 3, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; try? await Task.sleep(nanoseconds: 5_000_000) }
        return condition()
    }

    // MARK: connecting

    func testConnectsListsTerminalsAndPicksTheFirst() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(s.terminals.map(\.id), ["session-1"])
        XCTAssertEqual(s.activeTerminalID, "session-1")
        let auth = try XCTUnwrap(world.wires.first?.receivedAuth)
        XCTAssertEqual(auth["deviceId"] as? String, "ios-test", "the install's device id is what the host sees")
        XCTAssertEqual(auth["keyTail"] as? String, "mnpqrstu", "read from the secret store")
    }

    func testAnEmptyHostGetsAFirstTerminal() async throws {
        let world = World(); world.sessions = []
        let (s, _) = make(world)
        await s.connect()
        XCTAssertEqual(s.terminals.count, 1)
        XCTAssertNotNil(s.activeTerminalID)
    }

    func testTheDeviceCodeIsWhatTheComputerShowsWhenItAsks() throws {
        XCTAssertEqual(HostSession.deviceCode(for: "ios-d64327b0-7ae9-401d-8a37-03e7f063a041"), "ios-d64327b0")
        XCTAssertEqual(HostSession.deviceCode(for: "ios-ab"), "ios-ab")
        // Same length as the host's prompt (host/lib/constants.js), read from the source so a change on one side is caught.
        // Reads the source tree at its build-time path: works in the Simulator, not on a device or a test-only CI machine.
        let constants = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../host/lib/constants.js").standardizedFileURL
        let js = try String(contentsOf: constants, encoding: .utf8)
        let match = try XCTUnwrap(js.range(of: #"DEVICE_ID_DISPLAY_CHARS = (\d+);"#, options: .regularExpression))
        let digits = js[match].filter(\.isNumber)
        XCTAssertEqual(Int(digits), HostSession.deviceCodeLength)
    }

    func testWaitingForThePersonAtTheComputer() async throws {
        let world = World(); world.admit = false
        let store = InMemorySecretStore(); try store.set("mnpqrstu", for: profile.secretAccount)
        // Long open timeout: this test is about waiting for a person, which `fast` (0.3 s) would cut short.
        let s = HostSession(profile: profile, deviceId: "d", secrets: store, makeWire: { _ in world.make() },
                            timing: .init(openTimeout: 5, probeTimeout: 0.2, reconnectDelays: [0.02]))
        let connecting = Task { await s.connect() }
        let waiting = await until { s.phase == .awaitingApproval }
        XCTAssertTrue(waiting)
        world.wires[0].deliver("terminal:ready"); world.wires[0].deliver("device:approved")
        await connecting.value
        XCTAssertEqual(s.phase, .connected)
    }

    func testNobodyApprovingEndsInTimedOutAndDoesNotRetryAutomatically() async throws {
        let world = World(); world.admit = false
        let (s, _) = make(world)
        let quick = HostSession(profile: profile, deviceId: "d", secrets: { let x = InMemorySecretStore(); try? x.set("mnpqrstu", for: profile.secretAccount); return x }(),
                                makeWire: { _ in world.make() }, timing: .init(openTimeout: 0.2, probeTimeout: 0.2, reconnectDelays: [0.02]))
        _ = s
        await quick.connect()
        XCTAssertEqual(quick.phase, .failed(.timedOut))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(world.wires.count, 1, "the person said nothing; asking again every second would be spam")
    }

    func testAMissingKeyFailsWithoutConnecting() async throws {
        let world = World()
        let (s, _) = make(world, secrets: InMemorySecretStore())
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.noKey))
        XCTAssertTrue(world.wires.isEmpty, "no network traffic without a key")
    }

    func testAKeychainReadErrorIsReported() async throws {
        final class Broken: SecretStore {
            func get(_ a: String) throws -> String? { throw SecretStoreError.keychain(-25308) }
            func set(_ v: String, for a: String) throws {}
            func remove(_ a: String) throws {}
        }
        let s = HostSession(profile: profile, deviceId: "d", secrets: Broken(), makeWire: { _ in World().make() }, timing: fast)
        await s.connect()
        guard case .failed(.other(let text)) = s.phase else { return XCTFail("\(s.phase)") }
        XCTAssertTrue(text.contains("-25308"))
    }

    func testRefusalsAreMappedAndNeverRetried() async throws {
        for (wire, expected) in [("mismatch", RejectReason.mismatch), ("seal-unreadable", .sealUnreadable)] {
            let world = World()
            let store = InMemorySecretStore(); try store.set("mnpqrstu", for: profile.secretAccount)
            let s = HostSession(profile: profile, deviceId: "d", secrets: store, makeWire: { _ in
                let w = FakeWire.rejecting(wire); world.wires.append(w); return w }, timing: fast)
            await s.connect()
            XCTAssertEqual(s.phase, .failed(.rejected(expected)))
            try await Task.sleep(nanoseconds: 120_000_000)
            XCTAssertEqual(world.wires.count, 1, "\(wire): retrying a wrong key just burns the host's guess limit")
        }
    }

    func testConnectWhileConnectedOrConnectingIsIgnored() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        await s.connect()
        XCTAssertEqual(world.wires.count, 1)
    }

    func testAKeyIssuedByTheHostIsStoredForNextTime() async throws {
        let world = World()
        let (s, store) = make(world)
        await s.connect()
        world.wires[0].deliver("device:keyIssued", [["tail": "newlongte"]])
        XCTAssertEqual(store.items[profile.secretAccount], "newlongte")
    }

    // MARK: staying connected

    func testALostConnectionReconnectsByItself() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        world.wires[0].drop("ping timeout")
        XCTAssertEqual(s.phase, .failed(.lost))
        XCTAssertTrue(s.isReconnecting)
        let back = await until { s.phase == .connected && world.wires.count == 2 }
        XCTAssertTrue(back, "phase \(s.phase), wires \(world.wires.count)")
        XCTAssertFalse(s.isReconnecting)
        XCTAssertEqual(s.reconnectAttempt, 0)
    }

    func testItGivesUpAfterTheConfiguredAttemptsAndTheUserCanRetry() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        world.failConnect = true
        world.wires[0].drop()
        let gaveUp = await until { !s.isReconnecting && world.wires.count == 1 + 3 }
        XCTAssertTrue(gaveUp, "wires \(world.wires.count) reconnecting \(s.isReconnecting)")
        XCTAssertEqual(s.phase, .failed(.unreachable))
        world.failConnect = false
        await s.retry()
        XCTAssertEqual(s.phase, .connected)
    }

    func testOnlyOneReconnectLoopRunsEvenWhenAttemptsKeepFailing() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        world.failConnect = true
        world.wires[0].drop()
        _ = await until { !s.isReconnecting }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(world.wires.count, 1 + 3, "exactly the configured number of attempts, not a growing storm")
    }

    func testLeavingStopsReconnecting() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        world.wires[0].drop()
        s.disconnect()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(s.phase, .idle)
        XCTAssertEqual(world.wires.count, 1, "no reconnect after the user left")
        XCTAssertTrue(s.terminals.isEmpty)
    }

    func testReturningToTheForegroundReconnectsAtOnceWhenTheLinkIsGone() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        // The OS killed the socket without telling us: the app thinks it is connected, requests get no answer.
        world.wires[0].ackReply = { _, _ in nil }
        await s.resumeIfNeeded()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(world.wires.count, 2, "a fresh connection was opened")
    }

    func testReturningToTheForegroundWithAHealthyLinkOnlyPatchesMissedOutput() async throws {
        let world = World()
        let (s, _) = make(world)
        let sink = Sink()
        await s.connect()
        await s.bind(sink: sink, cols: 80, rows: 24)
        world.wires[0].deliver("output", [["sessionId": "session-1", "enc": "bin", "seq": 6, "data": Data("a".utf8)]])
        world.peek = 8                                   // two chunks went by while suspended
        await s.resumeIfNeeded()
        XCTAssertEqual(world.wires.count, 1, "no reconnect")
        let ask = try XCTUnwrap(world.wires[0].emitted("requestGap").last?.first as? [String: Any])
        XCTAssertEqual(ask["fromSeq"] as? Int, 7); XCTAssertEqual(ask["toSeq"] as? Int, 8)
    }

    // Replayed scrollback can hold a program's query ("which terminal are you?"). The view drops what it answers to replay,
    // so the replay must reach it through feedReplay, and live output through feed only.
    func testReplayedScrollbackReachesTheViewAsReplayAndLiveOutputDoesNot() async throws {
        let world = World()
        let (s, _) = make(world)
        let sink = Sink()
        await s.connect()
        await s.bind(sink: sink, cols: 80, rows: 24)
        world.wires[0].deliver("output", [["sessionId": "session-1", "enc": "bin", "seq": 5, "replay": true, "data": Data("old\u{1B}[c".utf8)]])
        world.wires[0].deliver("output", [["sessionId": "session-1", "enc": "bin", "seq": 6, "data": Data("live".utf8)]])
        XCTAssertEqual(String(decoding: sink.replayed, as: UTF8.self), "old\u{1B}[c")
        XCTAssertEqual(sink.text, "old\u{1B}[clive", "both are shown, in order")
    }

    func testForegroundDoesNotRetryAWrongKeyButDoesRetryAnUnreachableHost() async throws {
        // A wrong key: coming back to the app must NOT try again, it would only burn the host's guess allowance.
        let refusing = World()
        let store = InMemorySecretStore(); try store.set("mnpqrstu", for: profile.secretAccount)
        let a = HostSession(profile: profile, deviceId: "d", secrets: store, makeWire: { _ in
            let w = FakeWire.rejecting("mismatch"); refusing.wires.append(w); return w }, timing: fast)
        await a.connect()
        await a.resumeIfNeeded()
        XCTAssertEqual(refusing.wires.count, 1)
        XCTAssertEqual(a.phase, .failed(.rejected(.mismatch)))

        // An unreachable host (the phone was offline): coming back retries at once.
        let flaky = World(); flaky.failConnect = true
        let (b, _) = make(flaky)
        await b.connect()
        let gaveUp = await until { !b.isReconnecting }
        XCTAssertTrue(gaveUp)
        let tried = flaky.wires.count
        flaky.failConnect = false
        await b.resumeIfNeeded()
        XCTAssertEqual(b.phase, .connected)
        XCTAssertEqual(flaky.wires.count, tried + 1)
    }

    // MARK: terminals and the view

    func testBindingTheViewJoinsAtItsSizeAndFeedsOutput() async throws {
        let world = World()
        let (s, _) = make(world)
        let sink = Sink()
        await s.connect()
        await s.bind(sink: sink, cols: 97, rows: 31)
        let join = try XCTUnwrap(world.wires[0].emitted("joinSession").first?.first as? [String: Any])
        XCTAssertEqual(join["cols"] as? Int, 97); XCTAssertEqual(join["rows"] as? Int, 31)
        XCTAssertEqual(sink.resets, 1)
        world.wires[0].deliver("output", [["sessionId": "session-1", "enc": "bin", "seq": 6, "data": Data("hello".utf8)]])
        XCTAssertEqual(sink.text, "hello")
        s.sendInput(Data("ls\n".utf8))
        XCTAssertEqual((world.wires[0].emitted("input").last?.first as? [String: Any])?["data"] as? String, "ls\n")
    }

    func testAfterAReconnectTheViewIsBoundAgainAndReplayed() async throws {
        let world = World()
        let (s, _) = make(world)
        let sink = Sink()
        await s.connect()
        await s.bind(sink: sink, cols: 80, rows: 24)
        world.wires[0].drop()
        let back = await until { s.phase == .connected && world.wires.count == 2 && !world.wires[1].emitted("joinSession").isEmpty }
        XCTAssertTrue(back)
        XCTAssertEqual(sink.resets, 2, "cleared again before the replay")
    }

    func testSwitchingAndCreatingAndClosingTerminals() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        await s.newTerminal()
        XCTAssertEqual(s.terminals.count, 2)
        XCTAssertEqual(s.activeTerminalID, "session-2", "the new terminal is shown")
        s.select("session-1")
        XCTAssertEqual(s.activeTerminalID, "session-1")
        await s.closeActiveTerminal()
        XCTAssertEqual(s.terminals.map(\.id), ["session-2"])
        XCTAssertEqual(s.activeTerminalID, "session-2")
        XCTAssertEqual(world.wires[0].emitted("deleteSession").first?.first as? String, "session-1")
    }

    func testClosingTheLastTerminalStartsAnother() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        await s.closeActiveTerminal()
        XCTAssertEqual(s.terminals.count, 1)
        XCTAssertNotNil(s.activeTerminalID)
    }

    func testATerminalEndedOnTheComputerIsReplacedNotFatal() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let sink = Sink()
        await s.connect()
        // session-1 disappears between listing and joining
        world.wires[0].ackReply = { [world] e, items in
            switch e {
            case "joinSession":
                if (items.first as? [String: Any])?["sessionId"] as? String == "session-1" { return [["success": false, "error": "Session not found"] as [String: Any]] }
                return [["success": true, "name": "b", "total": 0, "replaySize": 0] as [String: Any]]
            case "getSessions": return [[["id": "session-2", "name": "b"]]]
            case "peekSeq": return [["seq": 1] as [String: Any]]
            default: return []
            }
        }
        await s.bind(sink: sink, cols: 80, rows: 24)
        XCTAssertEqual(s.activeTerminalID, "session-2")
        XCTAssertEqual(s.phase, .connected)
    }

    func testInputWithoutATerminalDoesNothingAndDoesNotCrash() async throws {
        let (s, _) = make(World())
        s.sendInput(Data("x".utf8))
        s.resizeTerminal(cols: 10, rows: 10)
    }

    func testInvalidUTF8InputBecomesAReplacementCharacterInsteadOfDroppingTheKey() async throws {
        let world = World()
        let (s, _) = make(world)
        let sink = Sink()
        await s.connect()
        await s.bind(sink: sink, cols: 80, rows: 24)
        s.sendInput(Data([0x61, 0xFF, 0x62]))
        let sent = (world.wires[0].emitted("input").last?.first as? [String: Any])?["data"] as? String
        XCTAssertEqual(sent, "a\u{FFFD}b")
    }
}
