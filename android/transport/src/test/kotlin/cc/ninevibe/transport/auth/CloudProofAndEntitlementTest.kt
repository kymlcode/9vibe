package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.B64
import cc.ninevibe.protocol.Hex
import cc.ninevibe.transport.Credentials
import cc.ninevibe.transport.DeviceIdentity
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.security.MessageDigest
import java.security.SecureRandom

class CloudProofAndEntitlementTest {
    @Test fun redeemProofIsTheCanonicalTextSignedByThisInstall() {
        val id = CloudProofIdentity.fresh()
        val boot = id.makeRedeemBootstrap("sk-aaaaaaaa-bbbbbbbb", "dev-1", "the-token", 1_760_000_000_000L)
        assertEquals(id.publicKeyBase64, boot.clientPublicKey); assertEquals(1_760_000_000_000L, boot.ts)
        val hash = Hex.encode(MessageDigest.getInstance("SHA-256").digest("the-token".toByteArray()))
        val text = "9vibe-cloud-redeem-v1|sk-aaaaaaaa-bbbbbbbb|dev-1|$hash|1760000000000".toByteArray()
        val v = Ed25519Signer().apply { init(false, Ed25519PublicKeyParameters(B64.decode(id.publicKeyBase64), 0)); update(text, 0, text.size) }
        assertTrue(v.verifySignature(B64.decode(boot.sig)))
        assertFalse(boot.toString().contains("the-token")); assertFalse(boot.toString().contains(boot.sig))
        assertEquals(43, id.thumbprint.length)
    }

    @Test fun identityIsStoredAndLoadedAgain() {
        val storage = InMemoryAuthSecretStorage()
        val a = CloudProofIdentity.loadOrCreate(storage)
        assertEquals(a.publicKeyBase64, CloudProofIdentity.loadOrCreate(storage).publicKeyBase64)
        storage.set(CloudProofIdentity.DEFAULT_ACCOUNT, "not a key")
        assertNotEquals(a.publicKeyBase64, CloudProofIdentity.loadOrCreate(storage).publicKeyBase64)
        assertNull(CloudProofIdentity.fromRawBase64("AAAA"))
    }

    @Test fun handshakeCarriesTheBootstrapAndNeverPrintsIt() {
        val boot = Credentials.CloudBootstrap("tok", "pub", 5L, "sig")
        val c = Credentials("sk-aaaaaaaa-bbbbbbbb", null, "X", cloudBootstrap = boot)
        val auth = c.handshakeAuth(DeviceIdentity.fresh("dev"))
        @Suppress("UNCHECKED_CAST") val sent = auth["cloudBootstrap"] as Map<String, Any>
        assertEquals(mapOf("token" to "tok", "clientPublicKey" to "pub", "ts" to 5L, "sig" to "sig"), sent)
        assertFalse(auth.containsKey("keyTail") || auth.containsKey("keyTailSealed"))
        assertFalse(c.toString().contains("tok"))
        assertFalse(Credentials("h", "t").handshakeAuth(DeviceIdentity.fresh("d")).containsKey("cloudBootstrap"))
    }

    // entitlement tokens

    private val seed = ByteArray(32).also(SecureRandom()::nextBytes)
    private val key = Ed25519PrivateKeyParameters(seed, 0)
    private val pub = B64.encode(key.generatePublicKey().encoded)
    private fun b64u(b: ByteArray) = AuthPkce.base64Url(b)
    private fun token(claims: JSONObject = claims(), alg: String = "EdDSA", signWith: Ed25519PrivateKeyParameters = key): String {
        val h = b64u(JSONObject().put("alg", alg).put("typ", "JWT").toString().toByteArray())
        val p = b64u(claims.toString().toByteArray())
        val input = "$h.$p".toByteArray()
        val s = Ed25519Signer().apply { init(true, signWith); update(input, 0, input.size) }.generateSignature()
        return "$h.$p.${b64u(s)}"
    }
    private fun claims(exp: Long = 2_000_000_000L, iat: Long = 1_000_000_000L) = JSONObject().put("iss", "https://9vibe.cc").put("aud", "9vibe-entitlement").put("typ", "entitlement")
        .put("sub", "u1").put("tier", "pro").put("status", "active").put("autoRenew", true).put("isEntitled", true).put("trialEligible", false).put("iat", iat).put("exp", exp)
    private val now = 1_500_000_000_000L

    @Test fun aGoodTokenVerifies() {
        val c = EntitlementVerifier.verify(token(), pub, "https://9vibe.cc", "u1", now)!!
        assertEquals("pro", c.tier); assertTrue(c.isEntitled)
    }

    @Test fun everyWayToBeWrongIsNull() {
        assertNull(EntitlementVerifier.verify(token(), pub, "https://other", "u1", now))
        assertNull(EntitlementVerifier.verify(token(), pub, "https://9vibe.cc", "u2", now))
        assertNull(EntitlementVerifier.verify(token(claims(exp = 1_400_000_000L)), pub, null, null, now))
        assertNull(EntitlementVerifier.verify(token(claims(iat = 1_600_000_000L)), pub, null, null, now))
        assertNull(EntitlementVerifier.verify(token(alg = "none"), pub, null, null, now))
        assertNull(EntitlementVerifier.verify(token(claims().put("aud", "x")), pub, null, null, now))
        assertNull(EntitlementVerifier.verify(token(claims().put("typ", "access")), pub, null, null, now))
        val other = Ed25519PrivateKeyParameters(ByteArray(32).also(SecureRandom()::nextBytes), 0)
        assertNull(EntitlementVerifier.verify(token(signWith = other), pub, null, null, now))
        val parts = token().split("."); assertNull(EntitlementVerifier.verify("${parts[0]}.${b64u(claims().put("tier", "team").toString().toByteArray())}.${parts[2]}", pub, null, null, now))
        assertNull(EntitlementVerifier.verify("a.b", pub, null, null, now))
        assertNull(EntitlementVerifier.verify("a".repeat(5000), pub, null, null, now))
        assertNull(EntitlementVerifier.verify(token(), "AAAA", null, null, now))
    }
}
