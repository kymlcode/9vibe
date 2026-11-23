import VibeTransportTesting
import XCTest
@testable import VibeTransport

@MainActor
final class RemoteWorkspaceSyncTests: XCTestCase {
    private func admittedConnection(_ wire: FakeWire) async throws -> HostConnection {
        let ep = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)
        let creds = Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu")
        let conn = HostConnection(endpoint: ep, identity: DeviceIdentity(deviceId: "ios-test"), credentials: creds, wire: wire)
        try await conn.open(timeout: 2)
        return conn
    }

    func testFetchPushAndParseLiveUpdateOverWire() async throws {
        let wire = FakeWire.admitting()
        var storedDoc: [String: Any]? = nil
        var rev = 0

        wire.ackReply = { event, items in
            let body = items.first as? [String: Any] ?? [:]
            switch event {
            case "workspace:get":
                return [[
                    "ok": true,
                    "exists": storedDoc != nil,
                    "revision": rev,
                    "doc": storedDoc as Any,
                ]]
            case "workspace:set":
                guard var doc = body["doc"] as? [String: Any] else {
                    return [["ok": false, "error": "missing doc"]]
                }
                rev += 1
                doc["revision"] = rev
                storedDoc = doc
                return [[
                    "ok": true,
                    "changed": true,
                    "merged": false,
                    "revision": rev,
                    "doc": doc,
                ]]
            default:
                return [["ok": true]]
            }
        }

        let conn = try await admittedConnection(wire)
        let sync = RemoteWorkspaceSync(connection: { conn })

        let initial = try await sync.fetch()
        XCTAssertFalse(initial.exists)
        XCTAssertEqual(initial.revision, 0)
        XCTAssertNil(initial.docData)

        let docData = Data(#"{"layoutUpdatedAt":1000,"schemaVersion":1,"workspace":{"blocks":[],"mode":"tabs","version":1,"windows":[]}}"#.utf8)
        let pushed = try await sync.push(docData: docData, baseRevision: 0)
        XCTAssertTrue(pushed.changed)
        XCTAssertEqual(pushed.revision, 1)

        let after = try await sync.fetch()
        XCTAssertTrue(after.exists)
        XCTAssertEqual(after.revision, 1)
        XCTAssertNotNil(after.docData)

        // Live broadcast parsing
        let live = RemoteWorkspaceSync.parseUpdate([[
            "revision": 2,
            "originDeviceId": "ipad-2",
            "doc": ["schemaVersion": 1, "revision": 2, "layoutUpdatedAt": 2000],
        ]])
        XCTAssertEqual(live?.revision, 2)
        XCTAssertEqual(live?.originDeviceId, "ipad-2")
        XCTAssertNotNil(live?.docData)
    }
}
