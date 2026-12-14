package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** `downloadToFile`: a file too big for memory goes straight to disk (`streamMedia:start`, with `download:start` as the fallback). */
class FileToDiskTest {
    private val content = ByteArray(300_000) { (it * 31 % 251).toByte() }
    private val dir: File = Files.createTempDirectory("vibe-disk").toFile().also { it.deleteOnExit() }
    private fun target(name: String = "out.bin") = File(dir, "sub/$name")

    private fun frames(wire: FakeWire, id: Long) {
        var at = 0
        while (at < content.size) { val to = minOf(at + 20_000, content.size); wire.host("file-bin", frame(id, at.toLong(), content.copyOfRange(at, to))); at = to }
    }

    @Test fun aFileStreamsToDiskAndTheFolderIsMade() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") { frames(wire, 9); listOf(JSONObject().put("success", true).put("streamId", 9).put("size", content.size).put("flow", true)) } else null }
        val seen = mutableListOf<Long>()
        val out = RemoteFiles { conn }.downloadToFile("/big.bin", target(), onProgress = { r, _ -> seen += r })
        assertArrayEquals(content, out.readBytes())
        assertTrue(seen.isNotEmpty() && seen == seen.sorted())
        assertEquals(mapOf("filePath" to "/big.bin", "raw" to true, "flow" to true), wire.emitted("streamMedia:start").single().first())
        assertTrue(wire.emitted("download:start").isEmpty())
        assertEquals("the last byte came but the host has not said done: told to stop", 1, wire.emitted("download:cancel").size)
    }

    @Test fun anOlderHostThatDoesNotKnowStreamMediaFallsBackToDownload() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            when (event) {
                "streamMedia:start" -> listOf(JSONObject())
                "download:start" -> { frames(wire, 12); downloadAck(content.size.toLong(), 12) }
                else -> null
            }
        }
        val out = RemoteFiles { conn }.downloadToFile("/big.bin", target())
        assertArrayEquals(content, out.readBytes())
        assertEquals(1, wire.emitted("download:start").size)
    }

    @Test fun aRefusalAndAnOverLimitSizeLeaveNoFile() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { _, _ -> refused("Access denied") }
        val t = target("denied.bin")
        try { RemoteFiles { conn }.downloadToFile("/x", t); fail() } catch (e: RemoteFiles.FileError.AccessDenied) {}
        assertFalse(t.exists())

        wire.ackReply = { _, _ -> listOf(JSONObject().put("success", true).put("streamId", 3).put("size", 1000)) }
        try { RemoteFiles { conn }.downloadToFile("/x", t, maxBytes = 999); fail() } catch (e: RemoteFiles.FileError.TooLarge) { assertEquals(1000L, e.bytes) }
        assertFalse(t.exists())
        assertEquals(1, wire.emitted("download:cancel").size)

        wire.ackReply = { _, _ -> listOf(JSONObject().put("success", true).put("streamId", 4)) }
        try { RemoteFiles { conn }.downloadToFile("/dir", t); fail() } catch (e: RemoteFiles.FileError.NotAFile) {}
        try { RemoteFiles { null }.downloadToFile("/x", t); fail() } catch (e: RemoteFiles.FileError.NotConnected) {}
    }

    @Test fun aStalledTransferFailsAndDeletesThePartialFile() = runBlocking<Unit> {
        var now = 0L
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") { wire.host("file-bin", frame(5, 0, ByteArray(1000))); listOf(JSONObject().put("success", true).put("streamId", 5).put("size", content.size)) } else null }
        val t = target("stall.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.downloadToFile("/big", t, stallTimeoutMillis = 300, clock = { now }) } }
        assertTrue(t.exists())
        now += 400; wire.elapse()
        assertTrue(job.await().exceptionOrNull() === RemoteFiles.FileError.Stalled)
        assertFalse(t.exists())
        assertEquals(1, wire.emitted("download:cancel").size)
    }

    @Test fun cancellingStopsTheHostAndDeletesTheFile() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") { wire.host("file-bin", frame(6, 0, ByteArray(1000))); listOf(JSONObject().put("success", true).put("streamId", 6).put("size", content.size)) } else null }
        val t = target("cancel.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { RemoteFiles { conn }.downloadToFile("/big", t) }
        job.cancel()
        try { job.await(); fail() } catch (e: CancellationException) {}
        assertFalse(t.exists())
        assertEquals(1, wire.emitted("download:cancel").size)
    }

    @Test fun theLinkDroppingFailsAtOnce() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") listOf(JSONObject().put("success", true).put("streamId", 7).put("size", content.size)) else null }
        val t = target("drop.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.downloadToFile("/big", t) } }
        wire.drop()
        assertTrue(job.await().exceptionOrNull() is HostError.ConnectionLost)
        assertFalse(t.exists())
    }

    private fun done(id: Long) = JSONObject().put("downloadId", id)
    private fun partial(wire: FakeWire, id: Long, bytes: Int) = wire.host("file-bin", frame(id, 0, content.copyOfRange(0, bytes)))

    @Test fun aRawFileThatIsShortWhenTheHostSaysDoneFailsAsIncomplete() = runBlocking<Unit> {
        var now = 0L
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") { partial(wire, 8, 100_000); listOf(JSONObject().put("success", true).put("streamId", 8).put("size", content.size)) } else null }
        val t = target("short.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.downloadToFile("/big", t, clock = { now }) } }
        wire.host("download:done", done(8))
        assertTrue("not a success at once: the missing bytes are waited for", job.isActive)
        now += 2_100; wire.elapse()
        assertTrue(job.await().exceptionOrNull() === RemoteFiles.FileError.Incomplete)
        assertFalse(t.exists())
    }

    @Test fun theSameWhenDoneArrivesBeforeTheAcknowledgement() = runBlocking<Unit> {
        var now = 0L
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ ->
            if (event == "streamMedia:start") { partial(wire, 9, 100_000); wire.host("download:done", done(9)); listOf(JSONObject().put("success", true).put("streamId", 9).put("size", content.size)) } else null
        }
        val t = target("early-short.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.downloadToFile("/big", t, clock = { now }) } }
        assertTrue(job.isActive)
        now += 2_100; wire.elapse()
        assertTrue(job.await().exceptionOrNull() === RemoteFiles.FileError.Incomplete)
        assertFalse(t.exists())
    }

    @Test fun aGapFilledInDuringTheGraceMakesItSucceed() = runBlocking<Unit> {
        var now = 0L
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") { partial(wire, 10, 100_000); listOf(JSONObject().put("success", true).put("streamId", 10).put("size", content.size)) } else null }
        val t = target("late.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.downloadToFile("/big", t, clock = { now }) } }
        wire.host("download:done", done(10))
        wire.host("file-bin", frame(10, 100_000, content.copyOfRange(100_000, content.size)))
        assertArrayEquals(content, job.await().getOrThrow().readBytes())
    }

    @Test fun aScaledPictureStreamsFewerBytesThanTheOriginalAndIsComplete() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> if (event == "streamMedia:start") { partial(wire, 11, 100_000); listOf(JSONObject().put("success", true).put("streamId", 11).put("size", content.size).put("scaled", true)) } else null }
        val t = target("scaled.bin")
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { RemoteFiles { conn }.downloadToFile("/pic", t) } }
        wire.host("download:done", done(11))
        assertArrayEquals(content.copyOfRange(0, 100_000), job.await().getOrThrow().readBytes())
    }

    @Test fun doneAndErrorBeforeTheAcknowledgementAreRememberedForAtMostSixtyFourIds() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        // 70 stray "done" answers of other transfers arrive first; the one of ours is among the first 64 or past them.
        fun run(id: Long): Int {
            wire.ackReply = { event, _ ->
                if (event == "streamMedia:start") { for (n in 1L..70L) wire.host("download:done", done(n)); frames(wire, id); listOf(JSONObject().put("success", true).put("streamId", id).put("size", content.size)) } else null
            }
            val before = wire.emitted("download:cancel").size
            runBlocking { RemoteFiles { conn }.downloadToFile("/big", target("cap-$id.bin")) }
            return wire.emitted("download:cancel").size - before
        }
        assertEquals("remembered: the host had said done, nothing to cancel", 0, run(5))
        assertEquals("not remembered (past the limit): the phone tells the host to stop", 1, run(70))
    }
}
