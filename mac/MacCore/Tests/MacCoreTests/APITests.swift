import Foundation
import XCTest
@testable import MacCore

/// A URLProtocol that answers from a table and records every request, so the API client is tested without a host.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var routes: [String: (status: Int, body: String)] = [:]
    nonisolated(unsafe) static var seen: [(method: String, path: String, body: String)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        var body = ""
        if let data = request.httpBody { body = String(decoding: data, as: UTF8.self) }
        else if let stream = request.httpBodyStream {
            stream.open(); var buf = [UInt8](repeating: 0, count: 4096); let n = stream.read(&buf, maxLength: 4096); stream.close()
            body = String(decoding: buf[0..<max(n, 0)], as: UTF8.self)
        }
        Self.seen.append((request.httpMethod ?? "GET", path, body))
        guard let route = Self.routes[path] else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: route.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(route.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class HostAPITests: XCTestCase {
    var api: HostAPI!

    override func setUp() {
        StubProtocol.routes = [:]; StubProtocol.seen = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        api = HostAPI(port: 2308, session: URLSession(configuration: config))
    }

    func testOnlyAnOkHealthAnswerCountsAsAHost() async {
        StubProtocol.routes["/api/health"] = (200, #"{"status":"ok","timestamp":1}"#)
        let ok = await api.isHealthy()
        XCTAssertTrue(ok)
        StubProtocol.routes["/api/health"] = (200, #"{"hello":"world"}"#)
        let other = await api.isHealthy()
        XCTAssertFalse(other, "some other program answering 200 is not a host")
        StubProtocol.routes["/api/health"] = (500, "{}")
        let broken = await api.isHealthy()
        XCTAssertFalse(broken)
        StubProtocol.routes = [:]
        let gone = await api.isHealthy()
        XCTAssertFalse(gone)
    }

    func testStateDecodesWhatTheAppShowsAndNeverTheKey() async throws {
        StubProtocol.routes["/api/ui/state"] = (200, #"""
        {"step":5,"tunnelUrl":"https://9vibe.cc","oneTimeKey":"ABCDEFGHJK","oneTimeKeyExpiresAt":1900000000000,
         "qrUrl":"https://9vibe.cc/c?x=1","permanentKey":"sk-secret-secret-secret","remoteAvailable":true,"desktopEnabled":true,
         "screenRecording":true,"accessibility":false,"localIp":"192.168.1.42:2308","loopbackOrigin":"http://127.0.0.1:2308",
         "transport":{"signaling":"connected","rtcDisabled":false,"rtcPeers":1,"wsPeers":2},"somethingNew":[1,2]}
        """#)
        let s = try await api.state()
        XCTAssertEqual(s.tunnelUrl, "https://9vibe.cc")
        XCTAssertEqual(s.oneTimeKey, "ABCDEFGHJK")
        XCTAssertEqual(s.accessibility, false)
        XCTAssertEqual(s.localIp, "192.168.1.42:2308")
        XCTAssertEqual(s.loopbackOrigin, "http://127.0.0.1:2308")
        XCTAssertEqual(s.transport, TransportState(signaling: "connected", rtcDisabled: false, rtcPeers: 1, wsPeers: 2))
        XCTAssertTrue(s.isOnline)
        let labels = Mirror(reflecting: s).children.compactMap(\.label)
        XCTAssertFalse(labels.contains { $0.lowercased().contains("permanent") }, "the permanent key is never decoded: \(labels)")
        XCTAssertFalse("\(s)".contains("sk-secret"), "and so it cannot show up in a log line")
    }

    func testACodeIsActiveOnlyBeforeItExpires() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func state(_ key: String?, _ ms: Double?) -> HostState { HostState(oneTimeKey: key, oneTimeKeyExpiresAt: ms) }
        XCTAssertEqual(state("ABCDEFGHJK", 1_000_000_000 + 60_000).activeCode(now: now)?.code, "ABCDEFGHJK")
        XCTAssertNil(state("ABCDEFGHJK", 1_000_000_000 - 1).activeCode(now: now), "past its expiry")
        XCTAssertNil(state("", 2_000_000_000).activeCode(now: now))
        XCTAssertNil(state(nil, nil).activeCode(now: now))
        XCTAssertEqual(state("ABCDEFGHJK", nil).activeCode(now: now)?.code, "ABCDEFGHJK", "no expiry given: trust the host")
    }

    func testPendingAndApprovedDevicesDecode() async throws {
        StubProtocol.routes["/api/device/pending"] = (200, #"{"pending":[{"socketId":"s1","deviceId":"ios-d64327b0aabbccdd","ip":"1.2.3.4","extra":1}]}"#)
        StubProtocol.routes["/api/device/approved"] = (200, #"{"devices":[{"deviceId":"ios-1","approvedAt":"2026-11-19T00:00:00Z","label":null}]}"#)
        let p = try await api.pending()
        XCTAssertEqual(p, [PendingDevice(socketId: "s1", deviceId: "ios-d64327b0aabbccdd", ip: "1.2.3.4")])
        let a = try await api.approved()
        XCTAssertEqual(a.first?.deviceId, "ios-1")
        StubProtocol.routes["/api/device/pending"] = (200, #"{"pending":"nope"}"#)
        do { _ = try await api.pending(); XCTFail("must not decode") } catch { XCTAssertEqual(error as? HostAPIError, .badBody) }
    }

    func testApproveRejectRemoveSendTheRightRequests() async throws {
        for path in ["/api/device/approve", "/api/device/reject", "/api/device/remove"] { StubProtocol.routes[path] = (200, #"{"ok":true}"#) }
        try await api.approve(socketId: "s1")
        try await api.reject(socketId: "s2")
        try await api.remove(deviceId: "ios-3")
        XCTAssertEqual(StubProtocol.seen.map(\.method), ["POST", "POST", "POST"])
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/device/approve", "/api/device/reject", "/api/device/remove"])
        XCTAssertTrue(StubProtocol.seen[0].body.contains(#""socketId":"s1""#), StubProtocol.seen[0].body)
        XCTAssertTrue(StubProtocol.seen[1].body.contains(#""socketId":"s2""#))
        XCTAssertTrue(StubProtocol.seen[2].body.contains(#""deviceId":"ios-3""#))
    }

    func testAnErrorStatusAndAnUnreachableHostAreDifferentErrors() async {
        StubProtocol.routes["/api/device/approve"] = (400, "{}")
        do { try await api.approve(socketId: "s"); XCTFail() } catch { XCTAssertEqual(error as? HostAPIError, .badStatus(400)) }
        StubProtocol.routes = [:]
        do { try await api.approve(socketId: "s"); XCTFail() } catch { XCTAssertEqual(error as? HostAPIError, .unreachable) }
    }

    func testANewCodeComesBackWithItsUrl() async throws {
        StubProtocol.routes["/api/key/one-time"] = (200, #"{"oneTimeKey":"QWERTYUIOP","fp2":"AB","expiresAt":1900000000000,"qrUrl":"https://9vibe.cc/c?k=1"}"#)
        let k = try await api.newOneTimeKey()
        XCTAssertEqual(k.oneTimeKey, "QWERTYUIOP")
        XCTAssertEqual(StubProtocol.seen.last?.method, "POST")
    }

    func testTheLocalKeyIsReadOnlyWhenAskedFor() async throws {
        StubProtocol.routes["/api/key/local"] = (200, #"{"key":"sk-abcd1234-qrstuvwx-mnpqrstu","hostPublicKey":"E","hostX25519Key":"X"}"#)
        let key = try await api.localKey()
        XCTAssertEqual(key, LocalKey(key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostPublicKey: "E", hostX25519Key: "X"))
        StubProtocol.routes = [:]
        do { _ = try await api.localKey(); XCTFail("no key") } catch {}
    }

    func testAnswersOfTheHostNeverReachAnOnDiskCache() {
        XCTAssertNil(HostAPI.uncached.configuration.urlCache)
    }

    func testTheClientOnlyEverTalksToLoopback() {
        XCTAssertEqual(api.base.host, "127.0.0.1")
        XCTAssertEqual(HostAPI(port: 4444).base.absoluteString, "http://127.0.0.1:4444")
    }

    func testVersionConnectionsAndRejectedDevicesDecode() async throws {
        StubProtocol.routes["/api/version"] = (200, #"{"version":"0.1.30"}"#)
        StubProtocol.routes["/api/connections"] = (200, #"""
        {"connections":[{"socketId":"sock-1","ip":"192.168.1.9","deviceId":"ios-aaa","type":"rtc","connectedAt":1700000000000}]}
        """#)
        StubProtocol.routes["/api/device/rejected"] = (200, #"""
        {"rejected":[{"deviceId":"ios-bad","ip":"10.0.0.9","socketId":"sock-bad"}]}
        """#)
        let v = try await api.version()
        XCTAssertEqual(v, "0.1.30")
        let conns = try await api.connections()
        XCTAssertEqual(conns.count, 1)
        XCTAssertEqual(conns[0].deviceId, "ios-aaa")
        XCTAssertEqual(conns[0].type, "rtc")
        let rej = try await api.rejected()
        XCTAssertEqual(rej, [RejectedDevice(deviceId: "ios-bad", ip: "10.0.0.9", socketId: "sock-bad")])
    }

    func testADirectConnectionIsNotASecondPhone() async throws {
        StubProtocol.routes["/api/connections"] = (200, #"""
        {"connections":[{"socketId":"a","ip":"1","deviceId":"phone","type":"ws"},{"socketId":"b","ip":"2","deviceId":"phone","type":"direct"},
                        {"socketId":"c","ip":"3","deviceId":"alone","type":"direct"}]}
        """#)
        let shown = try await api.connections().map(\.socketId)
        XCTAssertEqual(shown, ["a", "c"])
    }

    func testDeviceActionsAndHostTogglesSendRightPayloads() async throws {
        for path in [
            "/api/device/approve-rejected",
            "/api/device/clear-rejected",
            "/api/device/disconnect",
            "/api/device/label",
            "/api/sessions/delete",
            "/api/logs/clear",
        ] {
            StubProtocol.routes[path] = (200, #"{"ok":true}"#)
        }
        StubProtocol.routes["/api/device/auto-approve"] = (200, #"{"enabled":true}"#)
        StubProtocol.routes["/api/desktop/toggle"] = (200, #"{"ok":true,"enabled":false}"#)
        StubProtocol.routes["/api/remote/enabled"] = (200, #"{"enabled":true}"#)
        StubProtocol.routes["/api/sleep-inhibit"] = (200, #"{"mode":"on-connect","active":true,"presets":["off","on-connect","always"]}"#)

        try await api.approveRejected(deviceId: "ios-r1")
        try await api.clearRejected(deviceId: "ios-r2")
        try await api.disconnect(deviceId: "ios-d1")
        try await api.setDeviceLabel(deviceId: "ios-d1", label: "Work iPhone")
        let autoGet = try await api.autoApprove()
        let autoSet = try await api.setAutoApprove(true)
        let deskSet = try await api.setDesktopEnabled(false)
        let remGet = try await api.remoteEnabled()
        let remSet = try await api.setRemoteEnabled(true)
        XCTAssertTrue(autoGet)
        XCTAssertTrue(autoSet)
        XCTAssertFalse(deskSet)
        XCTAssertTrue(remGet)
        XCTAssertTrue(remSet)
        let sleepGet = try await api.sleepInhibit()
        XCTAssertEqual(sleepGet, SleepInhibitState(mode: "on-connect", active: true, presets: ["off", "on-connect", "always"]))
        let sleepPost = try await api.setSleepInhibit(mode: "on-connect")
        XCTAssertEqual(sleepPost.mode, "on-connect")
        try await api.deleteSession(sessionId: "sess-9")
        try await api.clearLogs()

        let paths = StubProtocol.seen.map(\.path)
        XCTAssertTrue(paths.contains("/api/device/approve-rejected"))
        XCTAssertTrue(paths.contains("/api/device/clear-rejected"))
        XCTAssertTrue(paths.contains("/api/device/disconnect"))
        XCTAssertTrue(paths.contains("/api/device/label"))
        XCTAssertTrue(paths.contains("/api/desktop/toggle"))
        XCTAssertTrue(paths.contains("/api/remote/enabled"))
        XCTAssertTrue(paths.contains("/api/sleep-inhibit"))
        XCTAssertTrue(paths.contains("/api/sessions/delete"))
        XCTAssertTrue(paths.contains("/api/logs/clear"))
        let labelReq = StubProtocol.seen.first { $0.path == "/api/device/label" }
        XCTAssertTrue(labelReq?.body.contains("Work iPhone") == true)
        let delReq = StubProtocol.seen.first { $0.path == "/api/sessions/delete" }
        XCTAssertTrue(delReq?.body.contains("sess-9") == true)
    }

    func testSessionsSystemStatsAndLogsDecode() async throws {
        StubProtocol.routes["/api/sessions"] = (200, #"""
        {"sessions":[
          {"id":"s1","name":"Backend","createdAt":1700000000000,"shellLabel":"zsh","cwd":"/Users/me/proj",
           "foregroundProcess":"claude","agent":"claude","agentStatus":"BLOCKED","agentMessage":"Needs confirmation","conversationId":"c-1"},
          {"id":"s2","name":"Plain","cwd":"/tmp"},
          {"id":"s3","name":"Terminal","cwd":"/tmp","companionOf":"s1"}
        ]}
        """#)
        StubProtocol.routes["/api/system/stats"] = (200, #"""
        {"agent":{"pid":1234,"version":"0.1.30","nodeVersion":"v22.14.0","platform":"darwin/arm64","uptimeSec":3661,
                  "memory":{"heapUsedMB":42.5,"heapTotalMB":80.0,"rssMB":110.2}},
         "os":{"hostname":"MacBook-Pro.local","platform":"darwin","arch":"arm64","uptimeSec":86400,"cpuCount":12,"totalMemMB":32768,"freeMemMB":8192},
         "remote":{"available":true,"total":1,"streaming":1}}
        """#)
        StubProtocol.routes["/api/logs"] = (200, #"{"logs":["[12:00:01] ready","[12:00:02] peer connected"]}"#)

        let sessions = try await api.sessions()
        XCTAssertEqual(sessions.count, 2, "the shell under a conversation is not a session of its own")
        XCTAssertEqual(sessions[0].normalizedStatus, "blocked")
        XCTAssertEqual(sessions[0].agent, "claude")
        XCTAssertEqual(sessions[0].agentMessage, "Needs confirmation")
        XCTAssertEqual(sessions[1].normalizedStatus, "idle")

        let stats = try await api.systemStats()
        XCTAssertEqual(stats.agent?.pid, 1234)
        XCTAssertEqual(stats.agent?.memory?.rssMB, 110.2)
        XCTAssertEqual(stats.os?.hostname, "MacBook-Pro.local")
        XCTAssertEqual(stats.remote?.streaming, 1)

        let logs = try await api.logs(lines: 50)
        XCTAssertEqual(logs, ["[12:00:01] ready", "[12:00:02] peer connected"])
    }

    func testQuotaDecodesOrdersProvidersAndFormatsCountdowns() async throws {
        StubProtocol.routes["/api/quota"] = (200, #"""
        {"success":true,"cachedAt":1700000000000,"providers":{
          "zeta":{"provider":"zeta","status":"ok","session":{"usedPercent":125,"windowMinutes":300,"resetsAt":null}},
          "codex":{"provider":"codex","status":"ok","session":{"usedPercent":45.5,"windowMinutes":300,"resetsAt":1700007200000},"weekly":{"usedPercent":78,"windowMinutes":10080,"resetsAt":1700172800000}},
          "claude":{"provider":"claude","status":"ok","session":{"usedPercent":-5,"windowMinutes":300,"resetsAt":1700000045}},
          "kimi":{"provider":"kimi","status":"no_credentials"}
        }}
        """#)
        let snap = try await api.quota()
        XCTAssertTrue(snap.success)
        let ordered = snap.orderedProviders
        XCTAssertEqual(ordered.map(\.provider), ["claude", "codex", "kimi", "zeta"])
        XCTAssertEqual(ordered[0].displayName, "Claude Code")
        XCTAssertEqual(ordered[1].displayName, "Codex")
        XCTAssertEqual(ordered[2].displayName, "Kimi Code")
        XCTAssertFalse(ordered[2].hasAnyWindow)

        // Clamping
        XCTAssertEqual(ordered[0].session?.clampedPercent, 0)
        XCTAssertEqual(ordered[3].session?.clampedPercent, 100)

        // Countdown formatting (supports both epoch seconds and milliseconds)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(ordered[0].session?.resetCountdown(now: now), "< 1m")
        XCTAssertEqual(ordered[1].session?.resetCountdown(now: now), "2h")
        XCTAssertEqual(ordered[1].weekly?.resetCountdown(now: now), "2d")
        XCTAssertNil(ordered[3].session?.resetCountdown(now: now))
    }

    func testCloudLinkEndpointsDecodeAndSendPayloads() async throws {
        StubProtocol.routes["/api/cloud/link"] = (200, """
        {
          "ok": true,
          "linked": true,
          "apiKeyHead": "sk-abcd1234-qrstuvwx",
          "hasPairedPhone": true,
          "cloudLink": {
            "userId": "u-1",
            "issuer": "https://9vibe.cc",
            "relayMintPublicKey": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "requireDeviceApproval": false,
            "linkedAt": 1730000000000
          },
          "hostProof": {
            "ts": 1730000001000,
            "sig": "sig123",
            "hasPairedPhone": true
          }
        }
        """)
        StubProtocol.routes["/api/cloud/device-approval"] = (200, """
        {
          "ok": true,
          "cloudLink": {
            "userId": "u-1",
            "issuer": "https://9vibe.cc",
            "relayMintPublicKey": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "requireDeviceApproval": true,
            "linkedAt": 1730000000000
          }
        }
        """)

        let res = try await api.setCloudLink(
            userId: "u-1",
            issuer: "https://9vibe.cc",
            relayMintPublicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            ownDeviceId: "mac-1",
            hasPairedPhone: true
        )
        XCTAssertTrue(res.linked)
        XCTAssertEqual(res.apiKeyHead, "sk-abcd1234-qrstuvwx")
        XCTAssertEqual(res.hasPairedPhone, true)
        XCTAssertEqual(res.hostProof?.sig, "sig123")
        XCTAssertEqual(StubProtocol.seen.last?.method, "POST")
        XCTAssertEqual(StubProtocol.seen.last?.path, "/api/cloud/link")

        let updated = try await api.setRequireCloudDeviceApproval(true)
        XCTAssertTrue(updated.requireDeviceApproval)

        try await api.clearCloudLink()
        XCTAssertEqual(StubProtocol.seen.last?.method, "DELETE")
        XCTAssertEqual(StubProtocol.seen.last?.path, "/api/cloud/link")
    }
}
