import XCTest
@testable import VibeApp

final class HostDraftTests: XCTestCase {
    let key = "sk-abcd1234-qrstuvwx-mnpqrstu"
    let goodHostKey = Data(repeating: 7, count: 32).base64EncodedString()

    // MARK: addresses

    func testAddressNormalisation() {
        let cases: [(String, String?)] = [
            ("192.168.1.5:2308", "http://192.168.1.5:2308"),            // LAN: no certificate, so plain http
            ("10.0.0.2", "http://10.0.0.2"),
            ("172.16.4.9:2308", "http://172.16.4.9:2308"),
            ("172.32.4.9", "https://172.32.4.9"),                        // just outside 172.16/12
            ("169.254.1.1", "http://169.254.1.1"),
            ("localhost:2308", "http://localhost:2308"),
            ("mac.local:2308", "http://mac.local:2308"),
            ("relay.9vibe.cc", "https://relay.9vibe.cc"),
            ("relay.9vibe.cc:8443", "https://relay.9vibe.cc:8443"),
            ("https://relay.9vibe.cc/", "https://relay.9vibe.cc"),
            ("  HTTPS://Relay.9vibe.cc  ", "https://relay.9vibe.cc"),
            ("wss://relay.9vibe.cc", "https://relay.9vibe.cc"),
            ("ws://192.168.1.5:2308", "http://192.168.1.5:2308"),
            ("http://[::1]:2308", "http://[::1]:2308"),
            ("", nil), ("   ", nil), ("a b", nil),
            ("ftp://host", nil), ("javascript:alert(1)", nil), ("file:///etc/passwd", nil),
            ("https://user:pw@host", nil), ("https://host/path", nil), ("https://host?x=1", nil), ("https://host#frag", nil),
            ("http://", nil),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(HostDraft.normalizedURL(input)?.absoluteString, expected, "'\(input)'")
        }
    }

    func testLocalHostRecognition() {
        for h in ["localhost", "127.0.0.1", "10.1.2.3", "192.168.0.1", "172.20.0.1", "169.254.0.1", "printer.local"] {
            XCTAssertTrue(HostDraft.isLocalHostName(h), h)
        }
        for h in ["example.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "11.0.0.1", "300.1.1.1", "9vibe.cc"] {
            XCTAssertFalse(HostDraft.isLocalHostName(h), h)
        }
    }

    // MARK: validation

    func testAGoodDraftBecomesAProfileAndASeparateSecret() throws {
        let id = UUID(), now = Date(timeIntervalSince1970: 1_700_000_000)
        let (profile, tail) = try HostDraft(name: "  Studio Mac ", address: "192.168.1.5:2308", key: key, hostKey: goodHostKey)
            .validated(id: id, now: now)
        XCTAssertEqual(profile.id, id)
        XCTAssertEqual(profile.name, "Studio Mac")
        XCTAssertEqual(profile.serverURL.absoluteString, "http://192.168.1.5:2308")
        XCTAssertEqual(profile.apiKeyHead, "sk-abcd1234-qrstuvwx")
        XCTAssertEqual(profile.hostX25519, goodHostKey)
        XCTAssertTrue(profile.isPinned)
        XCTAssertEqual(tail, "mnpqrstu")
        let json = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        XCTAssertFalse(json.contains("mnpqrstu"), "the tail must never be part of what is written to disk")
        XCTAssertFalse(json.contains(key))
    }

    func testNameFallsBackToTheHost() throws {
        XCTAssertEqual(try HostDraft(name: " ", address: "relay.9vibe.cc", key: key).validated().profile.name, "relay.9vibe.cc")
    }

    func testNoHostKeyMeansNotPinned() throws {
        let (profile, _) = try HostDraft(address: "10.0.0.2", key: key, hostKey: "  ").validated()
        XCTAssertNil(profile.hostX25519)
        XCTAssertFalse(profile.isPinned)
    }

    func testProblems() {
        func problem(_ d: HostDraft) -> HostDraft.Problem? { do { _ = try d.validated(); return nil } catch { return error as? HostDraft.Problem } }
        XCTAssertEqual(problem(HostDraft(address: "", key: key)), .badAddress)
        XCTAssertEqual(problem(HostDraft(address: "ftp://x", key: key)), .badAddress)
        XCTAssertEqual(problem(HostDraft(address: "10.0.0.2", key: "nope")), .badKey)
        XCTAssertEqual(problem(HostDraft(address: "10.0.0.2", key: "")), .badKey)
        XCTAssertEqual(problem(HostDraft(address: "10.0.0.2", key: "sk-abcd1234-qrstuvwx")), .keyHasNoTail, "a bare HEAD cannot pair")
        XCTAssertEqual(problem(HostDraft(address: "10.0.0.2", key: key, hostKey: "tooshort")), .badHostKey)
        XCTAssertEqual(problem(HostDraft(address: "10.0.0.2", key: key, hostKey: Data(count: 31).base64EncodedString())), .badHostKey)
        XCTAssertEqual(problem(HostDraft(address: "10.0.0.2", key: key, hostKey: Data(count: 33).base64EncodedString())), .badHostKey)
    }

    func testTheAddressIsCheckedBeforeTheKey() {
        XCTAssertThrowsError(try HostDraft(address: "", key: "").validated()) { XCTAssertEqual($0 as? HostDraft.Problem, .badAddress) }
    }
}
