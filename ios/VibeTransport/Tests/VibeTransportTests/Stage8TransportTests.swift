import XCTest
@testable import VibeTransport
import VibeTransportTesting
import VibeProtocol

@MainActor
final class Stage8TransportTests: XCTestCase {
    private func makeAdmittedConnection(wire: FakeWire) async throws -> HostConnection {
        let conn = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!),
            identity: DeviceIdentity(deviceId: "ios-test-s8"),
            credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"),
            wire: wire
        )
        try await conn.open(timeout: 2)
        return conn
    }

    func testRemoteQuotaParsesAllProvidersSortsClampsAndFormatsCountdowns() async throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let in2h15m = (now.timeIntervalSince1970 + 2 * 3600 + 15 * 60) * 1000
        let in3d4h = (now.timeIntervalSince1970 + (3 * 24 + 4) * 3600) * 1000

        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            guard event == "quota:get" else { return [["success": true]] }
            return [[
                "success": true,
                "cachedAt": now.timeIntervalSince1970 * 1000,
                "providers": [
                    "grok": ["provider": "grok", "status": "unavailable", "error": "Not signed in to Grok CLI"],
                    "kimi": ["provider": "kimi", "status": "error", "error": "HTTP 401"],
                    "codex": [
                        "provider": "codex",
                        "status": "ok",
                        "session": ["usedPercent": 115.0, "windowMinutes": 300, "resetsAt": in2h15m],
                        "weekly": ["usedPercent": -4.0, "windowMinutes": 10080, "resetsAt": in3d4h],
                    ],
                    "claude": [
                        "provider": "claude",
                        "status": "ok",
                        "session": ["usedPercent": 42.5, "windowMinutes": 300, "resetsAt": in2h15m],
                        "weekly": ["usedPercent": 68.0, "windowMinutes": 10080, "resetsAt": in3d4h],
                    ],
                ],
            ]]
        }

        // Disconnected quota fetch fails with `.notConnected`.
        let disconnectedQuota = RemoteQuota(connection: { nil })
        do {
            _ = try await disconnectedQuota.fetch()
            XCTFail("Expected .notConnected")
        } catch let err as RemoteQuota.QuotaError {
            XCTAssertEqual(err, .notConnected)
        }

        let conn = try await makeAdmittedConnection(wire: wire)
        defer { conn.close() }

        let quota = RemoteQuota(connection: { conn })
        let snap = try await quota.fetch()
        XCTAssertEqual(snap.providers.map(\.provider), ["claude", "codex", "kimi", "grok"], "canonical provider order")

        let claude = try XCTUnwrap(snap.providers.first { $0.provider == "claude" })
        XCTAssertEqual(claude.status, .ok)
        XCTAssertEqual(claude.displayName, "Claude Code")
        XCTAssertEqual(claude.session?.usedPercent, 42.5)
        XCTAssertEqual(claude.session?.remainingPercent, 57.5)
        XCTAssertEqual(claude.session?.resetCountdown(now: now), "2h 15m")
        XCTAssertEqual(claude.weekly?.resetCountdown(now: now), "3d 4h")

        let codex = try XCTUnwrap(snap.providers.first { $0.provider == "codex" })
        XCTAssertEqual(codex.session?.usedPercent, 100.0, "usedPercent clamped at 100")
        XCTAssertEqual(codex.weekly?.usedPercent, 0.0, "usedPercent clamped at 0")

        let kimi = try XCTUnwrap(snap.providers.first { $0.provider == "kimi" })
        XCTAssertEqual(kimi.status, .error)
        XCTAssertEqual(kimi.error, "HTTP 401")

        let grok = try XCTUnwrap(snap.providers.first { $0.provider == "grok" })
        XCTAssertEqual(grok.status, .unavailable)

        // Countdown edge cases: < 1m, minutes only, and past timestamps.
        let soon = RemoteQuota.Window(usedPercent: 10, windowMinutes: 300, resetsAt: (now.timeIntervalSince1970 + 30) * 1000)
        XCTAssertEqual(soon.resetCountdown(now: now), "< 1m")
        let minsOnly = RemoteQuota.Window(usedPercent: 10, windowMinutes: 300, resetsAt: (now.timeIntervalSince1970 + 45 * 60) * 1000)
        XCTAssertEqual(minsOnly.resetCountdown(now: now), "45m")
        let past = RemoteQuota.Window(usedPercent: 10, windowMinutes: 300, resetsAt: (now.timeIntervalSince1970 - 60) * 1000)
        XCTAssertNil(past.resetCountdown(now: now))
    }

    func testHostConnectionCapturesHandshakeServerInfoAndHostControlsWork() async throws {
        let wire = FakeWire()
        wire.onEmit = { event, _ in
            if event == "device:clientReady" {
                wire.deliver("serverInfo", [[
                    "version": "1.9.4",
                    "platform": "darwin",
                    "daemonMode": true,
                    "remoteAvailable": true,
                    "artifactEnabled": false,
                    "canSelfUpdate": true,
                    "updateAvailable": "1.9.5",
                    "mcpClients": ["claude", "codex"],
                ]])
                wire.deliver("device:approved", [])
                wire.deliver("terminal:ready", [])
            }
        }
        wire.ackReply = { event, items in
            if event == "setArtifactEnabled" {
                let enabled = (items.first as? [String: Any])?["enabled"] as? Bool ?? false
                return [["success": true, "enabled": enabled]]
            }
            return [["success": true]]
        }

        let conn = try await makeAdmittedConnection(wire: wire)
        defer { conn.close() }

        let info = try XCTUnwrap(conn.lastServerInfo, "serverInfo captured during handshake before terminal:ready")
        XCTAssertEqual(info.version, "1.9.4")
        XCTAssertEqual(info.platformLabel, "macOS")
        XCTAssertTrue(info.daemonMode)
        XCTAssertFalse(info.artifactEnabled)
        XCTAssertEqual(info.updateAvailable, "1.9.5")
        XCTAssertEqual(info.mcpClients, ["claude", "codex"])

        let enabled = try await TerminalSession.setArtifactEnabled(on: conn, enabled: true)
        XCTAssertTrue(enabled)

        try TerminalSession.requestHostRestart(on: conn)
        XCTAssertEqual(wire.emitted("requestRestart").count, 1)
    }
}
