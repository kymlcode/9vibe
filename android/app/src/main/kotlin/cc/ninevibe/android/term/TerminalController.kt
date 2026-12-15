package cc.ninevibe.android.term

import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import cc.ninevibe.transport.TerminalSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.connectbot.terminal.ModifierManager
import org.connectbot.terminal.TerminalDimensions
import org.connectbot.terminal.TerminalEmulator
import org.connectbot.terminal.TerminalEmulatorFactory

/**
 * One terminal of the computer on screen: the termlib emulator (kept across reconnects, so the screen stays while the
 * link comes back) bound to the host's [TerminalSession] of the current connection.
 *
 * Threads: [TerminalSession] calls back on the connection's wire thread; the emulator parses there (its `writeInput`
 * is synchronized) and posts its own answers and key input to the main thread, where everything else here runs.
 */
class TerminalController(val terminalId: String, name: String) {
    var name by mutableStateOf(name)
    /** The on-screen Ctrl key: applies to the next key, then lets go. */
    var ctrlArmed by mutableStateOf(false)

    /** The view's text selection, once it exists; what the Copy key copies. Main thread. */
    var selection: org.connectbot.terminal.SelectionController? = null

    /** The last readable lines of output, for the cards of the hub's grid. */
    var previewLines by mutableStateOf<List<String>>(emptyList())
        private set
    private val previewStream = PreviewLines.Stream()
    private val previewPending = java.util.concurrent.atomic.AtomicReference<List<String>?>(null)

    /** True while the host still holds scrollback older than the screen shows (the "Load earlier output" button). */
    var hasMoreHistory by mutableStateOf(false)
        private set
    /** True while older output is being fetched. */
    var loadingEarlier by mutableStateOf(false)
        private set
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var lastMore = false
    private var session: TerminalSession? = null
    @Volatile private var closed = false
    /** Main thread only. True while the emulator answers the replayed scrollback (see [deliverReplay]). */
    private var answeringReplay = false
    private var size: TerminalDimensions? = null
    private var joined = false
    private var pendingJoin: (() -> Unit)? = null

    val modifiers = object : ModifierManager {
        override fun isCtrlActive() = ctrlArmed
        override fun isAltActive() = false
        override fun isShiftActive() = false
        override fun clearTransients() { ctrlArmed = false }
    }

    val emulator: TerminalEmulator = TerminalEmulatorFactory.create(
        looper = Looper.getMainLooper(),
        initialRows = 24,
        initialCols = 80,
        defaultForeground = FOREGROUND,
        defaultBackground = BACKGROUND,
        onKeyboardInput = ::keyboardInput,
        onResize = ::resized,
    )

    /** Paints the terminal in a colour scheme (the sixteen colours and the default text and background, 0xRRGGBB). Main thread. */
    fun applyColors(ansi: List<Int>, foreground: Int, background: Int) {
        val opaque = 0xFF000000.toInt()
        emulator.applyColorScheme(IntArray(16) { ansi[it] or opaque }, foreground or opaque, background or opaque)
    }

    /**
     * Uses `session` (of a connection that was just admitted) from now on and joins it once the view has its size, so
     * the host replays the scrollback at the width it will be shown at. Main thread.
     */
    fun bind(session: TerminalSession, join: (cols: Int, rows: Int) -> Unit) {
        this.session?.let { if (it !== session) it.detach() }
        this.session = session
        joined = false
        session.onReset = { write(RESET); syncHistoryMeta() }
        session.onData = { write(it); syncHistoryMeta() }
        session.onReplayData = { deliverReplay(it); syncHistoryMeta() }
        session.onHistoryReplay = ::historyPrepended
        val start = { val d = size ?: emulator.dimensions; pendingJoin = null; joined = true; join(d.columns, d.rows) }
        if (size != null) start() else {
            pendingJoin = start
            main.postDelayed({ if (pendingJoin === start) start() }, FIRST_LAYOUT_WAIT_MS)   // the view may never report a change
        }
    }

    /** The connection went: keep the screen, stop sending. Main thread. */
    fun unbind() {
        session?.let { it.onReset = null; it.onData = null; it.onReplayData = null; it.onHistoryReplay = null; it.detach() }
        session = null
        lastMore = false
        main.post { hasMoreHistory = false; loadingEarlier = false }
        pendingJoin = null
        joined = false
    }

    /** Wire thread: lets the main thread know when "older output exists" changes. */
    private fun syncHistoryMeta() {
        val more = session?.hasMoreHistory ?: false
        if (more == lastMore) return
        lastMore = more
        main.post { hasMoreHistory = more }
    }

    /**
     * Fetches every older chunk of scrollback and shows the whole buffer again (the view lands at the bottom: the
     * library keeps its scroll controller internal, so the reading place of the iPhone cannot be restored). Main thread.
     */
    fun loadEarlier(scope: CoroutineScope) {
        val s = session ?: return
        if (loadingEarlier || !s.hasMoreHistory || closed) return
        loadingEarlier = true
        scope.launch {
            try { s.requestOlderHistory() } catch (_: Exception) {}
            loadingEarlier = false
            syncHistoryMeta()
        }
    }

    /** Wire thread: the whole buffer with older output in front. */
    private fun historyPrepended(bytes: ByteArray) {
        write(RESET)
        deliverReplay(bytes)
        syncHistoryMeta()
    }

    /** Text from outside the emulator (the paste button): bracketed if the program asked for it. */
    fun paste(text: String) { if (!closed) emulator.pasteText(text) }

    /** The extra-keys row: lets the emulator encode the key for the mode the program is in. */
    fun key(vtermKey: Int) {
        if (closed) return
        val mods = if (ctrlArmed) MOD_CTRL else 0
        ctrlArmed = false
        emulator.dispatchKey(mods, vtermKey)
    }

    /**
     * Its view may still be on screen for a frame and hand the emulator a key, which throws once it is closed: the
     * controller stops at once, the emulator a moment later, when the view is gone.
     */
    fun close() {
        unbind()
        closed = true
        main.postDelayed({ emulator.close() }, CLOSE_DELAY_MS)
    }

    private fun write(bytes: ByteArray) {
        if (closed) return
        recordPreview(bytes)
        try { emulator.writeInput(bytes) } catch (_: IllegalStateException) {}     // closed while the wire thread wrote
    }

    /**
     * The scrollback replayed on join may hold queries (cursor position, colours, device attributes) the program once
     * sent; the emulator answers them as if it were typed. Those answers belong to the past and must not reach the shell.
     * The emulator posts its answers to the main thread while it parses, so a flag set by a post before the parse and
     * cleared by a post after it brackets exactly them (the main queue keeps posting order).
     */
    private fun deliverReplay(bytes: ByteArray) {
        main.post { answeringReplay = true }
        write(bytes)
        main.post { answeringReplay = false }
    }

    /** Wire thread: the lines are worked out here, shown on the main thread (one post at a time). */
    private fun recordPreview(bytes: ByteArray) {
        val base = previewPending.get() ?: previewLines
        val next = previewStream.feed(bytes)          // keeps what a chunk cut in two leaves open
        if (next == base) return
        if (previewPending.getAndSet(next) == null) main.post { previewPending.getAndSet(null)?.let { previewLines = it } }
    }

    private fun keyboardInput(bytes: ByteArray) {
        if (answeringReplay || closed) return
        val s = session ?: return
        try { s.input(String(bytes, Charsets.UTF_8)) } catch (_: Exception) {}   // not admitted any more: the key is lost, as on a dropped ssh
    }

    private fun resized(d: TerminalDimensions) {
        size = d
        pendingJoin?.let { it(); return }
        if (!joined) return
        try { session?.resize(d.columns, d.rows) } catch (_: Exception) {}
    }

    companion object {
        val FOREGROUND = Color(0xFFE6E6E6)
        val BACKGROUND = Color(0xFF0B0B0C)
        /** Full reset, then the scrollback cleared too (`ESC c` keeps it in libvterm): the replay redraws both. */
        private val RESET = "\u001bc\u001b[3J".toByteArray()
        private const val MOD_CTRL = 4      // VTERM_MOD_CTRL
        private const val FIRST_LAYOUT_WAIT_MS = 400L
        private const val CLOSE_DELAY_MS = 1_000L
    }
}
