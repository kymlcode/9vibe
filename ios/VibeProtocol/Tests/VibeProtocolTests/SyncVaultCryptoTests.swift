import CryptoKit
import Foundation
import XCTest
@testable import VibeProtocol

final class SyncVaultCryptoTests: XCTestCase {
    func testGenerateFormatParseAndChecksumValidation() {
        let key = SyncVaultKey.generate()
        XCTAssertTrue(key.formatted.hasPrefix("9VSYNC-"))
        XCTAssertEqual(key.vaultId.count, 32)
        XCTAssertEqual(key.publicKeyData.count, 32)

        let parsed = SyncVaultKey.parse(key.formatted)
        XCTAssertEqual(parsed, key)

        // Lowercase, whitespace, and QR URI wrappers all parse cleanly.
        XCTAssertEqual(SyncVaultKey.parse(key.formatted.lowercased().replacingOccurrences(of: "-", with: " ")), key)
        XCTAssertEqual(SyncVaultKey.parse("vibe9://sync?k=\(key.formatted)"), key)
        XCTAssertEqual(SyncVaultKey.parse("https://9vibe.cc/sync#\(key.formatted)"), key)

        // Mutating any single character breaks the embedded 16-bit checksum.
        var chars = Array(key.formatted)
        let last = chars.count - 1
        chars[last] = chars[last] == "A" ? "B" : "A"
        XCTAssertNil(SyncVaultKey.parse(String(chars)), "checksum catches single-character typo")
        XCTAssertNil(SyncVaultKey.parse("9VSYNC-TOO-SHORT"))
    }

    func testSealAndOpenRoundTripAndRejectTamperingOrWrongKey() throws {
        let keyA = SyncVaultKey.generate()
        let keyB = SyncVaultKey.generate()
        let plain = Data(#"{"hello":"multi-computer workspace","note":"secret"}"#.utf8)

        let ct = try keyA.seal(plain)
        let opened = try keyA.open(ct)
        XCTAssertEqual(opened, plain)

        // Wrong key cannot decrypt.
        XCTAssertThrowsError(try keyB.open(ct))

        // Bit-flipped ciphertext fails GCM authentication.
        var raw = B64.decode(ct)
        raw[raw.count - 1] ^= 0xFF
        XCTAssertThrowsError(try keyA.open(B64.encode(raw)))
    }

    func testSignRequestProducesValidEd25519SignatureMatchingCanonicalFormat() throws {
        let key = SyncVaultKey.generate()
        let body = Data(#"{"baseRevision":0,"ciphertext":"abc"}"#.utf8)
        let ts: Int64 = 1_760_000_000_000
        let sigB64 = try key.signRequest(method: "PUT", timestampMs: ts, body: body)
        let sig = B64.decode(sigB64)
        XCTAssertEqual(sig.count, 64)

        let bodyHash = Data(SHA256.hash(data: body)).map { String(format: "%02x", $0) }.joined()
        let expectedMsg = Data("\(SyncVaultKey.signatureLabel)\nPUT\n\(SyncVaultKey.vaultPath)\n\(key.vaultId)\n\(ts)\n\(bodyHash)".utf8)
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: key.publicKeyData)
        XCTAssertTrue(pub.isValidSignature(sig, for: expectedMsg))
    }
}
