package cc.ninevibe.android.desktop

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import cc.ninevibe.transport.DesktopControls
import cc.ninevibe.transport.DesktopScheduler
import cc.ninevibe.transport.DirectPath
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.HostError
import cc.ninevibe.transport.RemoteDesktopSession
import cc.ninevibe.transport.StreamStats

/** The session's thread is the main thread. */
object MainScheduler : DesktopScheduler {
    private val main = Handler(Looper.getMainLooper())
    override fun now() = SystemClock.uptimeMillis() / 1000.0
    override fun post(block: () -> Unit) { if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block) }
    override fun postDelayed(seconds: Double, block: () -> Unit): () -> Unit {
        val r = Runnable(block)
        main.postDelayed(r, (seconds * 1000).toLong().coerceAtLeast(0))
        return { main.removeCallbacks(r) }
    }
}

/**
 * One computer's screen on this phone: the session, the video player and the tile canvas, wired together. Main thread
 * only. The screen calls [start] when it appears and the connection is up, [pause] when it goes away.
 */
class RemoteDesktopModel(
    connection: () -> HostConnection?,
    /** How the connection the screen runs on reaches the computer; null while it goes through the relay. */
    private val directPath: () -> DirectPath? = { null },
    /** Tells the computer's session whether this screen wants the direct connection. */
    private val wantDirect: (Boolean, Any) -> Unit = { _, _ -> },
) {
    val session = RemoteDesktopSession(connection, MainScheduler)
    val player = DesktopVideoPlayer()
    val controls = DesktopControls()

    var state by mutableStateOf<RemoteDesktopSession.State>(RemoteDesktopSession.State.Idle)
        private set
    var screen by mutableStateOf<RemoteDesktopSession.ScreenInfo?>(null)
        private set
    /** Showing hardware video (else the tile canvas). */
    var video by mutableStateOf(false)
        private set
    /** Bumped when the tile canvas changed, so the view redraws. */
    var canvasVersion by mutableIntStateOf(0)
        private set
    var monitors by mutableStateOf<List<RemoteDesktopSession.Monitor>>(emptyList())
        private set
    var activeMonitor by mutableStateOf<Int?>(null)
        private set
    var quality by mutableStateOf(RemoteDesktopSession.QualityMode.Auto)
        private set
    var stats by mutableStateOf<StreamStats?>(null)
        private set
    /** The host refused input once; shown as a notice and cleared by the screen. */
    var inputRejected by mutableStateOf(false)
    /** A short notice at the bottom (refused key, busy computer, window hints); cleared after 2.5 s. */
    var toast by mutableStateOf<String?>(null)
        private set
    private var toastCancel: (() -> Unit)? = null
    /** Video paused by the host (image mode), with whether it comes back by itself. */
    var videoPause by mutableStateOf<RemoteDesktopSession.VideoPause?>(null)
        private set
    /** The tier the computer streams at (what Auto picked). */
    var activeTier by mutableStateOf<RemoteDesktopSession.QualityTier?>(null)
        private set
    /** Where the pointer is, percent of the screen; the touchpad moves it relatively. */
    var cursor by mutableStateOf(50.0 to 50.0)
    /** The computer refused a click on a target too small: the screen zooms to it. */
    var withheld by mutableStateOf<RemoteDesktopSession.WithheldClick?>(null)
    /** Where somebody types on the computer, while the keyboard is up and auto zoom is on. */
    var typingPlace by mutableStateOf<RemoteDesktopSession.TypingPlace?>(null)
        private set

    // Settings (persisted by the screen through [settings]).
    var settings: DesktopSettings? = null
        set(value) {
            field = value
            value ?: return
            touchpad = value.touchpad; autoZoom = value.autoZoom; showsStats = value.showsStats
            controlShortcuts = value.controlShortcuts; quality = value.quality
        }
    var touchpad by mutableStateOf(true)
        private set
    var autoZoom by mutableStateOf(true)
        private set
    var showsStats by mutableStateOf(false)
        private set
    var controlShortcuts by mutableStateOf(false)
        private set
    fun chooseTouchpad(on: Boolean) { touchpad = on; settings?.touchpad = on }
    fun chooseAutoZoom(on: Boolean) { autoZoom = on; settings?.autoZoom = on }
    fun chooseStats(on: Boolean) { showsStats = on; settings?.showsStats = on }

    fun showToast(text: String) {
        toastCancel?.invoke()
        toast = text
        toastCancel = MainScheduler.postDelayed(2.5) { toast = null }
    }

    /** Whether the computer tells where typing happens (keyboard up and auto zoom on). */
    fun watchTyping(on: Boolean) {
        session.watchesTyping = on
        if (!on) typingPlace = null
    }
    /** A picture of the computer's screen is up (it stays while the stream comes back). */
    val hasCachedFrame: Boolean get() = screen != null && (canvas.bitmap != null || video)
    private var lastViewport: Pair<Double, Double>? = null
    /** The screen is on display (between [start] and [pause]). */
    private var showing = false

    val canvas = TileCanvas { canvasVersion++ }
    private val owner = Any()
    private var lastResync = 0.0

    init {
        canvas.onOverflow = {
            val now = MainScheduler.now()
            if (now - lastResync >= 2) { lastResync = now; input { requestFullFrame() } }
        }
        session.videoCodecs = DesktopVideoPlayer.codecs
        player.onShown = { s -> MainScheduler.post { session.videoShown(s.sequence, s.decodeMs) } }
        player.onFailed = { seq -> MainScheduler.post { session.videoFailed(seq) } }
    }

    private fun bindCallbacks() {
        session.begin(owner)
        session.onStateChange = { s -> state = s; controls.streamingChanged(s) }
        session.onScreen = { info -> screen = info; canvas.resize(info.width, info.height) }
        session.onReset = { canvas.reset(); player.reset() }
        session.onMonitors = { monitors = session.monitors; activeMonitor = session.activeMonitorIndex }
        session.onBatch = { batch -> video = false; canvas.apply(batch) { session.acknowledge(batch.timestamp) } }
        session.onVideo = { packet -> video = true; player.play(packet) }
        session.onVideoStopped = { video = false; player.reset(silent = true); videoPause = session.videoPause }
        session.onInputRejected = { inputRejected = true }
        session.onQualityChange = { q -> activeTier = q.tier; videoPause = session.videoPause }
        session.onClickWithheld = { w -> if (autoZoom) withheld = w }
        session.onTypingPlace = { place -> typingPlace = place }
    }

    /** The screen is visible and the connection admitted: stream (again). Safe to call repeatedly. */
    fun start(viewerWidthDp: Double, density: Double) {
        showing = true
        wantDirect(true, owner)
        val tookOwnership = !session.isOwner(owner)
        if (tookOwnership) bindCallbacks()
        if (session.isBoundToCurrentConnection && state != RemoteDesktopSession.State.Idle) return
        lastViewport = viewerWidthDp to density
        // A held button or typing in flight is not cut by a better connection coming; the health check moves later.
        if (!tookOwnership && session.mustStayOnConnection) return
        settings?.monitor?.let { session.preferredMonitorIndex = it }
        try { session.start(viewerWidthDp, density, quality, fastStart = true) } catch (_: HostError) {}
    }

    /** Whether [start] has something to do: no stream, not ours, or a stream on a connection that is not the current one. */
    fun needsStart(): Boolean =
        state == RemoteDesktopSession.State.Idle || !session.isOwner(owner) || !session.isBoundToCurrentConnection

    /** The connection went; the screen restarts on the next one. */
    fun connectionLost() {
        session.connectionLost()
        video = false
    }

    /** The way to the computer changed (the direct connection came or went): the screen moves to the connection that is there now. */
    fun connectionChanged() {
        controls.handle(DesktopControls.Event.ConnectionChanged)
        if (!showing) return
        val (width, density) = lastViewport ?: return
        start(width, density)
    }

    /** The screen went away (or the app to the background). */
    fun pause() {
        session.stop()
        controls.handle(DesktopControls.Event.ScreenClosed)
        video = false
        showing = false
        wantDirect(false, owner)                     // after the goodbye that went over it
    }

    fun setSurface(surface: Surface?) = player.setSurface(surface)

    fun chooseQuality(mode: RemoteDesktopSession.QualityMode) {
        quality = mode
        settings?.quality = mode
        try { session.setQuality(mode) } catch (_: HostError) {}
    }

    fun selectMonitor(index: Int) {
        controls.handle(DesktopControls.Event.MonitorPicked)
        settings?.monitor = index
        cursor = 50.0 to 50.0; typingPlace = null
        try { session.selectMonitor(index) } catch (_: HostError) {}
    }

    /** The picture's zoom (1 = whole screen) changed: the computer may send a sharper part. */
    fun zoomChanged(zoom: Double) {
        val (w, dpr) = lastViewport ?: return
        if (!session.isOwner(owner) || state == RemoteDesktopSession.State.Idle) return
        input { setViewport(zoom, w, dpr) }
    }

    fun refreshStats() {
        stats = session.stats()?.let { if (session.isBoundToCurrentConnection) it.copy(direct = directPath()) else it }
        videoPause = session.videoPause
    }

    /** Starts over after the screen was unavailable. */
    fun retry(viewerWidthDp: Double, density: Double) {
        session.stop()
        state = RemoteDesktopSession.State.Idle
        start(viewerWidthDp, density)
    }

    /** Sends Select All, then Copy, with Command or Control. */
    fun selectAllAndCopy() {
        val m = if (controlShortcuts) cc.ninevibe.transport.Modifier.Control else cc.ninevibe.transport.Modifier.Command
        input { press("a", listOf(m)); press("c", listOf(m)) }
    }

    suspend fun windows(): List<cc.ninevibe.transport.DesktopWindow>? =
        try { session.windows() } catch (_: HostError) { null }

    /** Brings a window forward; false when it did not come to the front. */
    suspend fun show(window: cc.ninevibe.transport.DesktopWindow): Pair<Int, cc.ninevibe.transport.DesktopRect>? =
        try { session.show(window) } catch (_: HostError) { null }

    fun requestMacAccessibility() = input { requestHostAccessibilityPrompt() }

    /** Runs an input action; a link that went away in between is not an error for the person. */
    fun input(action: RemoteDesktopSession.() -> Unit) {
        try { session.action() } catch (_: HostError) {}
    }

    fun release() {
        wantDirect(false, owner)
        session.end(owner)
        player.release()
        canvas.release()
    }
}

/** The screen's settings, kept per app (the monitor per computer). */
class DesktopSettings(private val prefs: android.content.SharedPreferences, private val computerKey: String) {
    var touchpad: Boolean
        get() = prefs.getString("remoteDesktopMode", "touchpad") != "direct"
        set(v) = prefs.edit().putString("remoteDesktopMode", if (v) "touchpad" else "direct").apply()
    var autoZoom: Boolean
        get() = prefs.getBoolean("remoteDesktopAutoZoom", true)
        set(v) = prefs.edit().putBoolean("remoteDesktopAutoZoom", v).apply()
    var showsStats: Boolean
        get() = prefs.getBoolean("remoteDesktopStats", false)
        set(v) = prefs.edit().putBoolean("remoteDesktopStats", v).apply()
    val controlShortcuts: Boolean get() = prefs.getBoolean("remoteDesktopControlShortcuts", false)
    var quality: RemoteDesktopSession.QualityMode
        get() = RemoteDesktopSession.QualityMode.entries.firstOrNull { it.wire == prefs.getString("remoteDesktopQualityMode", null) }
            ?: RemoteDesktopSession.QualityMode.Auto
        set(v) = prefs.edit().putString("remoteDesktopQualityMode", v.wire).apply()
    var monitor: Int?
        get() = prefs.getInt("remoteDesktopMonitor.$computerKey", -1).takeIf { it >= 0 }
        set(v) = prefs.edit().putInt("remoteDesktopMonitor.$computerKey", v ?: -1).apply()
    /** How often the "too small" hint was shown; at most 3 times. */
    var zoomHints: Int
        get() = prefs.getInt("remoteDesktopZoomHints", 0)
        set(v) = prefs.edit().putInt("remoteDesktopZoomHints", v).apply()
}
