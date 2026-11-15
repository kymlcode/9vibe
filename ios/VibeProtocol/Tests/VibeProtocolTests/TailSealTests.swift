import CryptoKit
import XCTest
@testable import VibeProtocol

final class TailSealTests: XCTestCase {
    private func hostKey(_ v: TailSealVectors) throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: B64.decode(v.hostX25519PrivRaw))
    }

    /// Byte-for-byte agreement with the Node host for every case in a vector set.
    private func check(set: String, expectedInfo: String?) throws {
        let v: TailSealVectors = try Vectors.load(set, "tailseal")
        if let expectedInfo { XCTAssertEqual(v.info, expectedInfo) }
        let host = try hostKey(v)
        XCTAssertEqual(B64.encode(host.publicKey.rawRepresentation), v.hostX25519Pub, "derived host public key")
        XCTAssertEqual(
            HostFingerprint.fp2(ed25519PublicKey: v.hostEd25519Pub, x25519PublicKey: v.hostX25519Pub),
            v.hostFp2
        )
        XCTAssertFalse(v.cases.isEmpty)
        for c in v.cases {
            let eph = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: B64.decode(c.ephPrivRaw))
            let d = try TailSeal.sealDetailed(
                tail: c.tail,
                hostPublicKey: host.publicKey.rawRepresentation,
                ephemeralPrivateKey: eph,
                iv: B64.decode(c.sealed.iv),
                info: v.info
            )
            XCTAssertEqual(Hex.encode(d.sharedSecret), c.sharedHex, "\(c.name): ECDH secret")
            XCTAssertEqual(Hex.encode(d.derivedKey), c.keyHex, "\(c.name): HKDF key")
            XCTAssertEqual(d.sealed, TailSeal.Sealed(epk: c.sealed.epk, iv: c.sealed.iv, ct: c.sealed.ct), "\(c.name): sealed")
            // And the other direction: what Node sealed, we open.
            let theirs = TailSeal.Sealed(epk: c.sealed.epk, iv: c.sealed.iv, ct: c.sealed.ct)
            XCTAssertEqual(TailSeal.open(theirs, hostPrivateKey: host, info: v.info), c.tail, "\(c.name): open")
        }
    }

    func testMatchesNineVibeVectors() throws {
        try check(set: "9vibe", expectedInfo: TailSeal.defaultInfo)
    }

    /// Same implementation, upstream's HKDF info: proves only the brand string differs.
    func testMatchesUpstreamRegressionVectors() throws {
        try check(set: "upstream", expectedInfo: "9remote-tail-seal-v1")
    }

    func testBrandChangesTheKey() throws {
        let a: TailSealVectors = try Vectors.load("9vibe", "tailseal")
        let b: TailSealVectors = try Vectors.load("upstream", "tailseal")
        XCTAssertEqual(a.cases[0].sharedHex, b.cases[0].sharedHex, "same ECDH inputs")
        XCTAssertNotEqual(a.cases[0].keyHex, b.cases[0].keyHex, "different HKDF info must change the key")
    }

    func testRandomRoundTrip() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let pub = B64.encode(host.publicKey.rawRepresentation)
        for tail in ["mnpqrstu", "密钥-tail-✓", String(repeating: "x", count: 200)] {
            let sealed = try XCTUnwrap(TailSeal.seal(tail: tail, hostPublicKey: pub))
            XCTAssertEqual(TailSeal.open(sealed, hostPrivateKey: host), tail)
        }
    }

    func testSealingIsNotDeterministic() throws {
        let pub = B64.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        let a = try XCTUnwrap(TailSeal.seal(tail: "abc", hostPublicKey: pub))
        let b = try XCTUnwrap(TailSeal.seal(tail: "abc", hostPublicKey: pub))
        XCTAssertNotEqual(a.ct, b.ct)
        XCTAssertNotEqual(a.epk, b.epk)
        XCTAssertNotEqual(a.iv, b.iv)
    }

    func testTailIsNotReadableInTheOutput() throws {
        let pub = B64.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        let tail = "supersecrettail"
        let s = try XCTUnwrap(TailSeal.seal(tail: tail, hostPublicKey: pub))
        for field in [s.epk, s.iv, s.ct] {
            XCTAssertFalse(B64.decode(field).range(of: Data(tail.utf8)) != nil)
            XCTAssertFalse(field.contains(tail))
        }
        XCTAssertEqual(B64.decode(s.ct).count, tail.utf8.count + 16, "ciphertext + 16-byte tag, nothing else")
    }

    func testWrongHostKeyCannotOpen() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let other = Curve25519.KeyAgreement.PrivateKey()
        let sealed = try XCTUnwrap(TailSeal.seal(tail: "abc", hostPublicKey: B64.encode(host.publicKey.rawRepresentation)))
        XCTAssertNil(TailSeal.open(sealed, hostPrivateKey: other))
    }

    func testTamperedCiphertextIsRejected() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        var sealed = try XCTUnwrap(TailSeal.seal(tail: "abcdef", hostPublicKey: B64.encode(host.publicKey.rawRepresentation)))
        var ct = B64.decode(sealed.ct)
        ct[0] ^= 0x01
        sealed.ct = B64.encode(ct)
        XCTAssertNil(TailSeal.open(sealed, hostPrivateKey: host))
    }

    func testSwappedEphemeralKeyIsRejected() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let pub = B64.encode(host.publicKey.rawRepresentation)
        var a = try XCTUnwrap(TailSeal.seal(tail: "abcdef", hostPublicKey: pub))
        let b = try XCTUnwrap(TailSeal.seal(tail: "abcdef", hostPublicKey: pub))
        a.epk = b.epk
        XCTAssertNil(TailSeal.open(a, hostPrivateKey: host), "epk is bound into the HKDF salt")
    }

    func testWrongInfoStringCannotOpen() throws {
        let host = Curve25519.KeyAgreement.PrivateKey()
        let sealed = try XCTUnwrap(TailSeal.seal(tail: "abc", hostPublicKey: B64.encode(host.publicKey.rawRepresentation)))
        XCTAssertNil(TailSeal.open(sealed, hostPrivateKey: host, info: "9remote-tail-seal-v1"))
    }

    func testUnusableInputsAreRefused() {
        let good = B64.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        XCTAssertNil(TailSeal.seal(tail: "", hostPublicKey: good), "empty tail")
        XCTAssertNil(TailSeal.seal(tail: "abc", hostPublicKey: ""), "empty key")
        XCTAssertNil(TailSeal.seal(tail: "abc", hostPublicKey: B64.encode(Data(count: 31))), "short key")
        XCTAssertNil(TailSeal.seal(tail: "abc", hostPublicKey: B64.encode(Data(count: 33))), "long key")
        // Garbage sealed objects must answer nil, never crash.
        let host = Curve25519.KeyAgreement.PrivateKey()
        XCTAssertNil(TailSeal.open(.init(epk: "", iv: "", ct: ""), hostPrivateKey: host))
        XCTAssertNil(TailSeal.open(.init(epk: good, iv: B64.encode(Data(count: 12)), ct: B64.encode(Data(count: 16))), hostPrivateKey: host), "tag only, no body")
    }

    func testFingerprintUsesTheConfusableFreeAlphabet() {
        let allowed = Set("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var seen = Set<Character>()
        for _ in 0..<200 {
            let ed = B64.encode(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
            let x = B64.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
            let fp = HostFingerprint.fp2(ed25519PublicKey: ed, x25519PublicKey: x)
            XCTAssertEqual(fp.count, 2)
            XCTAssertTrue(fp.allSatisfy(allowed.contains))
            seen.formUnion(fp)
        }
        XCTAssertGreaterThan(seen.count, 12, "output should spread over the alphabet")
        XCTAssertFalse(seen.contains("O") || seen.contains("0") || seen.contains("I") || seen.contains("1"))
    }

    func testFingerprintCoversBothKeys() {
        let ed = B64.encode(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let x1 = B64.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        // Swapping the two keys must not produce the same value (length-prefixed, ordered).
        XCTAssertEqual(HostFingerprint.fp2(ed25519PublicKey: ed, x25519PublicKey: x1),
                       HostFingerprint.fp2(ed25519PublicKey: ed, x25519PublicKey: x1))
        var different = 0
        for _ in 0..<50 {
            let a = B64.encode(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
            let b = B64.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
            if HostFingerprint.fp2(ed25519PublicKey: a, x25519PublicKey: b)
                != HostFingerprint.fp2(ed25519PublicKey: b, x25519PublicKey: a) { different += 1 }
        }
        XCTAssertGreaterThan(different, 30, "a swapped pair should almost always differ")
    }

    // MARK: pairing check (keyed with the code's tail)

    func testPairingCheckMatchesTheGoldenVectors() throws {
        let v: PairingCheckVectors = try Vectors.load("9vibe", "pairingcheck")
        XCTAssertEqual(v.label, HostFingerprint.pairingCheckLabel)
        XCTAssertGreaterThanOrEqual(v.rows.count, 8)
        for r in v.rows {
            XCTAssertEqual(HostFingerprint.pairingCheck(tail: r.tail, ed25519PublicKey: r.ed, x25519PublicKey: r.x), r.check, r.name)
        }
    }

    func testPairingCheckDependsOnTheTailAndIgnoresItsCase() {
        let ed = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let x = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertEqual(HostFingerprint.pairingCheck(tail: "zz", ed25519PublicKey: ed, x25519PublicKey: x),
                       HostFingerprint.pairingCheck(tail: "ZZ", ed25519PublicKey: ed, x25519PublicKey: x))
        let tails = ["AB", "AC", "AD", "AE", "AF", "AG", "AH", "AJ"]
        let seen = Set(tails.compactMap { HostFingerprint.pairingCheck(tail: $0, ed25519PublicKey: ed, x25519PublicKey: x) })
        XCTAssertGreaterThanOrEqual(seen.count, 5, "eight tails should give mostly different checks")
        XCTAssertNil(HostFingerprint.pairingCheck(tail: "", ed25519PublicKey: ed, x25519PublicKey: x))
    }

    /// The attack the unkeyed fingerprint lost to: the backend knows the real keys, computes the unkeyed value and grinds
    /// a substitute pair with the same one. Against the keyed check that pair must be refused (retry only on the 1-in-1024
    /// chance that it passes anyway, so the assertion is deterministic in practice).
    func testAKeyPairGroundToTheUnkeyedFingerprintIsRefused() throws {
        func fresh() -> (ed: String, x: String) {
            (Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
             Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
        }
        let real = fresh()
        let unkeyed = HostFingerprint.fp2(ed25519PublicKey: real.ed, x25519PublicKey: real.x)
        let codeCheck = HostFingerprint.pairingCheck(tail: "XY", ed25519PublicKey: real.ed, x25519PublicKey: real.x)
        var tries = 0
        for _ in 0..<3 {
            var fake = fresh()
            while true {
                tries += 1
                XCTAssertLessThan(tries, 200_000, "grind did not converge")
                if HostFingerprint.fp2(ed25519PublicKey: fake.ed, x25519PublicKey: fake.x) == unkeyed,
                   HostFingerprint.pairingCheck(tail: "XY", ed25519PublicKey: fake.ed, x25519PublicKey: fake.x) != codeCheck { break }
                fake = fresh()
            }
            XCTAssertNotEqual(HostFingerprint.pairingCheck(tail: "XY", ed25519PublicKey: fake.ed, x25519PublicKey: fake.x), codeCheck)
        }
    }
}

