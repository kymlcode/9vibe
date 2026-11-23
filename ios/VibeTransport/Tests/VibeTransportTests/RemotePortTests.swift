import VibeTransportTesting
import XCTest
@testable import VibeTransport

@MainActor
final class RemotePortTests: XCTestCase {
    private func admittedConnection(_ wire: FakeWire) async throws -> HostConnection {
        let ep = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)
        let creds = Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu")
        let conn = HostConnection(endpoint: ep, identity: DeviceIdentity(deviceId: "ios-test"), credentials: creds, wire: wire)
        try await conn.open(timeout: 2)
        return conn
    }

    func testPortAndPathValidationAndCustomURLRoundTrip() {
        XCTAssertTrue(RemotePort.isValidPort(3000))
        XCTAssertTrue(RemotePort.isValidPort(1024))
        XCTAssertTrue(RemotePort.isValidPort(65535))
        XCTAssertFalse(RemotePort.isValidPort(80))
        XCTAssertFalse(RemotePort.isValidPort(1023))
        XCTAssertFalse(RemotePort.isValidPort(65536))

        XCTAssertEqual(RemotePort.normalizePath(nil), "/")
        XCTAssertEqual(RemotePort.normalizePath(""), "/")
        XCTAssertEqual(RemotePort.normalizePath("api/v1"), "/api/v1")
        XCTAssertEqual(RemotePort.normalizePath("//evil.com/x"), "/evil.com/x")
        XCTAssertEqual(RemotePort.normalizePath("/a\r\nb"), "/ab")

        let url = RemotePort.customURL(port: 5173, path: "/dash?tab=1")!
        XCTAssertEqual(url.absoluteString, "vibe-port://port-5173/dash?tab=1")
        let parsed = RemotePort.parseCustomURL(url)
        XCTAssertEqual(parsed?.port, 5173)
        XCTAssertEqual(parsed?.path, "/dash?tab=1")

        // External / invalid URLs must never parse.
        XCTAssertNil(RemotePort.parseCustomURL(URL(string: "https://example.com/")!))
        XCTAssertNil(RemotePort.parseCustomURL(URL(string: "vibe-port://port-80/")!))
        XCTAssertNil(RemotePort.parseCustomURL(URL(string: "vibe-port://evil.com/")!))
    }

    func testListAllowFetchAndBlockedRedirectOverWire() async throws {
        let wire = FakeWire.admitting()
        var allowed = [3000]
        wire.ackReply = { event, items in
            let body = items.first as? [String: Any] ?? [:]
            switch event {
            case "port:list":
                return [[
                    "ok": true,
                    "ports": allowed,
                    "statuses": allowed.map { ["port": $0, "listening": $0 == 3000] },
                    "hostPort": 2308,
                ]]
            case "port:allow":
                if let p = body["port"] as? Int, !allowed.contains(p) { allowed.append(p); allowed.sort() }
                return [["ok": true, "ports": allowed]]
            case "port:disallow":
                if let p = body["port"] as? Int { allowed.removeAll { $0 == p } }
                return [["ok": true, "ports": allowed]]
            case "port:fetch":
                let path = body["path"] as? String ?? "/"
                if path == "/blocked" {
                    return [["ok": false, "blocked": true, "error": "Off-machine redirect blocked"]]
                }
                return [[
                    "ok": true,
                    "status": 200,
                    "statusText": "OK",
                    "headers": ["content-type": "text/html"],
                    "contentType": "text/html",
                    "bodyBase64": Data("<h1>Hi</h1>".utf8).base64EncodedString(),
                ]]
            default:
                return [["ok": true]]
            }
        }

        let conn = try await admittedConnection(wire)
        let ports = RemotePort(connection: { conn })

        let list = try await ports.list()
        XCTAssertEqual(list.allowed, [3000])
        XCTAssertEqual(list.statuses, [.init(port: 3000, listening: true)])
        XCTAssertEqual(list.hostPort, 2308)

        let afterAllow = try await ports.allow(port: 5173)
        XCTAssertEqual(afterAllow, [3000, 5173])

        let res = try await ports.fetch(port: 3000, path: "/")
        XCTAssertEqual(res.status, 200)
        XCTAssertEqual(res.contentType, "text/html")
        XCTAssertEqual(String(decoding: res.body, as: UTF8.self), "<h1>Hi</h1>")

        do {
            _ = try await ports.fetch(port: 3000, path: "/blocked")
            XCTFail("Expected blockedRedirect error")
        } catch let err as RemotePort.PortError {
            XCTAssertEqual(err, .blockedRedirect("Off-machine redirect blocked"))
        }

        let afterDisallow = try await ports.disallow(port: 5173)
        XCTAssertEqual(afterDisallow, [3000])
    }
}
