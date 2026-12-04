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
        var workspaces: [[String: Any]] = []
        var agentHistory: [[String: Any]] = []
        var peek = 5
        var admit = true
        var failConnect = false
        var holdAcks = false
        var workspaceDoc: [String: Any]? = nil
        var workspaceRevision = 0
        func make() -> FakeWire {
            let w = FakeWire()
            w.refuseConnect = failConnect
            w.holdAcks = holdAcks
            w.onEmit = { [unowned w] e, _ in
                guard e == "device:clientReady" else { return }
                if self.admit { w.deliver("terminal:ready"); w.deliver("device:approved") } else { w.deliver("device:pendingApproval") }
            }
            w.ackReply = { [self, unowned w] e, items in
                switch e {
                case "getSessions": return [sessions]
                case "getWorkspaces": return [workspaces]
                case "getAgentSessions": return [["success": true, "sessions": agentHistory] as [String: Any]]
                case "claimAgentSession": return [["success": true] as [String: Any]]
                case "moveSession":
                    if let payload = items.first as? [String: Any],
                       let sid = payload["sessionId"] as? String,
                       let idx = sessions.firstIndex(where: { $0["id"] as? String == sid }) {
                        if let wsId = payload["workspaceId"] as? String {
                            sessions[idx]["workspaceId"] = wsId
                        } else {
                            sessions[idx].removeValue(forKey: "workspaceId")
                        }
                    }
                    return [["success": true] as [String: Any]]
                case "renameSession":
                    if let payload = items.first as? [String: Any],
                       let sid = payload["sessionId"] as? String,
                       let name = payload["name"] as? String,
                       let idx = sessions.firstIndex(where: { $0["id"] as? String == sid }) {
                        sessions[idx]["name"] = name
                    }
                    return [["success": true] as [String: Any]]
                case "syncSessionHistory":
                    return [["success": true, "reloaded": true] as [String: Any]]
                case "createSession":
                    let payload = items.first as? [String: Any]
                    let id = "session-\(sessions.count + 1)"
                    var row: [String: Any] = ["id": id, "name": (payload?["name"] as? String) ?? "t"]
                    if let wsId = payload?["workspaceId"] as? String { row["workspaceId"] = wsId }
                    if let cwd = payload?["cwd"] as? String { row["cwd"] = cwd }
                    if let agent = payload?["agent"] as? String { row["agent"] = agent }
                    sessions.append(row)
                    return [["success": true, "sessionId": id] as [String: Any]]
                case "joinSession": return [["success": true, "name": "work", "total": 0, "replaySize": 0] as [String: Any]]
                case "peekSeq": return [["seq": peek] as [String: Any]]
                case "deleteSession":
                    if let id = items.first as? String { sessions.removeAll { $0["id"] as? String == id } }
                    return []
                case "workspace:get":
                    return [[
                        "ok": true,
                        "exists": workspaceDoc != nil,
                        "revision": workspaceRevision,
                        "doc": workspaceDoc as Any,
                    ]]
                case "workspace:set":
                    guard let body = items.first as? [String: Any], var doc = body["doc"] as? [String: Any] else {
                        return [["ok": false, "error": "Invalid payload"]]
                    }
                    workspaceRevision += 1
                    doc["revision"] = workspaceRevision
                    let origin = (w.receivedAuth?["deviceId"] as? String) ?? (doc["updatedBy"] as? String)
                    doc["updatedBy"] = origin
                    workspaceDoc = doc
                    let broadcastPayload: [String: Any] = [
                        "revision": workspaceRevision,
                        "originDeviceId": origin as Any,
                        "doc": doc,
                    ]
                    for peer in wires where peer !== w {
                        peer.deliver("workspace:updated", [broadcastPayload])
                    }
                    return [[
                        "ok": true,
                        "changed": true,
                        "merged": false,
                        "revision": workspaceRevision,
                        "doc": doc,
                    ]]
                default: return nil
                }
            }
            wires.append(w)
            return w
        }
    }

    func make(_ world: World, secrets: SecretStore? = nil, timing: HostSession.Timing? = nil) -> (HostSession, InMemorySecretStore) {
        let store = (secrets as? InMemorySecretStore) ?? InMemorySecretStore()
        if store.items[profile.secretAccount] == nil, secrets == nil { try? store.set("mnpqrstu", for: profile.secretAccount) }
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: store, makeWire: { _ in world.make() }, timing: timing ?? fast)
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
        let p = s.pane(UUID())
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(s.terminals.map(\.id), ["session-1"])
        XCTAssertEqual(p.terminalID, "session-1")
        let auth = try XCTUnwrap(world.wires.first?.receivedAuth)
        XCTAssertEqual(auth["deviceId"] as? String, "ios-test", "the install's device id is what the host sees")
        XCTAssertEqual(auth["keyTail"] as? String, "mnpqrstu", "read from the secret store")
    }

    func testAnEmptyHostGetsAFirstTerminal() async throws {
        let world = World(); world.sessions = []
        let (s, _) = make(world)
        let p = s.pane(UUID())
        await s.connect()
        XCTAssertEqual(s.terminals.count, 1)
        XCTAssertNotNil(p.terminalID)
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

    func testOfflineRetryKeepsFailedPhaseSteadyWithoutFlashingToConnecting() async throws {
        let world = World()
        world.failConnect = true
        let store = InMemorySecretStore(); try store.set("mnpqrstu", for: profile.secretAccount)
        let quick = HostSession.Timing(openTimeout: 0.15, probeTimeout: 0.1, reconnectDelays: [], minManualRetryDisplaySeconds: 0.05)
        let s = HostSession(profile: profile, deviceId: "d", secrets: store, makeWire: { _ in world.make() }, timing: quick)
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.unreachable))

        // Poll phase during manual retry: it must stay .failed (never flash .idle or .connecting!).
        var sawConnectingOrIdle = false
        let retryTask = Task { await s.retry() }
        for _ in 0..<20 {
            if s.phase == .connecting || s.phase == .idle { sawConnectingOrIdle = true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await retryTask.value
        XCTAssertFalse(sawConnectingOrIdle, "offline retry must stay in-place on .failed instead of flashing .connecting")
        XCTAssertEqual(s.phase, .failed(.unreachable))
        XCTAssertFalse(s.isRetrying)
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

    /// A desktop on screen is asked for as soon as the computer lets the phone in, once, and not again while its first picture is on the way.
    func testAReconnectAsksForTheDesktopBeforeTheListsAndOnlyOnce() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        let desktop = s.tabDesktopModel
        desktop.appeared(hidden: false)
        XCTAssertEqual(world.wires[0].emitted("start-streaming").count, 1)

        world.holdAcks = true                           // the lists take their time
        world.wires[0].ackReply = { _, _ in nil }       // the old link is dead and says nothing
        let resume = Task { await s.resumeIfNeeded() }
        let asked = await until { world.wires.count == 2 && world.wires[1].emitted("start-streaming").count == 1 }
        XCTAssertTrue(asked, "asked for while the lists are still loading")
        XCTAssertNotEqual(s.phase, .connected)
        XCTAssertTrue(s.isRetrying, "shown as a reconnect, so a picture on screen stays")
        world.wires[1].holdAcks = false
        world.wires[1].releaseHeldAcks(Array(0..<world.wires[1].heldAckCount))
        await resume.value
        XCTAssertEqual(s.phase, .connected)
        desktop.connectionPhaseChanged()                // the view does this when the phase and the warm-up change
        desktop.warmUpEnded()
        XCTAssertEqual(world.wires[1].emitted("start-streaming").count, 1)
        XCTAssertTrue(world.wires[1].emitted("stop-streaming").isEmpty)
        XCTAssertEqual(world.wires.count, 2)
        desktop.disappeared()
    }

    /// Hidden and shown again while the first picture is on its way: a request that got lost is still repeated.
    func testALostDesktopRequestIsRepeatedAfterAQuickTabSwitch() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        let desktop = s.tabDesktopModel
        desktop.appeared(hidden: false)
        desktop.hiddenChanged(true)
        desktop.hiddenChanged(false)
        XCTAssertEqual(world.wires[0].emitted("start-streaming").count, 1)
        let repeated = await until(4) { world.wires[0].emitted("start-streaming").count > 1 }
        XCTAssertTrue(repeated)
        desktop.disappeared()
    }

    func testADropWhileTheListsLoadIsReconnected() async throws {
        let world = World()
        world.holdAcks = true
        let (s, _) = make(world)
        let connecting = Task { await s.connect() }
        let loading = await until { world.wires.first?.emitted("getSessions").isEmpty == false }
        XCTAssertTrue(loading)
        world.holdAcks = false
        world.wires[0].drop("the network changed")
        await connecting.value
        XCTAssertNotEqual(s.phase, .connected, "there is no connection")
        let back = await until { s.phase == .connected }
        XCTAssertTrue(back)
        XCTAssertEqual(world.wires.count, 2)
    }

    /// The drop comes while the loop that made the connection is still joining the terminals: a new loop starts, and the old
    /// one does not report it as given up.
    func testADropRightAfterAReconnectStartsAFreshLoop() async throws {
        let world = World()
        let (s, _) = make(world, timing: .init(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.1]))
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
        world.holdAcks = true
        world.wires[0].drop("the network changed")
        let loading = await until { world.wires.count == 2 && world.wires[1].heldAckCount == 2 }
        XCTAssertTrue(loading)
        world.wires[1].releaseHeldAcks([0, 1])              // the lists; the answer to the join stays out
        let again = await until { s.phase == .connected && world.wires[1].heldAckCount > 0 }
        XCTAssertTrue(again)
        world.holdAcks = false
        world.wires[1].drop("and again")
        XCTAssertTrue(s.isReconnecting)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(s.isReconnecting || s.phase == .connected, "not given up")
        let back = await until { s.phase == .connected }
        XCTAssertTrue(back)
        XCTAssertEqual(world.wires.count, 3)
    }

    func testReturningToTheForegroundWithAHealthyLinkOnlyPatchesMissedOutput() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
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
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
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
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 97, rows: 31)
        let join = try XCTUnwrap(world.wires[0].emitted("joinSession").first?.first as? [String: Any])
        XCTAssertEqual(join["cols"] as? Int, 97); XCTAssertEqual(join["rows"] as? Int, 31)
        XCTAssertEqual(sink.resets, 1)
        world.wires[0].deliver("output", [["sessionId": "session-1", "enc": "bin", "seq": 6, "data": Data("hello".utf8)]])
        XCTAssertEqual(sink.text, "hello")
        p.sendInput(Data("ls\n".utf8))
        XCTAssertEqual((world.wires[0].emitted("input").last?.first as? [String: Any])?["data"] as? String, "ls\n")
    }

    func testAfterAReconnectTheViewIsBoundAgainAndReplayed() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
        world.wires[0].drop()
        // The request is recorded before its acknowledgment resets the terminal sink.
        let back = await until {
            s.phase == .connected && world.wires.count == 2 && !world.wires[1].emitted("joinSession").isEmpty
                && sink.resets >= 2
        }
        XCTAssertTrue(back)
        XCTAssertEqual(sink.resets, 2, "cleared again before the replay")
    }

    func testSwitchingAndCreatingAndClosingTerminals() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        await s.connect()
        await s.newTerminal(in: p)
        XCTAssertEqual(s.terminals.count, 2)
        XCTAssertEqual(p.terminalID, "session-2", "the new terminal is shown")
        s.select("session-1", in: p)
        XCTAssertEqual(p.terminalID, "session-1")
        await s.closeTerminal(in: p)
        XCTAssertEqual(s.terminals.map(\.id), ["session-2"])
        XCTAssertEqual(p.terminalID, "session-2")
        XCTAssertEqual(world.wires[0].emitted("deleteSession").first?.first as? String, "session-1")
    }

    func testClosingTheLastTerminalStartsAnother() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        await s.connect()
        await s.closeTerminal(in: p)
        XCTAssertEqual(s.terminals.count, 1)
        XCTAssertNotNil(p.terminalID)
    }

    func testATerminalEndedOnTheComputerIsReplacedNotFatal() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let p = s.pane(UUID())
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
        await p.bind(sink: sink, cols: 80, rows: 24)
        XCTAssertEqual(p.terminalID, "session-2")
        XCTAssertEqual(s.phase, .connected)
    }

    func testInputWithoutATerminalDoesNothingAndDoesNotCrash() async throws {
        let (s, _) = make(World())
        let p = s.pane(UUID())
        p.sendInput(Data("x".utf8))
        p.resize(cols: 10, rows: 10)
    }

    func testInvalidUTF8InputBecomesAReplacementCharacterInsteadOfDroppingTheKey() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
        p.sendInput(Data([0x61, 0xFF, 0x62]))
        let sent = (world.wires[0].emitted("input").last?.first as? [String: Any])?["data"] as? String
        XCTAssertEqual(sent, "a\u{FFFD}b")
    }

    // MARK: several panes

    func testTwoPanesShowTwoTerminalsEachAtItsOwnSize() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let p1 = s.pane(UUID()), p2 = s.pane(UUID())
        let sink1 = Sink(), sink2 = Sink()
        await s.connect()
        XCTAssertEqual(p1.terminalID, "session-1")
        XCTAssertEqual(p2.terminalID, "session-2", "not the terminal the other pane shows")
        await p1.bind(sink: sink1, cols: 100, rows: 30)
        await p2.bind(sink: sink2, cols: 40, rows: 12)
        let joins = world.wires[0].emitted("joinSession").compactMap { $0.first as? [String: Any] }
        XCTAssertEqual(joins.map { $0["sessionId"] as? String }, ["session-1", "session-2"])
        XCTAssertEqual(joins.map { $0["cols"] as? Int }, [100, 40])
        world.wires[0].deliver("output", [["sessionId": "session-2", "enc": "bin", "seq": 6, "data": Data("two".utf8)]])
        world.wires[0].deliver("output", [["sessionId": "session-1", "enc": "bin", "seq": 6, "data": Data("one".utf8)]])
        XCTAssertEqual(sink1.text, "one")
        XCTAssertEqual(sink2.text, "two")
        p2.sendInput(Data("x".utf8))
        XCTAssertEqual((world.wires[0].emitted("input").last?.first as? [String: Any])?["sessionId"] as? String, "session-2")
        p1.resize(cols: 90, rows: 20)
        let resize = try XCTUnwrap(world.wires[0].emitted("resize").last?.first as? [String: Any])
        XCTAssertEqual(resize["sessionId"] as? String, "session-1"); XCTAssertEqual(resize["cols"] as? Int, 90)
    }

    func testASecondPaneOnAComputerWithOneTerminalGetsANewOneOnlyOnce() async throws {
        let world = World()
        let (s, _) = make(world)
        let p1 = s.pane(UUID()), p2 = s.pane(UUID())
        await s.connect()
        await s.refreshTerminals()                       // a second caller must not start another terminal
        XCTAssertEqual(p1.terminalID, "session-1")
        XCTAssertEqual(p2.terminalID, "session-2")
        XCTAssertEqual(world.wires[0].emitted("createSession").count, 1)
    }

    func testTwoCallersAtOnceStartOnlyOneTerminalForAnEmptyPane() async throws {
        let world = World(); world.sessions = []
        let (s, _) = make(world)
        await s.connect()
        let p = s.pane(UUID())              // starts making a terminal in the background
        await s.refreshTerminals()          // while a second caller asks too
        let settled = await until { p.terminalID != nil }
        XCTAssertTrue(settled)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world.wires[0].emitted("createSession").count, 1)
    }

    func testAPaneMadeWhileConnectedGetsAFreeTerminalAtOnce() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let p1 = s.pane(UUID())
        await s.connect()
        let p2 = s.pane(UUID())
        XCTAssertEqual(p2.terminalID, "session-2", "known before its view is built")
        XCTAssertEqual(s.pane(p1.id).terminalID, "session-1", "asking again returns the same pane")
        XCTAssertEqual(s.panes.count, 2)
    }

    func testATerminalShownInAnotherPaneCannotBePicked() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let p1 = s.pane(UUID()), p2 = s.pane(UUID())
        await s.connect()
        XCTAssertFalse(s.select("session-2", in: p1))
        XCTAssertEqual(p1.terminalID, "session-1")
        XCTAssertTrue(s.select("session-1", in: p1), "its own terminal")
        s.releasePane(p2.id)
        XCTAssertTrue(s.select("session-2", in: p1), "free once the other pane is gone")
    }

    func testAPaneComesBackToTheTerminalItShowedIfTheComputerStillHasIt() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let kept = s.pane(UUID(), preferring: "session-2")
        let gone = s.pane(UUID(), preferring: "session-9")
        var changes: [String?] = []
        gone.onTerminalChanged = { changes.append($0) }
        await s.connect()
        XCTAssertEqual(kept.terminalID, "session-2")
        XCTAssertEqual(gone.terminalID, "session-1", "the terminal it remembered is gone: a free one")
        XCTAssertEqual(changes, [nil, "session-1"], "a saved layout hears about it")
    }

    func testAReconnectJoinsEveryPaneAgain() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let p1 = s.pane(UUID()), p2 = s.pane(UUID())
        let sink1 = Sink(), sink2 = Sink()
        await s.connect()
        await p1.bind(sink: sink1, cols: 80, rows: 24)
        await p2.bind(sink: sink2, cols: 80, rows: 24)
        world.wires[0].drop()
        // The wire records the request before its async acknowledgment restores the pane's sink.
        let back = await until {
            s.phase == .connected && world.wires.count == 2 && world.wires[1].emitted("joinSession").count == 2
                && sink1.resets == 2 && sink2.resets == 2
        }
        XCTAssertTrue(back)
        XCTAssertEqual(sink1.resets, 2); XCTAssertEqual(sink2.resets, 2)
        world.wires[1].deliver("output", [["sessionId": "session-2", "enc": "bin", "seq": 6, "data": Data("after".utf8)]])
        XCTAssertEqual(sink2.text, "after")
        XCTAssertEqual(sink1.text, "")
    }

    func testTheForegroundPatchesEveryPaneAndAReleasedPaneHearsNothing() async throws {
        let world = World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let (s, _) = make(world)
        let p1 = s.pane(UUID()), p2 = s.pane(UUID())
        let sink1 = Sink(), sink2 = Sink()
        await s.connect()
        await p1.bind(sink: sink1, cols: 80, rows: 24)
        await p2.bind(sink: sink2, cols: 80, rows: 24)
        for id in ["session-1", "session-2"] {
            world.wires[0].deliver("output", [["sessionId": id, "enc": "bin", "seq": 6, "data": Data("a".utf8)]])
        }
        world.peek = 8
        await s.resumeIfNeeded()
        let gaps = world.wires[0].emitted("requestGap").compactMap { ($0.first as? [String: Any])?["sessionId"] as? String }
        XCTAssertEqual(Set(gaps), ["session-1", "session-2"])
        s.releasePane(p2.id)
        world.wires[0].deliver("output", [["sessionId": "session-2", "enc": "bin", "seq": 7, "data": Data("late".utf8)]])
        XCTAssertEqual(sink2.text, "a", "nothing after the block closed")
        XCTAssertEqual(s.panes.map(\.id), [p1.id])
    }

    func testAHostWhoseTerminalsAlwaysFailToJoinStopsAfterTheLimit() async throws {
        let world = World()
        var failJoin = true
        let (s, _) = make(world)
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        let wire = world.wires[0]
        let baseAck = wire.ackReply
        wire.ackReply = { e, items in
            if e == "joinSession" && failJoin { return [["success": false, "error": "gone"] as [String: Any]] }
            return baseAck?(e, items)
        }
        // Each failed join drops the terminal and assigns/creates another; the view binds each one until maxFailedJoins.
        for _ in 0..<HostSession.maxFailedJoins {
            XCTAssertNotNil(p.terminalID)
            await p.bind(sink: sink, cols: 80, rows: 24)
        }
        XCTAssertEqual(wire.emitted("joinSession").count, HostSession.maxFailedJoins)
        XCTAssertNil(p.terminalID, "stopped trying automatically after the limit")
        // Refreshing again does not create yet another terminal.
        let createsBefore = wire.emitted("createSession").count
        await s.refreshTerminals()
        XCTAssertEqual(wire.emitted("createSession").count, createsBefore)
        // Starting one by hand resets the counter and joins normally once the host behaves.
        failJoin = false
        await s.newTerminal(in: p)
        XCTAssertNotNil(p.terminalID)
        await p.bind(sink: sink, cols: 80, rows: 24)
        XCTAssertEqual(wire.emitted("joinSession").count, HostSession.maxFailedJoins + 1)
    }

    func testBindAllDoesNotRejoinAPaneThatAlreadyJoined() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
        XCTAssertEqual(world.wires[0].emitted("joinSession").count, 1)
        await s.refreshTerminals()
        XCTAssertEqual(world.wires[0].emitted("joinSession").count, 1, "still bound, not detached and rejoined")
    }

    func testDestroyTerminalsClosesAllUngroupedTerminalsWithoutSpawningReplacements() async throws {
        let world = World()
        world.workspaces = [["id": "ws-1", "name": "Alpha", "path": "/tmp/alpha"]]
        world.sessions = [
            ["id": "ws-term-1", "name": "In Folder", "workspaceId": "ws-1"],
            ["id": "other-1", "name": "Loose 1"],
            ["id": "other-2", "name": "Loose 2"],
            ["id": "other-3", "name": "Loose 3"],
        ]
        let (s, _) = make(world)
        _ = s.pane(UUID(), preferring: "other-1", autoCreate: false)
        _ = s.pane(UUID(), preferring: "other-2", autoCreate: false)
        await s.connect()
        XCTAssertEqual(s.terminals.count, 4)

        await s.destroyTerminals(["other-1", "other-2", "other-3"])
        XCTAssertEqual(s.terminals.map(\.id), ["ws-term-1"], "only workspace terminal remains")
        XCTAssertEqual(world.wires[0].emitted("createSession").count, 0, "must NOT spawn replacement blank terminals")
    }

    func testCalmStatusToneNeverFlagsAttentionWhileConnectingOrReconnecting() async throws {
        let world = World()
        world.failConnect = true
        let store = InMemorySecretStore(); try store.set("mnpqrstu", for: profile.secretAccount)
        let timing = HostSession.Timing(openTimeout: 0.12, probeTimeout: 0.1, reconnectDelays: [0.2])
        let s = HostSession(profile: profile, deviceId: "d", secrets: store, makeWire: { _ in world.make() }, timing: timing)
        XCTAssertEqual(s.calmStatusTone, .idle)
        await s.connect()
        // Immediately after failing with reconnect loop active, tone stays calm `.connecting` (never red/attention!).
        XCTAssertTrue(s.isReconnecting)
        XCTAssertEqual(s.calmStatusTone, .connecting)
        _ = await until { !s.isReconnecting }
        // Even once retries exhaust on transient unreachable, tone is gentle `.offline` (never alarming `.attention`).
        XCTAssertEqual(s.calmStatusTone, .offline)
    }

    func testResumingHistoryItemHidesItFromVisibleHistoryClaimsOnHostAndPreservesExactTitle() async throws {
        let world = World()
        world.workspaces = [["id": "ws-1", "name": "Remotecoding", "path": "/tmp/remotecoding"]]
        world.sessions = [["id": "existing-1", "name": "Existing", "workspaceId": "ws-1"]]
        world.agentHistory = [
            [
                "agent": "claude",
                "sessionId": "conv-100",
                "title": "实现远程桌面清晰度切换功能",
                "cwd": "/tmp/remotecoding",
                "updatedAt": 1_700_000_000_000,
                "resume": "claude --resume conv-100"
            ],
            [
                "agent": "codex",
                "sessionId": "conv-200",
                "title": "Already open elsewhere",
                "cwd": "/tmp/remotecoding",
                "updatedAt": 1_700_000_000_000,
                "resume": "codex resume conv-200",
                "openSessionId": "existing-1"
            ]
        ]

        let (s, _) = make(world)
        await s.connect()
        await s.refreshHistory(forWorkspaceKey: "ws-1", cwd: "/tmp/remotecoding")

        // Item already linked via openSessionId is hidden immediately; only un-opened conv-100 remains visible.
        let before = s.visibleHistory(forWorkspaceKey: "ws-1")
        XCTAssertEqual(before.map(\.sessionId), ["conv-100"])

        let item = try XCTUnwrap(before.first)
        let resumedID = await s.resumeHistoryItem(item, workspaceId: "ws-1", cwd: "/tmp/remotecoding")
        let createdID = try XCTUnwrap(resumedID)

        // 1. Disappears from visibleHistory immediately & appears inside ws-1!
        XCTAssertTrue(s.visibleHistory(forWorkspaceKey: "ws-1").isEmpty, "resumed session must disappear from External & past sessions")
        let createdSummary = try XCTUnwrap(s.summary(for: createdID))
        XCTAssertEqual(createdSummary.workspaceId, "ws-1")
        XCTAssertEqual(createdSummary.name, "实现远程桌面清晰度切换功能")

        // 2. Host received claimAgentSession to persist linkage across restarts/devices.
        let claim = try XCTUnwrap(world.wires[0].emitted("claimAgentSession").last?.first as? [String: Any])
        XCTAssertEqual(claim["sessionId"] as? String, createdID)
        XCTAssertEqual(claim["agent"] as? String, "claude")
        XCTAssertEqual(claim["conversationId"] as? String, "conv-100")

        // 3. Transient shell/CLI OSC titles MUST NOT overwrite the exact resumed history title!
        XCTAssertEqual(
            HostSession.displayTitle(hostName: createdSummary.name, oscTitle: "✳ Claude Code", agent: createdSummary.agent),
            "实现远程桌面清晰度切换功能"
        )
        XCTAssertEqual(
            HostSession.displayTitle(hostName: createdSummary.name, oscTitle: "zhimakankan@MacBook-Pro: ~/remotecoding", agent: createdSummary.agent),
            "实现远程桌面清晰度切换功能"
        )
        // Generic default names ("Terminal 1") still adopt helpful OSC titles.
        XCTAssertEqual(
            HostSession.displayTitle(hostName: "Terminal 1", oscTitle: "✳ Fix auth flow", agent: nil),
            "Fix auth flow"
        )

        // 4. Closing the resumed terminal cleanly restores it to visibleHistory so it can be resumed again later.
        await s.destroyTerminal(createdID)
        XCTAssertEqual(s.visibleHistory(forWorkspaceKey: "ws-1").map(\.sessionId), ["conv-100"])
    }

    func testResumingAlreadyOpenHistoryItemMovesIntoWorkspaceFolderSyncsTitleAndTriggersHistorySync() async throws {
        let world = World()
        world.workspaces = [["id": "ws-1", "name": "Remotecoding", "path": "/tmp/remotecoding"]]
        // Session is already open outside the workspace folder with a generic default name.
        world.sessions = [["id": "loose-1", "name": "Terminal 1", "cwd": "/tmp/remotecoding", "agent": "antigravity"]]
        let item = TerminalSession.AgentHistoryItem(
            agent: "antigravity",
            sessionId: "conv-agy-99",
            title: "UI Style and Feature Refinement",
            cwd: "/tmp/remotecoding",
            updatedAt: 1_700_000_000_000,
            resume: "agy --conversation conv-agy-99",
            isLive: true,
            openSessionId: "loose-1"
        )
        let (s, _) = make(world)
        await s.connect()

        let resumedID = await s.resumeHistoryItem(item, workspaceId: "ws-1", cwd: "/tmp/remotecoding")
        XCTAssertEqual(resumedID, "loose-1")
        let updated = try XCTUnwrap(s.summary(for: "loose-1"))
        XCTAssertEqual(updated.workspaceId, "ws-1", "must move already-open session into the workspace folder")
        XCTAssertEqual(updated.name, "UI Style and Feature Refinement", "must preserve exact history title")
        let renamePayload = try XCTUnwrap(world.wires[0].emitted("renameSession").last?.first as? [String: Any])
        XCTAssertEqual(renamePayload["skipConversationSync"] as? Bool, true)
        XCTAssertEqual(world.wires[0].emitted("syncSessionHistory").count, 1, "must sync external transcript freshness")
    }

    func testRemoteDesktopNoticeSuppressesReconnectOverlayWhenCachedFrameExistsDuringBriefReconnect() async throws {
        let world = World()
        let (s, _) = make(world)
        await s.connect()
        let desktopModel = s.tabDesktopModel
        desktopModel.appeared(hidden: false)
        desktopModel.viewportChanged(width: 390, dpr: 3)
        // Deliver real screen dimensions + binary tile frame so RemoteDesktopSession transitions to `.streaming`.
        world.wires[0].deliver("screen-dimensions", [["width": 1280, "height": 800, "logicalWidth": 1280, "logicalHeight": 800]])
        let tsBits = Double(1000.0).bitPattern
        let tsBytes: [UInt8] = (0..<8).map { UInt8((tsBits >> UInt64(56 - 8 * $0)) & 0xFF) }
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        var frameBytes: [UInt8] = []
        frameBytes += le32(1)
        frameBytes += tsBytes
        frameBytes += le32(0) // index
        frameBytes += le32(0) // x
        frameBytes += le32(0) // y
        frameBytes += le32(16) // w
        frameBytes += le32(16) // h
        frameBytes += le32(4) // size
        frameBytes += le32(0) // hash
        frameBytes += [0xFF, 0xD8, 0xFF, 0xD9]
        world.wires[0].deliver("tiles-bin-v2", [Data(frameBytes)])

        XCTAssertTrue(desktopModel.hasCachedFrame, "first live frame must latch hasCachedFrame")
        XCTAssertEqual(desktopModel.notice, .none)

        // Drop the connection while automatic reconnect loop is active.
        world.wires[0].drop()
        XCTAssertTrue(s.isReconnecting)
        XCTAssertEqual(desktopModel.notice, .none, "cached frame must stay visible with zero reconnecting overlay flash")
        desktopModel.disappeared()
    }

    func testTerminalScrollToBottomImmediatelyClearsJumpButtonStateAndFollowsLiveFeed() {
        let terminalView = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        terminalView.layoutIfNeeded()
        // Feed enough lines to produce scrollback overflow.
        let lines = (1...120).map { "line \($0)\r\n" }.joined()
        terminalView.feed(text: lines)
        terminalView.layoutIfNeeded()

        // Simulate user scrolling up to read earlier history.
        var observedStates: [Bool] = []
        terminalView.onScrolledFromBottomChanged = { observedStates.append($0) }
        if terminalView.maxScrollOffsetY > 40 {
            terminalView.setContentOffset(CGPoint(x: 0, y: 0), animated: false)
            XCTAssertTrue(terminalView.isScrolledFromBottom, "scrolling up must show the jump-to-bottom button")
            // Tapping jump-to-bottom (animated) immediately hides the button and marks snapping state.
            terminalView.scrollToBottom(animated: true)
            XCTAssertFalse(terminalView.isScrolledFromBottom, "tapping jump-to-bottom must clear scrolled-up state immediately")
            XCTAssertEqual(observedStates.last, false)
        }
    }

    func testDuplicateBindForSamePaneAndSinkDoesNotSendSecondJoinSession() async throws {
        let world = World()
        let (s, _) = make(world)
        let p = s.pane(UUID())
        let sink = Sink()
        await s.connect()
        await p.bind(sink: sink, cols: 80, rows: 24)
        await p.bind(sink: sink, cols: 80, rows: 24)
        XCTAssertEqual(world.wires[0].emitted("joinSession").count, 1, "re-binding same pane/sink must not trigger duplicate replay")
    }

    func testTerminalSnapshotCacheRoundTripsTrimsCleanlyAndPersistsResolvedURL() throws {
        let computerID = UUID()
        defer { TerminalSnapshotCache.removeAll(computerID: computerID) }

        let payload = Data("hello \u{1B}[32mclaude\u{1B}[0m\r\nline 2\r\n".utf8)
        TerminalSnapshotCache.save(payload, computerID: computerID, terminalID: "session-cache-1")
        XCTAssertTrue(TerminalSnapshotCache.exists(computerID: computerID, terminalID: "session-cache-1"))
        XCTAssertEqual(TerminalSnapshotCache.load(computerID: computerID, terminalID: "session-cache-1"), payload)

        // Trimming a buffer larger than maxBytes skips leading UTF-8 continuation bytes and partial ANSI fragments.
        var broken = Data(repeating: 0x41, count: 600)
        broken.append(contentsOf: [0x80, 0x81]) // broken UTF-8 tail
        broken.append(Data("38;2;10;20;30m\u{1B}[32mCLEAN\u{1B}[0m".utf8))
        let trimmed = TerminalSnapshotCache.trimmedTail(broken, maxBytes: 40)
        XCTAssertTrue(String(decoding: trimmed, as: UTF8.self).hasPrefix("\u{1B}[32mCLEAN"), "trimmed tail must start on clean ESC boundary")

        // Prune removes closed sessions while keeping live ones.
        TerminalSnapshotCache.save(payload, computerID: computerID, terminalID: "session-stale")
        TerminalSnapshotCache.prune(keeping: ["session-cache-1"], computerID: computerID)
        XCTAssertTrue(TerminalSnapshotCache.exists(computerID: computerID, terminalID: "session-cache-1"))
        XCTAssertFalse(TerminalSnapshotCache.exists(computerID: computerID, terminalID: "session-stale"))

        // HostSessionSnapshotCache persists lastResolvedURL for instant cold-start direct dial.
        let url = try XCTUnwrap(URL(string: "https://fast-tunnel.example.trycloudflare.com"))
        HostSessionSnapshotCache.save(
            terminals: [.init(id: "session-cache-1", name: "Work", workspaceId: "ws-1")],
            workspaces: [.init(id: "ws-1", name: "Repo", path: "/tmp/repo")],
            lastResolvedURL: url,
            for: computerID
        )
        let loaded = try XCTUnwrap(HostSessionSnapshotCache.load(for: computerID))
        XCTAssertEqual(loaded.lastResolvedURL, url)
        XCTAssertEqual(loaded.terminals.map(\.id), ["session-cache-1"])
    }

    func testHostTerminalViewStaysAnchoredAcrossLiveOutputKeyboardOverlapAndSwiftTermInternalScrolls() {
        let terminalView = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
        terminalView.layoutIfNeeded()
        // 1. Short session (only 4 lines): opening keyboard MUST NOT move contentOffset at all!
        terminalView.feed(text: "line 1\r\nline 2\r\nline 3\r\nline 4\r\n")
        terminalView.layoutIfNeeded()
        XCTAssertEqual(terminalView.contentOffset.y, 0, accuracy: 1.0)
        terminalView.setKeyboardOverlap(150, duration: 0, animationOptions: [])
        XCTAssertEqual(terminalView.contentOffset.y, 0, accuracy: 1.0, "short session must stay at y=0 when keyboard opens")
        XCTAssertFalse(terminalView.isScrolledFromBottom, "opening keyboard on short session must not trigger jump button")
        terminalView.setKeyboardOverlap(0, duration: 0, animationOptions: [])

        // 2. Long scrollback session: user scrolls up to y=120 -> MUST stay rock-solid at y=120 across live output,
        //    keyboard open/close, layoutSubviews, and SwiftTerm internal updateScroller/ensureCaretIsVisible calls!
        let many = (1...140).map { "scrollback line \($0)\r\n" }.joined()
        terminalView.feed(text: many)
        terminalView.layoutIfNeeded()
        XCTAssertGreaterThan(terminalView.maxScrollOffsetY, 200)

        let pinnedY: CGFloat = 120
        terminalView.setContentOffset(CGPoint(x: 0, y: pinnedY), animated: false)
        XCTAssertTrue(terminalView.isScrolledFromBottom)
        XCTAssertEqual(terminalView.contentOffset.y, pinnedY, accuracy: 1.0)

        // Live streaming output arrives while user is reading earlier history -> zero jump!
        terminalView.feed(text: (141...170).map { "new live output \($0)\r\n" }.joined())
        terminalView.settleScrollAfterLiveFeed()
        XCTAssertEqual(terminalView.contentOffset.y, pinnedY, accuracy: 1.0, "live output must NOT jump a pinned viewport")

        // SwiftTerm internal contentOffset overwrite (e.g. ensureCaretIsVisible / updateScroller) -> blocked!
        terminalView.contentOffset = CGPoint(x: 0, y: terminalView.maxScrollOffsetY)
        XCTAssertEqual(terminalView.contentOffset.y, pinnedY, accuracy: 1.0, "SwiftTerm internal scroll must NOT yank a pinned viewport")

        // Keyboard opens and closes while user is pinned -> zero jump!
        terminalView.setKeyboardOverlap(160, duration: 0, animationOptions: [])
        XCTAssertEqual(terminalView.contentOffset.y, pinnedY, accuracy: 1.0, "opening keyboard must NOT jump a pinned viewport")
        terminalView.layoutSubviews()
        XCTAssertEqual(terminalView.contentOffset.y, pinnedY, accuracy: 1.0, "layoutSubviews must NOT jump a pinned viewport")
        terminalView.setKeyboardOverlap(0, duration: 0, animationOptions: [])
        XCTAssertEqual(terminalView.contentOffset.y, pinnedY, accuracy: 1.0, "hiding keyboard must NOT jump a pinned viewport")

        // Tapping jump-to-bottom cleanly re-engages bottom follow mode.
        terminalView.scrollToBottom(animated: false)
        XCTAssertFalse(terminalView.isScrolledFromBottom)
        XCTAssertEqual(terminalView.contentOffset.y, terminalView.maxScrollOffsetY, accuracy: 1.5)

        // Synchronized output (CSI ?2026h/l used by Claude Code / Codex) while keyboard is open must stay steady
        // right above the keyboard without ping-ponging back to rowOffset or falsely triggering scrolled-up state.
        terminalView.setKeyboardOverlap(160, duration: 0, animationOptions: [])
        let followWithKeyboardY = terminalView.contentOffset.y
        XCTAssertEqual(followWithKeyboardY, terminalView.maxScrollOffsetY, accuracy: 1.5)
        terminalView.feedWithScrollGuard(text: "\u{1B}[?2026h\u{1B}[2Kspinner tick\u{1B}[?2026l")
        XCTAssertFalse(terminalView.isScrolledFromBottom, "synchronized output with keyboard open must stay in follow mode")
        XCTAssertEqual(terminalView.contentOffset.y, followWithKeyboardY, accuracy: 1.5, "synchronized output must not ping-pong offset")
    }
}
