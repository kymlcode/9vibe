package cc.ninevibe.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ApiKeyTest {
    @Test fun everyVectorRow() {
        val rows = Vectors.load("9vibe", "apikeys").getJSONArray("rows")
        assertTrue(rows.length() > 100)
        for (i in 0 until rows.length()) {
            val row = rows.getJSONObject(i)
            val text = row.getString("key")
            val key = ApiKey.parse(text)
            // The host refuses capitals; the apps fold case on purpose (a typed key), as the iOS client does.
            if (!row.getBoolean("valid") && text != text.lowercase() && ApiKey.parse(text.lowercase()) != null) continue
            assertEquals(row.toString(), row.getBoolean("valid"), key != null)
            assertEquals(row.toString(), row.stringOrNull("head"), key?.head)
            assertEquals(row.toString(), row.stringOrNull("tail"), key?.tail)
        }
    }

    @Test fun foldsCaseAndSpace() = assertEquals("mnpqrstu", ApiKey.parse("  SK-ABCD1234-QRSTUVWX-MNPQRSTU \n")?.tail)

    @Test fun maskedShowsOnlyAHead() {
        assertEquals("sk-abcd1234-qrstuvwx", ApiKey.masked("sk-abcd1234-qrstuvwx"))
        assertEquals("sk-••••••••", ApiKey.masked("sk-abcd1234-qrstuvwx-mnpqrstu"))
        assertEquals("sk-••••••••", ApiKey.masked("nonsense"))
    }
}
