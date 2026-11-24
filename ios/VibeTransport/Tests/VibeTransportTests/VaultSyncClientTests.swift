import Foundation
import VibeProtocol
import XCTest
@testable import VibeTransport

final class VaultSyncClientTests: XCTestCase {
    private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
        static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.unknown))
                return
            }
            do {
                let (res, data) = try handler(request)
                client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
        override func stopLoading() {}
    }

    private func mockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    func testMockPushFetchConflictAndDeleteFlow() async throws {
        let key = SyncVaultKey.generate()
        let baseURL = URL(string: "https://9vibe.invalid")!
        let client = VaultSyncClient(baseURL: baseURL, session: mockSession(), nowMs: { 1_760_000_000_000 })

        // 1. Empty GET
        MockURLProtocol.handler = { req in
            XCTAssertEqual(req.httpMethod, "GET")
            XCTAssertEqual(req.value(forHTTPHeaderField: SyncVaultKey.pubHeader), key.publicKeyBase64)
            XCTAssertNotNil(req.value(forHTTPHeaderField: SyncVaultKey.sigHeader))
            let body = Data(#"{"exists":false,"vaultId":"\#(key.vaultId)","revision":0}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let empty = try await client.fetch(using: key)
        XCTAssertFalse(empty.exists)
        XCTAssertEqual(empty.revision, 0)

        // 2. Push -> 409 conflict with encrypted server bundle
        let remotePlain = Data(#"{"entries":{"sk-a":{"note":"remote"}}}"#.utf8)
        let remoteCt = try key.seal(remotePlain)
        MockURLProtocol.handler = { req in
            XCTAssertEqual(req.httpMethod, "PUT")
            let body = Data(#"{"error":"conflict","exists":true,"revision":2,"ciphertext":"\#(remoteCt)","updatedAt":9999}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!, body)
        }
        let outcome = try await client.push(plaintext: Data("{\"local\":1}".utf8), baseRevision: 0, using: key)
        XCTAssertEqual(outcome, .conflict(revision: 2, plaintext: remotePlain, updatedAt: 9999))

        // 3. Push with baseRevision 2 -> 200 saved rev 3
        MockURLProtocol.handler = { req in
            let body = Data(#"{"vaultId":"\#(key.vaultId)","revision":3,"updatedAt":10001}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let saved = try await client.push(plaintext: remotePlain, baseRevision: 2, using: key)
        XCTAssertEqual(saved, .saved(revision: 3, updatedAt: 10001))

        // 4. Delete
        MockURLProtocol.handler = { req in
            XCTAssertEqual(req.httpMethod, "DELETE")
            let body = Data(#"{"deleted":true,"vaultId":"\#(key.vaultId)"}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let deleted = try await client.delete(using: key)
        XCTAssertTrue(deleted)
    }

    /// Live Swift <-> Node backend interop test: verifies Swift CryptoKit Ed25519 signatures and AES-GCM ciphertext
    /// against the REAL self-hosted SQLite backend when `VIBE_BACKEND_URL` is provided.
    func testLiveBackendVaultRoundTripAndConflict() async throws {
        guard let urlText = ProcessInfo.processInfo.environment["VIBE_BACKEND_URL"],
              let url = URL(string: urlText) else {
            throw XCTSkip("Live backend test skipped offline (set VIBE_BACKEND_URL via run-with-host.mjs --backend)")
        }
        let key = SyncVaultKey.generate()
        let client = VaultSyncClient(baseURL: url)

        let empty = try await client.fetch(using: key)
        XCTAssertFalse(empty.exists)
        XCTAssertEqual(empty.vaultId, key.vaultId)

        let payload1 = Data(#"{"v":1,"note":"Swift->Node Ed25519 + AES-GCM live"}"#.utf8)
        let push1 = try await client.push(plaintext: payload1, baseRevision: 0, using: key)
        guard case .saved(let rev1, _) = push1 else { return XCTFail("expected .saved, got \(push1)") }
        XCTAssertEqual(rev1, 1)

        let fetched = try await client.fetch(using: key)
        XCTAssertTrue(fetched.exists)
        XCTAssertEqual(fetched.revision, 1)
        XCTAssertEqual(fetched.plaintext, payload1)

        // Stale baseRevision 0 returns .conflict with decrypted payload1.
        let payload2 = Data(#"{"v":2,"note":"Updated"}"#.utf8)
        let conflict = try await client.push(plaintext: payload2, baseRevision: 0, using: key)
        guard case .conflict(let conflictRev, let conflictPlain, _) = conflict else {
            return XCTFail("expected .conflict, got \(conflict)")
        }
        XCTAssertEqual(conflictRev, 1)
        XCTAssertEqual(conflictPlain, payload1)

        // Resolving with rev 1 saves rev 2.
        let push2 = try await client.push(plaintext: payload2, baseRevision: 1, using: key)
        guard case .saved(let rev2, _) = push2 else { return XCTFail("expected .saved, got \(push2)") }
        XCTAssertEqual(rev2, 2)

        // Clean up.
        let deleted = try await client.delete(using: key)
        XCTAssertTrue(deleted)
        let afterDelete = try await client.fetch(using: key)
        XCTAssertFalse(afterDelete.exists)
    }
}
