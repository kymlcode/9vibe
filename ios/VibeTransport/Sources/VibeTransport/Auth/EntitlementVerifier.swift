import CryptoKit
import Foundation

/// Offline-verifiable Ed25519 JWT claims issued by `backend/auth/tokens.js` (`issueEntitlementToken`).
public struct VerifiedEntitlementClaims: Codable, Equatable, Sendable {
    public let iss: String
    public let aud: String
    public let typ: String
    public let sub: String
    public let tier: String
    public let status: String
    public let provider: String?
    public let planId: String?
    public let autoRenew: Bool
    public let isEntitled: Bool
    public let trialEligible: Bool
    public let trialEndsAt: Int64?
    public let currentPeriodEnd: Int64?
    public let iat: Int64
    public let exp: Int64
}

public enum EntitlementVerifier {
    private struct JWTHeader: Decodable {
        let alg: String
        let typ: String?
    }

    /// Cryptographically verifies a backend-signed Ed25519 `entitlementToken` offline using CryptoKit.
    public static func verify(
        token: String,
        publicKeyBase64: String,
        expectedIssuer: String? = nil,
        expectedUserId: String? = nil,
        now: Date = Date()
    ) -> VerifiedEntitlementClaims? {
        guard token.count <= 4096 else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let headerPart = String(parts[0])
        let payloadPart = String(parts[1])
        let sigPart = String(parts[2])

        guard let headerData = decodeBase64URL(headerPart),
              let payloadData = decodeBase64URL(payloadPart),
              let sigData = decodeBase64URL(sigPart),
              sigData.count == 64,
              let rawPub = Data(base64Encoded: publicKeyBase64),
              rawPub.count == 32,
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawPub) else {
            return nil
        }

        guard let header = try? JSONDecoder().decode(JWTHeader.self, from: headerData),
              header.alg == "EdDSA" else {
            return nil
        }

        let signingInput = Data("\(headerPart).\(payloadPart)".utf8)
        guard pubKey.isValidSignature(sigData, for: signingInput) else { return nil }

        guard let claims = try? JSONDecoder().decode(VerifiedEntitlementClaims.self, from: payloadData) else {
            return nil
        }
        guard claims.typ == "entitlement", claims.aud == "9vibe-entitlement" else { return nil }
        if let expectedIssuer, claims.iss != expectedIssuer { return nil }
        if let expectedUserId, claims.sub != expectedUserId { return nil }

        let nowSec = Int64(now.timeIntervalSince1970)
        guard claims.exp > nowSec, claims.iat <= nowSec + 300 else { return nil }
        return claims
    }

    private static func decodeBase64URL(_ text: String) -> Data? {
        var s = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 { s.append(String(repeating: "=", count: 4 - rem)) }
        return Data(base64Encoded: s)
    }
}
