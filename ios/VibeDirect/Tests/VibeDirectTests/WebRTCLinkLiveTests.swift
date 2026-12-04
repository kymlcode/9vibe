import CryptoKit
import VibeTransport
import XCTest
@testable import VibeDirect

/// The whole way against a real host in the sandbox: relay connection, offer, signed answer, data channel, HTTP server, admission.
///   node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/VibeDirect && swift test'
@MainActor
final class WebRTCLinkLiveTests: XCTestCase {
    struct Host { var url: URL, head: String, tail: String, x25519: String, ed25519: String }

    func host() throws -> Host {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["VIBE_HOST_URL"].flatMap(URL.init), let head = env["VIBE_HEAD"], let tail = env["VIBE_TAIL"],
              let x = env["VIBE_HOST_X25519"], let ed = env["VIBE_HOST_ED25519"] else { throw XCTSkip("needs a host: shared/tools/run-with-host.mjs") }
        return Host(url: url, head: head, tail: tail, x25519: x, ed25519: ed)
    }

    /// The person at the computer allows every device: here that is the sandbox's own local API.
    func allowDevices(_ host: Host) async throws {
        var request = URLRequest(url: host.url.appendingPathComponent("api/device/auto-approve"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"enabled":true}"#.utf8)
        let (_, answer) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 200)
    }

    func connect(_ host: Host, at endpoint: HostEndpoint? = nil) async throws -> HostConnection {
        let conn = HostConnection(endpoint: endpoint ?? HostEndpoint(url: host.url), identity: .fresh(deviceId: "direct-test-device"),
                                  credentials: Credentials(apiKeyHead: host.head, tail: host.tail, pinnedHostX25519: host.x25519))
        try await conn.open(timeout: 15)
        return conn
    }

    func testAHostConnectionOverTheLink() async throws {
        let host = try host()
        try await allowDevices(host)
        let relay = try await connect(host)
        XCTAssertEqual(relay.lastServerInfo?.supportsDirect, true)
        let link = WebRTCLink(relay: relay, hostEd25519: host.ed25519, stunServers: [])
        let began = Date()
        let endpoint = try await link.open()
        print("link after \(Int(Date().timeIntervalSince(began) * 1000)) ms, path \(String(describing: link.path))")
        XCTAssertEqual(link.path, .sameNetwork)
        let direct = try await connect(host, at: endpoint)
        print("admitted after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        let sessions = try await direct.request("getSessions")
        XCTAssertNotNil(sessions as? [Any], "\(sessions)")

        // The link leads to Socket.IO only: no route of the host, also not one that is open on the relay.
        for path in ["api/key/local", "api/health"] {
            var request = URLRequest(url: endpoint.url.appendingPathComponent(path))
            request.setValue(endpoint.extraHeaders.values.first, forHTTPHeaderField: endpoint.extraHeaders.keys.first!)
            let (_, answer) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 403, path)
        }

        // Closing the link ends the connection over it, and leaves the other one.
        let ended = expectation(description: "direct connection closed")
        direct.onClosed { _ in ended.fulfill() }
        link.close()
        await fulfillment(of: [ended], timeout: 3)
        XCTAssertEqual(relay.state, .admitted)
        relay.close()
    }

    /// From a network where no ordinary link works. Needs the host of shared/tools/punch-lab.mjs.
    func testAHolePunchAndTheLinkOverIt() async throws {
        let host = try host()
        guard let lan = ProcessInfo.processInfo.environment["VIBE_PUNCH_LAB"] else { throw XCTSkip("needs shared/tools/punch-lab.mjs") }
        try await allowDevices(host)
        let relay = try await connect(host)
        XCTAssertEqual(relay.lastServerInfo?.supportsPunch, true)
        let link = PunchingLink(relay: relay, hostEd25519: host.ed25519, stunServers: [23971, 23972, 23973].map { "stun:\(lan):\($0)" }, own: lan)
        let began = Date()
        let endpoint = try await link.open()
        print("punched link after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        XCTAssertEqual(link.path, .internet)
        let direct = try await connect(host, at: endpoint)
        let sessions = try await direct.request("getSessions")
        XCTAssertNotNil(sessions as? [Any], "\(sessions)")

        // Everything goes through this package's own forwarding: whole, and faster than any video needs.
        let file = try XCTUnwrap(ProcessInfo.processInfo.environment["VIBE_WORKDIR"]) + "/large.txt"
        let text = String((0..<5_000).map { "line \($0)\n" }.joined())
        try text.write(toFile: file, atomically: true, encoding: .utf8)
        let files = RemoteFiles { direct }
        let start = Date()
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<200 { group.addTask { try await files.readText(file).content == text } }
            for try await same in group { XCTAssertTrue(same) }
        }
        let speed = Double(text.utf8.count * 200 * 8) / Date().timeIntervalSince(start) / 1e6
        print("over the punched link: \(Int(speed)) Mbit/s")
        XCTAssertGreaterThan(speed, 20)

        var closed = 0
        link.onClosed = { closed += 1 }
        // Long enough for the report about lost packets (agent.log, "on the way:").
        try await Task.sleep(nanoseconds: 10_000_000_000)
        XCTAssertTrue(link.isUsable, "a quiet link stays")
        XCTAssertEqual(closed, 0)
        let ended = expectation(description: "direct connection closed")
        direct.onClosed { _ in ended.fulfill() }
        link.close()
        await fulfillment(of: [ended], timeout: 3)
        relay.close()
    }

    func testAnAnswerThatIsNotFromThePinnedHostIsRefused() async throws {
        let host = try host()
        try await allowDevices(host)
        let relay = try await connect(host)
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let link = WebRTCLink(relay: relay, hostEd25519: other, stunServers: [])
        do {
            _ = try await link.open()
            XCTFail("it was accepted")
        } catch { XCTAssertEqual(error as? WebRTCLink.Failure, .badSignature) }
        relay.close()
    }

    /// The host goes silent without a goodbye, as when the phone leaves the Wi-Fi.
    func testASilentHostIsNoticedSoon() async throws {
        let host = try host()
        let port = try XCTUnwrap(host.url.port)
        try XCTSkipIf(port == 2308, "that is the real host: never stop it")
        try await allowDevices(host)
        let relay = try await connect(host)
        let link = WebRTCLink(relay: relay, hostEd25519: host.ed25519, stunServers: [])
        _ = try await link.open()
        var noticed: Date?
        link.onClosed = { noticed = Date() }
        try await Task.sleep(nanoseconds: 6_000_000_000)
        XCTAssertNil(noticed, "a quiet link stays")
        let pid = try run("/usr/sbin/lsof", "-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN")
        XCTAssertFalse(pid.isEmpty || pid.contains("\n"), pid)
        _ = try run("/bin/kill", "-STOP", pid)
        defer { _ = try? run("/bin/kill", "-CONT", pid) }
        let stopped = Date()
        while noticed == nil, Date().timeIntervalSince(stopped) < 15 { try await Task.sleep(nanoseconds: 20_000_000) }
        let after = try XCTUnwrap(noticed).timeIntervalSince(stopped)
        print("silence noticed after \(Int(after * 1000)) ms")
        XCTAssertLessThan(after, 6, "2 to 5 s, depending on when the last question was asked")
        relay.close()
    }

    func run(_ tool: String, _ arguments: String...) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testTheRouteConnectsAndComesBackAfterItsLinkBroke() async throws {
        let host = try host()
        try await allowDevices(host)
        let relay = try await connect(host)
        var links: [WebRTCLink] = []
        var timing = DirectRoute.Timing()
        timing.retryDelays = [0.2]
        let route = DirectRoute(
            relay: { relay },
            makeLink: { relay in links.append(WebRTCLink(relay: relay, hostEd25519: host.ed25519, stunServers: [])); return links.last! },
            makeConnection: { endpoint in
                HostConnection(endpoint: endpoint, identity: .fresh(deviceId: "direct-test-device", prefix: "direct"),
                               credentials: Credentials(apiKeyHead: host.head, tail: host.tail, pinnedHostX25519: host.x25519))
            }, timing: timing)
        route.isWanted = true
        try await until { route.connection != nil }
        let first = route.connection
        links[0].onClosed?()
        XCTAssertNil(route.connection)
        try await until { route.connection != nil }
        XCTAssertFalse(route.connection === first)
        route.isWanted = false
        XCTAssertNil(route.connection)
        relay.close()
    }

    @nonobjc func until(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("not in time")
    }

    /// The same values are in host/test/directLink.test.mjs.
    nonisolated func testWhatTheComputerSigns() {
        let key = "6kpsY+KcUgq+9VB7Ey7F+ZVHdq6+vnuSQh7qaRRG0iw="
        let sig = "soBsHH8CaESD3R3zf0cX5Xkoegc5FaEqeyzCsuwQKLOAa8OHInWhfBV5imGECcAFThDXrWtrTF2Hx8sbEZMDCw=="
        let (offer, answer) = ("v=0\r\noffer\r\n", "v=0\r\nanswer\r\n")
        XCTAssertTrue(WebRTCLink.isSigned(offer: offer, answer: answer, signature: sig, by: key))
        XCTAssertFalse(WebRTCLink.isSigned(offer: offer + " ", answer: answer, signature: sig, by: key))
        XCTAssertFalse(WebRTCLink.isSigned(offer: offer, answer: answer + " ", signature: sig, by: key))
        XCTAssertFalse(WebRTCLink.isSigned(offer: offer, answer: answer, signature: "", by: key))
        XCTAssertFalse(WebRTCLink.isSigned(offer: offer, answer: answer, signature: sig, by: ""))
    }
}
