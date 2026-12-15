package cc.ninevibe.android.account.hero

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Where things are and what a finger does: everything that moves, without drawing it (the iPhone's `HeroStage`).
 * Points (dp here) count from the top left, cells (of `cell` points) from the bottom left.
 */
class HeroStage {
    enum class Haptic { Light, Selection }
    enum class Pointer { Down, Move, Up }

    class Layout {
        var width = 1.0; var height = 1.0
        var top = 0.0; var bottom = 0.0
        var cell = 3.0
        var tileHalfCells = 6.0
        val tileX = DoubleArray(AGENT_COUNT)
        var vignetteX = 0.0; var vignetteY = 0.0; var vignetteW = 0.0; var vignetteH = 0.0
        var textX = 0.0; var textY = 0.0; var textW = 0.0; var textH = 0.0
        var dockY = 0.0; var busY = 0.0; var pipsY = 0.0
        var fieldHalfWidth = 0.0
        val tileSize: Double get() = tileHalfCells * 2 * cell

        fun cellX(x: Double): Double = floor(x / cell)
        fun cellY(y: Double): Double = floor((height - y) / cell)
        fun row(y: Double): Double = Math.round((height - y) / cell).toDouble()
    }

    class Spark { var x = 0.0; var y = 0.0; var vx = 0.0; var vy = 0.0; var life = 0.0; var maxLife = 1.0; var color = ACCENT_COLOR }
    class Ripple { var x = 0.0; var y = 0.0; var progress = -1.0; var radius = 15.0 }

    /** What one picture shows. */
    class Frame {
        var beat = 0; var seconds = 0.0
        val progress: Double get() = seconds / HeroScore.BEAT_SECONDS
        var reveal = 0.0; var flash = 0.0
        val act = DoubleArray(AGENT_COUNT)
        val packet = DoubleArray(AGENT_COUNT) { -1.0 }
        val pressed = BooleanArray(AGENT_COUNT)
    }

    var layout = Layout(); private set
    val sparks = Array(SPARK_COUNT) { Spark() }
    val ripples = Array(RIPPLE_COUNT) { Ripple() }
    var pointerCellX = -999.0; private set
    var pointerCellY = -999.0; private set
    var pointerAlpha = 0.0; private set
    var onHaptic: ((Haptic) -> Unit)? = null

    private var clock = 0.0
    private var offset = 0.0
    private val act = DoubleArray(AGENT_COUNT)
    private val press = DoubleArray(AGENT_COUNT)
    private val packet = DoubleArray(AGENT_COUNT) { -1.0 }
    private val lastStrum = DoubleArray(AGENT_COUNT) { -10.0 }
    private var flash = 0.0
    private var nextSpark = 0
    private var nextRipple = 0
    private var isDown = false
    private var swiped = false
    private var downX = 0.0; private var downY = 0.0
    private var trail = 0.0
    private var random = 0x9e3779b9L and 0xFFFFFFFFL

    private fun rand(): Double {
        var r = random
        r = (r xor (r shl 13)) and 0xFFFFFFFFL
        r = r xor (r ushr 17)
        r = (r xor (r shl 5)) and 0xFFFFFFFFL
        random = r
        return (r % 1_000_000) / 1_000_000.0
    }

    /** `time`: seconds of the animation. `dt`: since the last picture, 0 for a still one. `agents`: the lit agents of each scene. */
    fun advance(time: Double, dt: Double, agents: List<List<Int>> = HeroScore.agents): Frame {
        clock = time
        if (dt > 0) decay(dt)
        val t = HeroScore.wrap(time + offset)
        val frame = Frame()
        frame.beat = min(HeroScore.BEAT_COUNT - 1, (t / HeroScore.BEAT_SECONDS).toInt())
        frame.seconds = t - frame.beat * HeroScore.BEAT_SECONDS
        val leaving = 1 - smooth(HeroScore.BEAT_SECONDS - 0.28, HeroScore.BEAT_SECONDS, frame.seconds)
        frame.reveal = smooth(0.0, 0.24, frame.seconds) * leaving
        frame.flash = min(1.0, max(flash, exp(-frame.seconds * 4.5) * 0.65))
        val lit = agents[frame.beat]
        for (i in 0 until AGENT_COUNT) {
            var idle = 0.0
            var sent = -1.0
            val position = lit.indexOf(i)
            if (position >= 0) {
                val age = frame.seconds - position * (if (lit.size > 2) 0.24 else 0.45)
                if (age >= 0) {
                    idle = smooth(0.0, 0.16, age) * leaving * (if (lit.size > 2) 0.92 else 1.0)
                    if (age >= 0.08 && age < 0.44) sent = (age - 0.08) / 0.36
                }
            }
            frame.act[i] = min(1.0, max(idle, act[i]))
            frame.packet[i] = if (packet[i] >= 0) packet[i] else sent
            frame.pressed[i] = press[i] > 0
        }
        return frame
    }

    private fun decay(dt: Double) {
        if (!isDown) pointerAlpha *= exp(-dt * 4.5)
        flash *= exp(-dt * 4)
        for (i in 0 until AGENT_COUNT) {
            act[i] *= exp(-dt * 1.6)
            press[i] = max(0.0, press[i] - dt)
            if (packet[i] < 0) continue
            packet[i] += dt / 0.36
            if (packet[i] >= 1) {
                packet[i] = -1.0
                spark(Math.round(layout.tileX[i] / layout.cell).toDouble(), layout.row(layout.busY), 3, i, 9.0)
            }
        }
        for (r in ripples) if (r.progress >= 0) {
            r.progress += dt / 0.7
            if (r.progress >= 1) r.progress = -1.0
        }
        for (s in sparks) if (s.life > 0) {
            s.life = max(0.0, s.life - dt)
            s.x += s.vx * dt
            s.y += s.vy * dt
            s.vx *= exp(-dt * 3.8)
            s.vy *= exp(-dt * 3.8)
        }
    }

    private fun spark(x: Double, y: Double, count: Int, color: Int, speed: Double) {
        repeat(count) {
            val angle = rand() * Math.PI * 2
            val v = speed * (0.4 + rand() * 0.75)
            val s = Spark()
            s.x = x + (rand() - 0.5) * 4
            s.y = y + (rand() - 0.5) * 4
            s.vx = cos(angle) * v
            s.vy = sin(angle) * v
            s.maxLife = 0.28 + rand() * 0.25
            s.life = s.maxLife
            s.color = color
            sparks[nextSpark] = s
            nextSpark = (nextSpark + 1) % SPARK_COUNT
        }
    }

    /** Tap or swipe the stage for another scene, tap or stroke the agents, or draw a trail of light. */
    fun pointer(phase: Pointer, x: Double, y: Double) {
        val cx = layout.cellX(x)
        val cy = layout.cellY(y)
        when (phase) {
            Pointer.Down -> {
                isDown = true; swiped = false; downX = x; downY = y
                pointerCellX = cx; pointerCellY = cy; pointerAlpha = 1.0
                agent(x, y)?.let { trigger(it, true); swiped = true }
            }
            Pointer.Move -> {
                trail += hypot(cx - pointerCellX, cy - pointerCellY)
                isDown = true; pointerCellX = cx; pointerCellY = cy; pointerAlpha = 1.0
                if (trail >= 3) { trail = 0.0; spark(cx, cy, 1, ACCENT_COLOR, 5.0) }
                val a = agent(x, y)
                if (a != null && clock - lastStrum[a] > 0.35) {
                    trigger(a, false); swiped = true
                } else if (!swiped && abs(x - downX) > 42 && abs(x - downX) > abs(y - downY) * 1.2) {
                    swiped = true
                    jump(if (x < downX) 1 else -1)
                }
            }
            Pointer.Up -> {
                isDown = false
                if (swiped || hypot(x - downX, y - downY) >= 18) return
                if (y < layout.dockY - layout.tileSize / 2 - 6) jump(1)
                val r = Ripple().also { it.x = cx; it.y = cy; it.progress = 0.0; it.radius = 14 + floor(rand() * 5) }
                ripples[nextRipple] = r
                nextRipple = (nextRipple + 1) % RIPPLE_COUNT
                spark(cx, cy, 4, ACCENT_COLOR, 10.0)
            }
        }
    }

    private fun agent(x: Double, y: Double): Int? {
        val reach = layout.tileSize / 2 + 5
        val i = layout.tileX.indexOfFirst { abs(x - it) <= reach && abs(y - layout.dockY) <= reach }
        return if (i >= 0 && abs(y - layout.dockY) <= reach) i else null
    }

    private fun trigger(agent: Int, pressed: Boolean) {
        lastStrum[agent] = clock
        act[agent] = 1.0
        if (pressed) press[agent] = 0.14
        packet[agent] = 0.0
        spark(layout.cellX(layout.tileX[agent]), layout.cellY(layout.dockY), if (pressed) 6 else 3, agent, if (pressed) 14.0 else 9.0)
        onHaptic?.invoke(if (pressed) Haptic.Light else Haptic.Selection)
    }

    private fun jump(by: Int) {
        val now = (HeroScore.wrap(clock + offset) / HeroScore.BEAT_SECONDS).toInt()
        val next = (now + by + HeroScore.BEAT_COUNT) % HeroScore.BEAT_COUNT
        offset = HeroScore.wrap(next * HeroScore.BEAT_SECONDS + 0.02 - clock)
        flash = 1.0
        spark(layout.cellX(layout.vignetteX), layout.cellY(layout.vignetteY), 10, ACCENT_COLOR, 16.0)
        onHaptic?.invoke(Haptic.Light)
    }

    /** `stageTop..stageBottom`: the free part of the screen, from the top, between the bar and the text above the buttons (null: a default). */
    fun lay(width: Double, height: Double, stageTop: Double?, stageBottom: Double?) {
        val l = Layout()
        l.width = width; l.height = height
        l.top = stageTop ?: (height * 0.11)
        l.bottom = stageBottom ?: (height * 0.57)
        val stageHeight = max(210.0, l.bottom - l.top)
        val agents = AGENT_COUNT.toDouble()
        val aspect = HeroPixelScene.HEIGHT.toDouble() / HeroPixelScene.WIDTH
        val textAspect = TEXT_HEIGHT / TEXT_WIDTH
        fun textW(w: Double) = w
        fun textH(w: Double) = Math.round(w * textAspect).toDouble()
        val dockGap: Double
        val bus: Double
        var gap1: Double; var gap2: Double; var gap3: Double
        val large = width >= 680 && stageHeight >= 320

        if (large) {
            val scale = max(1.08, min(min(1.85, (stageHeight - 36) / 326), min(width - 96, 1280.0) / 680))
            l.cell = if (scale >= 1.24) 4.0 else 3.0
            l.tileHalfCells = if (l.cell == 4.0) (if (scale >= 1.48) 7.0 else 6.0) else 7.0
            val tile = l.tileSize
            val halfW = max(26.0, Math.round(min(width - 96, 184 * min(1.92, scale * 1.06)) / (2 * l.cell)).toDouble())
            fun pictureW(half: Double) = half * 2 * l.cell
            fun pictureH(half: Double, atLeast: Double): Double = max(atLeast, Math.round(pictureW(half) * aspect / (2 * l.cell)).toDouble()) * 2 * l.cell
            l.vignetteW = pictureW(halfW); l.vignetteH = pictureH(halfW, 12.0)
            l.textW = min(width - 64, Math.round(368 * scale).toDouble()); l.textH = textH(l.textW)
            val widest = floor((width - 96 - agents * tile) / (agents - 1))
            dockGap = max(6.0, min(min(20.0, Math.round(10 * scale).toDouble()), widest))
            gap1 = Math.round(14 * scale).toDouble(); gap2 = Math.round(22 * scale).toDouble(); gap3 = Math.round(18 * scale).toDouble()
            val stack = l.vignetteH + gap1 + l.textH + gap2 + tile + gap3 + l.cell * 2
            if (stack > stageHeight - 32) {
                val shrink = (stageHeight - 32) / stack
                val half = max(24.0, floor(halfW * shrink))
                l.vignetteW = pictureW(half); l.vignetteH = pictureH(half, 11.0)
                l.textW = max(320.0, Math.round(l.textW * shrink).toDouble()); l.textH = textH(l.textW)
                gap1 = max(10.0, Math.round(gap1 * shrink).toDouble()); gap2 = max(16.0, Math.round(gap2 * shrink).toDouble()); gap3 = max(12.0, Math.round(gap3 * shrink).toDouble())
            }
            bus = max(l.cell * 3, Math.round(gap2 * 0.56).toDouble())
        } else {
            val compact = stageHeight < 285
            l.tileHalfCells = if (width >= 375) 6.0 else 5.0
            dockGap = min(8.0, max(4.0, floor((width - 36 - agents * l.tileSize) / (agents - 1))))
            val w = Math.round((if (compact) 156.0 else 180.0) / l.cell) * l.cell
            l.vignetteW = w; l.vignetteH = Math.round(w * aspect / l.cell) * l.cell
            l.textW = min(width - 16, if (compact) 328.0 else 370.0); l.textH = textH(l.textW)
            if (compact) { gap1 = 10.0; gap2 = 16.0; gap3 = 15.0; bus = 10.0 } else { gap1 = 15.0; gap2 = 22.0; gap3 = 20.0; bus = 14.0 }
        }

        val tile = l.tileSize
        val dockWidth = agents * tile + (agents - 1) * dockGap
        val stack = l.vignetteH + gap1 + l.textH + gap2 + tile + gap3 + l.cell * 2
        val start = l.top + max(6.0, (stageHeight - stack) * (if (large) 0.5 else 0.48))
        fun snap(v: Double) = Math.round(v / l.cell) * l.cell
        l.vignetteX = width / 2; l.vignetteY = snap(start + l.vignetteH / 2)
        l.textX = width / 2; l.textY = Math.round(start + l.vignetteH + gap1 + l.textH / 2).toDouble()
        l.dockY = snap(start + l.vignetteH + gap1 + l.textH + gap2 + tile / 2)
        l.busY = snap(l.dockY - tile / 2 - bus)
        l.pipsY = snap(l.dockY + tile / 2 + gap3)
        for (i in 0 until AGENT_COUNT) l.tileX[i] = snap((width - dockWidth) / 2 + tile / 2 + i * (tile + dockGap))
        l.fieldHalfWidth = if (large) min(width / 2, max(l.textW * 0.82, width * 0.44)) else width / 2
        layout = l
    }

    companion object {
        const val AGENT_COUNT = 8
        const val RIPPLE_COUNT = 4
        const val SPARK_COUNT = 28
        const val ACCENT_COLOR = 8
        /** The text image's units (see [HeroTypewriter]). */
        const val TEXT_WIDTH = 740.0
        const val TEXT_HEIGHT = 244.0

        fun smooth(a: Double, b: Double, x: Double): Double {
            val t = min(1.0, max(0.0, (x - a) / (b - a)))
            return t * t * (3 - 2 * t)
        }
    }
}
