import CryptoKit
import Foundation

/// Stage 4b zero-knowledge Cloud Sync Vault cryptography (pure Swift + CryptoKit).
///
/// A single 256-bit random `SyncVaultKey` (stored only in the device Keychain, formatted with a 16-bit checksum
/// as `9VSYNC-XXXXX-...` for manual copy or QR transfer between the user's phones/iPads) deterministically derives:
/// 1. An **Ed25519** signing keypair (authenticates every `GET`/`PUT`/`DELETE` request to `/api/vault/workspace`).
/// 2. A **vaultId** (`hex(SHA256(ed25519Pub)[0..<16])`) bound cryptographically to the Ed25519 key so nobody can squat
///    or read another vault.
/// 3. An **AES-256-GCM** encryption key so the backend stores only opaque ciphertext and never sees workspace content.
public struct SyncVaultKey: Equatable, Sendable {
    public static let signatureLabel = "9vibe-vault-v1"
    public static let vaultPath = "/api/vault/workspace"
    public static let pubHeader = "X-9Vibe-Vault-Pub"
    public static let tsHeader = "X-9Vibe-Vault-Ts"
    public static let sigHeader = "X-9Vibe-Vault-Sig"

    private static let rawSecretBytes = 32
    /// 3-byte (24-bit) SHA256 checksum: 32 + 3 = 35 bytes = 280 bits = exactly 56 base32 characters (zero padding bits).
    private static let checksumBytes = 3
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    private static let hkdfSalt = Data("9vibe-vault-v1".utf8)

    public enum CryptoError: Error, Equatable {
        case invalidCiphertext
        case decryptFailed
    }

    public let rawSecret: Data
    public let publicKeyData: Data
    public let publicKeyBase64: String
    /// 32 lowercase hex chars (`sha256(ed25519Pub)[0..<16]`), matching `backend/vault/vaultRoutes.js`.
    public let vaultId: String

    private let signingKeyData: Data
    private let encryptionKeyData: Data

    public init?(rawSecret: Data) {
        guard rawSecret.count == Self.rawSecretBytes else { return nil }
        self.rawSecret = rawSecret
        let inputKey = SymmetricKey(data: rawSecret)
        let signBytes = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: Self.hkdfSalt,
            info: Data("sign".utf8),
            outputByteCount: 32
        ).withUnsafeBytes { Data($0) }
        let encBytes = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: Self.hkdfSalt,
            info: Data("encrypt".utf8),
            outputByteCount: 32
        ).withUnsafeBytes { Data($0) }
        guard let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: signBytes) else { return nil }
        let pub = signingKey.publicKey.rawRepresentation
        self.signingKeyData = signBytes
        self.encryptionKeyData = encBytes
        self.publicKeyData = pub
        self.publicKeyBase64 = B64.encode(pub)
        self.vaultId = Self.hex(Data(SHA256.hash(data: pub)).prefix(16))
    }

    /// Generates a fresh cryptographically random 256-bit vault key.
    public static func generate() -> SyncVaultKey {
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        return SyncVaultKey(rawSecret: raw)!
    }

    /// Human-friendly grouped string with embedded 16-bit SHA256 checksum (`9VSYNC-XXXXX-XXXXX-...`).
    public var formatted: String {
        let check = Data(SHA256.hash(data: rawSecret)).prefix(Self.checksumBytes)
        let encoded = Self.encodeBase32(rawSecret + check)
        var groups: [String] = []
        var idx = encoded.startIndex
        while idx < encoded.endIndex {
            let end = encoded.index(idx, offsetBy: 5, limitedBy: encoded.endIndex) ?? encoded.endIndex
            groups.append(String(encoded[idx..<end]))
            idx = end
        }
        return "9VSYNC-" + groups.joined(separator: "-")
    }

    /// Short non-secret fingerprint shown in UI to confirm two devices share the same vault (never reveals the secret).
    public var shortFingerprint: String {
        String(vaultId.prefix(8)).uppercased()
    }

    /// Parses a formatted key (`9VSYNC-...`), raw base32 payload, or QR URI (`vibe9://sync?k=...` / `https://9vibe.cc/sync#...`), validating checksum.
    public static func parse(_ text: String) -> SyncVaultKey? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URLComponents(string: s), let k = url.queryItems?.first(where: { $0.name == "k" })?.value {
            s = k
        } else if let range = s.range(of: "#") {
            let fragment = String(s[range.upperBound...])
            if fragment.uppercased().contains("9VSYNC") { s = fragment }
        } else if let range = s.range(of: "k=", options: .caseInsensitive) {
            s = String(s[range.upperBound...]).split(separator: "&").first.map(String.init) ?? s
        }
        let cleaned = s.uppercased().filter { $0.isLetter || $0.isNumber }
        let body: String
        if cleaned.hasPrefix("9VSYNC") {
            body = String(cleaned.dropFirst(6))
        } else {
            body = cleaned
        }
        guard let decoded = decodeBase32(body), decoded.count == rawSecretBytes + checksumBytes else { return nil }
        let secret = decoded.prefix(rawSecretBytes)
        let givenCheck = decoded.suffix(checksumBytes)
        let expectedCheck = Data(SHA256.hash(data: secret)).prefix(checksumBytes)
        guard givenCheck == expectedCheck else { return nil }
        return SyncVaultKey(rawSecret: Data(secret))
    }

    // MARK: request authentication

    /// Builds the canonical Ed25519 signature for `/api/vault/workspace` (`GET`, `PUT`, `DELETE`).
    public func signRequest(method: String, path: String = vaultPath, timestampMs: Int64, body: Data = Data()) throws -> String {
        let bodyHash = Self.hex(Data(SHA256.hash(data: body)))
        let message = "\(Self.signatureLabel)\n\(method)\n\(path)\n\(vaultId)\n\(timestampMs)\n\(bodyHash)"
        let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: signingKeyData)
        let signature = try signingKey.signature(for: Data(message.utf8))
        return B64.encode(signature)
    }

    // MARK: authenticated encryption (AES-256-GCM)

    private var aad: Data { Data("\(Self.signatureLabel):\(vaultId)".utf8) }

    /// Encrypts plaintext JSON with AES-256-GCM and vault-bound AAD, returning base64(`nonce || ciphertext || tag`).
    public func seal(_ plaintext: Data) throws -> String {
        let key = SymmetricKey(data: encryptionKeyData)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else { throw CryptoError.invalidCiphertext }
        return B64.encode(combined)
    }

    /// Decrypts and authenticates a vault ciphertext blob produced by `seal(_:)`.
    public func open(_ ciphertextBase64: String) throws -> Data {
        let raw = B64.decode(ciphertextBase64)
        guard raw.count >= 28 else { throw CryptoError.invalidCiphertext }
        let key = SymmetricKey(data: encryptionKeyData)
        do {
            let box = try AES.GCM.SealedBox(combined: raw)
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw CryptoError.decryptFailed
        }
    }

    // MARK: base32 & hex helpers

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func encodeBase32(_ data: Data) -> String {
        var out = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int((buffer >> bits) & 0x1F)])
            }
        }
        if bits > 0 {
            out.append(alphabet[Int((buffer << (5 - bits)) & 0x1F)])
        }
        return out
    }

    private static func decodeBase32(_ text: String) -> Data? {
        var lookup: [Character: UInt32] = [:]
        for (i, ch) in alphabet.enumerated() { lookup[ch] = UInt32(i) }
        var out = Data()
        var buffer: UInt32 = 0
        var bits = 0
        for ch in text {
            guard let val = lookup[ch] else { return nil }
            buffer = (buffer << 5) | val
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        if bits > 0 {
            let mask: UInt32 = (1 << bits) - 1
            guard (buffer & mask) == 0 else { return nil }
        }
        return out
    }
}
