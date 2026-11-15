import CryptoKit
import Foundation

/// Client half of tail sealing; port of `host/lib/tailSeal.js` (shared/protocol.md section 4).
///
/// The key TAIL admits a device to the host. Over the tunnel carrier a third party could
/// read it, so the client encrypts it to the host's pinned X25519 key:
/// ephemeral X25519 -> HKDF-SHA256 (salt = epk || hostPub, info = brand string) -> AES-256-GCM.
public enum TailSeal {
    /// Brand-bearing string: host, web and iOS must use the same value.
    public static let defaultInfo = "9vibe-tail-seal-v1"
    static let rawKeyBytes = 32
    static let ivBytes = 12
    static let tagBytes = 16

    public struct Sealed: Equatable, Sendable, Codable {
        public var epk: String
        public var iv: String
        public var ct: String

        public init(epk: String, iv: String, ct: String) {
            self.epk = epk
            self.iv = iv
            self.ct = ct
        }
    }

    /// Everything a deterministic seal produces; tests compare each field with the Node host.
    public struct Details {
        public let sealed: Sealed
        public let sharedSecret: Data
        public let derivedKey: Data
    }

    /// Seal `tail` for the host that holds the private half of `hostPublicKey` (base64, raw 32 bytes).
    /// `nil` when either input is unusable, like the host implementation.
    public static func seal(tail: String, hostPublicKey: String, info: String = defaultInfo) -> Sealed? {
        guard !tail.isEmpty else { return nil }
        let hostPub = B64.decode(hostPublicKey)
        guard hostPub.count == rawKeyBytes else { return nil }
        let iv = Data(AES.GCM.Nonce())
        return try? sealDetailed(
            tail: tail,
            hostPublicKey: hostPub,
            ephemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey(),
            iv: iv,
            info: info
        ).sealed
    }

    /// Deterministic core: caller supplies the ephemeral key and IV. Never reuse an IV with a key
    /// outside tests; `seal(tail:hostPublicKey:)` draws both fresh every time.
    public static func sealDetailed(
        tail: String,
        hostPublicKey: Data,
        ephemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        iv: Data,
        info: String = defaultInfo
    ) throws -> Details {
        let hostPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: hostPublicKey)
        let epk = ephemeralPrivateKey.publicKey.rawRepresentation
        let shared = try ephemeralPrivateKey.sharedSecretFromKeyAgreement(with: hostPub)
        let key = derive(shared, epk: epk, hostPub: hostPub.rawRepresentation, info: info)
        let box = try AES.GCM.seal(Data(tail.utf8), using: key, nonce: AES.GCM.Nonce(data: iv))
        return Details(
            sealed: Sealed(
                epk: B64.encode(epk),
                iv: B64.encode(iv),
                ct: B64.encode(box.ciphertext + box.tag)
            ),
            sharedSecret: shared.withUnsafeBytes { Data($0) },
            derivedKey: key.withUnsafeBytes { Data($0) }
        )
    }

    /// Host side: recover a sealed tail. Used by tests and by any future Swift host; every failure is `nil`.
    public static func open(
        _ sealed: Sealed,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        info: String = defaultInfo
    ) -> String? {
        let epk = B64.decode(sealed.epk)
        let iv = B64.decode(sealed.iv)
        let ct = B64.decode(sealed.ct)
        guard epk.count == rawKeyBytes, iv.count == ivBytes, ct.count > tagBytes else { return nil }
        guard let ephPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: epk),
              let shared = try? hostPrivateKey.sharedSecretFromKeyAgreement(with: ephPub),
              let nonce = try? AES.GCM.Nonce(data: iv) else { return nil }
        let key = derive(shared, epk: epk, hostPub: hostPrivateKey.publicKey.rawRepresentation, info: info)
        guard let box = try? AES.GCM.SealedBox(
            nonce: nonce,
            ciphertext: ct.prefix(ct.count - tagBytes),
            tag: ct.suffix(tagBytes)
        ), let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    /// Both public keys go into the salt so a secret derived for one pair is never valid for another.
    private static func derive(_ shared: SharedSecret, epk: Data, hostPub: Data, info: String) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: epk + hostPub,
            sharedInfo: Data(info.utf8),
            outputByteCount: 32
        )
    }
}

/// The two characters a user compares between the host screen and the client to anchor the
/// host's signing key and sealing key at once (shared/protocol.md section 5).
public enum HostFingerprint {
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// Both keys, each with a u16 big-endian length in front so a future key size cannot shift the boundary.
    private static func lengthPrefixed(_ ed25519PublicKey: String, _ x25519PublicKey: String) -> Data {
        var input = Data()
        for key in [ed25519PublicKey, x25519PublicKey] {
            let raw = B64.decode(key)
            input.append(UInt8(raw.count >> 8 & 0xff))
            input.append(UInt8(raw.count & 0xff))
            input.append(raw)
        }
        return input
    }

    /// Unkeyed fingerprint of the two keys. It has no secret input: anyone who knows the keys (the backend does) can
    /// compute it and search for a substitute pair with the same value, so it proves nothing against that backend.
    public static func fp2(ed25519PublicKey: String, x25519PublicKey: String) -> String {
        let digest = Array(SHA256.hash(data: lengthPrefixed(ed25519PublicKey, x25519PublicKey)))
        return String([alphabet[Int(digest[0]) % 32], alphabet[Int(digest[1]) % 32]])
    }

    public static let pairingCheckLabel = "9vibe-pairing-check-v1"

    /// The 2-character check at the end of a pairing code, keyed with the code's own TAIL: HMAC-SHA256(key: upper-cased
    /// tail, message: label + both keys, length-prefixed). The backend holds both public keys but never the tail, so it
    /// cannot choose substitute keys that pass for sure: one prepared pair happens to pass for a few of the 1156 possible
    /// tails (about 1% of attempts at best, not 1 in 1024), and a failed try is visible. As secret as the tail: never log it. nil for an empty tail. Same construction as host/lib/tailSeal.js `pairingCheckOf`;
    /// golden vectors: shared/vectors/9vibe/pairingcheck.json.
    public static func pairingCheck(tail: String, ed25519PublicKey: String, x25519PublicKey: String) -> String? {
        guard !tail.isEmpty else { return nil }
        let message = Data(pairingCheckLabel.utf8) + lengthPrefixed(ed25519PublicKey, x25519PublicKey)
        let mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Data(tail.uppercased().utf8))))
        return String([alphabet[Int(mac[0]) % 32], alphabet[Int(mac[1]) % 32]])
    }
}
