package cc.ninevibe.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HostFingerprintTest {
    @Test fun everyPairingCheckRow() {
        val v = Vectors.load("9vibe", "pairingcheck")
        assertEquals(HostFingerprint.PAIRING_CHECK_LABEL, v.getString("label"))
        val rows = v.getJSONArray("rows")
        assertTrue(rows.length() >= 4)
        for (i in 0 until rows.length()) {
            val r = rows.getJSONObject(i)
            assertEquals(r.getString("name"), r.getString("check"), HostFingerprint.pairingCheck(r.getString("tail"), r.getString("ed"), r.getString("x")))
        }
    }

    @Test fun anEmptyTailHasNoCheck() = assertNull(HostFingerprint.pairingCheck("", "AAAA", "AAAA"))

    @Test fun theTailIsReadInCapitals() {
        val r = Vectors.load("9vibe", "pairingcheck").getJSONArray("rows").getJSONObject(0)
        assertEquals(r.getString("check"), HostFingerprint.pairingCheck(r.getString("tail").lowercase(), r.getString("ed"), r.getString("x")))
    }
}
