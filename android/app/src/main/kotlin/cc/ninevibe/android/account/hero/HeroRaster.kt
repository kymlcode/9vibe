package cc.ninevibe.android.account.hero

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * The login animation's pictures on a grid of `cell` points, one ARGB pixel per cell (the iPhone does the same with Metal shaders:
 * `heroField`, `heroVignette`, `heroTile`). The image is enlarged with nearest-neighbour filtering by the caller. Cells count from the
 * bottom left in the shader; [argb] is stored from the top row down, as a bitmap wants it.
 *
 * Differences from the iPhone (docs/android-app.md, A11): the picture frame and the keys are drawn on the field's own cell grid (the
 * iPhone draws them at pixel resolution, half a cell off the field), and the text is drawn on top by the view, not rasterised here.
 */
class HeroRaster {
    var cellsW = 1; private set
    var cellsH = 1; private set
    var argb = IntArray(1); private set

    private val bayer = floatArrayOf(0.5f, 8.5f, 2.5f, 10.5f, 12.5f, 4.5f, 14.5f, 6.5f, 3.5f, 11.5f, 1.5f, 9.5f, 15.5f, 7.5f, 13.5f, 5.5f)
    private fun bayer4(x: Int, y: Int): Double = bayer[(x and 3) + (y and 3) * 4] / 16.0

    private fun sat(v: Double) = min(1.0, max(0.0, v))
    private fun mix(a: Double, b: Double, t: Double) = a + (b - a) * t

    // The working colour of one cell, as floats 0..1.
    private var cr = 0.0; private var cg = 0.0; private var cb = 0.0
    private fun set(c: HeroColor) { cr = c.r / 255.0; cg = c.g / 255.0; cb = c.b / 255.0 }
    private fun over(c: HeroColor, a: Double) {
        val t = sat(a)
        cr = mix(cr, c.r / 255.0, t); cg = mix(cg, c.g / 255.0, t); cb = mix(cb, c.b / 255.0, t)
    }
    private fun overRgb(r: Double, g: Double, b: Double, a: Double) { val t = sat(a); cr = mix(cr, r, t); cg = mix(cg, g, t); cb = mix(cb, b, t) }
    private fun pack(): Int = (255 shl 24) or ((sat(cr) * 255 + 0.5).toInt() shl 16) or ((sat(cg) * 255 + 0.5).toInt() shl 8) or (sat(cb) * 255 + 0.5).toInt()

    /**
     * @param picture the pixel scene (56 x 26, ARGB), [logos] the 192 x 48 strip (8 logos of 24 x 24, dark row then light row).
     */
    fun draw(stage: HeroStage, frame: HeroStage.Frame, palette: HeroPalette, picture: IntArray, logos: IntArray?) {
        val l = stage.layout
        cellsW = max(1, Math.ceil(l.width / l.cell).toInt())
        cellsH = max(1, Math.ceil(l.height / l.cell).toInt())
        if (argb.size != cellsW * cellsH) argb = IntArray(cellsW * cellsH)
        field(stage, frame, palette)
        vignette(stage, frame, palette, picture)
        for (i in 0 until HeroStage.AGENT_COUNT) tile(stage, frame, palette, i, logos)
    }

    private fun put(x: Int, yFromBottom: Int, c: Int) {
        if (x < 0 || x >= cellsW || yFromBottom < 0 || yFromBottom >= cellsH) return
        argb[(cellsH - 1 - yFromBottom) * cellsW + x] = c
    }

    private fun get(x: Int, yFromBottom: Int): Int = argb[(cellsH - 1 - yFromBottom) * cellsW + x]

    private fun field(stage: HeroStage, f: HeroStage.Frame, p: HeroPalette) {
        val l = stage.layout
        val light = if (p.light) 1.0 else 0.0
        val middle = Math.round(l.width / 2 / l.cell).toDouble()
        val centerX = middle
        val centerY = l.row((l.top + l.bottom) / 2)
        val vigX = middle
        val vigY = l.row(l.vignetteY)
        val fadeY = l.row(l.bottom)
        val halfW = Math.round(l.fieldHalfWidth / l.cell).toDouble()
        val halfH = Math.round(max(210.0, l.bottom - l.top) / 2 / l.cell).toDouble()
        val dockY = l.row(l.dockY - l.tileSize / 2)
        val busY = l.row(l.busY)
        val pipsY = l.row(l.pipsY)
        val agentX = DoubleArray(HeroStage.AGENT_COUNT) { Math.round(l.tileX[it] / l.cell).toDouble() }
        val colors = HeroPalette.agents + p.accent
        val anySpark = stage.sparks.any { it.life > 0 }
        val ripples = stage.ripples.filter { it.progress >= 0 }
        val ink = p.ink; val accent = p.accent
        val px = stage.pointerCellX; val py = stage.pointerCellY; val pAlpha = stage.pointerAlpha
        val beatStart = floor(centerX - (10.0 + (HeroScore.BEAT_COUNT - 1) * 6.0) * 0.5)

        for (cy in 0 until cellsH) for (cx in 0 until cellsW) {
            val x = cx.toDouble(); val y = cy.toDouble()
            val qx = x - centerX; val qy = y - centerY
            val b = bayer4(cx, cy)
            set(p.bg)
            val inStage = b <= sat((y - (fadeY - 5.0)) / 12.0)
            val fromPointer = if (pAlpha > 0.01) sqrt((x - px) * (x - px) + (y - py) * (y - py)) else 1e9

            if (inStage) {
                // A warm, dithered glow behind the picture and the text.
                val ax = (x - mix(centerX, vigX, 0.45)) / (halfW * 0.9)
                val ay = (y - mix(centerY, vigY, 0.45)) / (halfH * 0.72)
                if (exp(-(ax * ax + ay * ay) * 1.45) * mix(0.24, 0.15, light) * (1.0 + f.flash * 0.6) > b) over(accent, mix(0.18, 0.12, light))
                // The finger's.
                if (pAlpha > 0.01 && exp(-(fromPointer / 11.0).pow(2.0)) * pAlpha * 0.52 > b) over(accent, mix(0.25, 0.17, light))

                // One dot every six cells.
                var gx = qx + 3.0; var gy = qy + 3.0
                gx = gx - 6.0 * floor(gx / 6.0) - 3.0
                gy = gy - 6.0 * floor(gy / 6.0) - 3.0
                if (abs(gx) < 0.1 && abs(gy) < 0.1) {
                    val rx = qx / (halfW * 1.15); val ry = qy / (halfH * 1.1)
                    val radial = exp(-(rx * rx + ry * ry))
                    val boost = if (pAlpha > 0.01) pAlpha * exp(-(fromPointer / 13.0).pow(2.0)) * 0.52 else 0.0
                    over(if (boost > 0.18) accent else ink, mix(0.11, 0.14, light) * (0.25 + 0.75 * radial) + f.flash * 0.1 * radial + boost)
                }

                // The line above the agents, what connects them to it, and what they send up.
                if (abs(y - busY) < 0.5 && x >= agentX[0] && x <= agentX[HeroStage.AGENT_COUNT - 1] && (cx and 1) == 0) over(ink, mix(0.12, 0.14, light))
                for (i in 0 until HeroStage.AGENT_COUNT) {
                    val dx = abs(x - agentX[i])
                    if (dx > 1.5) continue
                    val act = f.act[i]; val packet = f.packet[i]
                    val color = colors[i]
                    val mixed = HeroColor(
                        Math.round(mix(ink.r.toDouble(), color.r.toDouble(), act)).toInt(), Math.round(mix(ink.g.toDouble(), color.g.toDouble(), act)).toInt(),
                        Math.round(mix(ink.b.toDouble(), color.b.toDouble(), act)).toInt(),
                    )
                    if (dx < 0.5 && y >= dockY && y <= busY) over(mixed, mix(0.13, 0.16, light) + 0.45 * act)
                    if (dx < 0.6 && abs(y - busY) < 0.6) over(mixed, mix(0.24, 0.25, light) + 0.55 * act)
                    if (packet >= 0.0 && dx < 0.6) {
                        val behind = floor(mix(dockY, busY + 1.0, packet) + 0.5) - y
                        if (abs(behind) <= 0.6) {
                            val w = 0.35 * (1.0 - light)
                            cr = mix(color.r / 255.0, 1.0, w); cg = mix(color.g / 255.0, 1.0, w); cb = mix(color.b / 255.0, 1.0, w)
                        } else if (behind > 0.6 && behind <= 4.0) over(color, 0.85 * (1.0 - behind / 4.5))
                    }
                }
            }

            // Which of the six scenes is on.
            if (y >= fadeY - 1.0 && abs(y - pipsY) <= 0.6) {
                var cursor = beatStart
                for (k in 0 until HeroScore.BEAT_COUNT) {
                    val on = abs(f.beat - k.toDouble()) < 0.5
                    val w = if (on) 10.0 else 3.0
                    if (x >= cursor && x < cursor + w) {
                        if (!on) over(ink, mix(0.18, 0.16, light))
                        else if ((x - cursor + 0.5) / w <= f.progress) set(accent) else over(ink, mix(0.22, 0.18, light))
                    }
                    cursor += w + 3.0
                }
            }

            if (inStage) {
                for (r in ripples) {
                    val radius = floor(mix(2.0, r.radius, 1.0 - (1.0 - r.progress).pow(2.4)) + 0.5)
                    val smoothStep = HeroStage.smooth(0.0, 0.08, r.progress)
                    if (abs(abs(x - r.x) + abs(y - r.y) - radius) < 0.6 && (1.0 - r.progress) * smoothStep * 1.1 > b) over(accent, mix(0.62, 0.52, light))
                }
                if (anySpark) for (s in stage.sparks) {
                    if (s.life <= 0) continue
                    val alpha = min(1.0, s.life / s.maxLife)
                    if (alpha <= 0.01) continue
                    val sx = floor(s.x + 0.5); val sy = floor(s.y + 0.5)
                    if (max(abs(x - sx), abs(y - sy)) < 0.55) over(colors[s.color], alpha)
                }
            }
            argb[(cellsH - 1 - cy) * cellsW + cx] = pack()
        }
    }

    private fun vignette(stage: HeroStage, f: HeroStage.Frame, p: HeroPalette, picture: IntArray) {
        val l = stage.layout
        val light = if (p.light) 1.0 else 0.0
        val kx = floor(l.vignetteX / l.cell).toInt()
        val ky = floor((l.height - l.vignetteY) / l.cell).toInt()
        val hw = floor(l.vignetteW / (2.0 * l.cell)).toInt()
        val hh = floor(l.vignetteH / (2.0 * l.cell)).toInt()
        for (ly in -hh..hh) for (lx in -hw..hw) {
            val ax = abs(lx); val ay = abs(ly)
            if (ax + ay > hw + hh - 2) continue
            val cx = kx + lx; val cy = ky + ly
            if (cx < 0 || cx >= cellsW || cy < 0 || cy >= cellsH) continue
            set(p.surface)
            if (ax >= hw - 0.5 || ay >= hh - 0.5 || ax + ay >= hw + hh - 2.5) {
                val corner = ax >= hw - 3.5 && ay >= hh - 3.5
                over(if (corner) p.accent else p.ink, if (corner) 0.85 else mix(0.18, 0.16, light))
                // mix(col, target, a) is "over" with the surface colour as the base: done above.
            } else {
                if (ly >= hh - 1.5) overRgb(1.0, 1.0, 1.0, mix(0.05, 0.55, light))
                val u = (lx + hw + 0.5) / (2 * hw + 1.0)
                val v = 1.0 - (ly + hh + 0.5) / (2 * hh + 1.0)
                val sx = min(HeroPixelScene.WIDTH - 1, (u * HeroPixelScene.WIDTH).toInt())
                val sy = min(HeroPixelScene.HEIGHT - 1, max(0, (v * HeroPixelScene.HEIGHT).toInt()))
                val sprite = picture[sy * HeroPixelScene.WIDTH + sx]
                val bayerX = cx; val bayerY = cy
                if ((sprite ushr 24) > 127 && sat(f.reveal * 1.35 - u * 0.35) > bayer4(bayerX, bayerY)) {
                    cr = (sprite shr 16 and 255) / 255.0; cg = (sprite shr 8 and 255) / 255.0; cb = (sprite and 255) / 255.0
                }
            }
            put(cx, cy, pack())
        }
    }

    private fun pixelBox(x: Double, y: Double, h: Double, c: Double): Double {
        val ax = abs(x); val ay = abs(y)
        return max(max(ax, ay) - h, (ax + ay) - (2.0 * h - c))
    }

    private fun tile(stage: HeroStage, f: HeroStage.Frame, p: HeroPalette, index: Int, logos: IntArray?) {
        val l = stage.layout
        val light = if (p.light) 1.0 else 0.0
        val kx = floor(l.tileX[index] / l.cell).toInt()
        val ky = floor((l.height - l.dockY) / l.cell).toInt()
        val h = l.tileHalfCells
        val reach = (h * 2).toInt()
        val act = f.act[index]
        val press = if (f.pressed[index]) 1.0 else 0.0
        val shift = if (press > 0.5) 1.0 else if (act > 0.55) -1.0 else 0.0
        val agent = HeroPalette.agents[index]
        for (ly in -reach..reach) for (lx in -reach..reach) {
            val cx = kx + lx; val cy = ky + ly
            if (cx < 0 || cx >= cellsW || cy < 0 || cy >= cellsH) continue
            val qx = lx.toDouble(); val qy = ly + shift
            val d = pixelBox(qx, qy, h, 2.0)
            if (d > 0.0) {
                // Outside the key: its shadow, and the glow of a lit one.
                if (press < 0.5 && pixelBox(lx.toDouble(), ly + 1.0, h, 2.0) <= 0.0) {
                    val a = mix(0.45, 0.14, light)
                    val cur = get(cx, cy)
                    val r = (cur shr 16 and 255) * (1 - a); val g = (cur shr 8 and 255) * (1 - a); val b = (cur and 255) * (1 - a)
                    put(cx, cy, (255 shl 24) or (r.toInt() shl 16) or (g.toInt() shl 8) or b.toInt())
                    continue
                }
                if (exp(-d / 3.2) * (1.0 - HeroStage.smooth(0.3, h * 0.85, d)) * act * mix(0.65, 0.48, light) <= bayer4(cx, cy)) continue
                val a = mix(0.46, 0.30, light)
                val cur = get(cx, cy)
                put(cx, cy, (255 shl 24) or (glow(cur shr 16 and 255, agent.r, a) shl 16) or (glow(cur shr 8 and 255, agent.g, a) shl 8) or glow(cur and 255, agent.b, a))
                continue
            }
            set(p.surface)
            if (qy >= h - 1.5 && abs(qx) <= h - 2.5) overRgb(1.0, 1.0, 1.0, mix(0.08, 0.65, light))
            if (qy <= -h + 1.5 && abs(qx) <= h - 2.5) overRgb(0.0, 0.0, 0.0, mix(0.25, 0.06, light))
            if (d > -1.05) {
                val k = 0.18 + 0.76 * act
                val ink = p.ink
                overRgb(mix(ink.r / 255.0, agent.r / 255.0, act), mix(ink.g / 255.0, agent.g / 255.0, act), mix(ink.b / 255.0, agent.b / 255.0, act), k)
            }
            if (logos != null) {
                val side = h * 2 - 3.5
                val u = qx / side + 0.5
                val v = qy / side + 0.5
                if (u in 0.0..1.0 && v in 0.0..1.0) {
                    val lxp = index * 24 + min((u * 24).toInt(), 23)
                    val lyp = (if (p.light) 24 else 0) + min(((1.0 - v) * 24).toInt(), 23)
                    val logo = logos[lyp * 192 + lxp]
                    if ((logo ushr 24) > 127) {
                        val ink = p.ink
                        val tr = mix(ink.r / 255.0, (logo shr 16 and 255) / 255.0, act)
                        val tg = mix(ink.g / 255.0, (logo shr 8 and 255) / 255.0, act)
                        val tb = mix(ink.b / 255.0, (logo and 255) / 255.0, act)
                        overRgb(tr, tg, tb, mix(0.72, 1.0, act))
                    }
                }
            }
            put(cx, cy, pack())
        }
    }

    /** The shader returns the colour premultiplied twice (`rgb * a * a`, alpha `a`) over the cell below. */
    private fun glow(dst: Int, src: Int, a: Double): Int = Math.round(src * a * a + dst * (1 - a)).toInt()
}
