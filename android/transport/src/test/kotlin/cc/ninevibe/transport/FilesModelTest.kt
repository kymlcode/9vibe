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

/** FilesModel against a scripted host: what the screen shows when answers arrive late, out of order, or not at all. */
class FilesModelTest {
    private fun listing(path: String, parent: String = "/", names: List<String> = emptyList()): JSONObject =
        (ok(
            "currentPath" to path, "parentPath" to parent, "truncated" to false,
            "files" to JSONArray(names.map { JSONObject().put("name", it).put("path", "$path/$it").put("type", "file").put("size", 5).put("modified", 1_700_000_000_000L) }),
        ).first() as JSONObject)

    private fun dirOf(items: List<Any?>) = (items.firstOrNull() as? Map<*, *>)?.get("dirPath") as? String
    private fun loaded(m: FilesModel) = (m.folder as? FilesModel.FolderState.Loaded)?.listing

    private val pixel = object : ShownImage { override val originalWidth = 64; override val originalHeight = 48; override val wasShrunk = false }
    private val decoder: suspend (ByteArray) -> ShownImage = { bytes ->
        if (bytes.size > 8 && bytes[0] == 0x89.toByte() && bytes[1] == 'P'.code.toByte()) pixel else throw RemoteImage.DecodeError.Unreadable
    }

    private suspend fun model(reply: (String, List<Any?>) -> List<Any?>?): Triple<FilesModel, FakeWire, HostConnection> {
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = reply
        return Triple(FilesModel(RemoteFiles { conn }, decoder), wire, conn)
    }

    private fun failed(m: FilesModel) = (m.folder as? FilesModel.FolderState.Failed)?.failure

    @Test fun anOlderAnswerThatArrivesLateIsDropped() = runBlocking<Unit> {
        val (m, wire, _) = model { _, _ -> null }
        val a = async(start = CoroutineStart.UNDISPATCHED) { m.open("/a") }
        val b = async(start = CoroutineStart.UNDISPATCHED) { m.open("/b") }
        assertEquals(2, wire.acks.size)
        wire.acks[1].third(listOf(listing("/b", names = listOf("b"))))      // B answers first, then A, which is stale by now
        wire.acks[0].third(listOf(listing("/a", names = listOf("a"))))
        a.await(); b.await()
        assertEquals("the screen shows the folder the user asked for last", "/b", loaded(m)?.path)
        assertEquals(listOf("b"), loaded(m)?.entries?.map { it.name })
    }

    @Test fun answersInOrderAlsoEndOnTheLastFolder() = runBlocking<Unit> {
        val (m, wire, _) = model { _, _ -> null }
        val a = async(start = CoroutineStart.UNDISPATCHED) { m.open("/a") }
        val b = async(start = CoroutineStart.UNDISPATCHED) { m.open("/b") }
        wire.acks[0].third(listOf(listing("/a"))); wire.acks[1].third(listOf(listing("/b")))
        a.await(); b.await()
        assertEquals("/b", loaded(m)?.path)
    }

    @Test fun reloadKeepsWhatIsOnScreenUntilTheAnswerArrives() = runBlocking<Unit> {
        var version = 1
        val (m, wire, _) = model { _, _ -> listOf(listing("/home", names = listOf("v$version"))) }
        m.open(null)
        assertEquals(listOf("v1"), loaded(m)?.entries?.map { it.name })
        version = 2
        wire.ackReply = null
        val reload = async(start = CoroutineStart.UNDISPATCHED) { m.reload() }
        assertEquals("no spinner flash over a folder that is already showing", listOf("v1"), loaded(m)?.entries?.map { it.name })
        wire.acks.last().third(listOf(listing("/home", names = listOf("v2")))); reload.await()
        assertEquals(listOf("v2"), loaded(m)?.entries?.map { it.name })
    }

    @Test fun aNewFolderShowsTheSpinnerNotTheOldFolder() = runBlocking<Unit> {
        val (m, wire, _) = model { _, items -> listOf(listing(dirOf(items) ?: "/home")) }
        m.open("/a")
        wire.ackReply = null
        val next = async(start = CoroutineStart.UNDISPATCHED) { m.open("/b") }
        assertTrue("another folder must not be shown under the new folder's name", m.folder === FilesModel.FolderState.Loading)
        wire.acks.last().third(listOf(listing("/b"))); next.await()
        assertEquals("/b", loaded(m)?.path)
    }

    @Test fun upGoesToTheListingsParentAndStopsAtTheTop() = runBlocking<Unit> {
        val (m, wire, _) = model { _, items -> val p = dirOf(items) ?: "/h/me"; listOf(listing(p, parent = "/")) }
        m.open("/h"); m.up()
        assertEquals("/", loaded(m)?.path)
        val before = wire.emitted("getFiles").size
        m.up()
        assertEquals("at the top there is nowhere to go and nothing is asked", before, wire.emitted("getFiles").size)
    }

    @Test fun failuresBecomeMessagesNotCrashes() = runBlocking<Unit> {
        val cases = listOf("Access denied" to FilesModel.Failure.AccessDenied, "Directory not found" to FilesModel.Failure.NotFound, "ENOENT: boom" to FilesModel.Failure.Host("ENOENT: boom"))
        for ((text, expected) in cases) {
            val (m, _, _) = model { _, _ -> refused(text) }
            m.open(null)
            assertEquals(text, expected, failed(m))
        }
        val (m, wire, _) = model { _, _ -> null }
        val job = async(start = CoroutineStart.UNDISPATCHED) { m.open(null) }
        wire.elapse(); job.await()
        assertEquals("a host that never answers is a failure, not an endless spinner", FilesModel.Failure.TimedOut, failed(m))
        val gone = FilesModel(RemoteFiles { null })
        gone.open(null)
        assertEquals(FilesModel.Failure.NotConnected, failed(gone))
    }

    @Test fun aFolderThatCannotBeOpenedLeavesThePersonWhereTheyWere() = runBlocking<Unit> {
        val (m, wire, _) = model { _, items ->
            val p = dirOf(items) ?: "/home"
            if (p == "/home/.ssh") refused("Access denied") else listOf(listing(p, parent = "/", names = listOf("x")))
        }
        m.open("/home"); m.open("/home/.ssh")
        assertEquals("still showing the folder that worked, not an error screen with no way out", "/home", loaded(m)?.path)
        assertEquals(FilesModel.Failure.AccessDenied, m.notice)
        m.reload()
        assertEquals("refresh reloads the folder on screen, not the one that was refused", "/home", dirOf(wire.emitted("getFiles").last()))
        assertNull("a later success clears the notice", m.notice)
    }

    @Test fun anOlderFailureThatArrivesLateIsDropped() = runBlocking<Unit> {
        val (m, wire, _) = model { _, items -> listOf(listing(dirOf(items) ?: "/home", names = listOf("ok"))) }
        m.open("/home")
        wire.ackReply = null
        val bad = async(start = CoroutineStart.UNDISPATCHED) { m.open("/bad") }
        val good = async(start = CoroutineStart.UNDISPATCHED) { m.open("/good") }
        wire.acks[1].third(listOf(listing("/good", names = listOf("ok"))))      // /good answers, then the refusal for /bad, which is stale
        wire.acks[0].third(refused("Access denied"))
        bad.await(); good.await()
        assertEquals("/good", loaded(m)?.path)
        assertNull("no alert from a folder the person has already moved on from", m.notice)
    }

    @Test fun theHiddenFilesSwitchDoesNotClaimAStateThatFailedToLoad() = runBlocking<Unit> {
        var offline = false
        val (m, _, _) = model { _, _ -> if (offline) refused("Directory not found") else listOf(listing("/home", names = listOf("a"))) }
        m.open(null)
        assertFalse(m.showHidden)
        offline = true
        m.toggleHidden()
        assertFalse("the list on screen is still the one without hidden files, so the switch stays off", m.showHidden)
        assertEquals(FilesModel.Failure.NotFound, m.notice)
        offline = false
        m.toggleHidden()
        assertTrue(m.showHidden)
    }

    @Test fun aPipeIsNeverRead() = runBlocking<Unit> {
        val (m, wire, _) = model { _, _ -> null }
        val state = m.readText(RemoteFiles.Entry("random", "/dev/random", RemoteFiles.Kind.File, null, null))
        assertEquals(FilesModel.TextState.Unavail(Unavailable.NotAFile), state)
        assertTrue("a read of a pipe or device never ends and blocks the computer's host", wire.emitted("readFile").isEmpty())
    }

    @Test fun theFirstLoadFailingHasNothingToFallBackTo() = runBlocking<Unit> {
        val (m, _, _) = model { _, _ -> refused("Access denied") }
        m.open(null)
        assertEquals(FilesModel.Failure.AccessDenied, failed(m)); assertNull(m.notice)
    }

    @Test fun toggleHiddenAsksAgainWithTheFlag() = runBlocking<Unit> {
        val (m, wire, _) = model { _, _ -> listOf(listing("/home")) }
        m.open(null); m.toggleHidden()
        assertEquals(listOf(false, true), wire.emitted("getFiles").map { (it.first() as Map<*, *>)["showHidden"] })
    }

    @Test fun aFileThatCannotBeShownAsksNothing() = runBlocking<Unit> {
        val (m, wire, _) = model { _, _ -> null }
        assertEquals(FilesModel.TextState.Unavail(Unavailable.TooLarge(70_000)), m.readText(RemoteFiles.Entry("big.log", "/big.log", RemoteFiles.Kind.File, 70_000, null)))
        assertEquals(FilesModel.TextState.Unavail(Unavailable.Binary), m.readText(RemoteFiles.Entry("a.zip", "/a.zip", RemoteFiles.Kind.Binary, 10, null)))
        assertTrue("no round trip for a file that can only fail", wire.emitted("readFile").isEmpty())
    }

    @Test fun readingMapsTheHostsAnswers() = runBlocking<Unit> {
        val (m, _, _) = model { _, items ->
            when ((items.first() as Map<*, *>)["filePath"]) {
                "/ok.txt" -> ok("content" to "hello")
                "/png.txt" -> ok("content" to "\u0000\u0000\u0000")
                "/denied.txt" -> refused("Access denied")
                else -> null
            }
        }
        fun entry(n: String) = RemoteFiles.Entry(n, "/$n", RemoteFiles.Kind.File, 3, null)
        assertEquals(FilesModel.TextState.Loaded("hello"), m.readText(entry("ok.txt")))
        assertEquals("content that is not text, behind a text-looking name", FilesModel.TextState.Unavail(Unavailable.Binary), m.readText(entry("png.txt")))
        assertEquals(FilesModel.TextState.Failed(FilesModel.Failure.AccessDenied), m.readText(entry("denied.txt")))
    }

    // file management

    @Test fun createRenameDeleteAskTheHostAndReloadTheFolder() = runBlocking<Unit> {
        val (m, wire, _) = model { event, items ->
            if (event == "getFiles") listOf(listing(dirOf(items) ?: "/home", names = listOf("a.txt"))) else listOf(JSONObject().put("success", true))
        }
        m.open(null)
        assertTrue(m.createItem("  new.txt ", isFolder = false))
        assertEquals(mapOf("itemPath" to "/home/new.txt", "type" to "file"), wire.emitted("createItem").single().first())
        val entry = loaded(m)!!.entries.first()
        assertTrue(m.rename(entry, "b.txt"))
        assertTrue(m.rename(entry, "a.txt"))                         // the same name: nothing to do
        assertEquals(1, wire.emitted("renameItem").size)
        assertTrue(m.delete(entry))
        assertEquals(1, wire.emitted("deleteItem").size)
        assertEquals("every change reloads", 4, wire.emitted("getFiles").size)
        assertFalse(m.createItem("a/b", false)); assertEquals(FilesModel.Failure.InvalidName, m.notice)
        assertFalse(m.rename(entry, "..")); assertEquals(FilesModel.Failure.InvalidName, m.notice)
    }

    @Test fun aRefusedChangeSetsTheNoticeAndKeepsTheFolder() = runBlocking<Unit> {
        val (m, _, _) = model { event, _ -> if (event == "getFiles") listOf(listing("/home", names = listOf("a.txt"))) else refused("Item already exists") }
        m.open(null)
        assertFalse(m.createItem("a.txt", false))
        assertEquals(FilesModel.Failure.AlreadyExists, m.notice)
        assertEquals("/home", loaded(m)?.path)
        assertEquals(FilesModel.Failure.AlreadyExists, m.saveText("/home/a.txt", "x"))
        val offline = FilesModel(RemoteFiles { null })
        assertFalse(offline.createItem("x", false)); assertEquals(FilesModel.Failure.NotConnected, offline.notice)
    }

    @Test fun savingWritesAndReloads() = runBlocking<Unit> {
        val (m, wire, _) = model { event, _ -> if (event == "getFiles") listOf(listing("/home")) else listOf(JSONObject().put("success", true)) }
        m.open(null)
        assertNull(m.saveText("/home/a.txt", "héllo"))
        assertEquals("héllo", (wire.emitted("writeFile").single().first() as Map<*, *>)["content"])
        assertEquals(2, wire.emitted("getFiles").size)
    }

    // project search

    @Test fun projectSearchKeepsOnlyTheLatestAnswer() = runBlocking<Unit> {
        val (m, wire, _) = model { event, items -> if (event == "getFiles") listOf(listing("/repo")) else null }
        m.open("/repo")
        val first = async(start = CoroutineStart.UNDISPATCHED) { m.runProjectSearch("App", FilesModel.SearchScope.Files) }
        val second = async(start = CoroutineStart.UNDISPATCHED) { m.runProjectSearch("Main", FilesModel.SearchScope.Files) }
        assertTrue(m.searching)
        val hit = { name: String -> ok("files" to JSONArray().put(JSONObject().put("name", name).put("path", "/repo/src/$name").put("type", "file").put("size", 4))) }
        val acks = wire.acks.filter { it.first == "searchFiles" }
        acks[1].third(hit("Main.kt")); acks[0].third(hit("App.kt"))
        first.await(); second.await()
        assertEquals(listOf("src/Main.kt"), m.fileSearchHits.map { it.relativePath })
        assertFalse(m.searching)
    }

    @Test fun shortOrEmptyQueriesAskNothing() = runBlocking<Unit> {
        val (m, wire, _) = model { event, _ -> if (event == "getFiles") listOf(listing("/repo")) else null }
        m.open("/repo")
        m.runProjectSearch("a", FilesModel.SearchScope.Files)
        m.runProjectSearch("   ", FilesModel.SearchScope.Code)
        m.runProjectSearch("x", FilesModel.SearchScope.Folder)
        assertTrue(wire.emitted("searchFiles").isEmpty() && wire.emitted("searchInFiles").isEmpty())
        assertFalse(m.searching)
    }

    @Test fun codeSearchRunsWithTheCaseFlagAndFailuresClearTheResults() = runBlocking<Unit> {
        var fail = false
        val (m, wire, _) = model { event, _ ->
            when {
                event == "getFiles" -> listOf(listing("/repo"))
                fail -> refused("Access denied")
                else -> ok("results" to JSONArray().put(JSONObject().put("path", "/repo/a.kt").put("matches", JSONArray().put(JSONObject().put("line", 12).put("column", 5).put("lineText", "let token = 42").put("matchLength", 5)))))
            }
        }
        m.open("/repo")
        m.runProjectSearch("token", FilesModel.SearchScope.Code, caseSensitive = true)
        assertEquals(12, m.codeSearchResults.single().matches.single().line)
        assertEquals(true, (wire.emitted("searchInFiles").single().first() as Map<*, *>)["caseSensitive"])
        fail = true
        m.runProjectSearch("token", FilesModel.SearchScope.Code)
        assertEquals(FilesModel.Failure.AccessDenied, m.searchError); assertTrue(m.codeSearchResults.isEmpty())
        m.clearProjectSearch(); assertNull(m.searchError)
    }

    @Test fun everyChangeIsAnnounced() = runBlocking<Unit> {
        val (m, _, _) = model { _, _ -> listOf(listing("/home")) }
        var n = 0
        m.onChange = { n++ }
        m.open(null)
        assertTrue(n >= 2)
    }

    // big files and pictures (download)

    private fun frames(wire: FakeWire, id: Long, bytes: ByteArray) {
        var at = 0
        while (at < bytes.size) { val to = minOf(at + 16_384, bytes.size); wire.host("file-bin", frame(id, at.toLong(), bytes.copyOfRange(at, to))); at = to }
    }

    private suspend fun fileHost(files: Map<String, ByteArray>): Triple<FilesModel, FakeWire, HostConnection> {
        var next = 10L
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items ->
            val path = (items.firstOrNull() as? Map<*, *>)?.get("filePath") as? String ?: ""
            val bytes = files[path]
            when {
                bytes == null -> refused("Not found")
                event == "readFile" ->
                    if (bytes.size > 65_536) ok("content" to "", "streamInstead" to true, "size" to bytes.size) else ok("content" to String(bytes, Charsets.UTF_8))
                event == "download:start" -> { next += 1; frames(wire, next, bytes); downloadAck(bytes.size.toLong(), next, path.substringAfterLast('/')) }
                else -> null
            }
        }
        return Triple(FilesModel(RemoteFiles { conn }, decoder), wire, conn)
    }

    private fun entry(name: String, size: Long, kind: RemoteFiles.Kind = RemoteFiles.Kind.File) = RemoteFiles.Entry(name, "/$name", kind, size, null)
    private fun png(n: Int = 2000) = ByteArray(n) { 7 }.also { it[0] = 0x89.toByte(); it[1] = 'P'.code.toByte() }

    @Test fun aBigTextFileIsDownloadedAndShownWithProgress() = runBlocking<Unit> {
        val text = "line of a log, with ünïcode 世界\n".repeat(4000)
        val (m, wire, _) = fileHost(mapOf("/big.log" to text.toByteArray()))
        val seen = mutableListOf<Long>()
        val state = m.load(entry("big.log", text.toByteArray().size.toLong())) { r, _ -> seen += r }
        val preview = ((state as FilesModel.ViewState.Loaded).content as FilesModel.Content.Text).preview
        assertEquals(text, preview.text); assertFalse(preview.isTruncated)
        assertEquals("known to be over 64 KiB: no wasted round trip", 0, wire.emitted("readFile").size)
        assertEquals(1, wire.emitted("download:start").size)
        assertTrue(seen.isNotEmpty() && seen == seen.sorted())
    }

    @Test fun aVeryLongTextShowsTheFirstHalfMegabyteAndSaysSo() = runBlocking<Unit> {
        val text = "0123456789abcdef世\n".repeat(70_000)
        val (m, _, _) = fileHost(mapOf("/huge.txt" to text.toByteArray()))
        val state = m.load(entry("huge.txt", text.toByteArray().size.toLong()))
        val preview = ((state as FilesModel.ViewState.Loaded).content as FilesModel.Content.Text).preview
        assertTrue(preview.isTruncated)
        assertTrue(preview.shownBytes <= RemoteFiles.TEXT_PREVIEW_LIMIT && preview.shownBytes > RemoteFiles.TEXT_PREVIEW_LIMIT - 4)
        assertEquals(text.toByteArray().size, preview.totalBytes)
        assertFalse("the cut did not land inside a character", preview.text.contains('�'))
        assertTrue(text.startsWith(preview.text))
    }

    @Test fun aSmallTextFileStillUsesOneRequest() = runBlocking<Unit> {
        val (m, wire, _) = fileHost(mapOf("/a.txt" to "hello".toByteArray()))
        val state = m.load(entry("a.txt", 5))
        assertEquals("hello", (((state as FilesModel.ViewState.Loaded).content) as FilesModel.Content.Text).preview.text)
        assertEquals(0, wire.emitted("download:start").size)
    }

    @Test fun aFileThatGrewPastSixtyFourKiBSinceTheListingIsDownloaded() = runBlocking<Unit> {
        val (m, wire, _) = fileHost(mapOf("/grew.log" to ByteArray(70_000) { 0x61 }))
        val state = m.load(entry("grew.log", 100))
        assertEquals(70_000, (((state as FilesModel.ViewState.Loaded).content) as FilesModel.Content.Text).preview.totalBytes)
        assertEquals(1, wire.emitted("readFile").size); assertEquals(1, wire.emitted("download:start").size)
    }

    @Test fun anImageIsDownloadedAndDecoded() = runBlocking<Unit> {
        val bytes = png()
        val (m, wire, _) = fileHost(mapOf("/photo.PNG" to bytes))
        val state = m.load(entry("photo.PNG", bytes.size.toLong()))
        val image = ((state as FilesModel.ViewState.Loaded).content as FilesModel.Content.Image).image
        assertEquals(64, image.originalWidth); assertEquals(48, image.originalHeight)
        assertEquals("an image is never read as text", 0, wire.emitted("readFile").size)
    }

    @Test fun bytesThatAreNotAPictureAreAFailureNotACrash() = runBlocking<Unit> {
        val (m, _, _) = fileHost(mapOf("/fake.png" to ByteArray(2000) { 0x41 }, "/empty.png" to ByteArray(0)))
        assertEquals(FilesModel.ViewState.Failed(FilesModel.Failure.BadImage), m.load(entry("fake.png", 2000)))
        assertEquals(FilesModel.ViewState.Failed(FilesModel.Failure.BadImage), m.load(entry("empty.png", 0)))
    }

    @Test fun anythingOverThePhonesLimitAsksNothing() = runBlocking<Unit> {
        val (m, wire, _) = fileHost(emptyMap())
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.TooLarge(RemoteFiles.DOWNLOAD_LIMIT + 1)), m.load(entry("scan.png", RemoteFiles.DOWNLOAD_LIMIT + 1)))
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.TooLarge(30_000_000)), m.load(entry("dump.log", 30_000_000)))
        assertTrue(wire.emitted("download:start").isEmpty() && wire.emitted("readFile").isEmpty())
    }

    @Test fun aBigFileThatIsNotTextSaysSo() = runBlocking<Unit> {
        val (m, _, _) = fileHost(mapOf("/blob.dat" to ByteArray(100_000) { (it * 7).toByte() }))
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.Binary), m.load(entry("blob.dat", 100_000)))
    }

    @Test fun aPipeAFolderAndAnArchiveAreNeverAskedFor() = runBlocking<Unit> {
        val (m, wire, _) = fileHost(emptyMap())
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.NotAFile), m.load(RemoteFiles.Entry("random", "/dev/random", RemoteFiles.Kind.File, null, null)))
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.Binary), m.load(RemoteFiles.Entry("dir", "/dir", RemoteFiles.Kind.Folder, null, null)))
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.Binary), m.load(entry("a.zip", 10, RemoteFiles.Kind.Binary)))
        assertTrue(wire.emitted("download:start").isEmpty() && wire.emitted("readFile").isEmpty())
    }

    @Test fun leavingTheScreenCancelsTheDownloadAndTellsTheComputer() = runBlocking<Unit> {
        val (m, wire, _) = fileHost(emptyMap())
        wire.ackReply = { event, _ -> if (event == "download:start") downloadAck(500_000, 77, "x.log") else null }
        val job = async(start = CoroutineStart.UNDISPATCHED) { m.load(entry("x.log", 500_000)) }
        wire.host("file-bin", frame(77, 0, ByteArray(1000) { 0x61 }))
        job.cancel()
        assertEquals(FilesModel.ViewState.Cancelled, runCatching { job.await() }.getOrElse { FilesModel.ViewState.Cancelled })
        assertEquals(1, wire.emitted("download:cancel").size)
    }

    @Test fun theLinkDroppingDuringADownloadIsNotConnectedAtOnce() = runBlocking<Unit> {
        val (m, wire, _) = fileHost(emptyMap())
        wire.ackReply = { event, _ -> if (event == "download:start") downloadAck(500_000, 78, "x.log") else null }
        val job = async(start = CoroutineStart.UNDISPATCHED) { m.load(entry("x.log", 500_000)) }
        wire.drop()
        assertEquals(FilesModel.ViewState.Failed(FilesModel.Failure.NotConnected), job.await())
    }

    @Test fun aCancelTapEndsInCancelledEvenWhenTheWorkAlreadyFinished() = runBlocking<Unit> {
        val bytes = png()
        val (m, _, _) = fileHost(mapOf("/p.png" to bytes))
        val control = OpenControl()
        control.cancel()
        val job = async(start = CoroutineStart.UNDISPATCHED) { m.load(entry("p.png", bytes.size.toLong()), control) }
        assertEquals("the picture arrived and decoded, but the person pressed Cancel", FilesModel.ViewState.Cancelled, job.await())
        assertFalse(control.leftScreen)
    }

    @Test fun transferFailuresAndOpenedResultsMapToScreenStates() {
        for (e in listOf(RemoteFiles.FileError.Stalled, RemoteFiles.FileError.Incomplete, RemoteFiles.FileError.BadTransfer("x"))) assertEquals(FilesModel.Failure.TransferFailed, FilesModel.failure(e))
        assertEquals(FilesModel.Failure.TimedOut, FilesModel.failure(HostError.Timeout))
        assertEquals(FilesModel.Failure.NotConnected, FilesModel.failure(HostError.ConnectionLost("x")))
        assertEquals(FilesModel.Failure.NotConnected, FilesModel.failure(HostError.NotAdmitted))
        assertEquals(FilesModel.Failure.Other, FilesModel.failure(RemoteFiles.FileError.TooLarge(5)))
        assertEquals(FilesModel.Failure.Other, FilesModel.failure(IllegalStateException()))
        assertEquals(FilesModel.ViewState.Unavail(Unavailable.TooLarge(7)), FilesModel.viewState(Opened.Unavail(Unavailable.TooLarge(7))))
        assertEquals(FilesModel.ViewState.Cancelled, FilesModel.viewState(Opened.Cancelled))
        assertEquals(FilesModel.ViewState.Failed(FilesModel.Failure.BadImage), FilesModel.viewState(Opened.Failed(RemoteFiles.FileError.BadImage)))
        val preview = TextPreview("x", 1, 1)
        assertEquals(FilesModel.ViewState.Loaded(FilesModel.Content.Text(preview)), FilesModel.viewState(Opened.Text(preview)))
    }
}
