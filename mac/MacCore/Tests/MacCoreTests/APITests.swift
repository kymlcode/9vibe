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
         "screenRecording":true,"accessibility":false,"somethingNew":[1,2]}
        """#)
        let s = try await api.state()
        XCTAssertEqual(s.tunnelUrl, "https://9vibe.cc")
        XCTAssertEqual(s.oneTimeKey, "ABCDEFGHJK")
        XCTAssertEqual(s.accessibility, false)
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

    func testTheClientOnlyEverTalksToLoopback() {
        XCTAssertEqual(api.base.host, "127.0.0.1")
        XCTAssertEqual(HostAPI(port: 4444).base.absoluteString, "http://127.0.0.1:4444")
    }
}
