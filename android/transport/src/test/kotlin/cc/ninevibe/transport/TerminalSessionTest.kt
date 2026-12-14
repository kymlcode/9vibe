package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.URI
import java.util.Base64

/** TerminalSession against a scripted host: the parts the live tests cannot provoke (lost chunks, a replay racing the
 *  join ack, flooding, foreground catch-up). Ported from the iOS `TerminalSessionTests`. */
class TerminalSessionTest {
    /** A host with one session `session-1`, whose live position is [peek]. */
    private class Script {
        var peek = 10
        var joinHook: (() -> Unit)? = null
        var gapHit = true
        fun reply(event: String): List<Any?>? = when (event) {
            "getSessions" -> listOf(JSONArray().put(JSONObject().put("id", "session-1").put("name", "work").put("cwd", "/tmp")))
            "createSession" -> listOf(JSONObject().put("success", true).put("sessionId", "session-2"))
            "joinSession" -> { joinHook?.invoke(); listOf(JSONObject().put("success", true).put("name", "work").put("cwd", "/tmp").put("total", 100).put("replaySize", 40)) }
            "peekSeq" -> listOf(JSONObject().put("seq", peek))
            "requestGap" -> listOf(JSONObject().put("hit", gapHit))
            "deleteSession" -> emptyList()
            else -> null
        }
    }

    private class Setup(val conn: HostConnection, val wire: FakeWire, val script: Script)

    private suspend fun admitted(): Setup = kotlinx.coroutines.coroutineScope {
        val wire = FakeWire(); val script = Script()
        val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { conn.open() }
        wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        wire.ackReply = { event, _ -> script.reply(event) }
        Setup(conn, wire, script)
    }

    private fun chunk(wire: FakeWire, seq: Int?, text: String? = null, session: String = "session-1", replay: Boolean = false,
                      gap: Boolean = false, b64: Boolean = false, fromSeq: Int? = null) {
        val bytes = (text ?: "c$seq").toByteArray()
        val o = JSONObject().put("sessionId", session).put("enc", if (b64) "b64" else "bin")
            .put("data", if (b64) Base64.getEncoder().encodeToString(bytes) else bytes)
        seq?.let { o.put("seq", it) }; fromSeq?.let { o.put("fromSeq", it) }
        if (replay) o.put("replay", true); if (gap) o.put("gap", true)
        wire.host("output", o)
    }

    private class Sink { val parts = mutableListOf<String>(); val replayParts = mutableListOf<String>(); var resets = 0
        val text get() = parts.joinToString("") }
    private fun sink(t: TerminalSession) = Sink().also { s -> t.onData = { s.parts += String(it) }; t.onReset = { s.resets++ } }

    @Suppress("UNCHECKED_CAST")
    private fun FakeWire.sent(event: String) = emitted(event).map { it.firstOrNull() as? Map<String, Any?> }

    private suspend fun waitUntil(check: () -> Boolean) { repeat(200) { if (check()) return; delay(5) } }

    @Test fun listParsesRowsAndCreateSendsNameAndCwd() = runBlocking {
        val x = admitted()
        assertEquals(listOf(TerminalSession.Summary("session-1", "work", "/tmp", null, null)), TerminalSession.list(x.conn))
        assertEquals("session-2", TerminalSession.create(x.conn, "n", "/w").id)
        assertEquals(mapOf("name" to "n", "cwd" to "/w"), x.wire.sent("createSession").single())
        x.wire.ackReply = { _, _ -> listOf(JSONObject().put("success", false)) }
        try { TerminalSession.create(x.conn, "n"); fail() } catch (e: HostError.BadReply) {}
    }

    @Test fun joinListensBeforeAskingSoARacingReplayIsNotLost() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        x.script.joinHook = { chunk(x.wire, 10, "SCROLLBACK", replay = true) }     // arrives BEFORE the ack
        val info = t.join(100, 30)
        assertEquals("SCROLLBACK", s.text); assertEquals("cleared once, before the replay", 1, s.resets)
        assertEquals(TerminalSession.JoinInfo("work", "/tmp", 100, 40), info)
        assertEquals(mapOf("sessionId" to "session-1", "cols" to 100, "rows" to 30), x.wire.sent("joinSession").single())
    }

    @Test fun replayedScrollbackGoesToOnReplayDataAndLiveOutputToOnData() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.onReplayData = { s.replayParts += String(it) }
        x.script.joinHook = { chunk(x.wire, 10, "OLD\u001B[c", replay = true) }
        t.join(80, 24); chunk(x.wire, 11, "live")
        assertEquals(listOf("OLD\u001B[c"), s.replayParts); assertEquals("live", s.text)
    }

    @Test fun theLivePositionAfterJoinIsTheBaseline() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24)
        chunk(x.wire, 9, "old"); chunk(x.wire, 10, "covered"); chunk(x.wire, 11, "new")
        assertEquals("new", s.text)
    }

    @Test fun joinRequestsTheGapWhenLiveOutputAdvancedPastTheReplay() = runBlocking {
        val x = admitted(); x.script.peek = 12
        val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.onReplayData = { s.replayParts += String(it) }
        x.script.joinHook = { chunk(x.wire, 10, "REPLAY", replay = true) }
        t.join(80, 24)
        val gaps = x.wire.sent("requestGap")
        assertEquals(1, gaps.size); assertEquals(11, gaps[0]!!["fromSeq"]); assertEquals(12, gaps[0]!!["toSeq"])
        chunk(x.wire, 11, "TURN_A", gap = true); chunk(x.wire, 12, "TURN_B", gap = true)
        assertEquals("TURN_ATURN_B", s.text)
    }

    @Test fun aJoinFailureIsReported() = runBlocking {
        val x = admitted()
        x.wire.ackReply = { _, _ -> listOf(JSONObject().put("success", false).put("error", "Session not found")) }
        try { TerminalSession.attach("nope", x.conn).join(80, 24); fail() } catch (e: HostError.BadReply) {}
    }

    @Test fun outputIsOrderedAndALostChunkIsRequestedAndPatched() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24)
        chunk(x.wire, 11, "a"); chunk(x.wire, 13, "c"); chunk(x.wire, 14, "d")
        assertEquals("13 and 14 wait for 12", "a", s.text)
        assertEquals(listOf(mapOf("sessionId" to "session-1", "fromSeq" to 12, "toSeq" to 12)), x.wire.sent("requestGap"))
        chunk(x.wire, 12, "b", gap = true)
        assertEquals("abcd", s.text)
    }

    @Test fun base64OutputIsDecodedAndOtherSessionsAndHistoryPrefixAreIgnored() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24)
        chunk(x.wire, 11, "other", session = "session-9")
        x.wire.host("output", JSONObject().put("sessionId", "session-1").put("enc", "bin").put("isHistoryPrefix", true).put("data", "hist".toByteArray()))
        chunk(x.wire, 11, "héllo", b64 = true)
        assertEquals("héllo", s.text)
    }

    @Test fun aFloodOfLaterChunksForcesOneRejoinAtTheCurrentSize() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); sink(t)
        t.join(120, 40); t.resize(97, 31)
        val before = x.wire.sent("joinSession").size
        for (n in 13 until 13 + OutputSequencer.MAX_STASHED + 2) chunk(x.wire, n)     // 12 never arrives
        waitUntil { x.wire.sent("joinSession").size > before }
        delay(50)
        val joins = x.wire.sent("joinSession")
        assertEquals("exactly one re-join", before + 1, joins.size)
        assertEquals(97, joins.last()!!["cols"]); assertEquals(31, joins.last()!!["rows"])
    }

    @Test fun inputAndResizePayloadsAndInputAfterALostLinkThrows() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn)
        t.join(80, 24); t.input("ls\n"); t.resize(90, 30)
        assertEquals(mapOf("sessionId" to "session-1", "data" to "ls\n"), x.wire.sent("input").single())
        assertEquals(mapOf("sessionId" to "session-1", "cols" to 90, "rows" to 30), x.wire.sent("resize").single())
        x.wire.drop()
        try { t.input("x"); fail() } catch (e: HostError) { assertEquals(HostError.NotAdmitted, e) }
    }

    @Test fun catchUpRequestsExactlyTheMissedRange() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24); chunk(x.wire, 11, "a")
        x.script.peek = 15
        assertEquals(4, t.catchUp())
        assertEquals(mapOf("sessionId" to "session-1", "fromSeq" to 12, "toSeq" to 15), x.wire.sent("requestGap").last())
        for (n in 12..15) chunk(x.wire, n, "$n", gap = true)
        assertEquals("a12131415", s.text)
    }

    @Test fun catchUpIsANoOpWhenNothingWasMissedOrBeforeJoin() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn)
        assertEquals(0, t.catchUp())
        t.join(80, 24); chunk(x.wire, 11); x.script.peek = 11
        assertEquals(0, t.catchUp())
        assertTrue(x.wire.sent("requestGap").isEmpty())
    }

    @Test fun aGapMissTriggersARejoin() = runBlocking {
        val x = admitted(); x.script.gapHit = false
        val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(100, 32); chunk(x.wire, 11, "a")
        x.script.peek = 25
        val before = x.wire.sent("joinSession").size
        t.catchUp()
        waitUntil { x.wire.sent("joinSession").size > before }
        assertEquals(before + 1, x.wire.sent("joinSession").size); assertEquals(2, s.resets)
    }

    @Test fun catchUpRejoinsWhenTheHostCounterStartedAgain() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24); chunk(x.wire, 11, "before")
        x.script.peek = 2
        val before = x.wire.sent("joinSession").size
        assertEquals(2, t.catchUp())
        assertEquals(before + 1, x.wire.sent("joinSession").size); assertEquals(2, s.resets)
    }

    @Test fun detachStopsDeliveryAndDestroyAsksTheHostToEndTheSession() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24); t.detach()
        chunk(x.wire, 11, "late")
        assertEquals("", s.text)
        t.destroy()
        assertEquals(listOf<Any?>("session-1"), x.wire.emitted("deleteSession").single())
    }

    @Test fun anUnsolicitedReplayAfterJoinIsIgnored() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.onReplayData = { s.replayParts += String(it) }
        x.script.joinHook = { chunk(x.wire, 10, "INITIAL", replay = true) }
        t.join(80, 24)
        chunk(x.wire, 11, "live1"); chunk(x.wire, 11, "DUPLICATE", replay = true); chunk(x.wire, 12, "live2")
        assertEquals(listOf("INITIAL"), s.replayParts); assertEquals("live1live2", s.text)
    }

    @Test fun aCoalescedGapPacketFromCatchUpIsDeliveredOnce() = runBlocking {
        val x = admitted(); val t = TerminalSession.attach("session-1", x.conn); val s = sink(t)
        t.join(80, 24); chunk(x.wire, 11, "a")
        x.script.peek = 15
        assertEquals(4, t.catchUp())
        val asked = x.wire.sent("requestGap").size
        chunk(x.wire, 15, "12-13-14-15", gap = true, fromSeq = 12)
        assertEquals("a12-13-14-15", s.text)
        assertEquals("no overlapping re-request", asked, x.wire.sent("requestGap").size)
        chunk(x.wire, 16, "-16")
        assertEquals("a12-13-14-15-16", s.text)
    }
}
