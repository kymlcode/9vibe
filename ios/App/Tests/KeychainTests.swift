import Security
import XCTest
@testable import VibeApp

/// The REAL Keychain (the other tests use the in-memory store). Uses its own service name and removes everything it adds.
final class KeychainTests: XCTestCase {
    private var service = ""
    private var store: KeychainSecretStore!

    override func setUp() {
        service = "cc.9vibe.ios.tests.\(UUID().uuidString)"
        store = KeychainSecretStore(service: service)
    }

    override func tearDown() {
        let wipe: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(wipe as CFDictionary)
    }

    func testRoundTripUpdateAndRemove() throws {
        XCTAssertNil(try store.get("tail.a"))
        try store.set("first", for: "tail.a")
        XCTAssertEqual(try store.get("tail.a"), "first")
        try store.set("second", for: "tail.a")                     // update in place, not a duplicate
        XCTAssertEqual(try store.get("tail.a"), "second")
        try store.set("other", for: "tail.b")
        XCTAssertEqual(try store.get("tail.b"), "other", "accounts are independent")
        try store.remove("tail.a")
        XCTAssertNil(try store.get("tail.a"))
        XCTAssertEqual(try store.get("tail.b"), "other")
        XCTAssertNoThrow(try store.remove("tail.a"), "removing something that is not there is not an error")
    }

    func testValuesKeepUnicodeAndAreNotSharedAcrossServices() throws {
        try store.set("密钥-✓", for: "x")
        XCTAssertEqual(try store.get("x"), "密钥-✓")
        XCTAssertNil(try KeychainSecretStore(service: service + ".other").get("x"), "another service cannot see it")
    }

    func testItemsAreStoredForThisDeviceOnlyAfterFirstUnlock() throws {
        try store.set("v", for: "attr")
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "attr", kSecReturnAttributes as String: true]
        var out: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(q as CFDictionary, &out), errSecSuccess)
        let attrs = out as? [String: Any]
        XCTAssertEqual(attrs?[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
                       "no iCloud sync, not restored onto another phone")
    }
}
