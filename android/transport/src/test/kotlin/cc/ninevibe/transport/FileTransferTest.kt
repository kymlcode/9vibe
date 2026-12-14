package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class DownloadAssemblerTest {
    private val content = ByteArray(30) { (it * 3 % 251).toByte() }
    private fun piece(range: IntRange, id: Long = 7) = frame(id, range.first.toLong(), content.copyOfRange(range.first, range.last + 1))
    private fun assembler(size: Int = 30) = DownloadAssembler(7, size, 1000)

    @Test fun inOrderFramesCompleteTheFile() {
        val a = assembler()
        assertEquals(DownloadAssembler.Outcome.Accepted(10), a.accept(piece(0..9)))
        a.accept(piece(10..19)); assertFalse(a.isComplete)
        a.accept(piece(20..29)); assertTrue(a.isComplete)
        assertArrayEquals(content, a.bytes)
    }

    @Test fun reversedFramesCompleteTheFileOnlyWhenEveryByteIsThere() {
        val a = assembler()
        a.accept(piece(20..29)); a.accept(piece(10..19))
        assertFalse(a.isComplete); assertEquals(0, a.contiguousPrefix)
        a.accept(piece(0..9))
        assertTrue(a.isComplete); assertEquals(30, a.contiguousPrefix); assertArrayEquals(content, a.bytes)
    }

    @Test fun aDuplicateFrameChangesNothingAndIsNotCountedTwice() {
        val a = assembler()
        a.accept(piece(0..9))
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(piece(0..9)))
        assertEquals(10, a.received)
    }

    @Test fun overlapKeepsTheFirstBytesAndCountsOnlyTheNewOnes() {
        val a = assembler()
        a.accept(piece(0..14))
        val other = frame(7, 10, ByteArray(10) { 0x55 })       // 10..19: five old bytes, five new
        assertEquals(DownloadAssembler.Outcome.Accepted(5), a.accept(other))
        assertEquals(20, a.received)
        assertArrayEquals(content.copyOfRange(0, 15), a.bytes.copyOfRange(0, 15))
        assertEquals(0x55.toByte(), a.bytes[15])
    }

    @Test fun framesForOtherIdsOrWithoutAHeaderOrPayloadAreIgnored() {
        val a = assembler()
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(piece(0..9, id = 8)))
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(byteArrayOf(1, 2, 3)))
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(frame(7, 0, ByteArray(0))))
        assertEquals(0, a.received)
    }

    @Test fun hostileOffsetsAndLengthsWriteNothingOutsideTheFile() {
        val a = assembler()
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(frame(7, 0xFFFF_FFFFL, byteArrayOf(1, 2))))
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(frame(7, 30, byteArrayOf(1))))
        assertEquals(DownloadAssembler.Outcome.Accepted(3), a.accept(frame(7, 27, byteArrayOf(9, 9, 9, 9, 9, 9))))
        assertEquals(3, a.received); assertEquals(30, a.bytes.size)
    }

    @Test fun anEmptyFileIsCompleteAtOnceAndAcceptsNoBytes() {
        val a = DownloadAssembler(7, 0, 1000)
        assertTrue(a.isComplete)
        assertEquals(DownloadAssembler.Outcome.Ignored, a.accept(frame(7, 0, byteArrayOf(1))))
    }

    @Test fun theSizeIsCheckedAgainstTheLimitBeforeAnythingIsAllocated() {
        try { DownloadAssembler(7, Int.MAX_VALUE, 1000); fail() } catch (e: DownloadAssembler.Violation.BadSize) {}
        try { DownloadAssembler(7, -1, 1000); fail() } catch (e: DownloadAssembler.Violation.BadSize) {}
    }

    @Test fun endlessSeparatePiecesAreRefusedNotTracked() {
        val a = DownloadAssembler(7, 40_000, 100_000)
        try {
            for (i in 0 until 5000) a.accept(frame(7, (i * 2).toLong(), byteArrayOf(1)))
            fail("must refuse")
        } catch (e: DownloadAssembler.Violation.TooFragmented) {}
    }

    @Test fun headerIsLittleEndian() {
        val f = DownloadAssembler.parse(byteArrayOf(0x01, 0x02, 0x03, 0x04, 0x10, 0x00, 0x00, 0x00, 0xEE.toByte()))!!
        assertEquals(0x04030201L, f.id); assertEquals(16L, f.offset); assertArrayEquals(byteArrayOf(0xEE.toByte()), f.payload)
        assertNull(DownloadAssembler.parse(ByteArray(7)))
        assertEquals(0xFFFFFFFFL, DownloadAssembler.parse(frame(0xFFFFFFFFL, 0, byteArrayOf(1)))!!.id)
    }
}

/** `download:start` against a scripted host: the test plays the frames. A clock the test moves stands in for time. */
class FileDownloadTest {
    private val id = 41L
    private val content = ByteArray(30) { (it * 3 % 251).toByte() }
    private fun piece(range: IntRange, id: Long = this.id) = frame(id, range.first.toLong(), content.copyOfRange(range.first, range.last + 1))
    private var now = 0L

    private class Setup(val wire: FakeWire, val conn: HostConnection, val files: RemoteFiles)

    private suspend fun host(size: Long?, name: String = "f.bin", flow: Boolean? = null): Setup {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "download:start") downloadAck(size, 41, name, flow) else null }
        return Setup(wire, conn, RemoteFiles { conn })
    }

    private fun cancels(wire: FakeWire) = wire.emitted("download:cancel").map { ((it.first() as Map<*, *>)["downloadId"] as Long) }

    private fun kotlinx.coroutines.CoroutineScope.start(s: Setup, path: String = "/f", stall: Long = 20_000, progress: ((Long, Long) -> Unit)? = null): Deferred<Result<RemoteFiles.Download>> =
        async(start = CoroutineStart.UNDISPATCHED) { runCatching { s.files.download(path, RemoteFiles.DOWNLOAD_LIMIT, stall, progress) { now } } }

    private suspend fun Deferred<Result<RemoteFiles.Download>>.failure(): Throwable = await().exceptionOrNull() ?: fail("must fail").let { Exception() }

    @Test fun framesInOrderGiveTheFileAndProgress() = runBlocking<Unit> {
        val s = host(30, "log.txt")
        val seen = mutableListOf<Pair<Long, Long>>()
        val d = start(s, "/log.txt") { r, t -> seen += r to t }
        assertEquals(mapOf("filePath" to "/log.txt", "flow" to true), s.wire.emitted("download:start").first().first())
        for (r in listOf(0..9, 10..19)) s.wire.host("file-bin", piece(r))
        assertEquals(20L, seen.last().first)
        s.wire.host("file-bin", piece(20..29))
        s.wire.host("download:done", JSONObject().put("downloadId", id))
        val got = d.await().getOrThrow()
        assertArrayEquals(content, got.data); assertEquals("log.txt", got.fileName); assertEquals("/log.txt", got.path)
        assertEquals(listOf(10L, 20L), seen.map { it.first })
        assertTrue(seen.all { it.second == 30L })
        assertEquals("the last byte is in but the host has not said done: the file may still be growing, so it is told to stop", listOf(id), cancels(s.wire))
    }

    @Test fun reversedFramesGiveTheSameFile() = runBlocking<Unit> {
        val s = host(30); val d = start(s)
        for (r in listOf(20..29, 10..19, 0..9)) s.wire.host("file-bin", piece(r))
        assertArrayEquals(content, d.await().getOrThrow().data)
    }

    @Test fun duplicatedFramesDoNotFinishTheFileEarly() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 5_000)
        repeat(5) { s.wire.host("file-bin", piece(0..9)) }
        assertFalse("finished on repeated bytes", d.isCompleted)
        s.wire.host("file-bin", piece(10..29))
        assertArrayEquals(content, d.await().getOrThrow().data)
    }

    @Test fun framesAndDoneThatArriveBeforeTheAnswerAreNotLost() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else {
                wire.host("file-bin", piece(0..29)); wire.host("download:done", JSONObject().put("downloadId", id)); downloadAck(30)
            }
        }
        val got = RemoteFiles { conn }.download("/f")
        assertArrayEquals(content, got.data)
        assertTrue("the host said done: nothing to stop", cancels(wire).isEmpty())
    }

    @Test fun earlyFramesOfAnotherIdAreNotUsed() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else { wire.host("file-bin", piece(0..29, id = 99)); wire.host("file-bin", piece(0..29)); downloadAck(30) }
        }
        assertArrayEquals(content, RemoteFiles { conn }.download("/f").data)
    }

    @Test fun anEmptyFileNeedsNoFrames() = runBlocking<Unit> {
        val s = host(0, "empty")
        val d = s.files.download("/empty")
        assertEquals(0, d.data.size); assertEquals("empty", d.fileName)
        assertEquals("a size-0 file can be a pseudo-file that never ends: stop it", listOf(id), cancels(s.wire))
    }

    @Test fun framesForAnotherIdAndJunkAreIgnored() = runBlocking<Unit> {
        val s = host(30); val d = start(s)
        s.wire.host("file-bin", piece(0..29, id = 99))
        s.wire.host("file-bin", "a string, not bytes")
        s.wire.host("file-bin")
        s.wire.host("file-bin", byteArrayOf(1, 2, 3))
        s.wire.host("download:done", JSONObject().put("downloadId", 99))
        s.wire.host("download:error", JSONObject().put("downloadId", 99).put("error", "not ours"))
        s.wire.host("download:done", "junk")
        assertFalse("something not ours ended the download", d.isCompleted)
        s.wire.host("file-bin", piece(0..29))
        assertArrayEquals(content, d.await().getOrThrow().data)
    }

    @Test fun twoDownloadsInARowEachGetTheirOwnFile() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        var next = 50L
        wire.ackReply = { event, items ->
            if (event != "download:start") null else {
                next += 1
                val name = ((items.first() as Map<*, *>)["filePath"] as String)
                val body = name.toByteArray()
                wire.host("file-bin", frame(next, 0, body))
                downloadAck(body.size.toLong(), next, name)
            }
        }
        val rf = RemoteFiles { conn }
        assertEquals("/first", String(rf.download("/first").data)); assertEquals("/second-file", String(rf.download("/second-file").data))
    }

    @Test fun silenceEndsTheDownloadAndTheHostIsToldToStop() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 300)
        s.wire.host("file-bin", piece(0..9)); s.wire.host("file-bin", piece(20..29))           // 10..19 never comes
        now += 400; s.wire.elapse()
        assertTrue(d.failure() === RemoteFiles.FileError.Stalled)
        assertEquals(listOf(id), cancels(s.wire))
    }

    @Test fun doneWithBytesMissingFailsSoonerThanTheStallTimeout() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 60_000)
        s.wire.host("file-bin", piece(0..9))
        s.wire.host("download:done", JSONObject().put("downloadId", id))
        now += 2_100; s.wire.elapse()
        assertTrue(d.failure() === RemoteFiles.FileError.Incomplete)
    }

    @Test fun aFileThatGrewWhileSendingStillFinishesWithTheDeclaredBytes() = runBlocking<Unit> {
        val s = host(30); val d = start(s)
        s.wire.host("file-bin", piece(0..19))
        s.wire.host("file-bin", frame(id, 20, content.copyOfRange(20, 30) + byteArrayOf(0xEE.toByte(), 0xEE.toByte(), 0xEE.toByte())))
        assertArrayEquals("exactly the declared bytes", content, d.await().getOrThrow().data)
        assertEquals("and the host is told to stop streaming the growth", listOf(id), cancels(s.wire))
    }

    @Test fun framesAfterTheEndAreIgnoredAndAreNotActivity() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 400)
        s.wire.host("file-bin", piece(0..9))
        for (t in 0 until 4) {
            s.wire.host("file-bin", frame(id, 30, byteArrayOf(1, 2, 3)))
            s.wire.host("file-bin", frame(id, 0xFFFF_FFFFL, byteArrayOf(1, 2, 3, 4)))
            now += 150; s.wire.elapse()
        }
        assertTrue("they must neither be kept nor keep the transfer alive", d.failure() === RemoteFiles.FileError.Stalled)
    }

    @Test fun doneBeforeTheLastByteMeansNoCancelAfterwards() = runBlocking<Unit> {
        val s = host(30); val d = start(s)
        s.wire.host("file-bin", piece(0..19))
        s.wire.host("download:done", JSONObject().put("downloadId", id))
        s.wire.host("file-bin", piece(20..29))
        d.await().getOrThrow()
        assertTrue("the host said it was finished: nothing to stop", cancels(s.wire).isEmpty())
    }

    @Test fun endlessSeparatePiecesEndTheDownload() = runBlocking<Unit> {
        val s = host(40_000); val d = start(s, stall = 30_000)
        for (i in 0 until 5000) s.wire.host("file-bin", frame(id, (i * 2).toLong(), byteArrayOf(1)))
        val e = d.failure() as RemoteFiles.FileError.BadTransfer
        assertTrue(e.text.contains("fragmented"))
        assertEquals(listOf(id), cancels(s.wire))
    }

    @Test fun theLinkDroppingMidTransferFailsAtOnce() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 60_000)
        s.wire.host("file-bin", piece(0..9))
        s.wire.drop()
        assertTrue(d.failure() is HostError.ConnectionLost)
    }

    @Test fun closingTheConnectionMidTransferFailsAtOnce() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 60_000)
        s.wire.host("file-bin", piece(0..9))
        s.conn.close()
        assertTrue(d.failure() is HostError.ConnectionLost)
    }

    @Test fun theLinkDroppingBeforeTheAnswerFailsAtOnce() = runBlocking<Unit> {
        val s = host(30); s.wire.ackReply = null
        val d = start(s)
        s.wire.drop()
        assertTrue(d.failure() is HostError.ConnectionLost)
        s.wire.acks.first().third(downloadAck(30))            // the late answer is harmless
    }

    @Test fun cancellingStopsTheTransferAndTellsTheHost() = runBlocking<Unit> {
        val s = host(30); val d = start(s, stall = 60_000)
        s.wire.host("file-bin", piece(0..9))
        d.cancel()
        try { d.await(); fail() } catch (e: CancellationException) {}
        assertEquals(listOf(id), cancels(s.wire))
        s.wire.host("file-bin", piece(10..29)); s.wire.host("download:done", JSONObject().put("downloadId", id))
        assertEquals("told once", 1, cancels(s.wire).size)
    }

    @Test fun cancellingBeforeTheAnswerStopsTheHostWhenTheAnswerComes() = runBlocking<Unit> {
        val s = host(30); s.wire.ackReply = null
        val d = start(s)
        d.cancel()
        try { d.await(); fail() } catch (e: CancellationException) {}
        assertTrue("no id yet", cancels(s.wire).isEmpty())
        s.wire.acks.first().third(downloadAck(30))
        assertEquals("the host had already started sending: it is told as soon as the id is known", listOf(id), cancels(s.wire))
    }

    @Test fun aFileOverThePhonesLimitIsRefusedWhateverTheHostSays() = runBlocking<Unit> {
        val s = host(30_000_000)
        try { s.files.download("/big"); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertEquals(30_000_000L, e.bytes) }
        assertEquals(listOf(id), cancels(s.wire))
        assertEquals(25L * 1024 * 1024, RemoteFiles.DOWNLOAD_LIMIT)
    }

    @Test fun theLimitCannotBeRaisedAboveTheHardCap() = runBlocking<Unit> {
        val s = host(RemoteFiles.DOWNLOAD_LIMIT + 1)
        try { s.files.download("/big", Long.MAX_VALUE, 1000, null); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertEquals(RemoteFiles.DOWNLOAD_LIMIT + 1, e.bytes) }
        val s2 = host(101)
        try { s2.files.download("/f", 100, 1000, null); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertEquals(101L, e.bytes) }
    }

    @Test fun aFolderIsRefusedAndTheHostIsToldBeforeItZipsIt() = runBlocking<Unit> {
        val s = host(null, "dir.zip")
        try { s.files.download("/dir"); fail() } catch (e: RemoteFiles.FileError.NotAFile) {}
        assertEquals("the host starts zipping as soon as it answers; stop it", listOf(id), cancels(s.wire))
    }

    @Test fun hostRefusalsMapToTheirCases() = runBlocking<Unit> {
        val table = listOf(
            "Access denied" to RemoteFiles.FileError.AccessDenied, "Not found" to RemoteFiles.FileError.NotFound, "Not a file" to RemoteFiles.FileError.NotAFile,
            "EACCES: permission denied, open '/x'" to RemoteFiles.FileError.AccessDenied,
        )
        for ((text, expected) in table) {
            val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = { _, _ -> refused(text) }
            try { RemoteFiles { conn }.download("/x"); fail(text) } catch (e: RemoteFiles.FileError) { assertTrue(text, e === expected) }
        }
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = { _, _ -> refused("File too large (max 52428800 bytes)") }
        try { RemoteFiles { conn }.download("/x"); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertNull(e.bytes) }
        wire.ackReply = { _, _ -> refused("Folder too large (1 bytes). Max 2.") }
        try { RemoteFiles { conn }.download("/x"); fail() } catch (e: RemoteFiles.FileError.Host) { assertEquals("Folder too large (1 bytes). Max 2.", e.message) }
    }

    @Test fun aHostErrorMidTransferEndsItWithTheHostsMessage() = runBlocking<Unit> {
        val s = host(30); val d = start(s)
        s.wire.host("file-bin", piece(0..9))
        s.wire.host("download:error", JSONObject().put("downloadId", id).put("error", "EIO: i/o error, read"))
        assertEquals("EIO: i/o error, read", (d.failure() as RemoteFiles.FileError.Host).message)
        assertTrue("the host stopped by itself", cancels(s.wire).isEmpty())
    }

    @Test fun anErrorForOurOwnIdThatComesBeforeTheAnswerEndsTheDownload() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else { wire.host("download:error", JSONObject().put("downloadId", id).put("error", "Access denied")); downloadAck(30) }
        }
        try { RemoteFiles { conn }.download("/f"); fail() } catch (e: RemoteFiles.FileError.AccessDenied) {}
    }

    @Test fun anEarlyDoneForAnotherIdDoesNotCountForOurs() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else { wire.host("download:done", JSONObject().put("downloadId", 99)); downloadAck(30) }
        }
        val d = async(start = CoroutineStart.UNDISPATCHED) { RemoteFiles { conn }.download("/f", 20_000) }
        wire.elapse()
        assertFalse(d.isCompleted)
        wire.host("file-bin", piece(0..29))
        assertArrayEquals(content, d.await().data)
    }

    @Test fun tinyEarlyFramesAreBoundedByCountNotJustBytes() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else { for (i in 0 until 300) wire.host("file-bin", frame(id, i.toLong(), byteArrayOf(1))); downloadAck(300) }
        }
        val d = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.download("/f", 20_000) } }
        assertFalse("only the first 128 tiny frames were kept", d.isCompleted)
        for (i in 128 until 300) wire.host("file-bin", frame(id, i.toLong(), byteArrayOf(1)))
        assertEquals(300, d.await().getOrThrow().data.size)
    }

    @Test fun malformedFramesBeforeTheAnswerDoNotUseUpTheBuffer() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else {
                repeat(500) { wire.host("file-bin", byteArrayOf(1, 2, 3)) }            // no header
                repeat(500) { wire.host("file-bin", frame(id, 0, ByteArray(0))) }      // no payload
                wire.host("file-bin", piece(0..29)); downloadAck(30)
            }
        }
        assertArrayEquals(content, RemoteFiles { conn }.download("/f").data)
    }

    @Test fun framesOfADownloadWeStoppedAreNotKeptForTheNext() = runBlocking<Unit> {
        val s = host(30)
        val first = start(s)
        first.cancel()
        try { first.await() } catch (_: CancellationException) {}
        assertTrue(41L in s.conn.abandonedDownloadIds || cancels(s.wire).isEmpty().not())
        // Frames of the stopped download are still in flight when the next one starts.
        val wire = s.wire
        wire.ackReply = { event, _ ->
            if (event != "download:start") null else { wire.host("file-bin", piece(0..29)); wire.host("file-bin", frame(42, 0, content)); downloadAck(30, 42) }
        }
        assertArrayEquals(content, s.files.download("/g").data)
    }

    @Test fun aFinishedTransferLeavesNoListenersBehind() = runBlocking<Unit> {
        val s = host(30)
        val before = s.conn.listenerCount
        val d = start(s)
        assertTrue(s.conn.listenerCount > before)
        s.wire.host("file-bin", piece(0..29)); d.await().getOrThrow()
        assertEquals(before, s.conn.listenerCount)
        // and after a failure
        val d2 = start(s); s.wire.host("download:error", JSONObject().put("downloadId", id).put("error", "x")); d2.await()
        assertEquals(before, s.conn.listenerCount)
    }

    @Test fun malformedAnswersAreBadRepliesNotCrashes() = runBlocking<Unit> {
        val bad: List<List<Any?>> = listOf(
            listOf(JSONObject.NULL), emptyList(), listOf(JSONObject().put("success", true)),
            listOf(JSONObject().put("success", true).put("downloadId", "x").put("size", 1)),
            listOf(JSONObject().put("success", true).put("downloadId", 5_000_000_000L).put("size", 1)),
            listOf(JSONObject().put("success", true).put("downloadId", -1).put("size", 1)),
            listOf(JSONObject().put("success", true).put("downloadId", 1).put("size", -5)),
            listOf(JSONObject().put("success", true).put("downloadId", 1).put("size", 1e300)),
            listOf(JSONObject().put("success", true).put("downloadId", 1).put("size", "12")),
        )
        for (reply in bad) {
            val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = { _, _ -> reply }
            try { RemoteFiles { conn }.download("/f"); fail("must fail: $reply") } catch (e: HostError.BadReply) {} catch (e: RemoteFiles.FileError) { fail("$e for $reply") }
        }
    }

    @Test fun noAnswerIsATimeoutAndNoConnectionIsNotConnected() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        val d = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.download("/f") } }
        wire.elapse()
        assertTrue(d.await().exceptionOrNull() === HostError.Timeout)
        try { RemoteFiles { null }.download("/f"); fail() } catch (e: RemoteFiles.FileError.NotConnected) {}
    }

    @Test fun everyDownloadUsesTheCurrentConnection() = runBlocking<Unit> {
        val wa = FakeWire(); val a = admittedOn(wa); wa.ackReply = { _, _ -> downloadAck(0) }
        val wb = FakeWire(); val b = admittedOn(wb); wb.ackReply = { _, _ -> downloadAck(0) }
        var current: HostConnection? = a
        val rf = RemoteFiles { current }
        rf.download("/x"); current = b; rf.download("/x")
        assertEquals(1, wa.emitted("download:start").size); assertEquals(1, wb.emitted("download:start").size)
    }

    // flow control

    @Test fun theRequestAsksForFlowControl() = runBlocking<Unit> {
        val s = host(30, flow = true); val d = start(s)
        assertEquals(true, (s.wire.emitted("download:start").first().first() as Map<*, *>)["flow"])
        s.wire.host("file-bin", piece(0..29)); d.await().getOrThrow()
    }

    private fun acks(wire: FakeWire) = wire.emitted.filter { it.first == "download:ack" }.map { (it.second.first() as Map<*, *>)["offset"] as Int }

    @Test fun anOlderHostThatDoesNotAnswerWithFlowIsNeverSentAcknowledgements() = runBlocking<Unit> {
        val s = host(300_000, flow = null); val d = start(s)
        for (i in 0 until 4) s.wire.host("file-bin", frame(id, i * 65_536L, ByteArray(65_536)))
        assertTrue(acks(s.wire).isEmpty())
        d.cancel(); d.join()
    }

    @Test fun anAcknowledgementGoesOutPerStepOfContiguousBytes() = runBlocking<Unit> {
        val s = host(300_000, flow = true); val d = start(s)
        for (i in 0 until 4) s.wire.host("file-bin", frame(id, i * 65_536L, ByteArray(65_536)))
        assertEquals(listOf(65_536, 131_072, 196_608, 262_144), acks(s.wire))
        d.cancel(); d.join()
    }

    @Test fun outOfOrderFramesNeverAcknowledgeBytesBehindAGap() = runBlocking<Unit> {
        val s = host(300_000, flow = true); val d = start(s)
        s.wire.host("file-bin", frame(id, 65_536, ByteArray(65_536)))
        s.wire.host("file-bin", frame(id, 131_072, ByteArray(65_536)))
        assertTrue("nothing is contiguous from the start", acks(s.wire).isEmpty())
        s.wire.host("file-bin", frame(id, 0, ByteArray(65_536)))
        assertEquals(listOf(196_608), acks(s.wire))
        d.cancel(); d.join()
    }

    @Test fun nothingIsAcknowledgedAfterTheDownloadEnded() = runBlocking<Unit> {
        val s = host(100_000, flow = true); val d = start(s)
        s.wire.host("file-bin", frame(id, 0, ByteArray(65_536)))
        d.cancel(); d.join()
        val n = acks(s.wire).size
        s.wire.host("file-bin", frame(id, 65_536, ByteArray(34_464)))
        assertEquals(n, acks(s.wire).size)
    }

    @Test fun theLastBytesNeedNoAcknowledgementBecauseTheHostIsDone() = runBlocking<Unit> {
        val s = host(131_072, flow = true); val d = start(s)
        s.wire.host("file-bin", frame(id, 0, ByteArray(65_536)))
        s.wire.host("file-bin", frame(id, 65_536, ByteArray(65_536)))
        d.await().getOrThrow()
        assertEquals(listOf(65_536), acks(s.wire))
    }
}

/** What opens, and what the screen is told, for each kind of entry. */
class FileOpenTest {
    private val shown = object : ShownImage { override val originalWidth = 10; override val originalHeight = 10; override val wasShrunk = false }
    private fun entry(name: String, size: Long?, kind: RemoteFiles.Kind = RemoteFiles.Kind.File) = RemoteFiles.Entry(name, "/p/$name", kind, size, null)
    private val noImage: suspend (ByteArray) -> ShownImage = { throw RemoteImage.DecodeError.Unreadable }
    private val anyImage: suspend (ByteArray) -> ShownImage = { shown }

    private suspend fun host(reply: (String, List<Any?>) -> List<Any?>?): Pair<RemoteFiles, FakeWire> {
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = reply
        return RemoteFiles { conn } to wire
    }

    @Test fun aSmallTextFileStillUsesOneRequest() = runBlocking<Unit> {
        val (rf, wire) = host { e, _ -> if (e == "readFile") ok("content" to "héllo") else null }
        val opened = rf.open(entry("a.txt", 5), decodeImage = noImage) as Opened.Text
        assertEquals(TextPreview("héllo", 6, 6), opened.preview)
        assertTrue(wire.emitted("download:start").isEmpty())
    }

    @Test fun aFileThatGrewPastSixtyFourKiBSinceTheListingIsDownloaded() = runBlocking<Unit> {
        val body = "x".repeat(70_000).toByteArray()
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { e, _ ->
            when (e) {
                "readFile" -> ok("content" to "", "streamInstead" to true, "size" to 70_000)
                "download:start" -> { wire.host("file-bin", frame(41, 0, body.copyOfRange(0, 60_000))); wire.host("file-bin", frame(41, 60_000, body.copyOfRange(60_000, 70_000))); downloadAck(70_000) }
                else -> null
            }
        }
        val opened = RemoteFiles { conn }.open(entry("grown.log", 100), decodeImage = noImage) as Opened.Text
        assertEquals(70_000, opened.preview.totalBytes); assertFalse(opened.preview.isTruncated)
    }

    @Test fun aBigTextFileIsDownloadedAndAVeryLongOneIsCutAndSaysSo() = runBlocking<Unit> {
        val size = 600_000
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { e, _ ->
            if (e != "download:start") null else { for (off in 0 until size step 60_000) wire.host("file-bin", frame(41, off.toLong(), ByteArray(60_000) { 'a'.code.toByte() })); downloadAck(size.toLong()) }
        }
        val progress = mutableListOf<Long>()
        val opened = RemoteFiles { conn }.open(entry("huge.log", size.toLong()), progress = { r, _ -> progress += r }, decodeImage = noImage) as Opened.Text
        assertEquals(RemoteFiles.TEXT_PREVIEW_LIMIT, opened.preview.shownBytes); assertEquals(size, opened.preview.totalBytes); assertTrue(opened.preview.isTruncated)
    }

    @Test fun anImageIsDownloadedAndDecoded() = runBlocking<Unit> {
        val png = ByteArray(2000) { 7 }
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { e, _ -> if (e != "download:start") null else { wire.host("file-bin", frame(41, 0, png)); downloadAck(2000) } }
        var decoded = 0
        val opened = RemoteFiles { conn }.open(entry("p.png", 2000), decodeImage = { assertEquals(2000, it.size); decoded++; shown })
        assertTrue(opened is Opened.Image); assertEquals(1, decoded)
    }

    @Test fun bytesThatAreNotAPictureAreAFailureNotACrash() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { e, _ -> if (e != "download:start") null else { wire.host("file-bin", frame(41, 0, ByteArray(10))); downloadAck(10) } }
        val opened = RemoteFiles { conn }.open(entry("p.png", 10), decodeImage = noImage)
        assertTrue((opened as Opened.Failed).error === RemoteFiles.FileError.BadImage)
    }

    @Test fun anImageOverThePhonesLimitAsksNothing() = runBlocking<Unit> {
        val (rf, wire) = host { _, _ -> null }
        val opened = rf.open(entry("big.png", RemoteFiles.DOWNLOAD_LIMIT + 1), decodeImage = anyImage)
        assertEquals(Opened.Unavail(Unavailable.TooLarge(RemoteFiles.DOWNLOAD_LIMIT + 1)), opened)
        assertTrue(wire.emitted("readFile").isEmpty() && wire.emitted("download:start").isEmpty())
    }

    @Test fun aBigFileThatIsNotTextSaysSo() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { e, _ -> if (e != "download:start") null else { wire.host("file-bin", frame(41, 0, ByteArray(100_000))); downloadAck(100_000) } }
        assertEquals(Opened.Unavail(Unavailable.Binary), RemoteFiles { conn }.open(entry("data.dat", 100_000), decodeImage = noImage))
    }

    @Test fun aPipeAFolderAndAnArchiveAreNeverAskedFor() = runBlocking<Unit> {
        val (rf, wire) = host { _, _ -> null }
        assertEquals(Opened.Unavail(Unavailable.NotAFile), rf.open(entry("pipe", null), decodeImage = anyImage))
        assertEquals(Opened.Unavail(Unavailable.Binary), rf.open(entry("dir", null, RemoteFiles.Kind.Folder), decodeImage = anyImage))
        assertEquals(Opened.Unavail(Unavailable.Binary), rf.open(entry("a.zip", 10, RemoteFiles.Kind.Binary), decodeImage = anyImage))
        assertEquals(Opened.Unavail(Unavailable.TooLarge(RemoteFiles.DOWNLOAD_LIMIT + 5)), rf.open(entry("huge.log", RemoteFiles.DOWNLOAD_LIMIT + 5), decodeImage = anyImage))
        assertTrue(wire.emitted("readFile").isEmpty() && wire.emitted("download:start").isEmpty())
    }

    @Test fun readFailuresBecomeUnavailableOrFailed() = runBlocking<Unit> {
        val (rf, _) = host { _, _ -> refused("Cannot open binary file") }
        assertEquals(Opened.Unavail(Unavailable.Binary), rf.open(entry("a.txt", 5), decodeImage = anyImage))
        val (rf2, _) = host { _, _ -> refused("Not a regular file") }
        assertEquals(Opened.Unavail(Unavailable.NotAFile), rf2.open(entry("a.txt", 5), decodeImage = anyImage))
        val (rf3, _) = host { _, _ -> refused("Access denied") }
        assertTrue((rf3.open(entry("a.txt", 5), decodeImage = anyImage) as Opened.Failed).error === RemoteFiles.FileError.AccessDenied)
    }

    @Test fun aCancelTapEndsInCancelledEvenWhenTheWorkAlreadyFinished() = runBlocking<Unit> {
        val (rf, _) = host { e, _ -> if (e == "readFile") ok("content" to "hi") else null }
        val control = OpenControl()
        control.cancel()
        assertEquals(Opened.Cancelled, rf.open(entry("a.txt", 2), control, decodeImage = anyImage))
        val control2 = OpenControl(); control2.leave()
        assertEquals(Opened.Cancelled, rf.open(entry("a.txt", 2), control2, decodeImage = anyImage))
        assertTrue(control2.leftScreen)
        assertTrue(rf.open(entry("a.txt", 2), OpenControl(), decodeImage = anyImage) is Opened.Text)
    }

    @Test fun aCancelThatRacesAFailureStillEndsInCancelled() = runBlocking<Unit> {
        val (rf, _) = host { _, _ -> refused("Access denied") }
        val control = OpenControl(); control.cancel()
        assertEquals(Opened.Cancelled, rf.open(entry("a.txt", 5), control, decodeImage = anyImage))
    }

    @Test fun leavingTheScreenIsDistinctFromCancel() {
        val c = OpenControl()
        c.cancel(); assertFalse(c.leftScreen)
        c.leave(); assertTrue(c.leftScreen)
        val d = OpenControl(); d.leave(); d.cancel(); assertEquals(OpenControl.Request.Leave, d.request)
    }

    @Test fun cancellingTheCoroutineOfAnOpenIsCancelledAndTellsTheComputer() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { e, _ -> if (e == "download:start") downloadAck(100_000) else null }
        val job = async(start = CoroutineStart.UNDISPATCHED) { RemoteFiles { conn }.open(entry("big.dat", 100_000), decodeImage = anyImage) }
        wire.host("file-bin", frame(41, 0, ByteArray(10_000)))
        job.cancel()
        assertEquals(Opened.Cancelled, runCatching { job.await() }.getOrElse { Opened.Cancelled })
        assertEquals(1, wire.emitted("download:cancel").size)
    }
}

class RemoteTextTest {
    private fun bytes(s: String) = s.toByteArray(Charsets.UTF_8)

    @Test fun shortTextIsKeptWhole() {
        val p = RemoteText.textPreview(bytes("héllo"))
        assertEquals("héllo", p.text); assertEquals(6, p.shownBytes); assertEquals(6, p.totalBytes); assertFalse(p.isTruncated)
    }

    @Test fun aTextDecodedLossilyIsMarkedSoItIsNotSavedBack() {
        assertFalse(RemoteText.textPreview(bytes("plain héllo")).isLossy)
        val bad = bytes("a long enough line of ordinary text before ") + byteArrayOf(0xFF.toByte()) + bytes(" and after it")   // one byte that is not UTF-8
        val p = RemoteText.textPreview(bad)
        assertEquals("a long enough line of ordinary text before \uFFFD and after it", p.text); assertTrue(p.isLossy)
        assertTrue(TextPreview("x\uFFFDy", 3, 3).isLossy)
        assertFalse(TextPreview("xy", 2, 2).isLossy)
    }

    @Test fun aLongFileIsCutAtTheLimitAndSaysSo() {
        val p = RemoteText.textPreview(ByteArray(1000) { 'a'.code.toByte() }, limit = 100)
        assertEquals(100, p.text.length); assertEquals(100, p.shownBytes); assertEquals(1000, p.totalBytes); assertTrue(p.isTruncated)
    }

    @Test fun aCutInsideACharacterDoesNotLeaveABrokenOne() {
        val data = bytes("ab" + "é" + "cd")             // a b C3 A9 c d
        val p = RemoteText.textPreview(data, limit = 3)
        assertEquals("ab", p.text); assertEquals(2, p.shownBytes)
        val four = bytes("a😀b")                          // a + 4-byte emoji + b
        assertEquals("a", RemoteText.textPreview(four, limit = 3).text)
        assertEquals("a😀", RemoteText.textPreview(four, limit = 5).text)
    }

    @Test fun badBytesBecomeReplacementCharactersNotAFailure() {
        val p = RemoteText.textPreview(byteArrayOf('a'.code.toByte(), 0xFF.toByte(), 'b'.code.toByte()) + ByteArray(97) { 'c'.code.toByte() })
        assertTrue(p.text.startsWith("a�b"))
    }

    @Test fun binaryContentIsRefused() {
        try { RemoteText.textPreview(byteArrayOf(1, 0, 2)); fail() } catch (e: RemoteFiles.FileError.Binary) {}
        try { RemoteText.textPreview(ByteArray(100) { 0xFF.toByte() }); fail() } catch (e: RemoteFiles.FileError.Binary) {}
    }

    @Test fun anEmptyFileIsEmptyText() {
        assertEquals(TextPreview("", 0, 0), RemoteText.textPreview(ByteArray(0)))
    }

    @Test fun piecesGiveTheTextBackExactlyAndStayBounded() {
        val text = (0 until 1000).joinToString("\n") { "line $it é😀" } + "\n"
        for ((lines, chars) in listOf(200 to 8000, 7 to 50, 1 to 1000, 3 to 12)) {
            val pieces = RemoteText.textPieces(text, lines, chars)
            val rebuilt = buildString { pieces.forEach { append(it.text); if (it.endsLine) append('\n') } }
            assertEquals("$lines/$chars", text, rebuilt)
            assertTrue(pieces.all { it.text.split('\n').size <= lines })
            assertTrue(pieces.all { it.text.codePointCount(0, it.text.length) <= chars })
        }
        assertEquals(listOf(TextPiece("", false)), RemoteText.textPieces(""))
    }

    @Test fun aHalfMegabyteLineIsManyPiecesNotOne() {
        val line = "x".repeat(500_000)
        val pieces = RemoteText.textPieces(line)
        assertEquals(63, pieces.size)
        assertEquals(line, pieces.joinToString("") { it.text })
        assertTrue(pieces.dropLast(1).none { it.endsLine })
    }

    @Test fun aLongLineIsNeverCutInsideASurrogatePair() {
        val line = "😀".repeat(30)
        val pieces = RemoteText.textPieces(line, maxLines = 5, maxChars = 7)
        assertEquals(line, pieces.joinToString("") { it.text })
        assertTrue(pieces.all { it.text.codePointCount(0, it.text.length) <= 7 })
    }
}

class RemoteImageTest {
    @Test fun anAbsurdHeaderIsRefusedBeforeAnythingIsDecoded() {
        RemoteImage.admit(7000, 5700)
        try { RemoteImage.admit(10_000, 10_000); fail() } catch (e: RemoteImage.DecodeError.TooManyPixels) { assertEquals(10_000, e.width) }
        try { RemoteImage.admit(0, 10); fail() } catch (e: RemoteImage.DecodeError.Unreadable) {}
        try { RemoteImage.admit(Int.MAX_VALUE, Int.MAX_VALUE); fail() } catch (e: RemoteImage.DecodeError.TooManyPixels) {}
    }

    @Test fun aSourceDeeperThanEightBitsGetsHalfTheAllowance() {
        RemoteImage.admit(6000, 5000, bitsPerChannel = 8)
        try { RemoteImage.admit(6000, 5000, bitsPerChannel = 16); fail() } catch (e: RemoteImage.DecodeError.TooManyPixels) {}
        RemoteImage.admit(4000, 4000, bitsPerChannel = 16)
    }

    @Test fun theSampleSizeKeepsTheLongestSideAtOrAboveTheTarget() {
        assertEquals(1, RemoteImage.sampleSize(4096, 100)); assertEquals(1, RemoteImage.sampleSize(5000, 100))
        assertEquals(2, RemoteImage.sampleSize(8192, 100)); assertEquals(4, RemoteImage.sampleSize(20_000, 5))
        assertEquals(1, RemoteImage.sampleSize(100, 100))
    }

    @Test fun theTargetSizeFitsTheLongestSide() {
        assertEquals(100 to 50, RemoteImage.targetSize(100, 50))
        assertEquals(4096 to 2048, RemoteImage.targetSize(8192, 4096))
        assertEquals(1000 to 4096, RemoteImage.targetSize(1000 * 2, 4096 * 2))
        assertEquals(1 to 4096, RemoteImage.targetSize(1, 100_000))
    }
}
