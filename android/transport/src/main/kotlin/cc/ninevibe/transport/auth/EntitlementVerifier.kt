package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.B64
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.json.JSONObject

/** Claims of the backend-signed entitlement token (`backend/auth/tokens.js`), once the signature checked out. */
data class VerifiedEntitlementClaims(
    val iss: String, val aud: String, val typ: String, val sub: String, val tier: String, val status: String,
    val provider: String?, val planId: String?, val autoRenew: Boolean, val isEntitled: Boolean, val trialEligible: Boolean,
    val trialEndsAt: Long?, val currentPeriodEnd: Long?, val iat: Long, val exp: Long,
)

/** Offline check of the Ed25519 JWT the backend signs; every failure is null. */
object EntitlementVerifier {
    fun verify(token: String, publicKeyBase64: String, expectedIssuer: String? = null, expectedUserId: String? = null, nowMs: Long = System.currentTimeMillis()): VerifiedEntitlementClaims? {
        if (token.length > 4096) return null
        val parts = token.split(".")
        if (parts.size != 3) return null
        val header = decode(parts[0]) ?: return null
        val payload = decode(parts[1]) ?: return null
        val sig = decode(parts[2])?.takeIf { it.size == 64 } ?: return null
        val pub = B64.decode(publicKeyBase64).takeIf { it.size == 32 } ?: return null
        val headerJson = try { JSONObject(String(header, Charsets.UTF_8)) } catch (_: Exception) { return null }
        if (headerJson.opt("alg") != "EdDSA") return null
        val input = "${parts[0]}.${parts[1]}".toByteArray(Charsets.UTF_8)
        val ok = try {
            Ed25519Signer().apply { init(false, Ed25519PublicKeyParameters(pub, 0)); update(input, 0, input.size) }.verifySignature(sig)
        } catch (_: RuntimeException) { false }
        if (!ok) return null
        val c = try { JSONObject(String(payload, Charsets.UTF_8)) } catch (_: Exception) { return null }
        val claims = VerifiedEntitlementClaims(
            iss = c.str("iss") ?: return null, aud = c.str("aud") ?: return null, typ = c.str("typ") ?: return null, sub = c.str("sub") ?: return null,
            tier = c.str("tier") ?: return null, status = c.str("status") ?: return null, provider = c.str("provider"), planId = c.str("planId"),
            autoRenew = c.bool("autoRenew") ?: return null, isEntitled = c.bool("isEntitled") ?: return null, trialEligible = c.bool("trialEligible") ?: return null,
            trialEndsAt = c.long("trialEndsAt"), currentPeriodEnd = c.long("currentPeriodEnd"), iat = c.long("iat") ?: return null, exp = c.long("exp") ?: return null,
        )
        if (claims.typ != "entitlement" || claims.aud != "9vibe-entitlement") return null
        if (expectedIssuer != null && claims.iss != expectedIssuer) return null
        if (expectedUserId != null && claims.sub != expectedUserId) return null
        val nowSec = nowMs / 1000
        if (claims.exp <= nowSec || claims.iat > nowSec + 300) return null
        return claims
    }

    private fun decode(text: String): ByteArray? = B64.decode(text).takeIf { it.isNotEmpty() }
}
