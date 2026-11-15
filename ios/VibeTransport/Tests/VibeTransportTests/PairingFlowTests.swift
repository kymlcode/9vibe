import CryptoKit
import Foundation
import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

final class PairingFlowTests: XCTestCase {
    /// A host identity as the host would generate it: raw 32-byte public keys, base64.
    struct Identity {
        let keys: HostKeys
        /// The check at the end of a code minted for this host with this pairing tail.
        func fp2(_ tail: String = "XY") -> String { HostFingerprint.pairingCheck(tail: tail, ed25519PublicKey: keys.ed25519, x25519PublicKey: keys.x25519)! }
        init() {
            keys = HostKeys(ed25519: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
                            x25519: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
        }
    }

    static let head = "sk-abcd1234-qrstuvwx"

    func answer(_ keys: HostKeys?, url: String = "http://192.168.1.5:2308", head: String = head, tempKey: String? = "ABCDEF") -> Data {
        var o: [String: Any] = ["tunnelUrl": url, "apiKey": head, "localIp": NSNull()]
        if let tempKey { o["tempKey"] = tempKey }
        if let keys { o["hostKeys"] = ["ed": keys.ed25519, "x": keys.x25519] }
        return try! JSONSerialization.data(withJSONObject: o)
    }

    func code(_ id: Identity, tail: String = "XY") -> String { "ABCDEF\(tail)\(id.fp2(tail))" }

    // MARK: the decision

    func testAcceptsTheKeysThatMatchTheFingerprint() async throws {
        let id = Identity()
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys)) }
        let paired = try await PairingFlow.pair(code: code(id), backend: backend)
        XCTAssertEqual(paired.hostKeys, id.keys)
        XCTAssertEqual(paired.apiKeyHead, Self.head)
        XCTAssertEqual(paired.tempKey, "ABCDEF")
        XCTAssertEqual(paired.codeTail, "XY")
        XCTAssertEqual(paired.tunnelURL, URL(string: "http://192.168.1.5:2308"))
    }

    /// The attack this whole feature exists for: a backend that returns ITS OWN keys for the code.
    func testRefusesKeysTheBackendSwappedIn() async throws {
        let real = Identity(), attacker = Identity()
        XCTAssertNotEqual(real.fp2(), attacker.fp2(), "test data: pick identities whose fingerprints differ")
        let backend = FakeBackend.client { _ in (200, self.answer(attacker.keys)) }
        do {
            _ = try await PairingFlow.pair(code: code(real), backend: backend)
            XCTFail("must refuse")
        } catch {
            XCTAssertEqual(error as? PairingError, .fingerprintMismatch)
        }
    }

    /// The fingerprint covers BOTH keys: swapping only one is as visible as swapping both.
    func testAnyOneKeySwappedIsRefused() throws {
        var refused = 0, tries = 0
        for _ in 0..<40 {
            let real = Identity(), other = Identity()
            guard real.fp2() != HostFingerprint.pairingCheck(tail: "XY", ed25519PublicKey: other.keys.ed25519, x25519PublicKey: real.keys.x25519),
                  real.fp2() != HostFingerprint.pairingCheck(tail: "XY", ed25519PublicKey: real.keys.ed25519, x25519PublicKey: other.keys.x25519) else { continue }
            tries += 1
            let input = PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: real.fp2())
            for swapped in [HostKeys(ed25519: other.keys.ed25519, x25519: real.keys.x25519), HostKeys(ed25519: real.keys.ed25519, x25519: other.keys.x25519)] {
                let resolved = ResolvedHost(tunnelURL: URL(string: "https://x.test")!, apiKeyHead: Self.head, tempKey: "ABCDEF", hostKeys: swapped)
                XCTAssertThrowsError(try PairingFlow.verify(input, resolved)) { XCTAssertEqual($0 as? PairingError, .fingerprintMismatch); refused += 1 }
            }
        }
        XCTAssertGreaterThan(tries, 30)
        XCTAssertEqual(refused, tries * 2)
    }

    /// A code whose last two characters are the OLD unkeyed fingerprint is refused even with the genuine keys. This is what
    /// separates "compares the keyed check" from anything else: the keys and the code are well formed, only the check is old-style.
    func testACodeMintedTheOldUnkeyedWayIsRefusedEvenWithTheGenuineKeys() throws {
        var tested = 0
        for _ in 0..<40 where tested < 12 {
            let id = Identity()
            let oldStyle = HostFingerprint.fp2(ed25519PublicKey: id.keys.ed25519, x25519PublicKey: id.keys.x25519)
            guard oldStyle != id.fp2() else { continue }       // skip the 1-in-1024 coincidence
            tested += 1
            let resolved = ResolvedHost(tunnelURL: URL(string: "https://x.test")!, apiKeyHead: Self.head, tempKey: "ABCDEF", hostKeys: id.keys)
            XCTAssertThrowsError(try PairingFlow.verify(PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: oldStyle), resolved)) {
                XCTAssertEqual($0 as? PairingError, .fingerprintMismatch)
            }
            XCTAssertNoThrow(try PairingFlow.verify(PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: id.fp2()), resolved), "control: new-style code accepted")
        }
        XCTAssertEqual(tested, 12)
    }

    func testAnOldHostCodeWithoutFingerprintIsRefusedBeforeAnyRequest() async throws {
        let id = Identity()
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys)) }
        do { _ = try await PairingFlow.pair(code: "ABCDEFXY", backend: backend); XCTFail() }
        catch { XCTAssertEqual(error as? PairingError, .missingFingerprint) }
        do { _ = try await PairingFlow.pair(code: "https://9vibe.cc/login?k=ABCDEF", backend: backend); XCTFail() }
        catch { XCTAssertEqual(error as? PairingError, .notACode) }
        do { _ = try await PairingFlow.pair(code: "nonsense", backend: backend); XCTFail() }
        catch { XCTAssertEqual(error as? PairingError, .notACode) }
        XCTAssertTrue(FakeBackend.requests.isEmpty, "nothing was sent to the backend")
    }

    func testMissingOrMalformedKeysAreRefused() async throws {
        let id = Identity()
        for keys in [nil, HostKeys(ed25519: "AAAA", x25519: "AAAA"), HostKeys(ed25519: id.keys.ed25519, x25519: "")] {
            let backend = FakeBackend.client { _ in (200, self.answer(keys)) }
            do { _ = try await PairingFlow.pair(code: code(id), backend: backend); XCTFail() }
            catch { XCTAssertEqual(error as? PairingError, .hostKeysMissing) }
        }
    }

    func testAnAnswerForAnotherComputerIsRefused() async throws {
        let id = Identity()
        for (head, temp) in [("sk-abcd1234-qrstuvwx-mnpqrstu", "ABCDEF"), ("garbage", "ABCDEF"), (Self.head, "ZZZZZZ")] {
            let backend = FakeBackend.client { _ in (200, self.answer(id.keys, head: head, tempKey: temp)) }
            do { _ = try await PairingFlow.pair(code: code(id), backend: backend); XCTFail(head) }
            catch { XCTAssertEqual(error as? PairingError, .wrongComputer, head) }
        }
    }

    func testTheRequestCarriesTheTempKeyAndNothingElse() async throws {
        let id = Identity()
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys)) }
        _ = try await PairingFlow.pair(code: code(id, tail: "QZ").lowercased(), backend: backend)
        let req = try XCTUnwrap(FakeBackend.requests.first)
        XCTAssertEqual(req.url?.path, "/api/connect")
        XCTAssertEqual(req.httpMethod, "POST")
        let sent = String(decoding: try XCTUnwrap(req.httpBodyStream.map(readAll) ?? req.httpBody), as: UTF8.self)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: String], ["token": "ABCDEF"])
        XCTAssertFalse(sent.contains("QZ"), "the tail never leaves the phone")
    }

    func testLaterLoginsMustPresentTheSamePinnedKeys() throws {
        let a = Identity(), b = Identity()
        let r = { (k: HostKeys?) in ResolvedHost(tunnelURL: URL(string: "https://x.test")!, apiKeyHead: Self.head, tempKey: nil, hostKeys: k) }
        XCTAssertNoThrow(try PairingFlow.confirmPinned(r(a.keys), pinned: a.keys))
        XCTAssertThrowsError(try PairingFlow.confirmPinned(r(b.keys), pinned: a.keys)) { XCTAssertEqual($0 as? PairingError, .fingerprintMismatch) }
        XCTAssertThrowsError(try PairingFlow.confirmPinned(r(nil), pinned: a.keys)) { XCTAssertEqual($0 as? PairingError, .hostKeysMissing) }
    }

    // MARK: the backend client

    func testBackendStatusCodesMapToErrors() async throws {
        let cases: [(Int, String, BackendError)] = [
            (401, "Invalid or expired temp key", .invalidCode), (410, "Temp key expired", .expiredCode),
            (404, "Session not found or expired", .noSession), (429, "Too many failed attempts", .tooManyAttempts),
            (503, "agent-offline", .hostOffline), (503, "Server not ready. Please wait...", .notReady), (500, "boom", .badReply("HTTP 500")),
        ]
        for (status, message, expected) in cases {
            let backend = FakeBackend.client { _ in (status, try! JSONSerialization.data(withJSONObject: ["error": message])) }
            do { _ = try await backend.resolve(tempKey: "ABCDEF"); XCTFail("\(status)") }
            catch { XCTAssertEqual(error as? BackendError, expected, "\(status) \(message)") }
        }
    }

    func testRegisteredComputerWithoutAddressIsNotReady() async throws {
        // What the real /api/connect answers before the host has published an address (the in-memory stand-in said 503).
        let body: [String: Any?] = ["tunnelUrl": nil, "apiKey": Self.head, "tempKey": nil, "localIp": nil, "hostKeys": nil]
        let backend = FakeBackend.client { _ in (200, try! JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() })) }
        do { _ = try await backend.resolve(apiKeyHead: Self.head); XCTFail() }
        catch { XCTAssertEqual(error as? BackendError, .notReady) }
    }

    func testNoAnswerIsUnreachable() async throws {
        let backend = FakeBackend.client { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await backend.resolve(apiKeyHead: Self.head); XCTFail() }
        catch { guard case .unreachable = error as? BackendError else { return XCTFail("\(error)") } }
    }

    func testOnlySafeAddressesAreAccepted() {
        let ok = ["https://abc.trycloudflare.com", "http://192.168.1.5:2308", "http://10.0.0.2:2308", "http://localhost:2308", "http://127.0.0.1:2399",
                  "http://mac.local:2308", "https://Relay.Example.com/", "http://172.16.0.9"]
        let bad = ["http://example.com", "http://8.8.8.8:2308", "http://172.32.0.1", "ftp://192.168.1.5", "file:///etc/passwd", "javascript:alert(1)",
                   "https://user:pw@x.test", "https://x.test/path", "https://x.test?x=1", "https://", "", "not a url", "wss://x.test"]
        for s in ok { XCTAssertNotNil(BackendClient.acceptableAddress(s), s) }
        for s in bad { XCTAssertNil(BackendClient.acceptableAddress(s), s) }
        XCTAssertEqual(BackendClient.acceptableAddress("https://Relay.Example.com/")?.absoluteString, "https://relay.example.com")
    }

    func testAnAddressTheBackendMakesUpIsRefused() async throws {
        let id = Identity()
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys, url: "http://evil.example.com")) }
        do { _ = try await PairingFlow.pair(code: code(id), backend: backend); XCTFail() }
        catch { XCTAssertEqual(error as? PairingError, .backend(.badReply("unusable address"))) }
    }

    private func readAll(_ stream: InputStream) -> Data {
        stream.open(); defer { stream.close() }
        var data = Data(), buf = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        return data
    }
}
