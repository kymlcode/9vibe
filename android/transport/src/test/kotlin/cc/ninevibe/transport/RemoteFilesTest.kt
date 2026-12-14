package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The listing, reading, editing and search calls against a scripted host (feeds JSONObject like the real wire). */
class RemoteFilesTest {
    private fun row(name: String, type: String = "file", size: Any? = 10, path: String = "/home/me/$name", modified: Any? = 1_700_000_000_000L) =
        JSONObject().put("name", name).put("path", path).put("type", type).put("size", size ?: JSONObject.NULL).put("modified", modified ?: JSONObject.NULL)

    private fun listing(vararg rows: JSONObject, truncated: Boolean = false, current: String = "/home/me", parent: String = "/home") =
        ok("files" to JSONArray(rows.toList()), "currentPath" to current, "parentPath" to parent, "truncated" to truncated)

    private suspend fun host(reply: (String, List<Any?>) -> List<Any?>?): Pair<RemoteFiles, FakeWire> {
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = reply
        return RemoteFiles { conn } to wire
    }

    @Test fun listingHomeSendsAnObjectWithNoPath() = runBlocking {
        val (rf, wire) = host { _, _ -> listing() }
        rf.list()
        assertEquals(mapOf("showHidden" to false), wire.emitted("getFiles").single().first())
    }

    @Test fun listingAFolderSendsItsPathAndTheHiddenFlag() = runBlocking {
        val (rf, wire) = host { _, _ -> listing() }
        rf.list("/home/me/src", showHidden = true)
        assertEquals(mapOf("showHidden" to true, "dirPath" to "/home/me/src"), wire.emitted("getFiles").single().first())
    }

    @Test fun readSendsAnObjectWithFilePath() = runBlocking {
        val (rf, wire) = host { _, _ -> ok("content" to "hello") }
        assertEquals("hello", rf.readText("/a/b.txt").content)
        assertEquals(mapOf("filePath" to "/a/b.txt"), wire.emitted("readFile").single().first())
    }

    @Test fun theListingIsParsedAndKeptInTheHostsOrder() = runBlocking {
        val (rf, _) = host { _, _ -> listing(row("src", "folder", size = null), row("a.txt", size = 12), row("z.bin", "binary", size = 4096)) }
        val l = rf.list()
        assertEquals(listOf("src", "a.txt", "z.bin"), l.entries.map { it.name })
        assertEquals(listOf(RemoteFiles.Kind.Folder, RemoteFiles.Kind.File, RemoteFiles.Kind.Binary), l.entries.map { it.kind })
        assertNull(l.entries[0].size); assertEquals(12L, l.entries[1].size)
        assertEquals(1_700_000_000_000.0, l.entries[1].modified!!, 0.0)
        assertFalse(l.isTop); assertFalse(l.truncated)
    }

    @Test fun theTopOfTheDiskIsItsOwnParent() = runBlocking {
        val (rf, _) = host { _, _ -> listing(current = "/", parent = "/") }
        assertTrue(rf.list("/").isTop)
    }

    @Test fun kindComesFromTheTypeFieldNotFromPosition() = runBlocking {
        val (rf, _) = host { _, _ -> listing(row("a.txt"), row("linked", "folder", size = null)) }
        val l = rf.list()
        assertEquals(RemoteFiles.Kind.Folder, l.entries[1].kind)
    }

    @Test fun truncationIsReported() = runBlocking {
        val (rf, _) = host { _, _ -> listing(truncated = true) }
        assertTrue(rf.list().truncated)
    }

    @Test fun entriesWithoutNameOrPathAreSkippedNotFatal() = runBlocking {
        val (rf, _) = host { _, _ -> listing(JSONObject().put("path", "/x"), JSONObject().put("name", "x"), row("ok")) }
        assertEquals(listOf("ok"), rf.list().entries.map { it.name })
    }

    @Test fun anUnknownTypeIsTreatedAsAFile() = runBlocking {
        val (rf, _) = host { _, _ -> listing(row("x", "weird")) }
        assertEquals(RemoteFiles.Kind.File, rf.list().entries.single().kind)
    }

    @Test fun previewDownloadAndImageRulesFollowKindAndSize() {
        fun e(name: String, kind: RemoteFiles.Kind, size: Long?) = RemoteFiles.Entry(name, "/$name", kind, size, null)
        assertTrue(e("a.txt", RemoteFiles.Kind.File, 65_536).canPreview)
        assertFalse(e("a.txt", RemoteFiles.Kind.File, 65_537).canPreview)
        assertFalse(e("a", RemoteFiles.Kind.Folder, null).canPreview)
        assertFalse(e("z.zip", RemoteFiles.Kind.Binary, 10).canPreview)
        assertFalse("a pipe has no size", e("pipe", RemoteFiles.Kind.File, null).canPreview)
        assertTrue(e("big.log", RemoteFiles.Kind.File, 25L * 1024 * 1024).canDownload)
        assertFalse(e("big.log", RemoteFiles.Kind.File, 25L * 1024 * 1024 + 1).canDownload)
        assertFalse(e("pipe", RemoteFiles.Kind.File, null).canDownload)
        assertFalse(e("z.zip", RemoteFiles.Kind.Binary, 10).canDownload)
        assertTrue(e("Photo.JPG", RemoteFiles.Kind.File, 5).isImage)
        assertFalse("svg is text", e("a.svg", RemoteFiles.Kind.File, 5).isImage)
        assertFalse("a hidden file called png has no extension", e(".png", RemoteFiles.Kind.File, 5).isImage)
        assertFalse(e("png", RemoteFiles.Kind.File, 5).isImage)
    }

    @Test fun aPipeIsListedAsAFileWithNoSizeAndIsNotPreviewable() = runBlocking {
        val (rf, _) = host { _, _ -> listing(row("pipe", size = null)) }
        val e = rf.list().entries.single()
        assertEquals(RemoteFiles.Kind.File, e.kind); assertNull(e.size); assertFalse(e.canPreview)
    }

    @Test fun hostErrorTextsMapToTheirCases() = runBlocking {
        val table = listOf<Pair<String, (Throwable) -> Boolean>>(
            "Access denied" to { it === RemoteFiles.FileError.AccessDenied },
            "Directory not found" to { it === RemoteFiles.FileError.NotFound },
            "File not found" to { it === RemoteFiles.FileError.NotFound },
            "Not found" to { it === RemoteFiles.FileError.NotFound },
            "Item already exists" to { it === RemoteFiles.FileError.AlreadyExists },
            "Cannot open binary file" to { it === RemoteFiles.FileError.Binary },
            "Not a regular file" to { it === RemoteFiles.FileError.NotAFile },
            "Not a file" to { it === RemoteFiles.FileError.NotAFile },
            "EACCES: permission denied, scandir '/x'" to { it === RemoteFiles.FileError.AccessDenied },
            "EPERM: operation not permitted" to { it === RemoteFiles.FileError.AccessDenied },
            "File too large (max 1048576 bytes)" to { it is RemoteFiles.FileError.TooLarge },
            "Something else" to { (it as? RemoteFiles.FileError.Host)?.message == "Something else" },
        )
        for ((text, check) in table) {
            val (rf, _) = host { _, _ -> refused(text) }
            try { rf.list("/x"); fail("must throw for $text") } catch (e: RemoteFiles.FileError) { assertTrue("$text -> $e", check(e)) }
        }
    }

    @Test fun aFileOverSixtyFourKiBIsNotAnEmptyFile() = runBlocking {
        val (rf, _) = host { _, _ -> ok("content" to "", "streamInstead" to true, "size" to 70_000) }
        try { rf.readText("/big.log"); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertEquals(70_000L, e.bytes) }
    }

    @Test fun binaryContentBehindATextNameIsRefused() = runBlocking {
        val (rf, _) = host { _, _ -> ok("content" to "PNG\u0000\u0001") }
        try { rf.readText("/x.txt"); fail() } catch (e: RemoteFiles.FileError.Binary) {}
        val (rf2, _) = host { _, _ -> ok("content" to "\uFFFD".repeat(30) + "x".repeat(70)) }
        try { rf2.readText("/x.txt"); fail("more than 5 % replacement characters is not text") } catch (e: RemoteFiles.FileError.Binary) {}
        val (rf3, _) = host { _, _ -> ok("content" to "\uFFFD" + "x".repeat(99)) }
        assertEquals(100, rf3.readText("/x.txt").content.length)
    }

    @Test fun anEmptyFileIsAnEmptyString() = runBlocking {
        val (rf, _) = host { _, _ -> ok("content" to "") }
        assertEquals("", rf.readText("/empty").content)
    }

    @Test fun malformedRepliesAreBadRepliesNotCrashes() = runBlocking {
        for (reply in listOf<List<Any?>>(listOf(JSONObject.NULL), listOf("text"), listOf(JSONObject().put("success", true)), emptyList())) {
            val (rf, _) = host { _, _ -> reply }
            try { rf.list(); fail("must fail for $reply") } catch (e: HostError.BadReply) {} catch (e: RemoteFiles.FileError) { fail("$e for $reply") }
        }
    }

    @Test fun noAnswerIsATimeoutAndNoConnectionIsNotConnected() = runBlocking {
        val wire = FakeWire(); val conn = admittedOn(wire)
        val result = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.list() } }
        wire.elapse()
        assertTrue(result.await().exceptionOrNull() === HostError.Timeout)
        try { RemoteFiles { null }.list(); fail() } catch (e: RemoteFiles.FileError.NotConnected) {}
    }

    @Test fun aRequestInFlightFailsAtOnceWhenTheLinkDrops() = runBlocking {
        val wire = FakeWire(); val conn = admittedOn(wire)
        val result = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.list() } }
        wire.drop()
        assertTrue(result.await().exceptionOrNull() is HostError.ConnectionLost)
        assertEquals(0, conn.pendingRequestCount)
    }

    @Test fun everyCallUsesTheCurrentConnection() = runBlocking {
        val wireA = FakeWire(); val a = admittedOn(wireA); wireA.ackReply = { _, _ -> listing() }
        val wireB = FakeWire(); val b = admittedOn(wireB); wireB.ackReply = { _, _ -> listing() }
        var current: HostConnection? = a
        val rf = RemoteFiles { current }
        rf.list(); current = b; rf.list()
        assertEquals(1, wireA.emitted("getFiles").size); assertEquals(1, wireB.emitted("getFiles").size)
    }

    @Test fun childPathAndParentPathRejectTraversalAndJoinCleanly() {
        assertEquals("/a/b.txt", RemoteFiles.childPath("/a", " b.txt "))
        assertEquals("/b", RemoteFiles.childPath("/", "b"))
        assertEquals("C:\\x\\y", RemoteFiles.childPath("C:\\x", "y"))
        for (bad in listOf("", "  ", ".", "..", "a/b", "a\\b", "a\u0000b")) assertNull(bad, RemoteFiles.childPath("/a", bad))
        assertEquals("/a", RemoteFiles.parentPath("/a/b"))
        assertEquals("/", RemoteFiles.parentPath("/a"))
        assertEquals("/a", RemoteFiles.parentPath("/a/b/"))
        assertEquals("C:\\x", RemoteFiles.parentPath("C:\\x\\y"))
        assertNull(RemoteFiles.parentPath("nodir"))
        assertEquals("src/Main.kt", RemoteFiles.relativePath("/p/src/Main.kt", "/p"))
        assertEquals("src/Main.kt", RemoteFiles.relativePath("/p/src/Main.kt", "/p/"))
        assertEquals("/other/x", RemoteFiles.relativePath("/other/x", "/p"))
    }

    @Test fun writeCreateRenameDeleteSendTheExpectedEventsAndMapErrors() = runBlocking {
        val (rf, wire) = host { _, _ -> ok() }
        rf.writeText("/a.txt", "héllo")
        assertEquals(mapOf("filePath" to "/a.txt", "content" to "héllo"), wire.emitted("writeFile").single().first())
        rf.createItem("/d", isFolder = true)
        rf.createItem("/f", isFolder = false)
        assertEquals(listOf(mapOf("itemPath" to "/d", "type" to "folder"), mapOf("itemPath" to "/f", "type" to "file")), wire.emitted("createItem").map { it.first() })
        rf.renameItem("/a", "/b")
        assertEquals(mapOf("oldPath" to "/a", "newPath" to "/b"), wire.emitted("renameItem").single().first())
        rf.deleteItem("/b")
        assertEquals(mapOf("itemPath" to "/b"), wire.emitted("deleteItem").single().first())
        try { rf.writeText("/big", "x".repeat(524_289)); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertEquals(524_289L, e.bytes) }
        rf.writeText("/limit", "x".repeat(524_288))
        wire.ackReply = { _, _ -> refused("Item already exists") }
        try { rf.createItem("/d", true); fail() } catch (e: RemoteFiles.FileError.AlreadyExists) {}
        wire.ackReply = { _, _ -> refused("Access denied") }
        try { rf.deleteItem("/d"); fail() } catch (e: RemoteFiles.FileError.AccessDenied) {}
    }

    @Test fun theWriteLimitCountsUtf8BytesNotCharacters() = runBlocking {
        val (rf, _) = host { _, _ -> ok() }
        try { rf.writeText("/x", "é".repeat(262_145)); fail("524290 bytes") } catch (e: RemoteFiles.FileError.TooLarge) {}
        rf.writeText("/x", "é".repeat(262_144))
    }

    @Test fun fileSearchTrimsAndNeedsTwoCharacters() = runBlocking {
        val (rf, wire) = host { _, _ ->
            ok("files" to JSONArray().put(JSONObject().put("name", "Main.kt").put("path", "/p/src/Main.kt").put("type", "file").put("size", 5))
                .put(JSONObject().put("name", "z.zip").put("path", "/p/z.zip").put("type", "binary").put("size", -1)).put(JSONObject().put("name", "no path")))
        }
        assertEquals(emptyList<Any>(), rf.searchFiles("/p", " a "))
        assertTrue(wire.emitted("searchFiles").isEmpty())
        val hits = rf.searchFiles("/p", "  Ma  ")
        assertEquals(mapOf("workspace" to "/p", "query" to "Ma"), wire.emitted("searchFiles").single().first())
        assertEquals(listOf("src/Main.kt", "z.zip"), hits.map { it.relativePath })
        assertEquals(RemoteFiles.Kind.Binary, hits[1].kind); assertNull("a negative size is no size", hits[1].size)
        assertEquals(5L, hits[0].asEntry.size)
    }

    @Test fun contentSearchParsesMatchesAndDropsEmptyOnes() = runBlocking {
        val (rf, wire) = host { _, _ ->
            ok("results" to JSONArray()
                .put(JSONObject().put("path", "/p/a.kt").put("matches", JSONArray()
                    .put(JSONObject().put("line", 3).put("column", 5).put("lineText", "val x").put("matchLength", 3))
                    .put(JSONObject().put("line", 0).put("lineText", "bad"))
                    .put(JSONObject().put("line", 9))))
                .put(JSONObject().put("path", "/p/b.kt").put("matches", JSONArray().put(JSONObject().put("line", -1))))
                .put(JSONObject().put("path", "").put("matches", JSONArray())))
        }
        assertEquals(emptyList<Any>(), rf.searchInFiles("/p", "   "))
        val r = rf.searchInFiles("/p", " val ", caseSensitive = true)
        assertEquals(mapOf("workspace" to "/p", "query" to "val", "caseSensitive" to true), wire.emitted("searchInFiles").single().first())
        assertEquals(1, r.size); assertEquals("a.kt", r[0].relativePath)
        assertEquals(listOf(RemoteFiles.ContentMatch(3, 5, "val x", 3), RemoteFiles.ContentMatch(9, 1, "", 0)), r[0].matches)
        assertEquals("a.kt", r[0].asEntry.name)
    }

    // hardening: numbers the host could send

    @Test fun numbersOutsideTheRangeAreNoNumbers() {
        assertEquals(5, JsonMaps.exactInt(5.9)); assertEquals(-5, JsonMaps.exactInt(-5.9))
        assertNull(JsonMaps.exactInt(1e300)); assertNull(JsonMaps.exactInt(Double.NaN)); assertNull(JsonMaps.exactInt(Double.POSITIVE_INFINITY))
        assertNull(JsonMaps.exactInt(3_000_000_000L)); assertEquals(3_000_000_000L, JsonMaps.exactLong(3_000_000_000L))
        assertNull(JsonMaps.exactLong("12")); assertNull(JsonMaps.exactLong(null))
    }

    @Test fun aListingWithAbsurdNumbersIsShownNotCrashed() = runBlocking {
        val (rf, _) = host { _, _ ->
            listing(row("a", size = 1e300), row("b", size = -4), row("c", size = 3_000_000_000L, modified = 1e300), row("d", size = "12"))
        }
        val l = rf.list().entries
        assertEquals(listOf(null, null, 3_000_000_000L, null), l.map { it.size })
        assertNull("a time past +-1e14 ms is dropped", l[2].modified)
        assertFalse("a file over 2 GiB is no pipe: it has a size", l[2].size == null)
    }

    @Test fun theTextOfAnImageNameDecidesNothingAboutBytes() {
        assertTrue(RemoteFiles.IMAGE_EXTENSIONS.containsAll(listOf("png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif")))
        assertFalse("svg" in RemoteFiles.IMAGE_EXTENSIONS)
    }
}
