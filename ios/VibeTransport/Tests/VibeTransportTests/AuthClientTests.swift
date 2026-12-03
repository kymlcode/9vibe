import CryptoKit
import Foundation
import XCTest
@testable import VibeTransport

final class AuthClientTests: XCTestCase {

    // MARK: PKCE & Apple Nonce

    func testPKCES256MatchesRFC7636Vector() {
        // RFC 7636 Appendix B test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        let pkce = AuthPKCE(codeVerifier: verifier, state: "state-12345678")
        XCTAssertEqual(pkce.codeChallenge, expectedChallenge)
        XCTAssertEqual(AuthPKCE.s256Challenge(for: verifier), expectedChallenge)
    }

    func testAppleNonceSHA256HexMatches() {
        let nonce = AuthAppleNonce.generate()
        XCTAssertGreaterThanOrEqual(nonce.raw.count, 32)
        XCTAssertEqual(nonce.sha256Hex.count, 64)
        let recomputed = SHA256.hash(data: Data(nonce.raw.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(nonce.sha256Hex, recomputed)
    }

    // MARK: Offline CryptoKit Ed25519 Entitlement Verification

    func testEntitlementVerifierAcceptsValidAndRejectsTamperedOrExpiredTokens() throws {
        let privKey = Curve25519.Signing.PrivateKey()
        let pubB64 = privKey.publicKey.rawRepresentation.base64EncodedString()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        func makeToken(payload: [String: Any], signingKey: Curve25519.Signing.PrivateKey = privKey) throws -> String {
            let header = ["alg": "EdDSA", "typ": "JWT", "kid": "v1"]
            let hStr = AuthPKCE.base64URLEncode(try JSONSerialization.data(withJSONObject: header))
            let pStr = AuthPKCE.base64URLEncode(try JSONSerialization.data(withJSONObject: payload))
            let input = Data("\(hStr).\(pStr)".utf8)
            let sig = try signingKey.signature(for: input)
            return "\(hStr).\(pStr).\(AuthPKCE.base64URLEncode(sig))"
        }

        let validPayload: [String: Any] = [
            "iss": "https://9vibe.cc",
            "aud": "9vibe-entitlement",
            "typ": "entitlement",
            "sub": "user-123",
            "tier": "pro",
            "status": "trialing",
            "provider": "creem",
            "planId": "pro_monthly",
            "autoRenew": true,
            "isEntitled": true,
            "trialEligible": false,
            "trialEndsAt": Int64(1_760_259_200_000),
            "currentPeriodEnd": Int64(1_760_259_200_000),
            "iat": Int64(1_760_000_000),
            "exp": Int64(1_760_086_400),
        ]
        let token = try makeToken(payload: validPayload)

        let claims = EntitlementVerifier.verify(
            token: token,
            publicKeyBase64: pubB64,
            expectedIssuer: "https://9vibe.cc",
            expectedUserId: "user-123",
            now: now
        )
        XCTAssertNotNil(claims)
        XCTAssertEqual(claims?.tier, "pro")
        XCTAssertEqual(claims?.status, "trialing")
        XCTAssertEqual(claims?.provider, "creem")
        XCTAssertEqual(claims?.isEntitled, true)
        XCTAssertEqual(claims?.trialEligible, false)

        // Wrong user id rejected
        XCTAssertNil(EntitlementVerifier.verify(
            token: token, publicKeyBase64: pubB64, expectedIssuer: "https://9vibe.cc", expectedUserId: "other-user", now: now
        ))

        // Expired token rejected
        XCTAssertNil(EntitlementVerifier.verify(
            token: token, publicKeyBase64: pubB64, expectedIssuer: "https://9vibe.cc", expectedUserId: "user-123",
            now: Date(timeIntervalSince1970: 1_760_086_500)
        ))

        // Wrong signing key rejected
        let attackerKey = Curve25519.Signing.PrivateKey()
        let forged = try makeToken(payload: validPayload, signingKey: attackerKey)
        XCTAssertNil(EntitlementVerifier.verify(
            token: forged, publicKeyBase64: pubB64, expectedIssuer: "https://9vibe.cc", expectedUserId: "user-123", now: now
        ))
    }

    // MARK: End-to-end Swift <-> Real Node Backend Auth Tests

    @MainActor
    func testSwiftAuthManagerEndToEndAgainstNodeBackend() async throws {
        #if os(macOS)
        // Locate repo root from this test file so this test runs cleanly via `swift test`.
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent() // VibeTransportTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // VibeTransport
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // 9vibe
        let backendEntry = repoRoot.appendingPathComponent("backend/createBackend.js")
        guard FileManager.default.fileExists(atPath: backendEntry.path) else {
            throw XCTSkip("backend/createBackend.js not found")
        }

        // Start an ephemeral in-memory Node backend with AUTH_DEV_EXPOSE_OTP=1 so Swift verifies real wire interop.
        let script = """
        import { createBackend } from \(JSON.stringify(backendEntry.path));
        const b = createBackend({
          dbFile: ":memory:",
          env: {
            AUTH_ISSUER: "https://9vibe.cc",
            AUTH_DEV_EXPOSE_OTP: "1",
            GOOGLE_CLIENT_ID: "test-google-cid",
            GOOGLE_CLIENT_SECRET: "test-google-csec",
          },
        });
        const port = await b.listen(0, "127.0.0.1");
        console.log(JSON.stringify({ port }));
        process.on("SIGTERM", async () => { await b.close(); process.exit(0); });
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["node", "--input-type=module", "-e", script]
        let stdoutPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = Pipe()
        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
        }

        // Read first JSON line with the bound port
        var lineData = Data()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let chunk = stdoutPipe.fileHandleForReading.availableData
            if !chunk.isEmpty {
                lineData.append(chunk)
                if lineData.contains(UInt8(ascii: "\n")) { break }
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let lineStr = String(data: lineData, encoding: .utf8)?.split(separator: "\n").first.map(String.init) ?? ""
        let info = try JSONSerialization.jsonObject(with: Data(lineStr.utf8)) as? [String: Any]
        guard let port = info?["port"] as? Int else {
            XCTFail("Failed to start ephemeral Node auth backend: \(lineStr)")
            return
        }

        let baseURL = URL(string: "http://127.0.0.1:\(port)")!
        let storage = InMemoryAuthSecretStorage()
        let manager = AuthManager(
            client: AuthClient(baseURL: baseURL),
            storage: storage,
            deviceId: { "swift-test-dev-1" },
            platform: "mac",
            deviceName: { "Test Mac" }
        )

        var transitions: [(String?, String?)] = []
        manager.onAccountChange = { prev, next in transitions.append((prev, next)) }

        await manager.loadProviders()
        XCTAssertEqual(manager.providersInfo?.providers.emailOtp, true)
        XCTAssertEqual(manager.providersInfo?.providers.google, true)
        XCTAssertEqual(manager.providersInfo?.requireSubscription, false)

        // 0. Pre-mint direct Google OAuth URL with loopback redirect URI via POST /api/auth/oauth/google/start + poll pending
        let (googleURL, googlePKCE) = try await manager.prepareOAuthLoginAsync(
            provider: .google,
            redirectURI: "http://127.0.0.1:49201/callback"
        )
        XCTAssertEqual(googleURL.host, "accounts.google.com")
        let pollPending = try await manager.client.pollOAuthStatus(
            clientState: googlePKCE.state,
            codeVerifier: googlePKCE.codeVerifier
        )
        XCTAssertEqual(pollPending.status, "pending")
        let polled = try await manager.pollPendingOAuthOnce()
        XCTAssertFalse(polled)
        manager.clearPendingOAuth()

        // 1. Start + verify Email OTP
        let started = try await manager.startEmailOTP(email: "swift@example.com")
        let devCode = try XCTUnwrap(started.devCode)
        try await manager.verifyEmailOTP(email: "swift@example.com", code: devCode)

        XCTAssertTrue(manager.isSignedIn)
        XCTAssertEqual(manager.user?.email, "swift@example.com")
        XCTAssertEqual(manager.identities.map(\.provider), [.emailOTP])
        XCTAssertEqual(manager.entitlement?.trialEligible, true)
        XCTAssertEqual(manager.entitlement?.isEntitled, false)

        // 2. Offline CryptoKit verification of backend-issued Ed25519 entitlementToken
        let verifiedClaims = try XCTUnwrap(manager.verifiedEntitlement)
        XCTAssertEqual(verifiedClaims.sub, manager.user?.id)
        XCTAssertEqual(verifiedClaims.trialEligible, true)
        XCTAssertEqual(verifiedClaims.status, "none")

        // 3. Persistence reload across app restart
        let reloaded = AuthManager(
            client: AuthClient(baseURL: baseURL),
            storage: storage,
            deviceId: { "swift-test-dev-1" },
            platform: "mac"
        )
        XCTAssertTrue(reloaded.isSignedIn)
        XCTAssertEqual(reloaded.user?.id, manager.user?.id)
        XCTAssertNotNil(reloaded.verifiedEntitlement)

        // 4. Update display name, list sessions, bind host
        try await manager.updateDisplayName("Swift Tester")
        XCTAssertEqual(manager.user?.displayName, "Swift Tester")

        try await manager.refreshSessions()
        XCTAssertEqual(manager.sessions.count, 1)
        XCTAssertEqual(manager.sessions.first?.current, true)

        await manager.linkHost(apiKeyHead: "sk-12345678-abcdefgh", label: "Work Mac")
        XCTAssertEqual(manager.hosts.count, 1)
        XCTAssertEqual(manager.hosts.first?.label, "Work Mac")

        // 5. Account deletion wipes server & local state cleanly
        try await manager.deleteAccount()
        XCTAssertFalse(manager.isSignedIn)
        XCTAssertNil(manager.user)
        XCTAssertNil(try storage.get(AuthManager.defaultStorageAccount))
        XCTAssertEqual(transitions.count, 2)
        XCTAssertNil(transitions[0].0)
        XCTAssertNotNil(transitions[0].1)
        XCTAssertNil(transitions[1].1)
        #else
        throw XCTSkip("Subprocess Node test runs on macOS host")
        #endif
    }
}

private enum JSON {
    static func stringify(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        let arr = String(data: data, encoding: .utf8)!
        return String(arr.dropFirst().dropLast())
    }
}
