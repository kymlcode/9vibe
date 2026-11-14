import Foundation
import VibeProtocol
import XCTest
@testable import VibeTransport

/// Drives VibeTransport against a REAL host in a sandbox:
///   node shared/tools/run-with-host.mjs -- swift test --filter LiveHostTests          (macOS)
///   TEST_RUNNER_VIBE_HOST_URL=... xcodebuild test ...                                  (iOS simulator, see docs)
/// Without the VIBE_* variables every test here is skipped, so a plain `swift test` stays offline.
@MainActor
final class LiveHostTests: XCTestCase {
    struct Host {
        let url: URL, head: String, tail: String, x25519: String, workdir: String
        var endpoint: HostEndpoint { HostEndpoint(url: url) }
    }

    private func host() throws -> Host {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["VIBE_HOST_URL"], let url = URL(string: u), let head = e["VIBE_HEAD"], let tail = e["VIBE_TAIL"],
              let x = e["VIBE_HOST_X25519"], let wd = e["VIBE_WORKDIR"] else {
            throw XCTSkip("needs a sandboxed host: run through shared/tools/run-with-host.mjs")
        }
        return Host(url: url, head: head, tail: tail, x25519: x, workdir: wd)
    }

    private func newDevice() -> DeviceIdentity { DeviceIdentity(deviceId: "xctest-\(UUID().uuidString.prefix(8))") }

    /// What the host's own UI does when its user taps "allow": ask which devices are pending, approve ours.
    private func approve(_ deviceId: String, on h: Host) async -> Bool {
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            if let list = await api(h, "GET", "api/device/pending")?["pending"] as? [[String: Any]],
               let entry = list.first(where: { $0["deviceId"] as? String == deviceId }), let sock = entry["socketId"] as? String {
                return await api(h, "POST", "api/device/approve", ["socketId": sock])?["ok"] as? Bool == true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    private func api(_ h: Host, _ method: String, _ path: String, _ body: [String: Any]? = nil) async -> [String: Any]? {
        var req = URLRequest(url: h.url.appendingPathComponent(path))
        req.httpMethod = method
        if let body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func credentials(_ h: Host, tail: String? = nil, pin: Bool = true, sealInfo: String = TailSeal.defaultInfo) -> Credentials {
        Credentials(apiKeyHead: h.head, tail: tail ?? h.tail, pinnedHostX25519: pin ? h.x25519 : nil, sealInfo: sealInfo)
    }

    /// Collect bytes until `needle` shows up (or time runs out).
    private func waitForText(_ needle: String, in box: Box, seconds: Double = 12) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if box.text.contains(needle) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return box.text.contains(needle)
    }
    final class Box { var data = Data(); var resets = 0; var text: String { String(decoding: data, as: UTF8.self) } }

    // MARK: admission

    func testWrongTailIsRejectedWithMismatch() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h, tail: "zzzzzzzz"))
        do {
            try await conn.open(timeout: 20)
            XCTFail("a wrong tail must not be admitted")
        } catch let e as HostError {
            XCTAssertEqual(e, .rejected(.mismatch))
        }
        XCTAssertEqual(conn.state, .rejected(.mismatch))
    }

    func testSealWithWrongInfoStringIsRefusedAsUnreadable() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h, sealInfo: "9remote-tail-seal-v1"))
        do { try await conn.open(timeout: 20); XCTFail("must be refused") } catch let e as HostError { XCTAssertEqual(e, .rejected(.sealUnreadable)) }
    }

    func testUnsealedTailIsAcceptedToo() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h, pin: false))
        // A plain Task, cancelled on the way out: `async let` would let a cancellation hide open()'s real error.
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error); state \(conn.state)") }
        let ok = await approver.value
        XCTAssertTrue(ok)
        XCTAssertEqual(conn.state, .admitted)
        conn.close()
    }

    func testRequestsBeforeAdmissionAreRefused() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h))
        do { _ = try await conn.request("getSessions"); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .notAdmitted) }
        XCTAssertThrowsError(try conn.send("input", ["x": 1]))
    }

    func testOpeningTimesOutWhenTheHostUserNeverAnswers() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h))
        var seen: [HostConnection.State] = []
        conn.onStateChange = { seen.append($0) }
        do { try await conn.open(timeout: 3); XCTFail("nobody approved") } catch let e as HostError { XCTAssertEqual(e, .timeout) }
        XCTAssertTrue(seen.contains(.awaitingHostApproval), "states: \(seen)")
        conn.close()
    }

    // MARK: the whole journey

    func testFirstConnectApprovalTerminalReconnectAndReplay() async throws {
        let h = try host()
        let id = newDevice()

        // 1. first connection: key proven, then the host's user approves
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        var states: [HostConnection.State] = []
        conn.onStateChange = { states.append($0) }
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        // XCTFail with the real reason: XCTest reports a rethrown error from an async test as "CancellationError".
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error); state \(conn.state)") }
        let didApprove = await approver.value
        XCTAssertTrue(didApprove, "the host listed us as pending and accepted the approval")
        XCTAssertEqual(states, [.connecting, .awaitingHostApproval, .admitted])

        // 2. a terminal
        let before = try await TerminalSession.list(on: conn)
        XCTAssertTrue(before.isEmpty)
        let term = try await TerminalSession.create(on: conn, name: "xctest", cwd: h.workdir)
        let box = Box()
        term.onData = { box.data.append($0) }
        term.onReset = { box.resets += 1 }
        var seqs: [Int] = []
        let spy = conn.on("output") { items in
            if let d = items.first as? [String: Any], d["replay"] as? Bool != true, let s = d["seq"] as? Int { seqs.append(s) }
        }
        let info = try await term.join(cols: 100, rows: 30)
        XCTAssertGreaterThanOrEqual(info.total, 0)
        XCTAssertEqual(box.resets, 1, "the terminal is reset once before the replay")

        try term.input("echo XCT_$((6*7))\n")
        let found = await waitForText("XCT_42", in: box)
        XCTAssertTrue(found, "output: \(box.text.suffix(200))")
        XCTAssertFalse(seqs.isEmpty)
        XCTAssertTrue(zip(seqs, seqs.dropFirst()).allSatisfy { $1 == $0 + 1 }, "contiguous: \(seqs)")

        // a burst bigger than one frame
        try term.input("head -c 60000 /dev/zero | tr '\\0' 'y'; echo; echo XCT_BIG_DONE\n")
        let big = await waitForText("XCT_BIG_DONE", in: box, seconds: 20)
        XCTAssertTrue(big)
        XCTAssertGreaterThanOrEqual(box.text.filter { $0 == "y" }.count, 60000, "no byte lost in the burst")
        XCTAssertTrue(zip(seqs, seqs.dropFirst()).allSatisfy { $1 == $0 + 1 }, "still contiguous after the burst")

        try term.resize(cols: 90, rows: 25)
        let pos = try await term.livePosition()
        XCTAssertGreaterThanOrEqual(pos, seqs.max() ?? 0)
        spy.cancel()

        // 3. drop the connection; the PTY must survive on the host
        term.detach()
        conn.close()
        try await Task.sleep(nanoseconds: 600_000_000)

        // 4. reconnect as the same device: already approved, so no waiting this time
        let conn2 = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        var states2: [HostConnection.State] = []
        conn2.onStateChange = { states2.append($0) }
        try await conn2.open(timeout: 20)
        XCTAssertEqual(states2, [.connecting, .admitted], "an approved device is not asked about again")
        let sessions = try await TerminalSession.list(on: conn2)
        XCTAssertTrue(sessions.contains { $0.id == term.id }, "session survived: \(sessions)")

        let again = TerminalSession.attach(to: term.id, on: conn2)
        let box2 = Box()
        again.onData = { box2.data.append($0) }
        again.onReset = { box2.resets += 1 }
        let info2 = try await again.join(cols: 100, rows: 30)
        XCTAssertGreaterThan(info2.replaySize, 0)
        let replayed = await waitForText("XCT_42", in: box2)
        XCTAssertTrue(replayed, "scrollback replayed after the reconnect: \(box2.text.suffix(160))")
        XCTAssertEqual(box2.resets, 1)

        // live output after the replay still flows and is not duplicated
        let marker = box2.data.count
        try again.input("echo XCT_AFTER_$((1+1))\n")
        let after = await waitForText("XCT_AFTER_2", in: box2)
        XCTAssertTrue(after)
        XCTAssertEqual(box2.text.components(separatedBy: "XCT_AFTER_2").count - 1, 1, "typed once, shown once (the command line shows $((1+1)))")
        XCTAssertGreaterThan(box2.data.count, marker)

        try await again.destroy()
        let left = try await TerminalSession.list(on: conn2)
        XCTAssertFalse(left.contains { $0.id == term.id })
        conn2.close()
    }
}
