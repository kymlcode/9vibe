package cc.ninevibe.protocol

import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom

class DirectAnswerTest {
    // The fixed example of host/test/directLink.test.mjs ("the signed text is the one the app checks").
    private val key = "6kpsY+KcUgq+9VB7Ey7F+ZVHdq6+vnuSQh7qaRRG0iw="
    private val sig = "soBsHH8CaESD3R3zf0cX5Xkoegc5FaEqeyzCsuwQKLOAa8OHInWhfBV5imGECcAFThDXrWtrTF2Hx8sbEZMDCw=="
    private val offer = "v=0\r\noffer\r\n"
    private val answer = "v=0\r\nanswer\r\n"

    @Test fun theHostsFixedExampleVerifies() {
        assertTrue(DirectAnswer.isSigned(offer, answer, sig, key))
    }

    @Test fun anyChangeBreaksIt() {
        assertFalse(DirectAnswer.isSigned("$offer ", answer, sig, key))
        assertFalse(DirectAnswer.isSigned(offer, "$answer ", sig, key))
        assertFalse(DirectAnswer.isSigned(offer, answer, "", key))
        assertFalse(DirectAnswer.isSigned(offer, answer, sig, ""))
        // Another host's key, and a signature with a flipped bit.
        val other = B64.encode(Ed25519PrivateKeyParameters(SecureRandom()).generatePublicKey().encoded)
        assertFalse(DirectAnswer.isSigned(offer, answer, sig, other))
        val bytes = B64.decode(sig).also { it[10] = (it[10].toInt() xor 1).toByte() }
        assertFalse(DirectAnswer.isSigned(offer, answer, B64.encode(bytes), key))
        // The answer alone was never what is signed.
        assertFalse(DirectAnswer.isSigned(offer, answer, B64.encode(ByteArray(64)), key))
    }

    @Test fun theSignedTextHasTheAgreedShape() {
        val text = String(DirectAnswer.signedText("abc", "xyz"), Charsets.UTF_8)
        assertEquals("9vibe-direct-v1\nba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\nxyz", text)
    }

    @Test fun aSignatureMadeHereVerifies() {
        val priv = Ed25519PrivateKeyParameters(SecureRandom())
        val signer = Ed25519Signer().also { it.init(true, priv) }
        val text = DirectAnswer.signedText("o", "a")
        signer.update(text, 0, text.size)
        val made = B64.encode(signer.generateSignature())
        assertTrue(DirectAnswer.isSigned("o", "a", made, B64.encode(priv.generatePublicKey().encoded)))
    }
}
