import XCTest
@testable import VibeTransport
import VibeTransportTesting
import VibeProtocol

@MainActor
final class CompanionSessionTests: XCTestCase {
    func testListCarriesCompanionOfAndListsLeaveCompanionsOut() async throws {
        let wire = FakeWire.admitting()
        var created: [String: Any] = [:]
        wire.ackReply = { event, items in
            switch event {
            case "getSessions":
                return [[
                    ["id": "s1", "name": "Chat", "agent": "claude-ui", "companionOf": NSNull()],
                    ["id": "s2", "name": "Terminal", "companionOf": "s1"],
                    ["id": "s3", "name": "Other", "companionOf": ""],
                    ["id": "s4", "name": "Second shell", "companionOf": "s1"],
                ]]
            case "createSession":
                created = items.first as? [String: Any] ?? [:]
                return [["success": true, "sessionId": "s9"]]
            default:
                return [["success": true]]
            }
        }
        let conn = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!),
            identity: DeviceIdentity(deviceId: "ios-test-companion"),
            credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"),
            wire: wire
        )
        try await conn.open(timeout: 2)
        defer { conn.close() }

        let all = try await TerminalSession.list(on: conn)
        XCTAssertEqual(all.map(\.companionOf), [nil, "s1", nil, "s1"])
        XCTAssertEqual(all.withoutCompanions.map(\.id), ["s1", "s3"])
        XCTAssertEqual(all.companionIDs, ["s1": "s2"], "the first companion counts")

        _ = try await TerminalSession.create(on: conn, name: "Terminal", cwd: "/repo", companionOf: "s1")
        XCTAssertEqual(created["companionOf"] as? String, "s1")
        _ = try await TerminalSession.create(on: conn, name: "Plain")
        XCTAssertNil(created["companionOf"], "an ordinary session sends no companionOf")
    }
}
