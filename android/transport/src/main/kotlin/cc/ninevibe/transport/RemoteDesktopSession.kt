package cc.ninevibe.transport

import org.json.JSONArray
import org.json.JSONObject

/**
 * The thread a [RemoteDesktopSession] lives on (the app's main thread), and its clock. Every public method of the
 * session is called there, and every callback comes there.
 */
interface DesktopScheduler {
    /** Seconds on a monotonic clock. */
    fun now(): Double
    /** Runs `block` on the session's thread, after what is already queued. */
    fun post(block: () -> Unit)
    /** Runs `block` on the session's thread after `seconds`; the returned function cancels it. */
    fun postDelayed(seconds: Double, block: () -> Unit): () -> Unit
}

/**
 * The computer's screen and its mouse and keyboard (shared/protocol.md 11a, 11a-2, 11a-3); the Kotlin side of the iOS
 * `RemoteDesktopSession`, with the same rules. The host sends image tiles ([onBatch]) or video pictures ([onVideo]);
 * the view draws them and acknowledges.
 *
 * It holds a way to FIND the connection, because the app replaces its [HostConnection] on every reconnect: [start] binds
 * to whichever is current, so after a reconnect the owner calls [start] again.
 *
 * ORDER: text, key presses and every pointer action except a plain move go through ONE ordered queue, paced so a long
 * paste is not one burst. A move sent while something waits is queued behind it (the newest waiting move replaces an
 * older one), so it never overtakes a click; with nothing waiting it goes out at once, at most once per `moveInterval`.
 *
 * INPUT IS REFUSED, silently, unless the screen is showing ([State.Streaming], a first picture has arrived): a tap on a
 * picture that is not there would click wherever the coordinates point. The one exception is letting go of a mouse
 * button this session pressed, which is always allowed and, when the link is gone, owed to the next connection.
 */
class RemoteDesktopSession(
    private val connection: () -> HostConnection?,
    private val scheduler: DesktopScheduler,
    private val timing: Timing = Timing(),
) {
    sealed class State {
        object Idle : State() { override fun toString() = "Idle" }
        /** Asked to stream; nothing has been drawn yet. */
        object WaitingForHost : State() { override fun toString() = "WaitingForHost" }
        /** Still nothing after [Timing.slowHint]. NOT a failure. */
        object StillWaiting : State() { override fun toString() = "StillWaiting" }
        object Streaming : State() { override fun toString() = "Streaming" }
        data class Unavailable(val reason: Reason) : State()
    }

    sealed class Reason {
        /** Nothing arrived in time; most likely the computer lacks Screen Recording or Accessibility permission. */
        object NoFrames : Reason()
        /** The host sent `remote:unavailable`. */
        object HostUnavailable : Reason()
        data class CaptureFailed(val error: String) : Reason()
        /** Somebody at the computer chose "Stop Sharing". */
        object StoppedAtComputer : Reason()
    }

    /** The capture size and tiling the host announces (`screen-dimensions`). */
    data class ScreenInfo(
        val width: Int, val height: Int,
        val tileWidth: Int = 0, val tileHeight: Int = 0, val tileCount: Int = 0,
        val scaleFactor: Double = 1.0,
        val originalWidth: Int = width, val originalHeight: Int = height,
        /** The captured frames already include the computer's pointer. */
        val cursorCaptured: Boolean = false,
        /** The computer currently allows injected input (false while macOS Accessibility is off). */
        val inputControlAllowed: Boolean = true,
        /** A double click is a click and a second one, so a click need not wait for a possible second tap. */
        val clickAtOnce: Boolean = false,
        /** The screen in the computer's own points, from a host that can say what is where on it. */
        val assist: DesktopZoom.Size? = null,
    )

    data class Monitor(val index: Int, val name: String, val width: Int, val height: Int, val x: Int, val y: Int,
                       val scale: Double, val primary: Boolean)

    /** A click the computer did not make, because what is there is smaller than the click allowed. Percent. */
    data class WithheldClick(val x: Double, val y: Double, val target: DesktopRect?)

    /** Where somebody types on the computer: the caret, or the whole field. Percent. */
    data class TypingPlace(val field: Int, val rect: DesktopRect, val isCaret: Boolean)

    enum class Button(val wire: String) { Left("left"), Right("right"), Middle("middle") }
    enum class ScrollDirection(val wire: String) { Up("up"), Down("down"), Left("left"), Right("right") }
    enum class ScrollPhase(val wire: String) { None("none"), Began("began"), Changed("changed"), Ended("ended"), Cancelled("cancelled") }
    enum class MomentumPhase(val wire: String) { None("none"), Begin("begin"), Continue("continue"), End("end") }

    /** The clarity the person picked. */
    enum class QualityMode(val wire: String) {
        Auto("auto"), Ultra("ultra"), High("high"), Standard("standard"), Smooth("smooth");
        val fixedTier get() = when (this) { Auto -> null; Ultra -> QualityTier.Ultra; High -> QualityTier.High; Standard -> QualityTier.Standard; Smooth -> QualityTier.Smooth }
        companion object { fun of(wire: String?) = entries.firstOrNull { it.wire == wire } }
    }

    enum class QualityTier(val wire: String, val targetScale: Double, val targetQuality: Int) {
        Ultra("ultra", 1.0, 92), High("high", 0.80, 78), Standard("standard", 0.60, 60), Smooth("smooth", 0.42, 45);
        companion object { fun of(wire: String?) = entries.firstOrNull { it.wire == wire } }
    }

    /** Live stream quality reported by the host (`stream-quality`). */
    data class StreamQuality(
        val mode: QualityMode, val tier: QualityTier, val outputScale: Double, val jpegQuality: Int, val rttMs: Int? = null,
        val codec: DesktopVideoPacket.Codec? = null, val bitrate: Int? = null, val fps: Int? = null,
    )

    /** Why the host sends image tiles although this device asked for video. */
    data class VideoPause(val reason: String, val retryIn: Double?)

    /** Seconds. */
    data class Timing(
        /** Minimum gap between two `mouse-move` events (the host drops moves within 8 ms). */
        val moveInterval: Double = 1.0 / 60,
        /** Minimum gap after a `type-text`; only keeps a long paste from arriving as one burst. */
        val typeTextInterval: Double = 0.15,
        /** Minimum gap after a `key-press` (the host drops the same key within 10 ms). */
        val keyInterval: Double = 0.03,
        /** Acks within this window are merged into one carrying the newest timestamp. 0 sends each at once. */
        val ackCoalesce: Double = 1.0 / 60,
        /** With no picture yet after this long, ask for a full frame once. */
        val noFrameRetry: Double = 2.5,
        /** With no picture yet after this long, tell the person we are still waiting. */
        val slowHint: Double = 10.0,
        /** With no picture yet after this long, report [Reason.NoFrames]. A later picture still works. */
        val noFrameTimeout: Double = 60.0,
        /** Minimum gap between two requests for a key frame. */
        val videoKeyInterval: Double = 0.4,
    )

    var state: State = State.Idle
        private set(value) { val old = field; field = value; if (value != old) onStateChange?.invoke(value) }
    var screen: ScreenInfo? = null
        private set
    var monitors: List<Monitor> = emptyList()
        private set
    var activeMonitorIndex: Int? = null
        private set
    /** The monitor the person last picked; re-applied on every start. */
    var preferredMonitorIndex: Int? = null
        set(value) { field = value?.takeIf { it in 0..MAX_MONITOR_INDEX } }

    var onStateChange: ((State) -> Unit)? = null
    /** Draw every tile, then call [acknowledge]. */
    var onBatch: ((TileBatch) -> Unit)? = null
    var onScreen: ((ScreenInfo) -> Unit)? = null
    var onMonitors: (() -> Unit)? = null
    /** Throw away the canvas: the host switched monitors and full tiles of the new one follow. */
    var onReset: (() -> Unit)? = null
    /** Frames that could not be parsed at all: for diagnostics, never shown. */
    var malformedFrames = 0
        private set
    /** The host refused input because too much was waiting; what was still queued here was dropped. Tell the person. */
    var onInputRejected: (() -> Unit)? = null
    var onQualityChange: ((StreamQuality) -> Unit)? = null
    var onClickWithheld: ((WithheldClick) -> Unit)? = null
    /** Where somebody types now, null for nowhere. Only while [watchesTyping]. */
    var onTypingPlace: ((TypingPlace?) -> Unit)? = null
    /** Asks the computer to say where somebody types. Kept over reconnects until set to false. */
    var watchesTyping = false
        set(value) { if (value != field) { field = value; sendTypingWatch() } }

    /** What this device can play, offered when the stream starts. Empty: tiles only. */
    var videoCodecs: List<DesktopVideoPacket.Codec> = emptyList()
    /** The next picture, in order and decodable after the ones before it. Report it with [videoShown] or [videoFailed]. */
    var onVideo: ((DesktopVideoPacket) -> Unit)? = null
    /** The host gave up on video: image tiles follow. */
    var onVideoStopped: (() -> Unit)? = null
    /** The picture that shows now came as video. */
    var isVideo = false
        private set
    /** The part of the display this device enlarged, null for all of it. Kept over restarts and reconnects. */
    var videoRegion: DesktopVideoPacket.Region? = null
        set(value) { if (value != field) { field = value; sendVideoRegion() } }
    var videoPause: VideoPause? = null
        private set
    /** The host has announced the screen since the last start. */
    val isAnswered get() = started && !awaitingScreen

    private var bound: HostConnection? = null
    private var subscriptions: List<HostConnection.Subscription> = emptyList()
    private var started = false
    private var sawFrame = false
    private var awaitingScreen = false
    private var noFrameTimer: (() -> Unit)? = null
    private var focusZoom = 1.0
    private var focusViewerWidth = 0.0
    private var focusDpr = 1.0
    private var focusQuality: QualityMode? = null
    private var fastStartEnabled = false
    var owner: Any? = null
        private set

    private var pendingAck: Double? = null
    private var ackTimer: (() -> Unit)? = null

    private var lastMoveSent = Double.NEGATIVE_INFINITY
    private var pendingMove: Pair<Double, Double>? = null
    private var moveTimer: (() -> Unit)? = null

    private data class Held(val button: Button, val x: Double, val y: Double)
    /** A button this session pressed that the host may still think is down. Survives a lost connection. */
    private var held: Held? = null
    private data class LastRelease(val x: Double, val y: Double, val button: Button, val at: Double)
    private var lastRelease: LastRelease? = null
    private var lastReleaseConnection: java.lang.ref.WeakReference<HostConnection>? = null
    /** The host was told about the press by an actual `mouse-press`: only then is there anything to release. */
    private var pressSent = false

    private sealed class KeyAction {
        data class Text(val text: String) : KeyAction()
        data class Key(val key: String, val modifiers: List<Modifier>, val raw: Boolean) : KeyAction()
        data class Pointer(val event: String, val payload: Map<String, Any?>) : KeyAction()
        data class Move(val x: Double, val y: Double) : KeyAction()
    }
    private val keyQueue = ArrayDeque<KeyAction>()
    private var keyTimer: (() -> Unit)? = null
    private var lastKeySent = Double.NEGATIVE_INFINITY
    private var lastKeyGap = 0.0

    private var lastVideo: Long? = null
    private var needsVideoKey = true
    private var firstVideo: Long? = null
    private var unshownKeys = 0
    private var lastVideoKeyRequest = Double.NEGATIVE_INFINITY
    private var videoKeyTimer: (() -> Unit)? = null
    private val meter = StreamMeter()
    private var lastTileTimestamp: Double? = null
    private var quality: StreamQuality? = null
    private var videoSize: Pair<Int, Int>? = null

    private fun clock() = scheduler.now()

    // ownership

    val isBoundToCurrentConnection get() = started && bound != null && bound === connection()

    /** A screen takes the session over; a previous owner is told the stream went idle. */
    fun begin(owner: Any) {
        val prev = this.owner
        if (prev != null && prev !== owner) onStateChange?.invoke(State.Idle)
        this.owner = owner
    }

    fun isOwner(candidate: Any) = owner === candidate

    /** Stops and clears the callbacks, but only for the current owner. */
    fun end(owner: Any) {
        if (this.owner !== owner) return
        stop()
        this.owner = null
        onBatch = null; onStateChange = null; onScreen = null; onReset = null; onMonitors = null; onInputRejected = null
        onQualityChange = null; onVideo = null; onVideoStopped = null; onClickWithheld = null; onTypingPlace = null
        watchesTyping = false
    }

    // lifecycle

    /**
     * Asks the host to stream. `viewerWidth` is the view's width in points (dp) and `dpr` the screen density. Safe to call
     * again (after a reconnect, or coming back to the foreground). A button still owed a release goes first.
     */
    fun start(viewerWidth: Double, dpr: Double, quality: QualityMode? = null, fastStart: Boolean = false) {
        val conn = connection()
        if (conn == null || conn.state != HostConnection.State.Admitted) throw HostError.NotAdmitted
        val old = bound
        if (started && old != null && old !== conn && old.state == HostConnection.State.Admitted) stop()
        bind(conn)
        started = true
        sawFrame = false
        awaitingScreen = true
        needsVideoKey = true
        firstVideo = null
        videoPause = null
        unshownKeys = 0
        this.quality = null
        meter.clear()
        fastStartEnabled = fastStart
        focusZoom = 1.0; focusViewerWidth = viewerWidth; focusDpr = dpr; focusQuality = quality
        state = State.WaitingForHost
        releaseOwed()
        // Order matters: the size first (the host re-sends the monitor list with it), then the quality, then frames.
        sendStart(conn)
        armNoFrameTimer()
    }

    private fun sendStart(conn: HostConnection) {
        preferredMonitorIndex?.let { conn.send("get-screen-dimensions", mapOf("monitorIndex" to it)) } ?: conn.send("get-screen-dimensions")
        conn.send("set-focus", focusPayload(focusZoom, focusViewerWidth, focusDpr, focusQuality, fastStartEnabled))
        conn.send("start-streaming", streamPayload())
        // The host forgets it with each start.
        if (videoRegion != null) sendVideoRegion()
    }

    private fun sendVideoRegion() {
        if (!started) return
        val r = videoRegion
        trySend("video-region", if (r == null) emptyMap<String, Any>() else mapOf("x" to r.x, "y" to r.y, "w" to r.w, "h" to r.h))
    }

    private fun streamPayload(): Map<String, Any>? {
        val payload = linkedMapOf<String, Any>()
        if (fastStartEnabled) payload["fastStart"] = true
        preferredMonitorIndex?.let { payload["monitorIndex"] = it }
        if (videoCodecs.isNotEmpty()) payload["video"] = mapOf("codecs" to videoCodecs.map { it.wireName }, "maxFps" to 60)
        return payload.takeIf { it.isNotEmpty() }
    }

    /** The view is zoomed or resized: the host re-picks the encoding sharpness. */
    fun setViewport(zoom: Double, viewerWidth: Double, dpr: Double, quality: QualityMode? = null) {
        if (!started) return
        val q = quality ?: focusQuality
        focusZoom = zoom; focusViewerWidth = viewerWidth; focusDpr = dpr; focusQuality = q
        current().send("set-focus", focusPayload(zoom, viewerWidth, dpr, q))
    }

    /** Changes the clarity mode on the running stream. */
    fun setQuality(quality: QualityMode) {
        focusQuality = quality
        if (!started) return
        current().send("set-focus", focusPayload(focusZoom, focusViewerWidth, focusDpr, quality))
    }

    /** Asks for a whole frame again (an empty hash list means "I have nothing"). */
    fun requestFullFrame() {
        if (isVideo) return send("video-key")
        current().send("request-screen-with-hashes", mapOf("tileHashes" to emptyList<Any>()))
    }

    /** The person is interacting: the host leaves its slow idle frame rate. */
    fun boostStream() = current().send("boost-stream")

    fun selectMonitor(index: Int) {
        if (index !in 0..MAX_MONITOR_INDEX) return
        preferredMonitorIndex = index
        activeMonitorIndex = index
        releaseHeld()
        current().send("select_monitor", mapOf("index" to index))
        sawFrame = false
        firstVideo = null
        if (started) { awaitingScreen = true; state = State.WaitingForHost; armNoFrameTimer() }
    }

    /** Stops streaming and lets go of the connection. A held button is released first (or owed). */
    fun stop() {
        if (started) {
            releaseHeld()
            trySend("stop-streaming")
        }
        halt()
        state = State.Idle
    }

    /** The link went away; nothing can be sent now, a button that was down stays owed. */
    fun connectionLost() {
        if (!started) return
        halt()
        state = State.Idle
    }

    private fun halt() {
        started = false
        awaitingScreen = false
        noFrameTimer?.invoke(); noFrameTimer = null
        ackTimer?.invoke(); ackTimer = null
        pendingAck = null
        videoKeyTimer?.invoke(); videoKeyTimer = null
        moveTimer?.invoke(); moveTimer = null
        pendingMove = null
        keyTimer?.invoke(); keyTimer = null
        keyQueue.clear()
        unbind()
    }

    // acknowledging

    /** The tiles of the frame with this timestamp are on screen. Calls close together are merged into one ack. */
    fun acknowledge(timestamp: Double) {
        if (!started || !timestamp.isFinite()) return
        pendingAck = maxOf(pendingAck ?: timestamp, timestamp)
        if (timing.ackCoalesce <= 0) { flushAck(); return }
        if (ackTimer != null) return
        ackTimer = scheduler.postDelayed(timing.ackCoalesce) { ackTimer = null; flushAck() }
    }

    private fun flushAck() {
        val ts = pendingAck
        if (!started || ts == null) return
        pendingAck = null
        // The exact double the host sent: it releases every frame in flight with a timestamp up to it.
        trySend("tile-ack", mapOf("ts" to ts))
    }

    // video

    /** The picture is on screen. Acknowledged at once: the round trip is how the host learns what the link carries. */
    fun videoShown(sequence: Long, decodeMs: Double) {
        if (!started) return
        unshownKeys = 0
        val first = firstVideo
        if (!awaitingScreen && first != null && sequence >= first) frameArrived()
        meter.decoded(clock(), decodeMs)
        acknowledgeVideo(sequence)
    }

    /** The picture could not be decoded. What follows is useless until a key frame. */
    fun videoFailed(sequence: Long) {
        if (!started) return
        needsVideoKey = true
        acknowledgeVideo(sequence)
        if (unshownKeys >= MAX_UNSHOWN_KEYS) refuseVideo() else requestVideoKey()
    }

    private fun refuseVideo() {
        videoCodecs = emptyList()
        leaveVideo()
        awaitingScreen = true
        trySend("start-streaming", streamPayload())
    }

    private fun acknowledgeVideo(sequence: Long) = trySend("video-ack", mapOf("seq" to sequence))

    private fun requestVideoKey() {
        if (videoKeyTimer != null) return
        val wait = lastVideoKeyRequest + timing.videoKeyInterval - clock()
        if (wait <= 0) {
            lastVideoKeyRequest = clock()
            trySend("video-key")
            return
        }
        // Not dropped: on a still screen nothing else would ever ask again.
        videoKeyTimer = scheduler.postDelayed(wait) {
            videoKeyTimer = null
            if (started && needsVideoKey) requestVideoKey()
        }
    }

    private fun handleVideo(items: List<Any?>) {
        if (!started) return
        val data = binary(items) ?: return
        val packet = DesktopVideoPacket.parse(data)
        if (packet == null) {
            malformedFrames += 1
            unshownKeys += 1
            DesktopVideoPacket.sequence(data)?.let { videoFailed(it) }
            return
        }
        // From before the host announced this screen, or after a hole: not drawable, but the host waits for the answer.
        val follows = packet.isKey || (!needsVideoKey && lastVideo?.let { (it + 1) and 0xFFFF_FFFFL } == packet.sequence)
        val play = onVideo
        if (awaitingScreen || !follows || play == null) {
            needsVideoKey = true
            acknowledgeVideo(packet.sequence)
            if (!awaitingScreen && play != null) requestVideoKey()
            return
        }
        needsVideoKey = false
        lastVideo = packet.sequence
        if (firstVideo == null) firstVideo = packet.sequence
        if (packet.isKey) unshownKeys += 1
        isVideo = true
        videoPause = null
        videoSize = packet.width to packet.height
        meter.received(clock(), data.size, !packet.isRefinement, packet.hostDelayMs)
        play(packet)
    }

    private fun handleVideoStopped(items: List<Any?>) {
        if (!started) return
        val payload = items.firstOrNull() as? JSONObject
        val reason = (payload?.opt("reason") as? String ?: "").take(40)
        videoPause = VideoPause(reason, WireNumber.int(payload?.opt("retryInMs"), 1..86_400_000)?.let { it / 1000.0 })
        leaveVideo()
        if (reason != "user-stopped") return
        noFrameTimer?.invoke(); noFrameTimer = null
        state = State.Unavailable(Reason.StoppedAtComputer)
    }

    private fun leaveVideo() {
        videoKeyTimer?.invoke(); videoKeyTimer = null
        needsVideoKey = true
        firstVideo = null
        isVideo = false
        quality = null
        meter.clear()
        onVideoStopped?.invoke()
    }

    private fun frameArrived() {
        if (state == State.Streaming) return
        noFrameTimer?.invoke(); noFrameTimer = null
        sawFrame = true
        state = State.Streaming
    }

    /** What the stream does right now; null while nothing streams. */
    fun stats(): StreamStats? {
        if (state != State.Streaming) return null
        val sum = meter.summary(clock())
        val q = quality
        // Tiles are placed on the full canvas, but their pictures are made smaller on a slow link.
        fun tiles(edge: Int?) = Math.round((edge ?: 0) * minOf(q?.outputScale ?: 1.0, 1.0)).toInt()
        return StreamStats(sum.picturesPerSecond, sum.kbps, if (isVideo) sum.hostDelay else null, if (isVideo) q?.rttMs else null,
            if (isVideo) sum.decodeMs else null, if (isVideo) q?.codec?.wireName?.uppercase() else null,
            if (isVideo) videoSize?.first ?: 0 else tiles(screen?.width), if (isVideo) videoSize?.second ?: 0 else tiles(screen?.height),
            q?.bitrate?.let { it / 1000 })
    }

    // mouse

    /** The connection input may go to; null (refuse, send nothing) while the screen is not showing. */
    private fun inputConnection(): HostConnection? {
        if (!started || state != State.Streaming || screen == null) return null
        return current()
    }

    /** Moves the pointer. At most one event per `moveInterval`; the last position of a burst still goes out. */
    fun moveMouse(x: Double, y: Double) {
        if (inputConnection() == null || !finite(x, y)) return
        val px = percent(x); val py = percent(y)
        if (keyQueue.isNotEmpty() || keyTimer != null) {
            moveTimer?.invoke(); moveTimer = null
            pendingMove = null
            if (keyQueue.lastOrNull() is KeyAction.Move) keyQueue[keyQueue.size - 1] = KeyAction.Move(px, py) else keyQueue.addLast(KeyAction.Move(px, py))
            return
        }
        val wait = lastMoveSent + timing.moveInterval - clock()
        if (wait <= 0 && moveTimer == null) {
            lastMoveSent = clock()
            send("mouse-move", mapOf("x" to px, "y" to py))
            return
        }
        pendingMove = px to py
        if (moveTimer != null) return
        moveTimer = scheduler.postDelayed(maxOf(wait, 0.001)) { moveTimer = null; flushMove() }
    }

    private fun flushMove() {
        val move = pendingMove
        pendingMove = null
        if (!started || state != State.Streaming || move == null) return
        lastMoveSent = clock()
        trySend("mouse-move", mapOf("x" to move.first, "y" to move.second))
    }

    /** @param smallest what is smaller than this (percent of the screen) is not clicked; [onClickWithheld] tells. */
    fun click(x: Double, y: Double, button: Button = Button.Left, double: Boolean = false, smallest: DesktopZoom.Size? = null) {
        if (!finite(x, y)) return
        val payload = point(x, y, mapOf("button" to button.wire)).toMutableMap()
        if (double) payload["double"] = true
        if (smallest != null && screen?.assist != null) payload["smallest"] = mapOf("w" to smallest.width, "h" to smallest.height)
        pointerEvent("mouse-click", payload)
    }

    /** Holds a button down; moves while it is held drag. Pair every press with a release. */
    fun press(x: Double, y: Double, button: Button = Button.Left) {
        if (held != null || !finite(x, y)) return
        if (inputConnection() == null) return
        // Recorded BEFORE it is sent: a press that fails half way must still be released.
        held = Held(button, percent(x), percent(y))
        pressSent = false
        try { pointerEvent("mouse-press", point(x, y, mapOf("button" to button.wire))) } catch (e: Exception) { held = null; throw e }
    }

    /** Lets go of the button this session pressed; owed to the next connection when the link is gone. */
    fun release(x: Double, y: Double, button: Button = Button.Left) {
        val h = held ?: return
        val at = if (finite(x, y)) percent(x) to percent(y) else h.x to h.y
        held = Held(h.button, at.first, at.second)
        moveTimer?.invoke(); moveTimer = null
        pendingMove = null
        val conn = activeConnection
        if (started && state == State.Streaming && conn != null && conn.state == HostConnection.State.Admitted) {
            enqueue(KeyAction.Pointer("mouse-release", point(at.first, at.second, mapOf("button" to h.button.wire))))
        } else {
            releaseHeld()
        }
    }

    /**
     * Sends a release this session still owes, and once repeats a release sent only a moment before the link changed (it
     * may have gone into a dead link). The owner calls it as soon as a new connection is admitted.
     */
    fun releaseOwed() {
        releaseHeld()
        val last = lastRelease ?: return
        if (held != null || clock() - last.at > RELEASE_RECHECK_WINDOW) return
        val conn = connection() ?: return
        if (conn.state != HostConnection.State.Admitted || lastReleaseConnection?.get() === conn) return
        lastRelease = null
        runCatching { conn.send("mouse-release", point(last.x, last.y, mapOf("button" to last.button.wire))) }
    }

    private fun releaseHeld() {
        val h = held ?: return
        val conn = activeConnection ?: return
        // A press that never left the phone left nothing on the computer to release.
        if (!pressSent) { held = null; return }
        try {
            conn.send("mouse-release", point(h.x, h.y, mapOf("button" to h.button.wire)))
        } catch (e: HostError) {
            return                                               // still owed
        }
        noteReleaseSent(h, conn)
        held = null
        pressSent = false
        lastMoveSent = clock()
    }

    private fun noteReleaseSent(h: Held, conn: HostConnection) {
        lastRelease = LastRelease(h.x, h.y, h.button, clock())
        lastReleaseConnection = java.lang.ref.WeakReference(conn)
    }

    fun dragSelect(startX: Double, startY: Double, endX: Double, endY: Double) {
        if (!finite(startX, startY, endX, endY)) return
        pointerEvent("mouse-drag-select", mapOf("startX" to percent(startX), "startY" to percent(startY),
            "endX" to percent(endX), "endY" to percent(endY)))
    }

    /** `amount` is the host's scroll units (60 when omitted). */
    fun scroll(direction: ScrollDirection, amount: Int? = null) {
        if (inputConnection() == null) return
        val payload = linkedMapOf<String, Any?>("direction" to direction.wire)
        if (amount != null) payload["amount"] = amount
        enqueue(KeyAction.Pointer("scroll", payload))
    }

    /** Continuous 2D trackpad scroll with gesture and momentum phases; carries `direction`/`amount` for older hosts. */
    fun scrollTrackpad(deltaX: Int, deltaY: Int, phase: ScrollPhase = ScrollPhase.Changed, momentumPhase: MomentumPhase = MomentumPhase.None) {
        if (inputConnection() == null) return
        val cx = deltaX.coerceIn(-1000, 1000)
        val cy = deltaY.coerceIn(-1000, 1000)
        val payload = linkedMapOf<String, Any?>("deltaX" to cx, "deltaY" to cy, "continuous" to true, "phase" to phase.wire,
            "momentumPhase" to momentumPhase.wire)
        if (kotlin.math.abs(cy) >= kotlin.math.abs(cx) && cy != 0) {
            payload["direction"] = if (cy > 0) ScrollDirection.Up.wire else ScrollDirection.Down.wire
            payload["amount"] = kotlin.math.abs(cy)
        } else if (cx != 0) {
            payload["direction"] = if (cx > 0) ScrollDirection.Left.wire else ScrollDirection.Right.wire
            payload["amount"] = kotlin.math.abs(cx)
            payload["horizontal"] = true
        }
        if (keyQueue.isEmpty() && keyTimer == null) send("scroll", payload) else enqueue(KeyAction.Pointer("scroll", payload))
    }

    /** Events that carry their own position replace a move still waiting its turn. */
    private fun pointerEvent(event: String, payload: Map<String, Any?>) {
        if (inputConnection() == null) return
        moveTimer?.invoke(); moveTimer = null
        pendingMove = null
        enqueue(KeyAction.Pointer(event, payload))
    }

    // keyboard

    /**
     * A key by its robotjs name (`enter`, `escape`, `tab`, `backspace`, `delete`, arrows, `home`, `end`, `pageup`,
     * `pagedown`, `f1`..`f12`, `space`) or a single character. With `raw` a single ASCII letter or digit is sent as a
     * physical key so the computer's input method receives it.
     */
    fun press(key: String, modifiers: List<Modifier> = emptyList(), raw: Boolean = false) {
        if (key.isEmpty() || inputConnection() == null) return
        enqueue(KeyAction.Key(key, modifiers, raw))
    }

    /** Typed text: line breaks and tabs become key presses, other control characters are dropped; long text is chunked. */
    fun typeText(text: String) {
        if (text.isEmpty() || inputConnection() == null) return
        for (piece in KeyText.pieces(text)) when (piece) {
            is KeyText.Piece.Key -> enqueue(KeyAction.Key(piece.name, emptyList(), false))
            is KeyText.Piece.Text -> for (chunk in chunks(piece.text)) enqueue(KeyAction.Text(chunk))
        }
    }

    private fun enqueue(action: KeyAction) {
        current()
        val last = keyQueue.lastOrNull()
        if (action is KeyAction.Text && last is KeyAction.Text && last.text.length + action.text.length <= TEXT_CHUNK_LIMIT) {
            keyQueue[keyQueue.size - 1] = KeyAction.Text(last.text + action.text)
        } else {
            keyQueue.addLast(action)
        }
        if (keyTimer != null) return
        pumpKeyboard()
    }

    private fun pumpKeyboard() {
        while (true) {
            val next = keyQueue.firstOrNull() ?: return
            if (!started || state != State.Streaming) { keyQueue.clear(); return }
            val wait = lastKeySent + lastKeyGap - clock()
            if (wait > 0) {
                keyTimer = scheduler.postDelayed(wait) { keyTimer = null; pumpKeyboard() }
                return
            }
            keyQueue.removeFirst()
            lastKeySent = clock()
            when (next) {
                is KeyAction.Text -> { lastKeyGap = timing.typeTextInterval; trySend("type-text", mapOf("text" to next.text)) }
                is KeyAction.Key -> {
                    lastKeyGap = timing.keyInterval
                    val payload = linkedMapOf<String, Any?>("key" to next.key, "modifier" to next.modifiers.map { it.wire })
                    if (next.raw) payload["raw"] = true
                    trySend("key-press", payload)
                }
                is KeyAction.Pointer -> {
                    lastKeyGap = 0.0                    // the host orders them itself
                    try {
                        send(next.event, next.payload)
                        if (next.event == "mouse-press") pressSent = true
                        val h = held
                        val conn = activeConnection
                        if (next.event == "mouse-release" && h != null && conn != null) {
                            noteReleaseSent(h, conn)
                            held = null
                            pressSent = false
                        }
                    } catch (_: HostError) {}           // a release that could not be sent stays owed
                    lastMoveSent = clock()
                }
                is KeyAction.Move -> {
                    lastKeyGap = timing.moveInterval
                    lastMoveSent = clock()
                    trySend("mouse-move", mapOf("x" to next.x, "y" to next.y))
                }
            }
        }
    }

    // wire

    /** What runs stays on the connection it was started on; the owner moves it with [stop] and [start]. */
    private val activeConnection: HostConnection? get() = if (started) bound ?: connection() else connection()

    private fun current(): HostConnection {
        val conn = activeConnection
        if (conn == null || conn.state != HostConnection.State.Admitted) throw HostError.NotAdmitted
        return conn
    }

    val isOnLiveConnection get() = started && bound?.state == HostConnection.State.Admitted
    fun isRunning(on: HostConnection) = started && bound === on
    /** A button is held or text still waits: not the moment to change the connection. */
    val isBusy get() = held != null || keyQueue.isNotEmpty() || keyTimer != null
    /** Streaming on a live connection while the person is in the middle of something: moving to a better connection waits. */
    val mustStayOnConnection get() = isBusy && state == State.Streaming && isOnLiveConnection

    private fun send(event: String, payload: Any? = null) = current().send(event, payload)

    /** Best effort: the link may already be gone. */
    private fun trySend(event: String, payload: Any? = null) {
        try { send(event, payload) } catch (_: HostError) {}
    }

    private fun bind(conn: HostConnection) {
        if (bound === conn) return
        unbind()
        bound = conn
        fun on(event: String, handle: (List<Any?>) -> Unit) = conn.on(event) { items ->
            scheduler.post { if (bound === conn) handle(items) }
        }
        subscriptions = listOf(
            on("screen-dimensions", ::handleScreen),
            on("monitors", ::handleMonitors),
            on("frame_meta", ::handleFrameMeta),
            on("tiles-bin-v2", ::handleTiles),
            on("remote:ready") { handleRemoteReady() },
            on("remote:unavailable") { handleUnavailable(Reason.HostUnavailable) },
            on("screen-error", ::handleScreenError),
            on("input:rejected", ::handleInputRejected),
            on("stream-quality", ::handleStreamQuality),
            on("video-bin-v1", ::handleVideo),
            on("video-stopped", ::handleVideoStopped),
            on("click-withheld", ::handleClickWithheld),
            on("typing-place", ::handleTypingPlace),
        )
    }

    private fun unbind() {
        subscriptions.forEach { it.cancel() }
        subscriptions = emptyList()
        bound = null
    }

    /** Asks a macOS host to open its Accessibility settings and show the system prompt. */
    fun requestHostAccessibilityPrompt() = send("request-accessibility")

    // what is on the desktop

    private fun sendTypingWatch() {
        // Off is always said: the computer may have stopped offering it after it was switched on.
        if (!started || (screen?.assist == null && watchesTyping)) return
        trySend("typing-watch", mapOf("on" to watchesTyping))
    }

    private fun handleClickWithheld(items: List<Any?>) {
        if (!started) return
        val d = items.firstOrNull() as? JSONObject ?: return
        val x = WireNumber.double(d.opt("x"), 0.0..100.0) ?: return
        val y = WireNumber.double(d.opt("y"), 0.0..100.0) ?: return
        onClickWithheld?.invoke(WithheldClick(x, y, DesktopRect.wire(d.opt("rect"))))
    }

    private fun handleTypingPlace(items: List<Any?>) {
        if (!started || !watchesTyping) return
        val d = items.firstOrNull() as? JSONObject
        val rect = DesktopRect.wire(d?.opt("rect"))
        if (rect == null) { onTypingPlace?.invoke(null); return }
        onTypingPlace?.invoke(TypingPlace(WireNumber.int(d?.opt("field"), 0..Int.MAX_VALUE) ?: 0, rect, d?.opt("caret") == true))
    }

    /** The windows on the computer; null when it cannot say. */
    suspend fun windows(): List<DesktopWindow>? {
        if (screen?.assist == null) return null
        val answer = current().request("desktop-windows", emptyMap<String, Any>(), 6_000)
        return DesktopWindow.list((answer as? JSONObject)?.opt("windows"))
    }

    /** Brings a window to the front: the display it is on and where (percent of that display), or null. */
    suspend fun show(window: DesktopWindow): Pair<Int, DesktopRect>? {
        val answer = current().request("desktop-show", mapOf("id" to window.id), 6_000)
        val shown = (answer as? JSONObject)?.opt("shown") as? JSONObject ?: return null
        val rect = DesktopRect.wire(shown.opt("rect")) ?: return null
        val monitor = WireNumber.int(shown.opt("monitorIndex"), 0..MAX_MONITOR_INDEX) ?: return null
        return monitor to rect
    }

    // host events

    private fun size(any: Any?): DesktopZoom.Size? {
        val d = any as? JSONObject ?: return null
        val w = WireNumber.double(d.opt("width"), 1.0..MAX_CANVAS_EDGE.toDouble()) ?: return null
        val h = WireNumber.double(d.opt("height"), 1.0..MAX_CANVAS_EDGE.toDouble()) ?: return null
        return DesktopZoom.Size(w, h)
    }

    private fun handleScreen(items: List<Any?>) {
        if (!started) return
        val d = items.firstOrNull() as? JSONObject ?: return
        val w = WireNumber.int(d.opt("width"), 1..MAX_CANVAS_EDGE) ?: return
        val h = WireNumber.int(d.opt("height"), 1..MAX_CANVAS_EDGE) ?: return
        val info = ScreenInfo(w, h,
            WireNumber.int(d.opt("tileWidth"), 0..MAX_CANVAS_EDGE) ?: 0,
            WireNumber.int(d.opt("tileHeight"), 0..MAX_CANVAS_EDGE) ?: 0,
            WireNumber.int(d.opt("tileCount"), 0..1_000_000) ?: 0,
            WireNumber.double(d.opt("scaleFactor"), 0.0..16.0) ?: 1.0,
            WireNumber.int(d.opt("originalWidth"), 1..MAX_CANVAS_EDGE) ?: w,
            WireNumber.int(d.opt("originalHeight"), 1..MAX_CANVAS_EDGE) ?: h,
            d.opt("cursorCaptured") == true,
            (d.opt("inputControlAllowed") as? Boolean) ?: true,
            d.opt("clickAtOnce") == true, size(d.opt("assist")))
        val couldAssist = screen?.assist != null && !awaitingScreen
        screen = info
        awaitingScreen = false
        onScreen?.invoke(info)
        // A start of the stream, or one whose video came back, has forgotten it.
        if (!couldAssist && watchesTyping) sendTypingWatch()
        // A screen size alone proves nothing about capture: only a picture ends the waiting.
    }

    private fun handleMonitors(items: List<Any?>) {
        val d = items.firstOrNull() as? JSONObject ?: return
        val rows = d.opt("list") as? JSONArray ?: return
        monitors = (0 until minOf(rows.length(), MAX_MONITOR_INDEX + 1)).mapNotNull { i ->
            val row = rows.optJSONObject(i) ?: return@mapNotNull null
            val index = WireNumber.int(row.opt("index"), 0..MAX_MONITOR_INDEX) ?: return@mapNotNull null
            Monitor(index, (row.opt("name") as? String ?: "").take(80),
                WireNumber.int(row.opt("width"), 0..MAX_CANVAS_EDGE) ?: 0,
                WireNumber.int(row.opt("height"), 0..MAX_CANVAS_EDGE) ?: 0,
                WireNumber.int(row.opt("x"), -1_000_000..1_000_000) ?: 0,
                WireNumber.int(row.opt("y"), -1_000_000..1_000_000) ?: 0,
                WireNumber.double(row.opt("scale"), 0.0..16.0) ?: 1.0,
                row.opt("primary") == true)
        }
        val hostActive = WireNumber.int(d.opt("activeIndex"), 0..MAX_MONITOR_INDEX)
        activeMonitorIndex = hostActive
        val preferred = preferredMonitorIndex
        if (preferred != null) {
            if (monitors.any { it.index == preferred }) {
                // An older host may have started on another display.
                if (started && hostActive != preferred) runCatching { selectMonitor(preferred) }
            } else if (monitors.isNotEmpty()) {
                // The display picked before was unplugged.
                preferredMonitorIndex = hostActive
            }
        }
        onMonitors?.invoke()
    }

    private fun handleFrameMeta(items: List<Any?>) {
        if (!started) return
        WireNumber.int((items.firstOrNull() as? JSONObject)?.opt("monitorIndex"), 0..MAX_MONITOR_INDEX)?.let {
            activeMonitorIndex = it
            onMonitors?.invoke()
        }
        onReset?.invoke()
    }

    private fun handleTiles(items: List<Any?>) {
        if (!started) return
        val data = binary(items) ?: return
        val batch = try { TileBatch.parse(data) } catch (_: TileBatch.ParseError) { malformedFrames += 1; return }
        if (batch.tiles.isEmpty()) {
            // Nothing to draw, but the host counts the frame in flight until acked.
            if (batch.skipped > 0) acknowledge(batch.timestamp)
            return
        }
        if (awaitingScreen) {
            // From before the host announced this screen: acked so the host does not stall, never painted.
            acknowledge(batch.timestamp)
            return
        }
        if (isVideo) leaveVideo()
        meter.received(clock(), data.size, batch.timestamp != lastTileTimestamp)
        lastTileTimestamp = batch.timestamp
        frameArrived()
        onBatch?.invoke(batch)
    }

    /** The host (re)attached its remote handlers. Start again unless frames already flow. */
    private fun handleRemoteReady() {
        val conn = bound
        if (!started || sawFrame || conn == null || conn !== connection()) return
        awaitingScreen = true
        runCatching { sendStart(conn) }
    }

    private fun handleStreamQuality(items: List<Any?>) {
        if (!started) return
        val d = items.firstOrNull() as? JSONObject ?: return
        val tier = QualityTier.of(d.opt("tier") as? String) ?: return
        val mode = QualityMode.of(d.opt("mode") as? String) ?: focusQuality ?: QualityMode.Auto
        val info = StreamQuality(mode, tier, WireNumber.double(d.opt("outputScale"), 0.1..4.0) ?: tier.targetScale,
            WireNumber.int(d.opt("jpegQuality"), 10..100) ?: tier.targetQuality,
            WireNumber.int(d.opt("rttMs"), 0..60_000),
            DesktopVideoPacket.Codec.named(d.opt("codec") as? String),
            WireNumber.int(d.opt("bitrate"), 0..1_000_000_000), WireNumber.int(d.opt("fps"), 0..240))
        quality = info
        onQualityChange?.invoke(info)
    }

    /**
     * The host refuses everything from this device until it hears `input:resume {epoch}`. Drop what is still queued, KEEP
     * a queued release (the host never refuses one), keep `held` truthful, tell the owner, answer with the epoch.
     */
    private fun handleInputRejected(items: List<Any?>) {
        if (!started) return
        val pressWasQueued = keyQueue.any { it is KeyAction.Pointer && it.event == "mouse-press" }
        val kept = keyQueue.filter { it is KeyAction.Pointer && it.event == "mouse-release" }
        keyQueue.clear()
        if (pressWasQueued) {
            // The press never reached the host: nothing to release.
            held = null
            pressSent = false
        } else {
            keyQueue.addAll(kept)
        }
        keyTimer?.invoke(); keyTimer = null
        onInputRejected?.invoke()
        WireNumber.long((items.firstOrNull() as? JSONObject)?.opt("epoch"), 0L..MAX_EPOCH)?.let { trySend("input:resume", mapOf("epoch" to it)) }
        pumpKeyboard()                                   // a kept release goes out now
    }

    private fun handleUnavailable(reason: Reason) {
        if (!started || sawFrame) return
        noFrameTimer?.invoke(); noFrameTimer = null
        state = State.Unavailable(reason)
    }

    private fun handleScreenError(items: List<Any?>) {
        if (!started || sawFrame) return
        handleUnavailable(Reason.CaptureFailed(((items.firstOrNull() as? JSONObject)?.opt("error") as? String ?: "").take(200)))
    }

    /** Waiting for the first picture: ask for a full frame once, say "still waiting", give up. */
    private fun armNoFrameTimer() {
        noFrameTimer?.invoke()
        fun waiting() = started && !sawFrame
        var cancel: () -> Unit = {}
        cancel = scheduler.postDelayed(timing.noFrameRetry) {
            if (!waiting()) return@postDelayed
            runCatching { requestFullFrame() }
            cancel = scheduler.postDelayed(maxOf(timing.slowHint - timing.noFrameRetry, 0.0)) {
                if (!waiting()) return@postDelayed
                state = State.StillWaiting
                cancel = scheduler.postDelayed(maxOf(timing.noFrameTimeout - timing.slowHint, 0.0)) {
                    if (waiting()) state = State.Unavailable(Reason.NoFrames)
                }
            }
        }
        noFrameTimer = { cancel() }
    }

    companion object {
        /** The host truncates `type-text` at 1000 UTF-16 units; stay well under it. */
        const val TEXT_CHUNK_LIMIT = 500
        /** How long after a release a new connection still gets the one repeat (the host reaps a dead one in ~42 s). */
        const val RELEASE_RECHECK_WINDOW = 60.0
        const val MAX_UNSHOWN_KEYS = 3
        const val MAX_CANVAS_EDGE = 16_384
        const val MAX_MONITOR_INDEX = 255
        const val MAX_EPOCH = 9_007_199_254_740_991L

        /** Pieces of at most [TEXT_CHUNK_LIMIT] UTF-16 units, never cutting a character (a code point, or a whole grapheme where it fits). */
        fun chunks(text: String): List<String> {
            val result = mutableListOf<String>()
            val chunk = StringBuilder()
            fun add(piece: String) {
                if (chunk.length + piece.length > TEXT_CHUNK_LIMIT && chunk.isNotEmpty()) { result += chunk.toString(); chunk.setLength(0) }
                chunk.append(piece)
            }
            val it = java.text.BreakIterator.getCharacterInstance()
            it.setText(text)
            var start = it.first()
            var end = it.next()
            while (end != java.text.BreakIterator.DONE) {
                val s = text.substring(start, end)
                if (s.length > TEXT_CHUNK_LIMIT) {
                    var i = 0
                    while (i < s.length) { val n = Character.charCount(s.codePointAt(i)); add(s.substring(i, i + n)); i += n }
                } else add(s)
                start = end
                end = it.next()
            }
            if (chunk.isNotEmpty()) result += chunk.toString()
            return result
        }

        /** Socket.IO hands binary over as a ByteArray. */
        fun binary(items: List<Any?>): ByteArray? = items.firstOrNull() as? ByteArray

        /** A NaN or infinite coordinate means a broken gesture: dropped, never a click in the corner. */
        fun finite(vararg values: Double) = values.all { it.isFinite() }
        fun percent(value: Double) = value.coerceIn(0.0, 100.0)
        fun point(x: Double, y: Double, extra: Map<String, Any?>): Map<String, Any?> = extra + mapOf("x" to percent(x), "y" to percent(y))

        fun focusPayload(zoom: Double, viewerWidth: Double, dpr: Double, quality: QualityMode? = null, fastStart: Boolean = false): Map<String, Any?> {
            if (quality == null) {
                val base = linkedMapOf<String, Any?>("rect" to null, "zoom" to zoom, "viewerWidth" to viewerWidth, "dpr" to dpr)
                if (fastStart) base["fastStart"] = true
                return base
            }
            val tier = quality.fixedTier ?: QualityTier.Ultra
            // Width hint so even an older host without `quality` support adjusts sharpness.
            val compatWidth = when (quality) {
                QualityMode.Auto, QualityMode.Ultra -> maxOf(viewerWidth, 1600.0)
                QualityMode.High -> maxOf(viewerWidth, 960.0)
                QualityMode.Standard -> minOf(maxOf(viewerWidth, 420.0), 680.0)
                QualityMode.Smooth -> minOf(maxOf(viewerWidth, 260.0), 420.0)
            }
            val compatZoom = when (quality) {
                QualityMode.Auto, QualityMode.Ultra -> maxOf(zoom, 1.0)
                QualityMode.High -> minOf(maxOf(zoom, 0.85), 1.0)
                QualityMode.Standard -> 0.72
                QualityMode.Smooth -> 0.50
            }
            val payload = linkedMapOf<String, Any?>("rect" to null, "zoom" to compatZoom, "viewerWidth" to compatWidth, "dpr" to dpr,
                "quality" to quality.wire, "targetScale" to tier.targetScale, "targetQuality" to tier.targetQuality,
                "adaptive" to (quality == QualityMode.Auto))
            if (fastStart) payload["fastStart"] = true
            return payload
        }
    }
}
