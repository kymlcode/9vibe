package cc.ninevibe.protocol

import org.bouncycastle.crypto.agreement.X25519Agreement
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.macs.HMac
import org.bouncycastle.crypto.modes.GCMBlockCipher
import org.bouncycastle.crypto.engines.AESEngine
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Client half of tail sealing; port of `host/lib/tailSeal.js` (shared/protocol.md section 4). The device secret
 * travels through the relay, so it is encrypted to the host's pinned X25519 key: ephemeral X25519, HKDF-SHA256
 * (salt = epk ‖ hostPub, info = brand string), AES-256-GCM with a 12-byte IV and no AAD.
 */
object TailSeal {
    /** Brand-bearing: host, web, iOS and Android must use the same value. */
    const val DEFAULT_INFO = "9vibe-tail-seal-v1"
    private const val KEY_BYTES = 32
    private const val IV_BYTES = 12
    private const val TAG_BYTES = 16
    private val random = SecureRandom()

    /** The wire object `{epk, iv, ct}` of the handshake's `auth.keyTailSealed`, standard base64. */
    data class Sealed(val epk: String, val iv: String, val ct: String)

    /** Everything a deterministic seal produces; the tests compare each part with the Node host. */
    class Details(val sealed: Sealed, val sharedSecret: ByteArray, val derivedKey: ByteArray)

    /** Seals `tail` for the holder of `hostPublicKey` (base64, raw 32 bytes); null when an input is unusable. */
    fun seal(tail: String, hostPublicKey: String, info: String = DEFAULT_INFO): Sealed? {
        if (tail.isEmpty()) return null
        val hostPub = B64.decode(hostPublicKey)
        if (hostPub.size != KEY_BYTES) return null
        val eph = ByteArray(KEY_BYTES).also { X25519PrivateKeyParameters(random).encode(it, 0) }
        val iv = ByteArray(IV_BYTES).also(random::nextBytes)
        return sealDetailed(tail, hostPub, eph, iv, info)?.sealed
    }

    /** Deterministic core: the caller gives the ephemeral private key and the IV. Never reuse them outside tests. */
    fun sealDetailed(tail: String, hostPublicKey: ByteArray, ephemeralPrivateKey: ByteArray, iv: ByteArray, info: String = DEFAULT_INFO): Details? {
        if (hostPublicKey.size != KEY_BYTES || ephemeralPrivateKey.size != KEY_BYTES || iv.size != IV_BYTES) return null
        val eph = X25519PrivateKeyParameters(ephemeralPrivateKey, 0)
        val epk = eph.generatePublicKey().encoded
        val shared = agree(eph, hostPublicKey) ?: return null
        val key = derive(shared, epk, hostPublicKey, info)
        val ct = gcm(true, key, iv, tail.toByteArray(Charsets.UTF_8)) ?: return null
        return Details(Sealed(B64.encode(epk), B64.encode(iv), B64.encode(ct)), shared, key)
    }

    /** Host side: recovers a sealed tail. For the tests; every failure is null. */
    fun open(sealed: Sealed, hostPrivateKey: ByteArray, info: String = DEFAULT_INFO): String? {
        val epk = B64.decode(sealed.epk); val iv = B64.decode(sealed.iv); val ct = B64.decode(sealed.ct)
        if (epk.size != KEY_BYTES || iv.size != IV_BYTES || ct.size <= TAG_BYTES || hostPrivateKey.size != KEY_BYTES) return null
        val host = X25519PrivateKeyParameters(hostPrivateKey, 0)
        val shared = agree(host, epk) ?: return null
        val key = derive(shared, epk, host.generatePublicKey().encoded, info)
        return gcm(false, key, iv, ct)?.toString(Charsets.UTF_8)
    }

    /** The public key of a raw X25519 private key (base64), for the tests. */
    fun publicKeyOf(privateKey: ByteArray): ByteArray = X25519PrivateKeyParameters(privateKey, 0).generatePublicKey().encoded

    private fun agree(priv: X25519PrivateKeyParameters, peer: ByteArray): ByteArray? {
        val out = ByteArray(KEY_BYTES)
        val agreement = X25519Agreement().apply { init(priv) }
        return try {
            agreement.calculateAgreement(X25519PublicKeyParameters(peer, 0), out, 0)
            out
        } catch (_: IllegalStateException) { null }   // an all-zero secret (a low-order point)
    }

    /** Both public keys go into the salt, so a secret derived for one pair is never valid for another. */
    private fun derive(shared: ByteArray, epk: ByteArray, hostPub: ByteArray, info: String): ByteArray {
        val hkdf = HKDFBytesGenerator(SHA256Digest())
        hkdf.init(HKDFParameters(shared, epk + hostPub, info.toByteArray(Charsets.UTF_8)))
        return ByteArray(KEY_BYTES).also { hkdf.generateBytes(it, 0, it.size) }
    }

    private fun gcm(encrypt: Boolean, key: ByteArray, iv: ByteArray, input: ByteArray): ByteArray? {
        val cipher = GCMBlockCipher.newInstance(AESEngine.newInstance())
        cipher.init(encrypt, AEADParameters(KeyParameter(key), TAG_BYTES * 8, iv))
        val out = ByteArray(cipher.getOutputSize(input.size))
        return try {
            val n = cipher.processBytes(input, 0, input.size, out, 0)
            val total = n + cipher.doFinal(out, n)
            out.copyOf(total)
        } catch (_: org.bouncycastle.crypto.InvalidCipherTextException) { null }
    }
}

/** The two characters that tie a host's two public keys to what the person sees (shared/protocol.md section 5). */
object HostFingerprint {
    private const val ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    const val PAIRING_CHECK_LABEL = "9vibe-pairing-check-v1"

    /** Both keys, each behind a u16 big-endian length, so a future key size cannot shift the boundary. */
    private fun lengthPrefixed(ed25519PublicKey: String, x25519PublicKey: String): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        for (key in listOf(ed25519PublicKey, x25519PublicKey)) {
            val raw = B64.decode(key)
            out.write(raw.size shr 8 and 0xff); out.write(raw.size and 0xff); out.write(raw)
        }
        return out.toByteArray()
    }

    private fun twoLetters(bytes: ByteArray) = "${ALPHABET[(bytes[0].toInt() and 0xff) % 32]}${ALPHABET[(bytes[1].toInt() and 0xff) % 32]}"

    /** Unkeyed fingerprint. No secret input: it proves nothing to anyone who knows the keys (the backend does). */
    fun fp2(ed25519PublicKey: String, x25519PublicKey: String): String =
        twoLetters(MessageDigest.getInstance("SHA-256").digest(lengthPrefixed(ed25519PublicKey, x25519PublicKey)))

    /**
     * The check at the end of a pairing code, keyed with the code's own tail: HMAC-SHA256(key = upper-cased tail,
     * message = label ‖ both keys length-prefixed). The backend knows both keys but never the tail, so it cannot pick
     * substitute keys that pass for sure. As secret as the tail: never log it. Null for an empty tail.
     */
    fun pairingCheck(tail: String, ed25519PublicKey: String, x25519PublicKey: String): String? {
        if (tail.isEmpty()) return null
        val mac = HMac(SHA256Digest())
        mac.init(KeyParameter(tail.uppercase().toByteArray(Charsets.UTF_8)))
        val message = PAIRING_CHECK_LABEL.toByteArray(Charsets.UTF_8) + lengthPrefixed(ed25519PublicKey, x25519PublicKey)
        mac.update(message, 0, message.size)
        return twoLetters(ByteArray(mac.macSize).also { mac.doFinal(it, 0) })
    }
}
