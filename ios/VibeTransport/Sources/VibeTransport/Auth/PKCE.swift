import CryptoKit
import Foundation
import Security

/// Client-side OAuth 2.0 PKCE (RFC 7636) state + S256 challenge generator.
public struct AuthPKCE: Equatable, Sendable {
    public let codeVerifier: String
    public let codeChallenge: String
    public let state: String

    public init(codeVerifier: String, state: String) {
        self.codeVerifier = codeVerifier
        self.codeChallenge = Self.s256Challenge(for: codeVerifier)
        self.state = state
    }

    public static func generate() -> AuthPKCE {
        AuthPKCE(
            codeVerifier: randomBase64URL(byteCount: 48),
            state: randomBase64URL(byteCount: 24)
        )
    }

    public static func s256Challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: max(1, byteCount))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for i in 0..<bytes.count {
                bytes[i] = UInt8.random(in: 0...255)
            }
        }
        return base64URLEncode(Data(bytes))
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Nonce pair for native Sign in with Apple (`ASAuthorizationAppleIDRequest.nonce = sha256Hex`, send `raw` to backend).
public struct AuthAppleNonce: Equatable, Sendable {
    public let raw: String
    public let sha256Hex: String

    public static func generate() -> AuthAppleNonce {
        let raw = AuthPKCE.randomBase64URL(byteCount: 32)
        let digest = SHA256.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return AuthAppleNonce(raw: raw, sha256Hex: hex)
    }
}
