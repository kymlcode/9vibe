package cc.ninevibe.transport

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

// Pure rules for turning touches and keys into what the computer receives (the Kotlin side of
// ios/VibeTransport/Sources/VibeTransport/DesktopInput.swift, same numbers). They live here, not in the views, so the JVM
// tests cover them: a mistake in any of them clicks, types or scrolls on a real computer.

/** The names the host's robotjs takes, in the order the host receives them. */
enum class Modifier(val wire: String) {
    Control("control"), Command("command"), Alt("alt"), Shift("shift");
    companion object { val order = listOf(Control, Command, Alt, Shift) }
}

/**
 * Text from the phone's keyboard, split into what the computer should TYPE and what it should PRESS. Every line break
 * becomes one Enter key press, a Tab a Tab key press, and every other control character is dropped (the host would type
 * a pasted CR LF as Return in the middle of a text).
 */
object KeyText {
    sealed class Piece {
        data class Text(val text: String) : Piece()
        /** A robotjs key name: `enter` or `tab`. */
        data class Key(val name: String) : Piece()
    }

    fun pieces(text: String): List<Piece> {
        val pieces = mutableListOf<Piece>()
        val buffer = StringBuilder()
        fun flush() { if (buffer.isNotEmpty()) { pieces += Piece.Text(buffer.toString()); buffer.setLength(0) } }
        var previousWasCR = false
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            i += Character.charCount(cp)
            val wasCR = previousWasCR
            previousWasCR = cp == '\r'.code
            when {
                cp == '\r'.code -> { flush(); pieces += Piece.Key("enter") }
                cp == '\n'.code -> { if (!wasCR) { flush(); pieces += Piece.Key("enter") } }
                cp == 0x2028 || cp == 0x2029 -> { flush(); pieces += Piece.Key("enter") }
                cp == '\t'.code -> { flush(); pieces += Piece.Key("tab") }
                cp < 0x20 || cp in 0x7F..0x9F -> {}
                else -> buffer.appendCodePoint(cp)
            }
        }
        flush()
        return pieces
    }
}

/** What a hardware keyboard reports as characters, as robotjs key names (a control character is not a key name). */
object HardwareKeyName {
    fun name(characters: String): String? = when (characters) {
        "\b", "\u007F" -> "backspace"
        "\r", "\n", "\u0003" -> "enter"
        "\t" -> "tab"
        "\u001B" -> "escape"
        " " -> "space"
        else -> null
    }
}

/**
 * A modifier tapped on the phone's key row waits for the next key, and not for ever: it is used up by that key, lapses
 * after [lifetime] seconds, and the owner clears it when the keyboard is hidden, the app leaves the foreground or the
 * connection is replaced. Time is passed in, so the rules are tested without waiting.
 */
class ModifierLatch(val lifetime: Double = DEFAULT_LIFETIME) {
    private val latched = mutableSetOf<Modifier>()
    private var armedAt = 0.0

    /** Arm or disarm one. Arming restarts the clock for all of them. */
    fun toggle(modifier: Modifier, now: Double) {
        expire(now)
        if (!latched.remove(modifier)) { latched += modifier; armedAt = now }
    }

    fun armed(now: Double): List<Modifier> = if (now - armedAt < lifetime) Modifier.order.filter { it in latched } else emptyList()

    fun isArmed(modifier: Modifier, now: Double) = modifier in armed(now)

    /** What the next key is sent with; clears the latch. */
    fun consume(now: Double): List<Modifier> = armed(now).also { latched.clear() }

    fun expire(now: Double): Boolean {
        if (latched.isEmpty() || now - armedAt < lifetime) return false
        latched.clear()
        return true
    }

    fun clear() = latched.clear()
    val isEmpty get() = latched.isEmpty()

    companion object { const val DEFAULT_LIFETIME = 8.0 }
}

/** A key and the modifiers it is sent with. */
data class KeyChord(val key: String, val modifiers: List<Modifier>)

/**
 * What the phone's quick keys and sticky modifiers may send. One-tap and armed-then-tap combinations that close a window,
 * quit an app, log out, empty or trash things, or reboot are refused: they are a tap away from a slip of the finger. The
 * system keyboard and a hardware keyboard are NOT filtered by this. The list covers macOS (Cmd) and the Windows and Linux
 * equivalents (Ctrl, Alt), because the phone does not know which computer it talks to.
 */
object QuickKeyPolicy {
    fun isRefused(key: String, modifiers: List<Modifier>): Boolean {
        val k = key.lowercase()
        val mods = modifiers.toSet()
        if (Modifier.Command in mods) {
            if (k == "q" || k == "w") return true
            if (k == "backspace" || k == "delete") return true
            if (k == "escape" && Modifier.Alt in mods) return true
        }
        if (Modifier.Control in mods && Modifier.Alt in mods && (k == "delete" || k == "backspace")) return true
        if (Modifier.Control in mods && (k == "w" || k == "q")) return true
        if (Modifier.Alt in mods && k == "f4") return true
        return false
    }

    /** The key as the host should get it, or null when refused. Shift plus a letter is sent as the capital. */
    fun chord(key: String, modifiers: List<Modifier>): KeyChord? {
        if (key.isEmpty() || isRefused(key, modifiers)) return null
        val ordered = Modifier.order.filter { it in modifiers }
        var sent = key
        if (Modifier.Shift in ordered && key.codePointCount(0, key.length) == 1 && Character.isLetter(key.codePointAt(0))) sent = key.uppercase()
        return KeyChord(sent, ordered)
    }

    /** A short label for a combination, for the "Not sent" notice. */
    fun label(key: String, modifiers: List<Modifier>): String {
        val symbols = mapOf(Modifier.Control to "⌃", Modifier.Command to "⌘", Modifier.Alt to "⌥", Modifier.Shift to "⇧")
        return Modifier.order.filter { it in modifiers }.joinToString("") { symbols.getValue(it) } + key.uppercase()
    }
}

/**
 * What happens on the phone's keyboard side, decided without Android views: whether anything may act on the computer,
 * when the armed modifiers are cleared, and what a key or a piece of typed text turns into.
 */
class DesktopControls {
    enum class Event { KeyboardHidden, AppLeftForeground, ConnectionChanged, MonitorPicked, ScreenClosed }

    sealed class Resolution {
        /** Not streaming: nothing is sent, nothing stays armed. */
        object Blocked : Resolution()
        data class Send(val chord: KeyChord) : Resolution()
        /** A dangerous combination: not sent. */
        data class Refused(val label: String) : Resolution()
    }

    sealed class Step {
        data class Text(val text: String) : Step()
        data class Key(val name: String) : Step()
        data class Chord(val chord: KeyChord) : Step()
        data class Refused(val label: String) : Step()
    }

    val latch = ModifierLatch()
    /** True while the picture is showing. */
    var streaming = false
        private set

    val allowsInput get() = streaming

    fun streamingChanged(state: RemoteDesktopSession.State) {
        streaming = state == RemoteDesktopSession.State.Streaming
        if (!streaming) latch.clear()
    }

    @Suppress("UNUSED_PARAMETER")
    fun handle(event: Event) = latch.clear()

    /** Tapping Ctrl, Cmd, Opt or Shift on the key row. Ignored unless the picture is showing. */
    fun toggle(modifier: Modifier, now: Double) {
        if (!streaming) { latch.clear(); return }
        latch.toggle(modifier, now)
    }

    fun armed(now: Double) = latch.armed(now)
    fun expire(now: Double) = latch.expire(now)

    /** A named key or shortcut from the key row. The armed modifiers are used up whatever the outcome. */
    fun resolve(key: String, extra: List<Modifier> = emptyList(), now: Double): Resolution {
        val used = latch.consume(now)
        if (!streaming) return Resolution.Blocked
        val mods = Modifier.order.filter { it in used || it in extra }
        val chord = QuickKeyPolicy.chord(key, mods) ?: return Resolution.Refused(QuickKeyPolicy.label(key, mods))
        return Resolution.Send(chord)
    }

    /** Backspace from the system keyboard is always plain Backspace. */
    fun plainBackspace(): Boolean {
        latch.clear()
        return streaming
    }

    /**
     * Text the system keyboard committed. With a modifier armed, the first character (or line break) is the shortcut key
     * and the rest is typed. Text that is nothing but control characters types nothing and leaves the modifiers armed.
     */
    fun steps(text: String, now: Double): List<Step> {
        if (!streaming) { latch.clear(); return emptyList() }
        val pieces = KeyText.pieces(text).toMutableList()
        val first = pieces.firstOrNull() ?: return emptyList()
        val armed = latch.armed(now)
        if (armed.isEmpty()) return pieces.map(::plain)
        latch.consume(now)
        pieces.removeAt(0)
        val result = mutableListOf<Step>()
        fun shortcut(key: String) {
            result += QuickKeyPolicy.chord(key, armed)?.let { Step.Chord(it) } ?: Step.Refused(QuickKeyPolicy.label(key, armed))
        }
        when (first) {
            is KeyText.Piece.Key -> shortcut(first.name)
            is KeyText.Piece.Text -> {
                val s = first.text
                val end = s.offsetByCodePoints(0, 1)
                shortcut(s.substring(0, end))
                if (end < s.length) result += Step.Text(s.substring(end))
            }
        }
        result += pieces.map(::plain)
        return result
    }

    private fun plain(piece: KeyText.Piece): Step = when (piece) {
        is KeyText.Piece.Text -> Step.Text(piece.text)
        is KeyText.Piece.Key -> Step.Key(piece.name)
    }
}

/** Numbers for the gestures, in points (dp on Android) and seconds. */
object TouchPolicy {
    const val TAP_SLOP = 12.0
    const val TAP_MAX_DURATION = 0.3
    const val DOUBLE_TAP_WINDOW = 0.28
    const val DOUBLE_TAP_SLOP = 30.0
    const val LONG_PRESS_DURATION = 0.45
    const val LONG_PRESS_SLOP = 6.0
    const val DRAG_START_SLOP = 4.0
    const val PINCH_THRESHOLD = 14.0
    const val SCROLL_THRESHOLD = 5.0
    const val SCROLL_MIN_HOLD = 0.025
    const val TWO_FINGER_TOUCH_DOWN_WINDOW = 0.14
    const val TWO_FINGER_LIFT_OFF_WINDOW = 0.16
    const val TWO_FINGER_MAX_DISTANCE = 260.0
    const val TWO_FINGER_EDGE_INSET = 12.0

    fun isTap(movement: Double, duration: Double) =
        movement.isFinite() && duration.isFinite() && movement < TAP_SLOP && duration >= 0 && duration < TAP_MAX_DURATION

    fun isTwoFingerTap(touchDownDelta: Double, liftOffDelta: Double, fingerDistance: Double, maxMovement: Double,
                       duration: Double, nearEdge: Boolean): Boolean {
        if (nearEdge || !listOf(touchDownDelta, liftOffDelta, fingerDistance, maxMovement, duration).all { it.isFinite() }) return false
        return touchDownDelta in 0.0..TWO_FINGER_TOUCH_DOWN_WINDOW && liftOffDelta in 0.0..TWO_FINGER_LIFT_OFF_WINDOW &&
            fingerDistance > 0 && fingerDistance <= TWO_FINGER_MAX_DISTANCE && maxMovement < TAP_SLOP &&
            duration >= 0 && duration < TAP_MAX_DURATION
    }
}

/** One tap, or two close together: a double click must not be preceded by a single click, so the single one waits. */
class TapSequencer {
    sealed class Outcome {
        /** Wait [TouchPolicy.DOUBLE_TAP_WINDOW], then call [windowEnded]; click if it says so. */
        data class DeferSingle(val token: Int) : Outcome()
        object Double : Outcome()
    }

    private data class Pending(val token: Int, val time: kotlin.Double, val x: kotlin.Double, val y: kotlin.Double)
    private var pending: Pending? = null
    private var counter = 0

    fun tap(x: kotlin.Double, y: kotlin.Double, time: kotlin.Double): Outcome {
        val p = pending
        if (p != null && time - p.time <= TouchPolicy.DOUBLE_TAP_WINDOW && hypot(x - p.x, y - p.y) <= TouchPolicy.DOUBLE_TAP_SLOP) {
            pending = null
            return Outcome.Double
        }
        counter += 1
        pending = Pending(counter, time, x, y)
        return Outcome.DeferSingle(counter)
    }

    /** True when this token's tap is still alone: send the single click now. */
    fun windowEnded(token: Int): Boolean {
        if (pending?.token != token) return false
        pending = null
        return true
    }

    fun cancel() { pending = null }
}

/**
 * Press and hold, then drag. The button goes down on the first real movement after the hold, so a finger that rests and
 * lifts clicks nothing and a finger that does not move never starts dragging by accident.
 */
class LongPressDrag {
    sealed class Action {
        object Press : Action()
        data class Move(val dx: Double, val dy: Double) : Action()
        object Release : Action()
    }

    var armed = false
        private set
    var pressed = false
        private set
    private var sx = 0.0
    private var sy = 0.0

    fun fired() { armed = true; pressed = false; sx = 0.0; sy = 0.0 }

    fun moved(dx: Double, dy: Double): List<Action> {
        if (!armed || !dx.isFinite() || !dy.isFinite()) return emptyList()
        if (pressed) return listOf(Action.Move(dx, dy))
        sx += dx; sy += dy
        if (sqrt(sx * sx + sy * sy) < TouchPolicy.DRAG_START_SLOP) return emptyList()
        pressed = true
        return listOf(Action.Press, Action.Move(sx, sy))
    }

    /** The finger lifted or the gesture was cancelled: let go if (and only if) the button is down. */
    fun ended(): List<Action> {
        val result = if (pressed) listOf(Action.Release) else emptyList()
        armed = false; pressed = false; sx = 0.0; sy = 0.0
        return result
    }
}

/** Two fingers: a scroll, a pinch, or not decided yet. Once decided it stays decided until the fingers lift. */
class TwoFingerGesture(private val d0: Double, private val x0: Double, private val y0: Double, private val t0: Double) {
    enum class Intent { Undecided, Scroll, Pinch }
    var intent = Intent.Undecided
        private set

    fun update(distance: Double, centroidX: Double, centroidY: Double, time: Double): Intent {
        if (intent != Intent.Undecided) return intent
        if (abs(distance - d0) >= TouchPolicy.PINCH_THRESHOLD) {
            intent = Intent.Pinch
        } else if (hypot(centroidX - x0, centroidY - y0) >= TouchPolicy.SCROLL_THRESHOLD && time - t0 >= TouchPolicy.SCROLL_MIN_HOLD) {
            intent = Intent.Scroll
        }
        return intent
    }
}

/** Finger travel becomes scroll steps: nothing until [threshold], then travel times [multiplier]. */
class ScrollAccumulator(var threshold: Double = 15.0, var multiplier: Double = 1.5) {
    private var accumulated = 0.0

    /** A signed step to send, or null while below the threshold. */
    fun add(delta: Double): Int? {
        if (!delta.isFinite()) return null
        val total = accumulated + delta
        if (abs(total) < threshold) { accumulated = total; return null }
        accumulated = 0.0
        val amount = maxOf(1, (abs(total) * multiplier).roundToInt())
        return if (total > 0) amount else -amount
    }

    fun reset() { accumulated = 0.0 }
}

private fun towardZero(v: Double): Int = if (v >= 0) floor(v).toInt() else ceil(v).toInt()

/** Two-finger scroll with a velocity-adaptive gain and sub-pixel remainders (the trackpad feel of the iPhone app). */
class TrackpadScrollEngine {
    /** Signed pixel deltas (+y = finger down, scroll up) and the unrounded ones for [ScrollMomentum]. */
    data class Step(val dx: Int, val dy: Int, val scaledDX: Double, val scaledDY: Double)

    private var remainderX = 0.0
    private var remainderY = 0.0
    private var totalX = 0.0
    private var totalY = 0.0
    private var lastTime: Double? = null

    fun reset() { remainderX = 0.0; remainderY = 0.0; totalX = 0.0; totalY = 0.0; lastTime = null }

    fun add(dx: Double, dy: Double, time: Double): Step {
        if (!dx.isFinite() || !dy.isFinite() || !time.isFinite()) return Step(0, 0, 0.0, 0.0)
        val dt = lastTime?.let { (time - it).coerceIn(0.004, 0.12) } ?: (1.0 / 60.0)
        lastTime = time
        totalX += dx
        totalY += dy
        var effDX = dx
        var effDY = dy
        if (abs(totalY) > 10 && abs(totalX) < 10 && abs(dx) < abs(dy) * 0.25) effDX = 0.0
        else if (abs(totalX) > 10 && abs(totalY) < 10 && abs(dy) < abs(dx) * 0.25) effDY = 0.0
        val g = gain(hypot(effDX, effDY) / dt)
        val sx = effDX * g
        val sy = effDY * g
        remainderX += sx
        remainderY += sy
        val outX = towardZero(remainderX)
        val outY = towardZero(remainderY)
        remainderX -= outX
        remainderY -= outY
        return Step(outX, outY, sx, sy)
    }

    companion object {
        fun gain(pointsPerSecond: Double): Double {
            val v = maxOf(0.0, if (pointsPerSecond.isFinite()) pointsPerSecond else 0.0)
            if (v <= 90) return 2.8
            if (v <= 600) { val t = (v - 90) / 510.0; return 2.8 + 4.4 * (t * t * (3 - 2 * t)) }
            val t = minOf(1.0, (v - 600) / 1100.0)
            return 7.2 + 6.3 * (1 - (1 - t).pow(1.8))
        }
    }
}

/** Inertia after a two-finger flick: exponential deceleration of 0.998 per millisecond. */
class ScrollMomentum {
    data class Tick(val dx: Int, val dy: Int, val finished: Boolean)

    var isCoasting = false
        private set
    var velocityX = 0.0
        private set
    var velocityY = 0.0
        private set
    private var lastSampleTime: Double? = null
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var coastElapsed = 0.0

    fun reset() {
        isCoasting = false; velocityX = 0.0; velocityY = 0.0; lastSampleTime = null
        remainderX = 0.0; remainderY = 0.0; coastElapsed = 0.0
    }

    fun record(scaledDX: Double, scaledDY: Double, time: Double) {
        if (!scaledDX.isFinite() || !scaledDY.isFinite() || !time.isFinite()) return
        val prev = lastSampleTime
        if (prev == null) {
            lastSampleTime = time
            velocityX = scaledDX * 60.0
            velocityY = scaledDY * 60.0
            return
        }
        val dt = time - prev
        if (dt <= 0.002) return
        if (dt > PAUSE_CUTOFF) { velocityX = 0.0; velocityY = 0.0 }
        val clampedDt = minOf(dt, 0.08)
        val alpha = minOf(1.0, clampedDt / 0.032)
        velocityX = velocityX * (1 - alpha) + scaledDX / clampedDt * alpha
        velocityY = velocityY * (1 - alpha) + scaledDY / clampedDt * alpha
        lastSampleTime = time
    }

    /** Tries to start coasting at finger lift; true when inertia engaged. */
    fun beginCoast(time: Double): Boolean {
        val last = lastSampleTime
        if (last != null && time - last > PAUSE_CUTOFF) { stop(); return false }
        val speed = hypot(velocityX, velocityY)
        if (!speed.isFinite() || speed < MIN_LAUNCH_SPEED) { stop(); return false }
        if (speed > MAX_LAUNCH_SPEED) { val s = MAX_LAUNCH_SPEED / speed; velocityX *= s; velocityY *= s }
        isCoasting = true
        coastElapsed = 0.0
        remainderX = 0.0
        remainderY = 0.0
        return true
    }

    fun step(dt: Double): Tick {
        if (!isCoasting || !dt.isFinite() || dt <= 0) return Tick(0, 0, true)
        val clampedDt = minOf(dt, 0.05)
        coastElapsed += clampedDt
        val factor = DECELERATION_RATE_PER_MS.pow(clampedDt * 1000.0)
        val integralScale = (factor - 1.0) / (1000.0 * ln(DECELERATION_RATE_PER_MS))
        remainderX += velocityX * integralScale
        remainderY += velocityY * integralScale
        val outX = towardZero(remainderX)
        val outY = towardZero(remainderY)
        remainderX -= outX
        remainderY -= outY
        velocityX *= factor
        velocityY *= factor
        if (hypot(velocityX, velocityY) < STOP_SPEED || coastElapsed >= MAX_DURATION) {
            isCoasting = false; velocityX = 0.0; velocityY = 0.0
            return Tick(outX, outY, true)
        }
        return Tick(outX, outY, false)
    }

    fun stop() {
        isCoasting = false; velocityX = 0.0; velocityY = 0.0; remainderX = 0.0; remainderY = 0.0; coastElapsed = 0.0
    }

    companion object {
        const val DECELERATION_RATE_PER_MS = 0.998
        const val MIN_LAUNCH_SPEED = 140.0
        const val MAX_LAUNCH_SPEED = 14_000.0
        const val STOP_SPEED = 18.0
        const val MAX_DURATION = 3.8
        const val PAUSE_CUTOFF = 0.095
    }
}

/**
 * Adaptive macOS-style pointer acceleration curve for trackpad mode (same numbers as iOS `PointerAcceleration`):
 * slow micro-movements stay precise (< 1.0x gain), while fast swipes accelerate smoothly.
 */
object PointerAcceleration {
    fun gain(pointsPerSecond: Double): Double {
        val v = maxOf(0.0, if (pointsPerSecond.isFinite()) pointsPerSecond else 0.0)
        if (v <= 90.0) return 0.65 + (v / 90.0) * 0.20
        if (v <= 360.0) return 0.85 + ((v - 90.0) / 270.0) * 0.55
        val extra = minOf(1.0, (v - 360.0) / 640.0)
        return 1.40 + extra * 0.85
    }
}

/** A point on the picture as percent of the screen; a point in the margin around the picture is not on the screen. */
object ScreenMapping {
    fun percent(x: Double, y: Double, width: Double, height: Double, clamped: Boolean = false): Pair<Double, Double>? {
        if (!listOf(x, y, width, height).all { it.isFinite() } || width <= 0 || height <= 0) return null
        if (!clamped && (x < 0 || y < 0 || x > width || y > height)) return null
        return (x / width * 100).coerceIn(0.0, 100.0) to (y / height * 100).coerceIn(0.0, 100.0)
    }
}

/** Every number from the host is untrusted: a huge, fractional or non-finite one becomes "no number", never a crash. */
object WireNumber {
    fun long(any: Any?): Long? = when (any) {
        is Int -> any.toLong()
        is Long -> any
        is Short -> any.toLong()
        is Byte -> any.toLong()
        is java.math.BigInteger -> if (any.bitLength() < 63) any.toLong() else null
        is Number -> {
            val d = any.toDouble()
            if (!d.isFinite() || abs(d) >= 9.2e18) null else (if (d >= 0) floor(d) else ceil(d)).toLong()
        }
        else -> null
    }

    fun double(any: Any?): Double? = (any as? Number)?.toDouble()?.takeIf { it.isFinite() }

    fun int(any: Any?, range: IntRange): Int? = long(any)?.takeIf { it >= range.first && it <= range.last }?.toInt()
    fun long(any: Any?, range: LongRange): Long? = long(any)?.takeIf { it in range }
    fun double(any: Any?, range: ClosedFloatingPointRange<Double>): Double? = double(any)?.takeIf { it in range }
}
