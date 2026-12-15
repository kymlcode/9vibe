package cc.ninevibe.protocol

import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.engines.AESEngine
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.GCMBlockCipher
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Zero-knowledge Cloud Sync Vault cryptography; port of `SyncVaultCrypto.swift` (backend/vault/vaultRoutes.js).
 *
 * One 256-bit random secret (kept only in the Keystore-sealed secret store, shown as `9VSYNC-XXXXX-...` for copy or QR
 * between the person's own devices) derives an Ed25519 key that signs every request, the vault id bound to that key,
 * and an AES-256-GCM key, so the backend only ever stores opaque ciphertext.
 */
class SyncVaultKey private constructor(
    val rawSecret: ByteArray,
    private val signingKey: ByteArray,
    private val encryptionKey: ByteArray,
    val publicKey: ByteArray,
) {
    val publicKeyBase64: String get() = B64.encode(publicKey)

    /** 32 lowercase hex chars: `sha256(ed25519Pub)[0..16]`. */
    val vaultId: String = Hex.encode(sha256(publicKey).copyOf(16))

    class DecryptFailed : Exception("decrypt failed")
    class InvalidCiphertext : Exception("invalid ciphertext")

    override fun equals(other: Any?): Boolean = other is SyncVaultKey && MessageDigest.isEqual(rawSecret, other.rawSecret)
    override fun hashCode(): Int = vaultId.hashCode()
    /** Never prints the secret. */
    override fun toString(): String = "SyncVaultKey($shortFingerprint)"

    /** `9VSYNC-XXXXX-XXXXX-...` with a 3-byte SHA-256 checksum, so a typo is caught. */
    val formatted: String
        get() {
            val encoded = encodeBase32(rawSecret + sha256(rawSecret).copyOf(CHECKSUM_BYTES))
            return "9VSYNC-" + encoded.chunked(5).joinToString("-")
        }

    /** Short non-secret fingerprint shown to confirm two devices share a vault. */
    val shortFingerprint: String get() = vaultId.take(8).uppercase()

    /** Ed25519 signature (base64) over the canonical text for `/api/vault/workspace`. */
    fun signRequest(method: String, timestampMs: Long, body: ByteArray = ByteArray(0), path: String = VAULT_PATH): String {
        val message = "$SIGNATURE_LABEL\n$method\n$path\n$vaultId\n$timestampMs\n${Hex.encode(sha256(body))}"
        val signer = Ed25519Signer()
        signer.init(true, Ed25519PrivateKeyParameters(signingKey, 0))
        val bytes = message.toByteArray(Charsets.UTF_8)
        signer.update(bytes, 0, bytes.size)
        return B64.encode(signer.generateSignature())
    }

    private val aad: ByteArray get() = "$SIGNATURE_LABEL:$vaultId".toByteArray(Charsets.UTF_8)

    /** base64(nonce ‖ ciphertext ‖ tag), AES-256-GCM with the vault-bound AAD. */
    fun seal(plaintext: ByteArray): String {
        val nonce = ByteArray(NONCE_BYTES).also(random::nextBytes)
        val cipher = GCMBlockCipher.newInstance(AESEngine.newInstance())
        cipher.init(true, AEADParameters(KeyParameter(encryptionKey), TAG_BYTES * 8, nonce, aad))
        val out = ByteArray(cipher.getOutputSize(plaintext.size))
        val n = cipher.processBytes(plaintext, 0, plaintext.size, out, 0)
        val total = n + cipher.doFinal(out, n)
        return B64.encode(nonce + out.copyOf(total))
    }

    /** Opens what [seal] produced; a wrong key, a changed byte or another vault's blob is [DecryptFailed]. */
    fun open(ciphertextBase64: String): ByteArray {
        val raw = B64.decode(ciphertextBase64)
        if (raw.size < NONCE_BYTES + TAG_BYTES) throw InvalidCiphertext()
        val cipher = GCMBlockCipher.newInstance(AESEngine.newInstance())
        cipher.init(false, AEADParameters(KeyParameter(encryptionKey), TAG_BYTES * 8, raw.copyOf(NONCE_BYTES), aad))
        val body = raw.copyOfRange(NONCE_BYTES, raw.size)
        val out = ByteArray(cipher.getOutputSize(body.size))
        return try {
            val n = cipher.processBytes(body, 0, body.size, out, 0)
            out.copyOf(n + cipher.doFinal(out, n))
        } catch (_: org.bouncycastle.crypto.InvalidCipherTextException) {
            throw DecryptFailed()
        }
    }

    companion object {
        const val SIGNATURE_LABEL = "9vibe-vault-v1"
        const val VAULT_PATH = "/api/vault/workspace"
        const val PUB_HEADER = "X-9Vibe-Vault-Pub"
        const val TS_HEADER = "X-9Vibe-Vault-Ts"
        const val SIG_HEADER = "X-9Vibe-Vault-Sig"
        private const val SECRET_BYTES = 32
        private const val CHECKSUM_BYTES = 3
        private const val NONCE_BYTES = 12
        private const val TAG_BYTES = 16
        private const val ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        private val SALT = SIGNATURE_LABEL.toByteArray(Charsets.UTF_8)
        private val random = SecureRandom()

        private fun sha256(data: ByteArray) = MessageDigest.getInstance("SHA-256").digest(data)

        private fun hkdf(secret: ByteArray, info: String): ByteArray {
            val g = HKDFBytesGenerator(SHA256Digest())
            g.init(HKDFParameters(secret, SALT, info.toByteArray(Charsets.UTF_8)))
            return ByteArray(32).also { g.generateBytes(it, 0, it.size) }
        }

        /** Null unless `rawSecret` is exactly 32 bytes. */
        fun fromSecret(rawSecret: ByteArray): SyncVaultKey? {
            if (rawSecret.size != SECRET_BYTES) return null
            val sign = hkdf(rawSecret, "sign")
            val enc = hkdf(rawSecret, "encrypt")
            val pub = Ed25519PrivateKeyParameters(sign, 0).generatePublicKey().encoded
            return SyncVaultKey(rawSecret.copyOf(), sign, enc, pub)
        }

        fun generate(): SyncVaultKey = fromSecret(ByteArray(SECRET_BYTES).also(random::nextBytes))!!

        /** Reads `9VSYNC-...`, the bare base32 body, or a link carrying it (`?k=` / `#`); null when the checksum fails. */
        fun parse(text: String): SyncVaultKey? {
            var s = text.trim()
            val query = Regex("[?&]k=([^&#]*)").find(s)
            val hash = s.indexOf('#')
            if (query != null) {
                s = query.groupValues[1]
            } else if (hash >= 0) {
                val fragment = s.substring(hash + 1)
                if (fragment.uppercase().contains("9VSYNC")) s = fragment
            } else {
                val k = s.indexOf("k=", ignoreCase = true)
                if (k >= 0) s = s.substring(k + 2).split('&').firstOrNull() ?: s
            }
            val cleaned = s.uppercase().filter { it.isLetterOrDigit() }
            val body = if (cleaned.startsWith("9VSYNC")) cleaned.drop(6) else cleaned
            val decoded = decodeBase32(body) ?: return null
            if (decoded.size != SECRET_BYTES + CHECKSUM_BYTES) return null
            val secret = decoded.copyOf(SECRET_BYTES)
            val given = decoded.copyOfRange(SECRET_BYTES, decoded.size)
            if (!MessageDigest.isEqual(given, sha256(secret).copyOf(CHECKSUM_BYTES))) return null
            return fromSecret(secret)
        }

        private fun encodeBase32(data: ByteArray): String {
            val out = StringBuilder()
            var buffer = 0
            var bits = 0
            for (b in data) {
                buffer = (buffer shl 8) or (b.toInt() and 0xff)
                bits += 8
                while (bits >= 5) { bits -= 5; out.append(ALPHABET[(buffer shr bits) and 0x1f]) }
                buffer = buffer and ((1 shl bits) - 1)
            }
            if (bits > 0) out.append(ALPHABET[(buffer shl (5 - bits)) and 0x1f])
            return out.toString()
        }

        private fun decodeBase32(text: String): ByteArray? {
            val out = java.io.ByteArrayOutputStream()
            var buffer = 0
            var bits = 0
            for (ch in text) {
                val v = ALPHABET.indexOf(ch)
                if (v < 0) return null
                buffer = (buffer shl 5) or v
                bits += 5
                if (bits >= 8) { bits -= 8; out.write((buffer shr bits) and 0xff); buffer = buffer and ((1 shl bits) - 1) }
            }
            if (bits > 0 && (buffer and ((1 shl bits) - 1)) != 0) return null
            return out.toByteArray()
        }
    }
}
