package cc.ninevibe.protocol

import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.junit.Assert.*
import org.junit.Test
import java.security.MessageDigest

class SyncVaultKeyTest {
    @Test fun generateFormatParseAndChecksum() {
        val key = SyncVaultKey.generate()
        assertTrue(key.formatted.startsWith("9VSYNC-"))
        assertEquals(32, key.vaultId.length)
        assertEquals(32, key.publicKey.size)
        assertEquals(key, SyncVaultKey.parse(key.formatted))
        assertEquals(key, SyncVaultKey.parse(key.formatted.lowercase().replace("-", " ")))
        assertEquals(key, SyncVaultKey.parse("vibe9://sync?k=${key.formatted}"))
        assertEquals(key, SyncVaultKey.parse("https://9vibe.cc/sync#${key.formatted}"))
        val chars = key.formatted.toCharArray()
        val last = chars.size - 1
        chars[last] = if (chars[last] == 'A') 'B' else 'A'
        assertNull("a typo is caught by the checksum", SyncVaultKey.parse(String(chars)))
        assertNull(SyncVaultKey.parse("9VSYNC-TOO-SHORT"))
        assertNull(SyncVaultKey.fromSecret(ByteArray(31)))
    }

    @Test fun derivationIsStableForTheSameSecret() {
        val secret = ByteArray(32) { it.toByte() }
        val a = SyncVaultKey.fromSecret(secret)!!
        val b = SyncVaultKey.fromSecret(secret)!!
        assertEquals(a.vaultId, b.vaultId)
        assertEquals(a.publicKeyBase64, b.publicKeyBase64)
        assertEquals(a.vaultId, Hex.encode(MessageDigest.getInstance("SHA-256").digest(a.publicKey).copyOf(16)))
        assertEquals(a.vaultId.take(8).uppercase(), a.shortFingerprint)
        assertFalse(a.toString().contains(a.formatted))
    }

    @Test fun sealOpenRoundTripAndTampering() {
        val a = SyncVaultKey.generate(); val b = SyncVaultKey.generate()
        val plain = """{"hello":"multi-computer workspace"}""".toByteArray()
        val ct = a.seal(plain)
        assertArrayEquals(plain, a.open(ct))
        assertThrows(SyncVaultKey.DecryptFailed::class.java) { b.open(ct) }
        val raw = B64.decode(ct); raw[raw.size - 1] = (raw[raw.size - 1].toInt() xor 0xff).toByte()
        assertThrows(SyncVaultKey.DecryptFailed::class.java) { a.open(B64.encode(raw)) }
        assertThrows(SyncVaultKey.InvalidCiphertext::class.java) { a.open("AAAA") }
        assertNotEquals("fresh nonce each time", a.seal(plain), a.seal(plain))
    }

    @Test fun signatureMatchesTheCanonicalText() {
        val key = SyncVaultKey.generate()
        val body = """{"baseRevision":0,"ciphertext":"abc"}""".toByteArray()
        val ts = 1_760_000_000_000L
        val sig = B64.decode(key.signRequest("PUT", ts, body))
        assertEquals(64, sig.size)
        val hash = Hex.encode(MessageDigest.getInstance("SHA-256").digest(body))
        val text = "9vibe-vault-v1\nPUT\n/api/vault/workspace\n${key.vaultId}\n$ts\n$hash".toByteArray()
        val v = Ed25519Signer().apply { init(false, Ed25519PublicKeyParameters(key.publicKey, 0)); update(text, 0, text.size) }
        assertTrue(v.verifySignature(sig))
    }
}
