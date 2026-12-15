package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.B64
import cc.ninevibe.protocol.Hex
import cc.ninevibe.transport.Credentials
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * This install's Ed25519 identity for Cloud Connect proof of possession. The private key stays on the phone (in the
 * Keystore-sealed secret store); only the raw 32-byte public key and a signature per bootstrap leave it.
 */
class CloudProofIdentity private constructor(private val seed: ByteArray) {
    private val privateKey = Ed25519PrivateKeyParameters(seed, 0)

    /** Raw 32-byte public key, standard base64 (what the backend and the host read). */
    val publicKeyBase64: String = B64.encode(privateKey.generatePublicKey().encoded)

    /** base64url(sha256(public key)) without padding. */
    val thumbprint: String = AuthPkce.base64Url(MessageDigest.getInstance("SHA-256").digest(privateKey.generatePublicKey().encoded))

    /** For storage only; never log it. */
    val rawPrivateKeyBase64: String get() = B64.encode(seed)

    /** The signed, single-use proof the host reads from the handshake (`host/lib/cloudConnect.js`). */
    fun makeRedeemBootstrap(apiKeyHead: String, deviceId: String, bootstrapToken: String, timestampMs: Long = System.currentTimeMillis()): Credentials.CloudBootstrap {
        val tokenHash = Hex.encode(MessageDigest.getInstance("SHA-256").digest(bootstrapToken.toByteArray(Charsets.UTF_8)))
        val canonical = "$REDEEM_LABEL|$apiKeyHead|$deviceId|$tokenHash|$timestampMs".toByteArray(Charsets.UTF_8)
        val signer = Ed25519Signer().apply { init(true, privateKey); update(canonical, 0, canonical.size) }
        return Credentials.CloudBootstrap(bootstrapToken, publicKeyBase64, timestampMs, B64.encode(signer.generateSignature()))
    }

    companion object {
        const val DEFAULT_ACCOUNT = "cloud.proof.ed25519.v1"
        const val REDEEM_LABEL = "9vibe-cloud-redeem-v1"

        fun fresh(): CloudProofIdentity = CloudProofIdentity(ByteArray(32).also(SecureRandom()::nextBytes))

        fun fromRawBase64(text: String): CloudProofIdentity? = B64.decode(text).takeIf { it.size == 32 }?.let { CloudProofIdentity(it) }

        /** The stored identity, or a new one that is stored first. */
        fun loadOrCreate(storage: AuthSecretStorage, account: String = DEFAULT_ACCOUNT): CloudProofIdentity {
            runCatching { storage.get(account) }.getOrNull()?.let { fromRawBase64(it) }?.let { return it }
            val fresh = fresh()
            runCatching { storage.set(account, fresh.rawPrivateKeyBase64) }
            return fresh
        }
    }
}
