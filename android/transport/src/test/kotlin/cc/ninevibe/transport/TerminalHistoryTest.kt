package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

/** "Load earlier output": `requestHistory` and the history-prefix packets, ported from the iOS `Stage6TransportTests`. */
class TerminalHistoryTest {
    private class Setup(val conn: HostConnection, val wire: FakeWire)

    private suspend fun admitted(): Setup = kotlinx.coroutines.coroutineScope {
        val wire = FakeWire()
        val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { conn.open() }
        wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        Setup(conn, wire)
    }

    private fun output(wire: FakeWire, bytes: ByteArray, replay: Boolean = false, seq: Int? = null, prefix: Boolean = false, part: Int? = null, parts: Int? = null, session: String = "s-hist") {
        val o = JSONObject().put("sessionId", session).put("enc", "bin").put("data", bytes)
        if (replay) o.put("replay", true)
        seq?.let { o.put("seq", it) }
        if (prefix) o.put("isHistoryPrefix", true)
        part?.let { o.put("part", it) }; parts?.let { o.put("parts", it) }
        wire.host("output", o)
    }

    /** A host whose scrollback is [full]; it answers requestHistory with blocks of [block] bytes ending where the client's `have` starts. */
    private fun script(x: Setup, full: ByteArray, block: Int, haves: MutableList<Int>, split: Int = 1, reverse: Boolean = false, liveLen: Int = 0) {
        val tail = full.copyOfRange(full.size - liveLen - block, full.size - liveLen)
        x.wire.ackReply = { event, items ->
            val dict = items.first() as? Map<*, *>
            when (event) {
                "joinSession" -> {
                    output(x.wire, tail, replay = true, seq = 10)
                    listOf(JSONObject().put("success", true).put("name", "Hist").put("cwd", "/tmp").put("total", full.size - liveLen).put("replaySize", tail.size).put("seq", 10))
                }
                "requestHistory" -> {
                    val have = dict?.get("have") as Int
                    haves += have
                    val end = maxOf(0, full.size - have)
                    val start = maxOf(0, end - block)
                    val slice = full.copyOfRange(start, end)
                    if (split > 1) {
                        val size = (slice.size + split - 1) / split
                        val order = (0 until split).let { if (reverse) it.reversed() else it.toList() }
                        for (p in order) output(x.wire, slice.copyOfRange(minOf(p * size, slice.size), minOf((p + 1) * size, slice.size)), prefix = true, part = p, parts = split)
                    } else output(x.wire, slice, prefix = true, part = 0, parts = 1)
                    listOf(JSONObject().put("success", true).put("prefixLen", slice.size).put("total", full.size).put("remaining", start))
                }
                else -> listOf(JSONObject().put("success", true))
            }
        }
    }

    private val full = (0 until 4).joinToString("") { i -> "BLK${i}_LINE\r\n".repeat(25) }.toByteArray()
    private val block = full.size / 4

    @Test fun oneCallLoadsEveryOlderChunkAndReplaysTheWholeBufferOnce() = runBlocking {
        val x = admitted(); val haves = mutableListOf<Int>(); script(x, full, block, haves)
        val t = TerminalSession.attach("s-hist", x.conn)
        val replays = mutableListOf<ByteArray>(); t.onHistoryReplay = { replays += it }
        t.join(80, 24)
        assertTrue(t.hasMoreHistory)
        assertTrue(t.requestOlderHistory())
        assertEquals(3, haves.size)
        assertFalse(t.hasMoreHistory); assertFalse(t.isFetchingHistory)
        assertEquals(1, replays.size)
        assertArrayEquals(full, replays.single())
        assertFalse("nothing left to load", t.requestOlderHistory())
    }

    @Test fun loadAllFalseFetchesOneChunkPerCall() = runBlocking {
        val x = admitted(); val haves = mutableListOf<Int>(); script(x, full, block, haves)
        val t = TerminalSession.attach("s-hist", x.conn)
        val replays = mutableListOf<ByteArray>(); t.onHistoryReplay = { replays += it }
        t.join(80, 24)
        assertTrue(t.requestOlderHistory(loadAll = false))
        assertEquals(1, haves.size); assertTrue(t.hasMoreHistory)
        assertArrayEquals(full.copyOfRange(full.size - 2 * block, full.size), replays.single())
        assertTrue(t.requestOlderHistory(loadAll = false)); assertEquals(listOf(block, 2 * block), haves)
    }

    @Test fun fragmentedPrefixPacketsAreReassembledInPartOrder() = runBlocking {
        val x = admitted(); val haves = mutableListOf<Int>(); script(x, full, block, haves, split = 3, reverse = true)
        val t = TerminalSession.attach("s-hist", x.conn)
        val replays = mutableListOf<ByteArray>(); t.onHistoryReplay = { replays += it }
        t.join(80, 24)
        assertTrue(t.requestOlderHistory())
        assertArrayEquals(full, replays.single())
    }

    @Test fun liveOutputIsKeptAtTheEndOfTheMirror() = runBlocking {
        val live = "live\r\n".toByteArray()
        val x = admitted(); val haves = mutableListOf<Int>(); script(x, full + live, block, haves, liveLen = live.size)
        val t = TerminalSession.attach("s-hist", x.conn)
        val replays = mutableListOf<ByteArray>(); t.onHistoryReplay = { replays += it }
        t.join(80, 24)
        output(x.wire, live, seq = 11)
        assertTrue(t.requestOlderHistory())
        assertArrayEquals(full + live, replays.single())
    }

    @Test fun anUnaskedPrefixAndAnotherSessionsPrefixAreIgnored() = runBlocking {
        val x = admitted(); val haves = mutableListOf<Int>(); script(x, full, block, haves)
        val t = TerminalSession.attach("s-hist", x.conn)
        val shown = mutableListOf<ByteArray>(); t.onData = { shown += it }
        t.join(80, 24); shown.clear()
        output(x.wire, "stray".toByteArray(), prefix = true, part = 0, parts = 1)
        output(x.wire, "other".toByteArray(), prefix = true, session = "elsewhere")
        assertTrue(shown.isEmpty())
        val replays = mutableListOf<ByteArray>(); t.onHistoryReplay = { replays += it }
        assertTrue(t.requestOlderHistory())
        assertArrayEquals(full, replays.single())
    }

    @Test fun aHostAnswerWithoutPrefixBytesEndsTheLoadWithoutReplay() = runBlocking {
        val x = admitted()
        x.wire.ackReply = { event, _ ->
            when (event) {
                "joinSession" -> { output(x.wire, "tail".toByteArray(), replay = true, seq = 10); listOf(JSONObject().put("success", true).put("total", 5000).put("replaySize", 4).put("seq", 10)) }
                "requestHistory" -> listOf(JSONObject().put("success", true).put("prefixLen", 0).put("total", 5000).put("remaining", 0))
                else -> listOf(JSONObject().put("success", true))
            }
        }
        val t = TerminalSession.attach("s-hist", x.conn)
        var replayed = 0; t.onHistoryReplay = { replayed++ }
        t.join(80, 24)
        assertTrue(t.hasMoreHistory)
        assertFalse(t.requestOlderHistory())
        assertEquals(0, replayed); assertFalse(t.hasMoreHistory); assertFalse(t.isFetchingHistory)
    }

    @Test fun notJoinedMeansNothingToLoad() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("s-hist", x.conn)
        assertFalse(t.requestOlderHistory())
        assertTrue(x.wire.emitted("requestHistory").isEmpty())
    }

    @Test fun theOverlapWithLiveOutputIsTrimmedOnACleanEscapeBoundary() {
        val prefix = "hello\n\u001B[38;2;255;0;0mRED".toByteArray()
        assertEquals("hello\n", String(TerminalSession.dedupeHistoryPrefix(prefix, 8)))
        assertEquals("AAA", String(TerminalSession.dedupeHistoryPrefix("AAAAA".toByteArray(), 2)))
        assertEquals(0, TerminalSession.dedupeHistoryPrefix("AA".toByteArray(), 2).size)
        assertEquals("AA", String(TerminalSession.dedupeHistoryPrefix("AA".toByteArray(), 0)))
    }

    @Test fun theMirrorTrimsInLargeStepsAndKeepsTheNewestBytes() {
        val cap = 1000
        val m = HistoryMirror(cap)
        val all = java.io.ByteArrayOutputStream()
        for (i in 0 until 5000) { val chunk = byteArrayOf((i % 251).toByte(), ((i * 7) % 251).toByte()); m.append(chunk); all.write(chunk) }
        val expected = all.toByteArray()
        assertTrue("never beyond 1.5 times the cap", m.size <= cap + cap / 2)
        assertTrue("never below the cap once it filled", m.size >= cap)
        assertArrayEquals(expected.copyOfRange(expected.size - m.size, expected.size), m.toByteArray())
        // 10_000 bytes at 2 per chunk: one trim per 500 bytes of output (about 19), not one per chunk (4500).
        assertTrue("trims=${m.trims}", m.trims in 15..25)
    }

    @Test fun aSmallBufferIsNeverTrimmed() {
        val m = HistoryMirror(1000)
        m.append(ByteArray(1400) { 1 })
        assertEquals(1400, m.size); assertEquals(0, m.trims)
    }

    @Test fun theNextRequestStartsWhereTheHostCoveredEvenWhenAnEscapeTailWasTrimmed() = runBlocking {
        // The block the host returns first ends in a cut colour escape, right before the 6 bytes live output delivered meanwhile.
        val older = "A".repeat(100).toByteArray()
        val cut = ("B".repeat(50) + "\u001B[38;2;255;").toByteArray()          // 65 bytes, the escape is unfinished
        val tail = "LIVE!\n".toByteArray()
        val newer = "NEW!!\n".toByteArray()
        var host = older + cut + tail
        val x = admitted(); val haves = mutableListOf<Int>()
        x.wire.ackReply = { event, items ->
            val dict = items.first() as? Map<*, *>
            when (event) {
                "joinSession" -> { output(x.wire, tail, replay = true, seq = 10); listOf(JSONObject().put("success", true).put("total", host.size).put("replaySize", tail.size).put("seq", 10)) }
                "requestHistory" -> {
                    val have = dict?.get("have") as Int
                    haves += have
                    if (haves.size == 1) { host += newer; output(x.wire, newer, seq = 11) }   // live output reaches the client while the request is out
                    val end = host.size - have
                    val start = maxOf(0, end - 65)
                    val slice = host.copyOfRange(start, end)
                    output(x.wire, slice, prefix = true, part = 0, parts = 1)
                    listOf(JSONObject().put("success", true).put("prefixLen", slice.size).put("total", host.size).put("remaining", start))
                }
                else -> listOf(JSONObject().put("success", true))
            }
        }
        val t = TerminalSession.attach("s-hist", x.conn)
        t.join(80, 24)
        assertTrue(t.requestOlderHistory())
        // First `have`: the 6 replay bytes. Then the client held 12 (replay + live) and the host covered 65 bytes, 6 of them
        // overlapping the live output: 12 + 59 = 71, not 12 + the trimmed size.
        assertEquals(listOf(tail.size, tail.size + newer.size + (65 - newer.size)), haves)
    }
}
