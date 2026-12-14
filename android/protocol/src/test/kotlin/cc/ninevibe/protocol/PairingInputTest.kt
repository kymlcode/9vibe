package cc.ninevibe.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PairingInputTest {
    /** The web parser's own answers, row for row. */
    @Test fun everyVectorRow() {
        val rows = Vectors.load("9vibe", "pairing").getJSONArray("rows")
        assertTrue(rows.length() > 600)
        for (i in 0 until rows.length()) {
            val row = rows.getJSONObject(i)
            val expected = if (row.isNull("parsed")) null else row.getJSONObject("parsed").let {
                PairingInput(it.getString("tempKey"), it.optString("tail").ifEmpty { null }, it.optString("fp2").ifEmpty { null })
            }
            assertEquals(row.toString(), expected, PairingInput.parse(row.getString("input")))
        }
    }
}
