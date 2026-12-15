package cc.ninevibe.android.account.hero

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.Typeface
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import cc.ninevibe.android.R

private class HeroBeatIds(val kicker: Int, val line1: Int, val line2: Int, val sub: Int)

private val BEAT_STRINGS = listOf(
        HeroBeatIds(R.string.ac_hero_1_kicker, R.string.ac_hero_1_line1, R.string.ac_hero_1_line2, R.string.ac_hero_1_sub),
        HeroBeatIds(R.string.ac_hero_2_kicker, R.string.ac_hero_2_line1, R.string.ac_hero_2_line2, R.string.ac_hero_2_sub),
        HeroBeatIds(R.string.ac_hero_3_kicker, R.string.ac_hero_3_line1, R.string.ac_hero_3_line2, R.string.ac_hero_3_sub),
        HeroBeatIds(R.string.ac_hero_4_kicker, R.string.ac_hero_4_line1, R.string.ac_hero_4_line2, R.string.ac_hero_4_sub),
        HeroBeatIds(R.string.ac_hero_5_kicker, R.string.ac_hero_5_line1, R.string.ac_hero_5_line2, R.string.ac_hero_5_sub),
        HeroBeatIds(R.string.ac_hero_6_kicker, R.string.ac_hero_6_line1, R.string.ac_hero_6_line2, R.string.ac_hero_6_sub),
)

/** Forwards the gestures of the welcome screen's stage, so that the animation takes no touches from the buttons. */
class LoginHeroController {
    internal var target: ((HeroStage.Pointer, Double, Double) -> Unit)? = null
    /** Coordinates in dp from the top left of the hero's own area (the whole window). */
    fun send(phase: HeroStage.Pointer, xDp: Double, yDp: Double) { target?.invoke(phase, xDp, yDp) }
}

/**
 * The pixel-art animation behind the welcome screen (the iPhone's `LoginHeroView`), drawn on the CPU into a small bitmap, one pixel per cell,
 * and enlarged without smoothing. [stageTopDp] and [stageBottomDp] are the free part of the screen between the bar and the buttons.
 */
@Composable
fun LoginHero(controller: LoginHeroController, isLight: Boolean, isActive: Boolean, reduceMotion: Boolean, stageTopDp: Float, stageBottomDp: Float, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val haptic = LocalHapticFeedback.current
    val stage = remember { HeroStage() }
    val raster = remember { HeroRaster() }
    val logos = remember {
        val opts = BitmapFactory.Options().apply { inScaled = false }
        BitmapFactory.decodeResource(context.resources, R.drawable.hero_logos, opts)?.let { b -> IntArray(b.width * b.height).also { b.getPixels(it, 0, b.width, 0, 0, b.width, b.height) } }
    }
    val beats = remember(context.resources.configuration) {
        BEAT_STRINGS.map { HeroLines(context.getString(it.kicker), context.getString(it.line1), context.getString(it.line2), context.getString(it.sub)) }
    }
    val painter = remember { HeroTextPainter() }
    var size by remember { mutableStateOf(IntSize.Zero) }
    var tick by remember { mutableLongStateOf(0L) }
    var bitmap by remember { mutableStateOf<Bitmap?>(null) }
    var moment by remember { mutableStateOf(HeroTypewriter.Moment()) }
    var beatLines by remember { mutableStateOf(beats[0]) }
    val palette = remember(isLight) { HeroPalette(isLight) }
    // The first letters are typed already.
    var time by remember { mutableStateOf(0.16) }
    val pictures = remember { HashMap<Triple<Int, Int, Boolean>, IntArray>() }

    LaunchedEffect(Unit) {
        controller.target = { phase, x, y -> stage.pointer(phase, x, y); if (!isActive || reduceMotion) tick++ }
        stage.onHaptic = { h -> haptic.performHapticFeedback(if (h == HeroStage.Haptic.Light) HapticFeedbackType.LongPress else HapticFeedbackType.TextHandleMove) }
    }

    fun render(dt: Double) {
        if (size.width <= 0 || size.height <= 0 || stageBottomDp - stageTopDp <= 60f) return
        stage.lay(size.width / density.toDouble(), size.height / density.toDouble(), stageTopDp.toDouble(), stageBottomDp.toDouble())
        val frame = stage.advance(if (reduceMotion) HeroScore.STILL else time, dt)
        val step = HeroPixelScene.step(frame.progress)
        val picture = pictures.getOrPut(Triple(frame.beat, step, isLight)) { HeroPixelScene(frame.beat, step, palette).pixels }
        raster.draw(stage, frame, palette, picture, logos)
        val b = bitmap?.takeIf { it.width == raster.cellsW && it.height == raster.cellsH } ?: Bitmap.createBitmap(raster.cellsW, raster.cellsH, Bitmap.Config.ARGB_8888).also { bitmap = it }
        b.setPixels(raster.argb, 0, raster.cellsW, 0, 0, raster.cellsW, raster.cellsH)
        val lines = beats[frame.beat]
        beatLines = lines
        moment = HeroTypewriter.moment(frame.beat, frame.seconds, lines.line1.length, lines.line2.length)
        tick++
    }

    // A still picture (no motion, or stopped) is drawn again when anything it depends on changes.
    LaunchedEffect(size, stageTopDp, stageBottomDp, isLight, beats, reduceMotion) { render(0.0) }

    LaunchedEffect(isActive, reduceMotion) {
        if (!isActive || reduceMotion) return@LaunchedEffect
        var last = 0L
        while (true) {
            androidx.compose.runtime.withFrameNanos { now ->
                if (last == 0L) { last = now; return@withFrameNanos }
                val dt = minOf(0.1, (now - last) / 1e9)
                // Thirty pictures a second are plenty for a grid this coarse.
                if (dt < 1.0 / 31) return@withFrameNanos
                last = now
                time += dt
                render(dt)
            }
        }
    }

    Canvas(modifier.fillMaxSize().clipToBounds().onSizeChanged { size = it }) {
        tick.let { }
        val b = bitmap ?: return@Canvas
        val l = stage.layout
        val cellPx = (l.cell * density).toFloat()
        // The bottom row of cells ends at the bottom of the screen; the grid may stick out at the top.
        val destH = (b.height * cellPx).toInt()
        drawImage(b.asImageBitmap(), dstOffset = IntOffset(0, size.height - destH), dstSize = IntSize((b.width * cellPx).toInt(), destH), filterQuality = FilterQuality.None)
        drawIntoCanvas { canvas ->
            painter.draw(canvas.nativeCanvas, palette, beatLines, moment, l.textX * density, l.textY * density, l.textW * density / HeroTypewriter.WIDTH)
        }
    }
}

private class HeroLines(val kicker: String, val line1: String, val line2: String, val sub: String)

/** The three texts of a scene: the line above (in a box), the two typed headlines with the block cursor, and the small line below. */
private class HeroTextPainter {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private fun argb(c: HeroColor, alpha: Double) = ((alpha * c.a * 255 + 0.5).toInt() shl 24) or (c.r shl 16) or (c.g shl 8) or c.b

    private fun fitted(text: String, base: Float, room: Double, typeface: Typeface): Float {
        paint.typeface = typeface; paint.textSize = base
        val w = paint.measureText(text)
        return if (w > room) Math.floor(base * room / w).toFloat() else base
    }

    fun draw(canvas: android.graphics.Canvas, p: HeroPalette, beat: HeroLines, m: HeroTypewriter.Moment, centerX: Double, centerY: Double, scale: Double) {
        val unitsW = HeroTypewriter.WIDTH
        val unitsH = HeroTypewriter.HEIGHT
        canvas.save()
        canvas.translate((centerX - unitsW * scale / 2).toFloat(), (centerY - unitsH * scale / 2).toFloat())
        canvas.scale(scale.toFloat(), scale.toFloat())
        val cx = unitsW / 2
        val small = m.small / 4.0
        val cjk = beat.line1.any { it.code > 0x2E80 }

        fun fill(c: HeroColor, alpha: Double, x: Double, y: Double, w: Double, h: Double) {
            paint.style = Paint.Style.FILL; paint.color = argb(c, alpha)
            canvas.drawRect(x.toFloat(), y.toFloat(), (x + w).toFloat(), (y + h).toFloat(), paint)
        }
        fun middleBaseline(middle: Double): Float { val fm = paint.fontMetrics; return (middle - (fm.ascent + fm.descent) / 2).toFloat() }
        fun text(s: String, c: HeroColor, alpha: Double, x: Double, middle: Double) {
            paint.color = argb(c, alpha); paint.style = Paint.Style.FILL
            canvas.drawText(s, x.toFloat(), middleBaseline(middle), paint)
        }

        if (m.small > 0) {
            val kicker = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            paint.typeface = kicker; paint.textSize = fitted(beat.kicker, 20f, HeroTypewriter.KICKER_ROOM, kicker)
            val len = paint.measureText(beat.kicker).toDouble()
            val w = Math.round(len + 40).toDouble(); val h = 36.0; val x = Math.round(cx - w / 2).toDouble(); val y = 12.0
            val tint = if (p.light) 0.06 else 0.08
            fill(p.ink, tint * small, x + 4, y, w - 8, h); fill(p.ink, tint * small, x, y + 4, w, h - 8)
            val edge = (if (p.light) 0.14 else 0.16) * small
            fill(p.ink, edge, x + 4, y, w - 8, 2.0); fill(p.ink, edge, x + 4, y + h - 2, w - 8, 2.0)
            fill(p.ink, edge, x, y + 4, 2.0, h - 8); fill(p.ink, edge, x + w - 2, y + 4, 2.0, h - 8)
            fill(p.accent, small, x + 12, y + 14, 7.0, 7.0)
            text(beat.kicker, p.muted, small, cx + 6 - len / 2, y + h / 2 + 1)
        }

        val head = Typeface.DEFAULT_BOLD
        val cursors = ArrayList<Double>()
        for ((whole, typed, middle, color) in listOf(Quad(beat.line1, m.typed1, 98.0, p.ink), Quad(beat.line2, m.typed2, 162.0, p.accent))) {
            val base = if (cjk) (if (whole.length >= 10) 50f else 56f) else (if (whole.length >= 21) 42f else 46f)
            paint.typeface = head; paint.textSize = fitted(whole, base, HeroTypewriter.HEADLINE_ROOM, head)
            val len = paint.measureText(whole).toDouble()
            val x = Math.round(cx - len / 2).toDouble()
            val shown = whole.substring(0, minOf(typed, whole.length))
            if (shown.isNotEmpty()) text(shown, color, 1.0, x, middle)
            cursors.add(if (shown.isNotEmpty()) x + paint.measureText(shown) + 8 else if (cursors.isEmpty()) cx - 6 else x + 8)
        }
        if (m.cursorOn) {
            val first = m.cursorLine == 1
            fill(p.accent, 1.0, Math.round(cursors[if (first) 0 else 1]).toDouble(), (if (first) 98 else 162) - 23.0, 12.0, 46.0)
        }

        if (m.small > 0) {
            val face = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            paint.typeface = face; paint.textSize = fitted(beat.sub, if (cjk) 22f else 20f, HeroTypewriter.CAPTION_ROOM, face)
            val len = paint.measureText(beat.sub).toDouble()
            text(beat.sub, p.muted, small, cx - len / 2, 218.0)
        }
        canvas.restore()
    }

    private data class Quad(val whole: String, val typed: Int, val middle: Double, val color: HeroColor)
}
