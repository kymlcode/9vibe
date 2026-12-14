package cc.ninevibe.protocol

import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.security.MessageDigest

/**
 * The host signs its answer to a direct-connection offer (shared/protocol.md 1b). The answer holds the DTLS fingerprint, so
 * this is what keeps a relay out of the middle: a client that does not check it, or ignores a failed check, is open to it.
 * The same text is built by `directAnswerPayload` in host/lib/hostKey.js.
 */
object DirectAnswer {
    /** Brand-bearing: host, iOS and Android must use the same value. */
    const val SIGNATURE_PREFIX = "9vibe-direct-v1"

    /** `"9vibe-direct-v1\n" + hex(sha256(offer)) + "\n" + answer`, as UTF-8. */
    fun signedText(offer: String, answer: String): ByteArray {
        val hash = Hex.encode(MessageDigest.getInstance("SHA-256").digest(offer.toByteArray(Charsets.UTF_8)))
        return "$SIGNATURE_PREFIX\n$hash\n$answer".toByteArray(Charsets.UTF_8)
    }

    /** True only when `signature` (base64) is the pinned host key's (`hostEd25519`, base64 of the raw 32 bytes) over this offer and answer. */
    fun isSigned(offer: String, answer: String, signature: String, hostEd25519: String): Boolean {
        val key = B64.decode(hostEd25519)
        val sig = B64.decode(signature)
        if (key.size != 32 || sig.size != 64) return false
        return try {
            val signer = Ed25519Signer()
            signer.init(false, Ed25519PublicKeyParameters(key, 0))
            val text = signedText(offer, answer)
            signer.update(text, 0, text.size)
            signer.verifySignature(sig)
        } catch (_: RuntimeException) {
            false
        }
    }
}
