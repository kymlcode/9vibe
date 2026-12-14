package cc.ninevibe.android

import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.ComputerStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class ComputerStoreTest {
    private fun sample(id: String = "6F1C2B9E-0000-4000-8000-000000000001", pending: String? = "ABC123") = Computer(
        id = id, name = "Mac", serverUrl = "https://a.example", apiKeyHead = "sk-abcd1234-qrstuvwx",
        hostX25519 = "x", hostEd25519 = "e", backendUrl = "https://9vibe.cc", pendingTempKey = pending, addedAt = 1_700_000_000_000,
    )

    @Test fun roundTripKeepsEveryField() {
        val list = listOf(sample(), sample(id = "b", pending = null).copy(backendUrl = null, name = ""))
        assertEquals(list, Computer.listFromJson(Computer.listToJson(list)))
    }

    @Test fun secretAccountIsLowerCasedId() {
        assertEquals("tail.6f1c2b9e-0000-4000-8000-000000000001", sample().secretAccount)
    }

    @Test fun badRowsAreSkippedAndGarbageIsEmpty() {
        val text = """[{"id":"a"}, ${sample().toJson()}, 3]"""
        assertEquals(listOf(sample()), Computer.listFromJson(text))
        assertTrue(Computer.listFromJson("not json").isEmpty())
        assertNull(Computer.fromJson(sample().toJson().put("hostX25519", "")))
    }

    @Test fun storeReplacesTheFileWhole() {
        val dir = Files.createTempDirectory("store").toFile()
        try {
            val store = ComputerStore(dir)
            assertTrue(store.load().isEmpty())
            store.save(listOf(sample()))
            store.save(listOf(sample(), sample(id = "b")))
            assertEquals(2, store.load().size)
            assertFalse("no temp file left behind", File(dir, "computers.json.tmp").exists())
        } finally {
            dir.deleteRecursively()
        }
    }
}
