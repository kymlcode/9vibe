import CryptoKit
import Foundation

/// Per-install Ed25519 identity used for TAO Cloud Connect Proof-of-Possession (DPoP-style token binding).
/// The private key stays in Keychain / `AuthSecretStorage` on this device; only the raw 32-byte public key
/// and per-bootstrap signatures ever leave the device.
public struct CloudProofIdentity: Sendable {
    public static let defaultStorageAccount = "cloud.proof.ed25519.v1"
    public static let redeemProofLabel = "9vibe-cloud-redeem-v1"

    private let privateKey: Curve25519.Signing.PrivateKey

    /// Raw 32-byte Ed25519 public key encoded as standard base64 (matches Backend & Host wire format).
    public let publicKeyBase64: String

    /// Base64url(SHA-256(raw32PublicKey)) without padding (`cnf.jkt` thumbprint).
    public let thumbprint: String

    public init(privateKey: Curve25519.Signing.PrivateKey = Curve25519.Signing.PrivateKey()) {
        self.privateKey = privateKey
        let rawPub = privateKey.publicKey.rawRepresentation
        self.publicKeyBase64 = rawPub.base64EncodedString()
        let digest = Data(SHA256.hash(data: rawPub))
        self.thumbprint = Self.base64URLEncode(digest)
    }

    public init(rawPrivateKeyBase64: String) throws {
        guard let raw = Data(base64Encoded: rawPrivateKeyBase64), raw.count == 32 else {
            throw AuthError.invalidInput("Invalid CloudProofIdentity private key")
        }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        self.init(privateKey: key)
    }

    public var rawPrivateKeyBase64: String {
        privateKey.rawRepresentation.base64EncodedString()
    }

    /// Loads an existing persisted Ed25519 identity or creates and stores a fresh one.
    public static func loadOrCreate(
        storage: AuthSecretStorage,
        account: String = defaultStorageAccount
    ) -> CloudProofIdentity {
        if let stored = try? storage.get(account),
           let loaded = try? CloudProofIdentity(rawPrivateKeyBase64: stored) {
            return loaded
        }
        let fresh = CloudProofIdentity()
        try? storage.set(fresh.rawPrivateKeyBase64, for: account)
        return fresh
    }

    /// Signs a single-use Cloud Connect bootstrap token for direct redemption on the Host's Socket.IO handshake.
    public func makeRedeemBootstrap(
        apiKeyHead: String,
        deviceId: String,
        bootstrapToken: String,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> Credentials.CloudBootstrap {
        let tokenHashHex = SHA256.hash(data: Data(bootstrapToken.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let canonical = "\(Self.redeemProofLabel)|\(apiKeyHead)|\(deviceId)|\(tokenHashHex)|\(timestampMs)"
        let signature = try privateKey.signature(for: Data(canonical.utf8))
        return Credentials.CloudBootstrap(
            token: bootstrapToken,
            clientPublicKey: publicKeyBase64,
            ts: timestampMs,
            sig: signature.base64EncodedString()
        )
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
