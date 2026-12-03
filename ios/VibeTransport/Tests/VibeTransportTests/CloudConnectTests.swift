import CryptoKit
import Foundation
import XCTest
@testable import VibeTransport

final class CloudConnectTests: XCTestCase {
    func testCloudProofIdentityPersistsAndSignsCanonicalRedeemProof() throws {
        let storage = InMemoryAuthSecretStorage()
        let first = CloudProofIdentity.loadOrCreate(storage: storage)
        let second = CloudProofIdentity.loadOrCreate(storage: storage)
        XCTAssertEqual(first.publicKeyBase64, second.publicKeyBase64)
        XCTAssertEqual(first.thumbprint, second.thumbprint)

        let rawPub = try XCTUnwrap(Data(base64Encoded: first.publicKeyBase64))
        XCTAssertEqual(rawPub.count, 32)
        XCTAssertFalse(first.thumbprint.contains("+"))
        XCTAssertFalse(first.thumbprint.contains("/"))
        XCTAssertFalse(first.thumbprint.contains("="))

        let bootstrap = try first.makeRedeemBootstrap(
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            deviceId: "iphone-test-1",
            bootstrapToken: "btok_sample_1234567890abcdef1234567890",
            timestampMs: 1_730_000_000_000
        )
        XCTAssertEqual(bootstrap.token, "btok_sample_1234567890abcdef1234567890")
        XCTAssertEqual(bootstrap.clientPublicKey, first.publicKeyBase64)
        XCTAssertEqual(bootstrap.ts, 1_730_000_000_000)

        let pubKey = try Curve25519.Signing.PublicKey(rawRepresentation: rawPub)
        let sigData = try XCTUnwrap(Data(base64Encoded: bootstrap.sig))
        XCTAssertEqual(sigData.count, 64)
        let tokenHashHex = SHA256.hash(data: Data(bootstrap.token.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let canonical = "9vibe-cloud-redeem-v1|sk-abcd1234-qrstuvwx|iphone-test-1|\(tokenHashHex)|1730000000000"
        XCTAssertTrue(pubKey.isValidSignature(sigData, for: Data(canonical.utf8)))
    }

    func testCredentialsHandshakeAuthIncludesCloudBootstrapWithoutTail() throws {
        let identity = CloudProofIdentity()
        let bootstrap = try identity.makeRedeemBootstrap(
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            deviceId: "iphone-test-2",
            bootstrapToken: "btok_abcdef1234567890abcdef1234567890",
            timestampMs: 1_730_000_123_456
        )
        let creds = Credentials(
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            tail: nil,
            pinnedHostX25519: nil,
            tempKey: nil,
            cloudBootstrap: bootstrap
        )
        let auth = creds.handshakeAuth(identity: DeviceIdentity(deviceId: "iphone-test-2", instance: "app"))
        XCTAssertEqual(auth["deviceId"] as? String, "iphone-test-2")
        XCTAssertNil(auth["keyTail"])
        XCTAssertNil(auth["keyTailSealed"])
        let cb = try XCTUnwrap(auth["cloudBootstrap"] as? [String: Any])
        XCTAssertEqual(cb["token"] as? String, bootstrap.token)
        XCTAssertEqual(cb["clientPublicKey"] as? String, bootstrap.clientPublicKey)
        XCTAssertEqual(cb["ts"] as? Int64, bootstrap.ts)
        XCTAssertEqual(cb["sig"] as? String, bootstrap.sig)
    }

    func testAuthLinkedHostDecodesCloudConnectMetadataAndLegacySnapshots() throws {
        let legacyJSON = """
        {"apiKeyHead":"sk-abcd1234-qrstuvwx","label":"Old Mac","linkedAt":1000,"lastSeenAt":2000}
        """
        let legacy = try JSONDecoder().decode(AuthLinkedHost.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.apiKeyHead, "sk-abcd1234-qrstuvwx")
        XCTAssertFalse(legacy.isOnline)
        XCTAssertFalse(legacy.isAutoConnectEnabled)
        XCTAssertNil(legacy.hostKeys)

        let cloudJSON = """
        {"apiKeyHead":"sk-abcd1234-qrstuvwx","label":"Studio Mac","linkedAt":1000,"lastSeenAt":2000,"firstQrPairedAt":1500,"online":true,"canAutoConnect":true,"hostKeys":{"ed":"AAAA","x":"BBBB"}}
        """
        let cloud = try JSONDecoder().decode(AuthLinkedHost.self, from: Data(cloudJSON.utf8))
        XCTAssertTrue(cloud.isOnline)
        XCTAssertTrue(cloud.isAutoConnectEnabled)
        XCTAssertEqual(cloud.firstQrPairedAt, 1500)
        XCTAssertEqual(cloud.hostKeys, AuthHostKeys(ed: "AAAA", x: "BBBB"))
    }
}
