package cc.ninevibe.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom

class TailSealTest {
    /** Byte for byte with the Node host: the ECDH secret, the HKDF key, the sealed object, and opening Node's seal. */
    private fun check(set: String, info: String) {
        val v = Vectors.load(set, "tailseal")
        assertEquals(info, v.getString("info"))
        val hostPriv = B64.decode(v.getString("hostX25519PrivRaw"))
        assertEquals(v.getString("hostX25519Pub"), B64.encode(TailSeal.publicKeyOf(hostPriv)))
        assertEquals(v.getString("hostFp2"), HostFingerprint.fp2(v.getString("hostEd25519Pub"), v.getString("hostX25519Pub")))
        val cases = v.getJSONArray("cases")
        assertTrue(cases.length() > 0)
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i); val name = c.getString("name"); val s = c.getJSONObject("sealed")
            val d = TailSeal.sealDetailed(c.getString("tail"), TailSeal.publicKeyOf(hostPriv), B64.decode(c.getString("ephPrivRaw")), B64.decode(s.getString("iv")), info)!!
            assertEquals("$name: ECDH", c.getString("sharedHex"), Hex.encode(d.sharedSecret))
            assertEquals("$name: HKDF", c.getString("keyHex"), Hex.encode(d.derivedKey))
            val theirs = TailSeal.Sealed(s.getString("epk"), s.getString("iv"), s.getString("ct"))
            assertEquals("$name: sealed", theirs, d.sealed)
            assertEquals("$name: open", c.getString("tail"), TailSeal.open(theirs, hostPriv, info))
        }
    }

    @Test fun matchesTheHost() = check("9vibe", TailSeal.DEFAULT_INFO)

    /** Upstream's brand string: proves only the info string differs. */
    @Test fun matchesUpstreamRegressionVectors() = check("upstream", "9remote-tail-seal-v1")

    @Test fun randomRoundTripAndFreshness() {
        val hostPriv = ByteArray(32).also(SecureRandom()::nextBytes)
        val pub = B64.encode(TailSeal.publicKeyOf(hostPriv))
        for (tail in listOf("mnpqrstu", "密钥-tail-✓", "x".repeat(200))) {
            assertEquals(tail, TailSeal.open(TailSeal.seal(tail, pub)!!, hostPriv))
        }
        val a = TailSeal.seal("abc", pub)!!; val b = TailSeal.seal("abc", pub)!!
        assertNotEquals(a.epk, b.epk); assertNotEquals(a.iv, b.iv); assertNotEquals(a.ct, b.ct)
        for (field in listOf(a.epk, a.iv, a.ct)) assertFalse(String(B64.decode(field), Charsets.ISO_8859_1).contains("abc"))
    }

    @Test fun refusesWhatCannotBeUsed() {
        assertNull(TailSeal.seal("", B64.encode(ByteArray(32) { 9 })))
        assertNull(TailSeal.seal("abc", B64.encode(ByteArray(31))))
        assertNull(TailSeal.seal("abc", "not base64 at all!"))
        // A tampered ciphertext does not open.
        val hostPriv = ByteArray(32).also(SecureRandom()::nextBytes)
        val sealed = TailSeal.seal("abc", B64.encode(TailSeal.publicKeyOf(hostPriv)))!!
        val ct = B64.decode(sealed.ct).also { it[0] = (it[0].toInt() xor 1).toByte() }
        assertNull(TailSeal.open(sealed.copy(ct = B64.encode(ct)), hostPriv))
        assertNotNull(TailSeal.open(sealed, hostPriv))
    }
}
