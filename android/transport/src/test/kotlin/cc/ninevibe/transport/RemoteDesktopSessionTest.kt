package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

/** Time and the session's thread, driven by hand: post runs at once, timers run on [advance]. */
class ManualScheduler : DesktopScheduler {
    var time = 100.0
    private var seq = 0L
    private val timers = sortedMapOf<Pair<Double, Long>, () -> Unit>(compareBy({ it.first }, { it.second }))
    override fun now() = time
    override fun post(block: () -> Unit) = block()
    override fun postDelayed(seconds: Double, block: () -> Unit): () -> Unit {
        val key = (time + seconds) to seq++
        timers[key] = block
        return { timers.remove(key) }
    }
    fun advance(seconds: Double) {
        val end = time + seconds
        while (true) {
            val next = timers.keys.firstOrNull()?.takeIf { it.first <= end } ?: break
            val block = timers.remove(next)!!
            time = maxOf(time, next.first)
            block()
        }
        time = end
    }
}

/**
 * The session against a scripted host: what it emits must match what the host's handlers read. Frame bytes are built by
 * hand from shared/protocol.md 11a. Ported from the iOS `RemoteDesktopTests` (same names where the case is the same).
 */
class RemoteDesktopSessionTest {
    private fun le32(v: Long) = byteArrayOf((v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte(), ((v shr 16) and 0xFF).toByte(), ((v shr 24) and 0xFF).toByte())
    private fun be64(v: Long) = ByteArray(8) { ((v shr (56 - 8 * it)) and 0xFF).toByte() }
    private fun tile(index: Long = 0, x: Long = 0, y: Long = 0, w: Long = 128, h: Long = 128, image: ByteArray = byteArrayOf(1, 2, 3)) =
        le32(index) + le32(x) + le32(y) + le32(w) + le32(h) + le32(image.size.toLong()) + le32(0) + image
    private fun frame(ts: Double, vararg tiles: ByteArray, count: Long = tiles.size.toLong()) =
        le32(count) + be64(ts.toRawBits()) + tiles.fold(ByteArray(0)) { a, b -> a + b }

    private fun dims(w: Int = 3456, h: Int = 2234) = JSONObject().put("width", w).put("height", h).put("tileWidth", 278).put("tileHeight", 278)
        .put("tileCount", 117).put("scaleFactor", 0.34).put("originalWidth", 1728).put("originalHeight", 1117)

    private fun newConnection(wire: FakeWire): HostConnection = runBlocking {
        val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { conn.open() }
        wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        conn
    }

    private class Rig(val session: RemoteDesktopSession, val wire: FakeWire, val clock: ManualScheduler, val conn: HostConnection)

    private fun admitted(timing: RemoteDesktopSession.Timing = RemoteDesktopSession.Timing()): Rig {
        val wire = FakeWire()
        val conn = newConnection(wire)
        val clock = ManualScheduler()
        return Rig(RemoteDesktopSession({ conn }, clock, timing), wire, clock, conn)
    }

    private fun started(timing: RemoteDesktopSession.Timing = RemoteDesktopSession.Timing()) =
        admitted(timing).also { it.session.start(390.0, 3.0) }

    private fun streaming(timing: RemoteDesktopSession.Timing = RemoteDesktopSession.Timing()) = started(timing).also {
        it.wire.host("screen-dimensions", dims())
        it.wire.host("tiles-bin-v2", frame(1.0, tile()))
        assertEquals(RemoteDesktopSession.State.Streaming, it.session.state)
    }

    private fun sent(wire: FakeWire) = wire.emitted.map { it.first }.filter { it != "caps" && it != "device:clientReady" }
    private val inputNames = setOf("mouse-click", "mouse-press", "mouse-release", "mouse-drag-select", "mouse-move", "scroll", "type-text", "key-press")
    private fun inputEvents(wire: FakeWire) = sent(wire).filter { it in inputNames }

    @Suppress("UNCHECKED_CAST")
    private fun payload(wire: FakeWire, event: String, n: Int = 0): Map<String, Any?> {
        val all = wire.emitted(event)
        assertTrue("no $event #$n; sent: ${sent(wire)}", n < all.size)
        return all[n].first() as Map<String, Any?>
    }

    private fun tryEverything(s: RemoteDesktopSession) {
        s.click(50.0, 50.0)
        s.click(50.0, 50.0, double = true)
        s.click(50.0, 50.0, RemoteDesktopSession.Button.Right)
        s.press(50.0, 50.0)
        s.release(50.0, 50.0)
        s.dragSelect(1.0, 1.0, 9.0, 9.0)
        s.moveMouse(50.0, 50.0)
        s.scroll(RemoteDesktopSession.ScrollDirection.Down, 60)
        s.typeText("hello")
        s.press("enter")
        s.press("c", listOf(Modifier.Command))
    }

    // start / stop

    @Test fun startSendsDimensionsThenFocusThenStreaming() {
        val r = admitted()
        assertEquals(RemoteDesktopSession.State.Idle, r.session.state)
        r.session.start(390.0, 3.0)
        assertEquals(listOf("get-screen-dimensions", "set-focus", "start-streaming"), sent(r.wire))
        assertEquals(mapOf("rect" to null, "zoom" to 1.0, "viewerWidth" to 390.0, "dpr" to 3.0), payload(r.wire, "set-focus"))
        assertEquals(RemoteDesktopSession.State.WaitingForHost, r.session.state)
    }

    @Test fun startWithoutAnAdmittedConnectionThrowsAndTheWireSeesNothing() {
        val wire = FakeWire()
        val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
        val session = RemoteDesktopSession({ conn }, ManualScheduler())
        try { session.start(390.0, 3.0); throw AssertionError("expected NotAdmitted") } catch (_: HostError.NotAdmitted) {}
        assertEquals(RemoteDesktopSession.State.Idle, session.state)
        assertTrue(wire.emitted.isEmpty())
        val none = RemoteDesktopSession({ null }, ManualScheduler())
        try { none.start(390.0, 3.0); throw AssertionError("expected NotAdmitted") } catch (_: HostError.NotAdmitted) {}
    }

    @Test fun aBetterConnectionIsTakenOnlyByStartingOnItAndTheOldStreamIsStopped() {
        val relayWire = FakeWire(); val directWire = FakeWire()
        val relay = newConnection(relayWire); val direct = newConnection(directWire)
        var current = relay
        val session = RemoteDesktopSession({ current }, ManualScheduler())
        session.start(390.0, 3.0)
        relayWire.host("screen-dimensions", dims()); relayWire.host("tiles-bin-v2", frame(1.0, tile()))
        session.press(20.0, 30.0)
        current = direct
        assertFalse(session.isBoundToCurrentConnection)
        assertTrue(session.isBusy)
        session.release(21.0, 31.0)
        assertFalse(session.isBusy)
        assertEquals("on the way the press took", 1, relayWire.emitted("mouse-release").size)
        assertEquals(emptyList<String>(), sent(directWire))
        session.start(390.0, 3.0)
        assertEquals("stop-streaming", sent(relayWire).last())
        assertTrue(sent(directWire).contains("start-streaming"))
        assertTrue(session.isBoundToCurrentConnection)
        relayWire.host("tiles-bin-v2", frame(2.0, tile()))
        assertEquals("what still comes the old way is not shown", RemoteDesktopSession.State.WaitingForHost, session.state)
    }

    @Test fun aMoveToAnotherConnectionWaitsWhileAButtonIsHeldOnALiveStream() {
        val relayWire = FakeWire(); val directWire = FakeWire()
        val relay = newConnection(relayWire); val direct = newConnection(directWire)
        var current = relay
        val session = RemoteDesktopSession({ current }, ManualScheduler())
        session.start(390.0, 3.0)
        relayWire.host("screen-dimensions", dims()); relayWire.host("tiles-bin-v2", frame(1.0, tile()))
        assertEquals(RemoteDesktopSession.State.Streaming, session.state)
        assertFalse("nothing is held", session.mustStayOnConnection)
        session.press(20.0, 30.0)
        current = direct
        assertTrue("a held button on a live stream", session.mustStayOnConnection)
        session.release(21.0, 31.0)
        assertFalse(session.mustStayOnConnection)
    }

    @Test fun stopSendsStopStreamingAndIgnoresLaterFrames() {
        val r = streaming()
        var batches = 0
        r.session.onBatch = { batches++ }
        r.wire.host("tiles-bin-v2", frame(2.0, tile()))
        assertEquals(1, batches)
        r.session.stop()
        assertEquals("stop-streaming", sent(r.wire).last())
        assertEquals(RemoteDesktopSession.State.Idle, r.session.state)
        r.wire.host("tiles-bin-v2", frame(3.0, tile()))
        assertEquals(1, batches)
        r.session.acknowledge(3.0)
        r.clock.advance(1.0)
        assertTrue(r.wire.emitted("tile-ack").isEmpty())
    }

    @Test fun stopReleasesAHeldButtonFirst() {
        val r = streaming()
        r.session.press(20.0, 30.0)
        r.session.stop()
        assertEquals(listOf("mouse-press", "mouse-release", "stop-streaming"), sent(r.wire).takeLast(3))
        assertEquals(mapOf("button" to "left", "x" to 20.0, "y" to 30.0), payload(r.wire, "mouse-release"))
    }

    @Test fun stopWhenTheLinkIsGoneSendsNothingAndDoesNotThrow() {
        val r = streaming()
        r.wire.drop()
        val before = r.wire.emitted.size
        r.session.stop()
        assertEquals(RemoteDesktopSession.State.Idle, r.session.state)
        assertEquals(before, r.wire.emitted.size)
    }

    // input is refused unless the screen is showing

    @Test fun noInputBeforeStart() {
        val r = admitted()
        tryEverything(r.session)
        r.clock.advance(1.0)
        assertEquals(emptyList<String>(), sent(r.wire))
    }

    @Test fun noInputWhenOnlyTheScreenSizeArrived() {
        val r = started()
        r.wire.host("screen-dimensions", dims())
        tryEverything(r.session)
        r.clock.advance(0.5)
        assertEquals(emptyList<String>(), inputEvents(r.wire))
    }

    @Test fun noInputWhileStillWaitingOrUnavailable() {
        val r = started()
        r.wire.host("screen-dimensions", dims())
        r.clock.advance(11.0)
        assertEquals(RemoteDesktopSession.State.StillWaiting, r.session.state)
        tryEverything(r.session)
        r.clock.advance(60.0)
        assertEquals(RemoteDesktopSession.State.Unavailable(RemoteDesktopSession.Reason.NoFrames), r.session.state)
        tryEverything(r.session)
        r.clock.advance(1.0)
        assertEquals(emptyList<String>(), inputEvents(r.wire))
        assertEquals("one full-frame request at 2.5 s", 1, r.wire.emitted("request-screen-with-hashes").size)
    }

    @Test fun noInputAfterTheConnectionIsLost() {
        val r = streaming()
        r.session.connectionLost()
        tryEverything(r.session)
        assertEquals(emptyList<String>(), inputEvents(r.wire))
    }

    @Test fun noInputUntilTheNewMonitorShowsItsFirstTile() {
        val r = streaming()
        r.session.selectMonitor(1)
        r.session.click(50.0, 50.0); r.session.typeText("x")
        assertEquals(emptyList<String>(), inputEvents(r.wire))
        r.wire.host("screen-dimensions", dims(2560, 1440))
        r.session.click(50.0, 50.0)
        assertEquals(emptyList<String>(), inputEvents(r.wire))
        r.wire.host("tiles-bin-v2", frame(5.0, tile()))
        r.session.click(50.0, 50.0)
        assertEquals(listOf("mouse-click"), inputEvents(r.wire))
    }

    @Test fun strayInputQueuedBehindPacingIsNotSentAfterTheScreenLeaves() {
        val r = streaming()
        r.session.press("a", listOf(Modifier.Command))
        r.session.press("b", listOf(Modifier.Command))
        assertEquals(1, r.wire.emitted("key-press").size)
        r.session.selectMonitor(1)
        r.clock.advance(1.0)
        assertEquals(1, r.wire.emitted("key-press").size)
    }

    // a button down when the link breaks

    @Test fun aButtonHeldWhenTheLinkBreaksIsReleasedFirstOnTheNewConnection() {
        val wire1 = FakeWire(); val wire2 = FakeWire()
        var current = newConnection(wire1)
        val session = RemoteDesktopSession({ current }, ManualScheduler())
        session.start(390.0, 3.0)
        wire1.host("screen-dimensions", dims()); wire1.host("tiles-bin-v2", frame(1.0, tile()))
        session.press(20.0, 30.0, RemoteDesktopSession.Button.Right)
        wire1.drop()
        session.connectionLost()
        assertEquals(0, wire1.emitted("mouse-release").size)
        current = newConnection(wire2)
        session.start(390.0, 3.0)
        assertEquals(listOf("mouse-release", "get-screen-dimensions", "set-focus", "start-streaming"), sent(wire2))
        assertEquals(mapOf("button" to "right", "x" to 20.0, "y" to 30.0), payload(wire2, "mouse-release"))
        session.start(390.0, 3.0)
        assertEquals("owed once", 1, wire2.emitted("mouse-release").size)
    }

    @Test fun aGestureThatEndsWhileTheLinkIsDownOwesTheReleaseToo() {
        val wire1 = FakeWire(); val wire2 = FakeWire()
        var current = newConnection(wire1)
        val session = RemoteDesktopSession({ current }, ManualScheduler())
        session.start(390.0, 3.0)
        wire1.host("screen-dimensions", dims()); wire1.host("tiles-bin-v2", frame(1.0, tile()))
        session.press(5.0, 6.0)
        wire1.drop()
        session.release(7.0, 8.0)
        assertEquals(0, wire1.emitted("mouse-release").size)
        current = newConnection(wire2)
        session.start(390.0, 3.0)
        assertEquals("mouse-release", sent(wire2).first())
        assertEquals(mapOf("button" to "left", "x" to 7.0, "y" to 8.0), payload(wire2, "mouse-release"))
    }

    @Test fun changingMonitorWhileDraggingReleasesTheButtonFirst() {
        val r = streaming()
        r.session.press(5.0, 6.0)
        r.session.selectMonitor(1)
        assertEquals(listOf("mouse-press", "mouse-release", "select_monitor"), sent(r.wire).takeLast(3))
    }

    @Test fun aPressThatNeverLeftThePhoneLeavesNothingToRelease() {
        val wire1 = FakeWire(); val wire2 = FakeWire()
        var current = newConnection(wire1)
        val session = RemoteDesktopSession({ current }, ManualScheduler())
        session.start(390.0, 3.0)
        wire1.host("screen-dimensions", dims()); wire1.host("tiles-bin-v2", frame(1.0, tile()))
        session.typeText("a"); session.typeText("b")
        session.press(5.0, 6.0); session.release(5.0, 6.0)
        wire1.drop(); session.connectionLost()
        current = newConnection(wire2)
        session.start(390.0, 3.0)
        assertEquals(listOf("get-screen-dimensions", "set-focus", "start-streaming"), sent(wire2))
    }

    @Test fun aReleaseSentJustBeforeTheLinkChangedIsRepeatedOnceOnTheNewConnection() {
        val wire1 = FakeWire(); val wire2 = FakeWire()
        var current = newConnection(wire1)
        val clock = ManualScheduler()
        val session = RemoteDesktopSession({ current }, clock)
        session.start(390.0, 3.0)
        wire1.host("screen-dimensions", dims()); wire1.host("tiles-bin-v2", frame(1.0, tile()))
        session.press(5.0, 6.0); session.release(7.0, 8.0)
        assertEquals(1, wire1.emitted("mouse-release").size)
        session.connectionLost()
        current = newConnection(wire2)
        session.releaseOwed()
        session.releaseOwed()
        assertEquals("repeated once: the first may have gone into a dead link", 1, wire2.emitted("mouse-release").size)
        // Older than the host's reap time: no repeat.
        val wire3 = FakeWire()
        session.start(390.0, 3.0)
        wire2.host("screen-dimensions", dims()); wire2.host("tiles-bin-v2", frame(2.0, tile()))
        session.press(5.0, 6.0); session.release(7.0, 8.0)
        session.connectionLost()
        clock.advance(RemoteDesktopSession.RELEASE_RECHECK_WINDOW + 1)
        current = newConnection(wire3)
        session.releaseOwed()
        assertEquals(0, wire3.emitted("mouse-release").size)
    }

    // frames and acks

    @Test fun firstFrameMakesItStreamingAndDeliversTheBatch() {
        val r = started()
        val states = mutableListOf<RemoteDesktopSession.State>()
        r.session.onStateChange = { states += it }
        val got = mutableListOf<TileBatch>()
        r.session.onBatch = { got += it }
        r.wire.host("screen-dimensions", dims())
        r.wire.host("tiles-bin-v2", frame(42.0, tile(index = 9, x = 128, image = byteArrayOf(1, 2))))
        assertEquals(listOf<RemoteDesktopSession.State>(RemoteDesktopSession.State.Streaming), states)
        assertEquals(42.0, got.single().timestamp, 0.0)
        assertEquals(128, got.single().tiles.single().x)
    }

    @Test fun tilesBeforeTheScreenIsAnnouncedAreDroppedButAcknowledged() {
        val r = started()
        var batches = 0
        r.session.onBatch = { batches++ }
        r.wire.host("tiles-bin-v2", frame(77.0, tile()))
        assertEquals(0, batches)
        r.clock.advance(0.1)
        assertEquals(mapOf("ts" to 77.0), payload(r.wire, "tile-ack"))
        r.wire.host("screen-dimensions", dims())
        r.wire.host("tiles-bin-v2", frame(78.0, tile()))
        assertEquals(1, batches)
    }

    @Test fun acknowledgeEmitsTheBatchTimestampExactly() {
        val r = started(RemoteDesktopSession.Timing(ackCoalesce = 0.0))
        val ts = 1_763_459_000_123.456
        r.session.onBatch = { r.session.acknowledge(it.timestamp) }
        r.wire.host("screen-dimensions", dims())
        r.wire.host("tiles-bin-v2", frame(ts, tile()))
        assertEquals(ts.toRawBits(), (payload(r.wire, "tile-ack")["ts"] as Double).toRawBits())
    }

    @Test fun acksCloseTogetherAreMergedIntoTheNewestTimestamp() {
        val r = streaming()
        r.session.acknowledge(100.0); r.session.acknowledge(300.0); r.session.acknowledge(200.0)
        assertTrue(r.wire.emitted("tile-ack").isEmpty())
        r.clock.advance(0.02)
        assertEquals(mapOf("ts" to 300.0), payload(r.wire, "tile-ack"))
        r.session.acknowledge(400.0)
        r.clock.advance(0.02)
        assertEquals(mapOf("ts" to 400.0), payload(r.wire, "tile-ack", 1))
    }

    @Test fun aFrameWithOnlyUnusableTilesIsStillAcknowledgedAndAnEmptyOneIsNot() {
        val r = started()
        r.wire.host("screen-dimensions", dims())
        r.wire.host("tiles-bin-v2", frame(77.0, tile(w = 0)))
        r.clock.advance(0.02)
        assertEquals(mapOf("ts" to 77.0), payload(r.wire, "tile-ack"))
        assertEquals(RemoteDesktopSession.State.WaitingForHost, r.session.state)
        r.wire.host("tiles-bin-v2", frame(78.0))
        r.clock.advance(0.1)
        assertEquals(1, r.wire.emitted("tile-ack").size)
    }

    @Test fun hostileFramesAreCountedAndIgnored() {
        val r = started()
        r.wire.host("screen-dimensions", dims())
        var batches = 0
        r.session.onBatch = { batches++ }
        r.wire.host("tiles-bin-v2", byteArrayOf(1, 2, 3))
        r.wire.host("tiles-bin-v2", le32(0xFFFF_FFFFL) + be64(1.0.toRawBits()))
        r.wire.host("tiles-bin-v2", "not binary")
        r.wire.host("tiles-bin-v2")
        assertEquals(0, batches)
        assertEquals(2, r.session.malformedFrames)
        assertEquals(RemoteDesktopSession.State.WaitingForHost, r.session.state)
    }

    // screen and monitors

    @Test fun screenDimensionsAreParsedAndHostileOnesIgnored() {
        val r = started()
        val screens = mutableListOf<RemoteDesktopSession.ScreenInfo>()
        r.session.onScreen = { screens += it }
        r.wire.host("screen-dimensions", JSONObject().put("width", 1e300).put("height", 10))
        r.wire.host("screen-dimensions", JSONObject().put("width", Double.NaN.toString()).put("height", 10))
        r.wire.host("screen-dimensions", JSONObject().put("width", -5).put("height", 10))
        r.wire.host("screen-dimensions", "nonsense")
        assertTrue(screens.isEmpty())
        r.wire.host("screen-dimensions", dims().put("cursorCaptured", true).put("clickAtOnce", true)
            .put("assist", JSONObject().put("width", 1728).put("height", 1117)))
        val s = screens.single()
        assertEquals(3456, s.width); assertEquals(278, s.tileWidth); assertEquals(0.34, s.scaleFactor, 0.0)
        assertTrue(s.cursorCaptured); assertTrue(s.clickAtOnce); assertEquals(DesktopZoom.Size(1728.0, 1117.0), s.assist)
    }

    @Test fun monitorListAndSelection() {
        val r = streaming()
        r.wire.host("monitors", JSONObject().put("activeIndex", 0).put("list", org.json.JSONArray()
            .put(JSONObject().put("index", 0).put("name", "Built-in").put("width", 3456).put("height", 2234).put("primary", true))
            .put(JSONObject().put("index", 1).put("name", "LG").put("width", 2560).put("height", 1440))
            .put(JSONObject().put("index", 999))))
        assertEquals(listOf(0, 1), r.session.monitors.map { it.index })
        assertEquals(0, r.session.activeMonitorIndex)
        r.session.selectMonitor(1)
        assertEquals(mapOf("index" to 1), payload(r.wire, "select_monitor"))
        assertEquals(1, r.session.preferredMonitorIndex)
        r.session.stop()
        r.session.start(390.0, 3.0)
        assertEquals("the picked display is asked for again", mapOf("monitorIndex" to 1), payload(r.wire, "get-screen-dimensions", 1))
    }

    @Test fun remoteUnavailableAndCaptureErrorsBeforeAnyFrame() {
        var r = started()
        r.wire.host("remote:unavailable")
        assertEquals(RemoteDesktopSession.State.Unavailable(RemoteDesktopSession.Reason.HostUnavailable), r.session.state)
        r = started()
        r.wire.host("screen-error", JSONObject().put("error", "no permission"))
        assertEquals(RemoteDesktopSession.State.Unavailable(RemoteDesktopSession.Reason.CaptureFailed("no permission")), r.session.state)
        r = streaming()
        r.wire.host("screen-error", JSONObject().put("error", "transient"))
        r.wire.host("remote:unavailable")
        assertEquals(RemoteDesktopSession.State.Streaming, r.session.state)
    }

    @Test fun remoteReadyAfterStartRestartsTheStreamWithTheCurrentViewport() {
        val r = started()
        r.session.setViewport(2.0, 844.0, 3.0)
        r.wire.host("remote:ready")
        assertEquals(listOf("get-screen-dimensions", "set-focus", "start-streaming", "set-focus", "get-screen-dimensions", "set-focus", "start-streaming"), sent(r.wire))
        assertEquals(mapOf("rect" to null, "zoom" to 2.0, "viewerWidth" to 844.0, "dpr" to 3.0), payload(r.wire, "set-focus", 2))
        r.wire.host("screen-dimensions", dims()); r.wire.host("tiles-bin-v2", frame(1.0, tile()))
        r.wire.host("remote:ready")
        assertEquals(7, sent(r.wire).size)
    }

    // one ordered queue

    @Test fun aClickAfterAPasteWaitsForTheRestOfThePaste() {
        val r = streaming()
        r.session.typeText("cd /tmp\nrm -rf build\n")
        r.session.click(50.0, 50.0)
        assertEquals(listOf("type-text"), inputEvents(r.wire))
        r.clock.advance(2.0)
        assertEquals(listOf("type-text", "key-press", "type-text", "key-press", "mouse-click"), inputEvents(r.wire))
    }

    @Test fun aMoveSentWhileSomethingWaitsGoesBehindItAndTheNewestReplacesTheOlder() {
        val r = streaming()
        r.session.typeText("one"); r.session.typeText("two")
        r.session.click(10.0, 10.0)
        r.session.moveMouse(20.0, 20.0); r.session.moveMouse(30.0, 30.0)
        assertTrue(r.wire.emitted("mouse-move").isEmpty())
        r.clock.advance(2.0)
        assertEquals(listOf("type-text", "type-text", "mouse-click", "mouse-move"), inputEvents(r.wire))
        assertEquals(mapOf("x" to 30.0, "y" to 30.0), payload(r.wire, "mouse-move"))
    }

    @Test fun mouseMovesAreThrottledAndTheLastPositionStillArrives() {
        val r = streaming()
        r.session.moveMouse(1.0, 1.0)
        r.session.moveMouse(2.0, 2.0)
        r.session.moveMouse(3.0, 3.0)
        assertEquals(1, r.wire.emitted("mouse-move").size)
        r.clock.advance(0.05)
        assertEquals(2, r.wire.emitted("mouse-move").size)
        assertEquals(mapOf("x" to 3.0, "y" to 3.0), payload(r.wire, "mouse-move", 1))
    }

    @Test fun textIsChunkedUnderTheHostLimitAndNeverSplitInsideACharacter() {
        val text = "😀".repeat(400)                     // 800 UTF-16 units
        val chunks = RemoteDesktopSession.chunks(text)
        assertTrue(chunks.all { it.length <= RemoteDesktopSession.TEXT_CHUNK_LIMIT })
        assertEquals(text, chunks.joinToString(""))
        assertTrue(chunks.all { !Character.isLowSurrogate(it.first()) })
        val r = streaming()
        r.session.typeText("a".repeat(1200))
        r.clock.advance(5.0)
        assertEquals(listOf(500, 500, 200), r.wire.emitted("type-text").map { ((it.first() as Map<*, *>)["text"] as String).length })
    }

    @Test fun keyPressPayloads() {
        val r = streaming()
        r.session.press("c", listOf(Modifier.Command, Modifier.Shift))
        r.clock.advance(1.0)
        r.session.press("a", raw = true)
        assertEquals(mapOf("key" to "c", "modifier" to listOf("command", "shift")), payload(r.wire, "key-press"))
        assertEquals(mapOf("key" to "a", "modifier" to emptyList<String>(), "raw" to true), payload(r.wire, "key-press", 1))
    }

    @Test fun clickAndScrollPayloads() {
        val r = streaming()
        r.session.click(150.0, -3.0, RemoteDesktopSession.Button.Right, double = true)
        r.session.click(Double.NaN, 1.0)
        r.clock.advance(1.0)
        assertEquals(mapOf("button" to "right", "double" to true, "x" to 100.0, "y" to 0.0), payload(r.wire, "mouse-click"))
        assertEquals(1, r.wire.emitted("mouse-click").size)
        r.session.scroll(RemoteDesktopSession.ScrollDirection.Down, 60)
        r.clock.advance(1.0)
        assertEquals(mapOf("direction" to "down", "amount" to 60), payload(r.wire, "scroll"))
        r.session.scrollTrackpad(0, 30)
        assertEquals(mapOf("deltaX" to 0, "deltaY" to 30, "continuous" to true, "phase" to "changed", "momentumPhase" to "none",
            "direction" to "up", "amount" to 30), payload(r.wire, "scroll", 1))
    }

    @Test fun aClickWithASmallestSizeOnlyGoesToAHostThatCanAnswer() {
        val r = streaming()
        r.session.click(50.0, 50.0, smallest = DesktopZoom.Size(1.0, 2.0))
        r.clock.advance(1.0)
        assertFalse(payload(r.wire, "mouse-click").containsKey("smallest"))
        r.wire.host("screen-dimensions", dims().put("assist", JSONObject().put("width", 1728).put("height", 1117)))
        r.session.click(50.0, 50.0, smallest = DesktopZoom.Size(1.0, 2.0))
        r.clock.advance(1.0)
        assertEquals(mapOf("w" to 1.0, "h" to 2.0), payload(r.wire, "mouse-click", 1)["smallest"])
        var withheld: RemoteDesktopSession.WithheldClick? = null
        r.session.onClickWithheld = { withheld = it }
        r.wire.host("click-withheld", JSONObject().put("x", 50).put("y", 50).put("rect", JSONObject().put("x", 49).put("y", 49).put("w", 1).put("h", 0.5)))
        assertEquals(DesktopRect(49.0, 49.0, 1.0, 0.5), withheld?.target)
    }

    // the host refused input

    private fun rejected(epoch: Any?) = JSONObject().put("reason", "queue-full").apply { if (epoch != null) put("epoch", epoch) }

    @Test fun aRejectionDropsQueuedTextButKeepsAQueuedReleaseAndAnswersWithTheEpoch() {
        val r = streaming()
        var told = 0
        r.session.onInputRejected = { told++ }
        r.session.press(5.0, 6.0)
        r.session.typeText("first"); r.session.typeText("second")
        r.session.press("enter")
        r.session.release(5.0, 6.0)
        r.wire.host("input:rejected", rejected(4))
        r.clock.advance(2.0)
        assertEquals(1, told)
        assertEquals(listOf("mouse-press", "type-text", "mouse-release"), inputEvents(r.wire))
        assertEquals(mapOf("epoch" to 4L), payload(r.wire, "input:resume"))
        r.session.releaseOwed()
        assertEquals(1, r.wire.emitted("mouse-release").size)
    }

    @Test fun noResumeForAMissingOrImpossibleEpoch() {
        val r = streaming()
        r.wire.host("input:rejected", rejected(null))
        r.wire.host("input:rejected")
        for (bad in listOf<Any>(1e300, -1.0, 9.3e18, "7", Long.MAX_VALUE, Long.MIN_VALUE)) r.wire.host("input:rejected", rejected(bad))
        assertEquals(0, r.wire.emitted("input:resume").size)
        r.wire.host("input:rejected", rejected(12.0))
        r.wire.host("input:rejected", rejected(9_007_199_254_740_991L))
        assertEquals(listOf(12L, 9_007_199_254_740_991L), r.wire.emitted("input:resume").map { (it.first() as Map<*, *>)["epoch"] })
    }

    @Test fun onlyTheOwnerCanEndTheSession() {
        val r = streaming()
        val a = Any(); val b = Any()
        r.session.begin(a)
        r.session.end(b)
        assertEquals(RemoteDesktopSession.State.Streaming, r.session.state)
        r.session.end(a)
        assertEquals(RemoteDesktopSession.State.Idle, r.session.state)
        assertNull(r.session.owner)
    }

    @Test fun qualityModesEmitFocusFieldsAndReceiveStreamQualityUpdates() {
        val r = streaming()
        r.session.setQuality(RemoteDesktopSession.QualityMode.Standard)
        val p = payload(r.wire, "set-focus", 1)
        assertEquals("standard", p["quality"]); assertEquals(0.6, p["targetScale"]); assertEquals(60, p["targetQuality"]); assertEquals(false, p["adaptive"])
        assertEquals(0.72, p["zoom"]); assertEquals(420.0, p["viewerWidth"])
        var q: RemoteDesktopSession.StreamQuality? = null
        r.session.onQualityChange = { q = it }
        r.wire.host("stream-quality", JSONObject().put("tier", "high").put("mode", "auto").put("outputScale", 0.8).put("jpegQuality", 78).put("rttMs", 40))
        assertEquals(RemoteDesktopSession.QualityTier.High, q?.tier)
        assertEquals(40, q?.rttMs)
        r.wire.host("stream-quality", JSONObject().put("tier", "bogus"))
        assertEquals(RemoteDesktopSession.QualityTier.High, q?.tier)
    }

    // video (11a-2)

    private fun le16(v: Int) = byteArrayOf((v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte())
    private fun videoPacket(seq: Long, key: Boolean, codec: Int = 2, flags: Int = if (key) 1 else 0, width: Int = 1920, height: Int = 1080): ByteArray {
        val sets = if (key) listOf(byteArrayOf(0x40, 1), byteArrayOf(0x42, 1), byteArrayOf(0x44, 1)) else emptyList()
        val header = byteArrayOf(1, codec.toByte(), flags.toByte(), sets.size.toByte()) + le32(seq) +
            ByteArray(8) { i -> ((1000.0.toRawBits() shr (8 * i)) and 0xFF).toByte() } + le16(width) + le16(height) + le16(25) + le16(0)
        val body = sets.fold(ByteArray(0)) { a, s -> a + le16(s.size) + s }
        val nal = byteArrayOf(0, 0, 0, 3, 0x26, 1, 2)
        return header + body + nal
    }

    private fun videoRig(): Rig {
        val r = admitted()
        r.session.videoCodecs = listOf(DesktopVideoPacket.Codec.Hevc, DesktopVideoPacket.Codec.H264)
        r.session.start(390.0, 3.0)
        return r
    }

    @Test fun videoIsAskedForAndPlayedInOrderUntilAHole() {
        val r = videoRig()
        assertEquals(mapOf("codecs" to listOf("hevc", "h264"), "maxFps" to 60), payload(r.wire, "start-streaming")["video"])
        val played = mutableListOf<Long>()
        r.session.onVideo = { played += it.sequence }
        r.wire.host("video-bin-v1", videoPacket(1, key = true))         // before the screen: acked, not played
        assertEquals(emptyList<Long>(), played)
        assertEquals(mapOf("seq" to 1L), payload(r.wire, "video-ack"))
        r.wire.host("screen-dimensions", dims())
        r.wire.host("video-bin-v1", videoPacket(2, key = true))
        r.wire.host("video-bin-v1", videoPacket(3, key = false))
        r.wire.host("video-bin-v1", videoPacket(5, key = false))        // a hole
        assertEquals(listOf(2L, 3L), played)
        assertEquals("a key frame is asked for", 1, r.wire.emitted("video-key").size)
        assertEquals(RemoteDesktopSession.State.WaitingForHost, r.session.state)
        r.session.videoShown(2, 4.0)
        assertEquals(RemoteDesktopSession.State.Streaming, r.session.state)
        assertTrue(r.session.isVideo)
        r.wire.host("stream-quality", JSONObject().put("tier", "ultra").put("codec", "hevc").put("bitrate", 8_000_000).put("fps", 60).put("rttMs", 30))
        r.wire.host("video-bin-v1", videoPacket(6, key = true))
        assertEquals(listOf(2L, 3L, 6L), played)
        assertEquals("HEVC", r.session.stats()?.codec)
    }

    @Test fun threeKeyFramesThatNeverShowTurnVideoOffAndTilesAreAskedFor() {
        val r = videoRig()
        r.session.onVideo = {}
        var stopped = 0
        r.session.onVideoStopped = { stopped++ }
        r.wire.host("screen-dimensions", dims())
        for (seq in 1L..3L) { r.wire.host("video-bin-v1", videoPacket(seq, key = true)); r.session.videoFailed(seq); r.clock.advance(1.0) }
        assertEquals(1, stopped)
        assertTrue(r.session.videoCodecs.isEmpty())
        assertTrue("tiles only now: no payload", r.wire.emitted("start-streaming")[1].isEmpty())
    }

    @Test fun videoStoppedByThePersonAtTheComputer() {
        val r = videoRig()
        r.wire.host("video-stopped", JSONObject().put("reason", "timeout").put("retryInMs", 15000))
        assertEquals(RemoteDesktopSession.VideoPause("timeout", 15.0), r.session.videoPause)
        assertEquals(RemoteDesktopSession.State.WaitingForHost, r.session.state)
        r.wire.host("video-stopped", JSONObject().put("reason", "user-stopped"))
        assertEquals(RemoteDesktopSession.State.Unavailable(RemoteDesktopSession.Reason.StoppedAtComputer), r.session.state)
    }

    @Test fun theVideoRegionIsSentAfterEveryStart() {
        val r = videoRig()
        r.session.videoRegion = DesktopVideoPacket.Region(0.25, 0.25, 0.5, 0.5)
        assertEquals(mapOf("x" to 0.25, "y" to 0.25, "w" to 0.5, "h" to 0.5), payload(r.wire, "video-region"))
        r.session.start(390.0, 3.0)
        assertEquals(2, r.wire.emitted("video-region").size)
        r.session.videoRegion = null
        assertEquals(emptyMap<String, Any>(), payload(r.wire, "video-region", 2))
    }
}
