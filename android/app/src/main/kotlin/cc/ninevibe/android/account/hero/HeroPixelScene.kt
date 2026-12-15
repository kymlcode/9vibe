package cc.ninevibe.android.account.hero

/** The small pixel pictures, 56 by 26, in 18 steps per scene (a line-for-line port of the iPhone's `HeroPixelScene`). */
class HeroPixelScene(beat: Int, step: Int, palette: HeroPalette) {
    /** ARGB, row by row from the top. Nothing (0), or opaque. */
    val pixels = IntArray(WIDTH * HEIGHT)
    private val rgb = IntArray(WIDTH * HEIGHT * 3)

    private val ink = palette.ink
    private val muted = palette.muted
    private val accent = palette.accent
    private val surface = palette.surface
    private val dim = HeroColor(palette.ink.r, palette.ink.g, palette.ink.b, 0.22)
    private val pocketFill = HeroColor(if (palette.light) 0xEFECE4 else 0x282725)
    private val green = HeroColor(if (palette.light) 0x059669 else 0x34D399)
    private val blue = HeroColor(if (palette.light) 0x2563EB else 0x60A5FA)
    private val amber = HeroColor(if (palette.light) 0xD97706 else 0xFBBF24)
    private var clipBottom = HEIGHT

    init {
        when (beat) {
            0 -> pocket(step)
            1 -> terminal(step)
            2 -> coffee(step)
            3 -> train(step)
            4 -> sofa(step)
            else -> hub(step)
        }
        for (i in pixels.indices) if (pixels[i] != 0) pixels[i] = (255 shl 24) or (rgb[i * 3] shl 16) or (rgb[i * 3 + 1] shl 8) or rgb[i * 3 + 2]
    }

    private fun px(x: Int, y: Int, c: HeroColor, w: Int = 1, h: Int = 1) {
        for (row in maxOf(0, y) until maxOf(0, y, minOf(clipBottom, y + h))) {
            for (column in maxOf(0, x) until maxOf(0, x, minOf(WIDTH, x + w))) {
                val i = row * WIDTH + column
                // A translucent colour shows on what is there, and is nothing on nothing.
                if (c.a < 1 && pixels[i] == 0) continue
                val values = intArrayOf(c.r, c.g, c.b)
                for (k in 0..2) rgb[i * 3 + k] = Math.round(values[k] * c.a + rgb[i * 3 + k] * (1 - c.a)).toInt()
                pixels[i] = 1
            }
        }
    }

    private fun box(x: Int, y: Int, w: Int, h: Int, border: HeroColor, fill: HeroColor) {
        px(x + 1, y + 1, fill, w - 2, h - 2)
        px(x + 1, y, border, w - 2, 1)
        px(x + 1, y + h - 1, border, w - 2, 1)
        px(x, y + 1, border, 1, h - 2)
        px(x + w - 1, y + 1, border, 1, h - 2)
    }

    private fun phone(x: Int, y: Int, glow: Boolean) {
        box(x, y, 9, 13, if (glow) accent else ink, surface)
        px(x + 3, y + 2, dim, 3, 1)
    }

    private fun check(x: Int, y: Int, c: HeroColor) {
        px(x, y + 2, c); px(x + 1, y + 3, c); px(x + 2, y + 2, c); px(x + 3, y + 1, c); px(x + 4, y, c)
    }

    /** The phone is pulled out of a stitched pocket and wakes the computer. */
    private fun pocket(frame: Int) {
        val lip = 15
        val rise = intArrayOf(13, 13, 12, 10, 8, 6, 4, 3, 2, 2, 2, 2, 2, 2, 2, 3, 5, 8)
        val x = 10
        val y = rise[frame]
        val pulling = frame in 3..8
        val out = frame in 7..15

        clipBottom = lip + 1
        phone(x, y, pulling || out)
        if (frame >= 5) {
            px(x + 2, y + 4, accent, 4, 1)
            px(x + 2, y + 6, ink, 5, 1)
            px(x + 2, y + 8, green, 3, 1)
            if (out) px(x + 6, y + 8, amber)
        }
        clipBottom = HEIGHT

        px(7, lip + 1, pocketFill, 15, 6)
        px(8, lip + 7, pocketFill, 13, 1)
        px(6, lip, ink, 17, 1)
        px(6, lip + 1, ink, 1, 6)
        px(22, lip + 1, ink, 1, 6)
        px(7, lip + 7, ink)
        px(21, lip + 7, ink)
        px(8, lip + 8, ink, 13, 1)
        px(7, lip, amber)
        px(21, lip, amber)
        for (stitch in 9..19 step 2) px(stitch, lip + 2, accent)
        px(8, lip + 4, dim, 1, 2)
        px(20, lip + 4, dim, 1, 2)

        if (frame <= 2) {
            if (frame % 2 == 0) { px(14, 9, accent, 1, 2); px(14, 12, amber) }
        } else if (pulling) {
            px(7, y + 5, accent, 1, 3)
            px(21, y + 4, accent, 1, 3)
            px(6, y + 2, amber)
            px(22, y + 1, amber)
        }

        val lit = out && frame >= 10
        box(35, 6, 16, 12, if (lit) ink else muted, surface)
        px(33, 19, muted, 20, 1)
        px(38, 9, accent, 2, 1)
        px(41, 9, if (lit) ink else dim, if (lit) 6 else 3, 1)
        px(38, 12, if (lit) green else dim, if (lit) 8 else 4, 1)
        px(38, 14, dim, 5, 1)
        px(48, 8, if (lit) green else dim)
        for (xx in 22..33 step 2) px(xx, 11, dim)
        if (out) {
            val packet = 22 + ((frame - 7) * 3) % 12
            px(packet, 11, accent, 2, 1)
            if (packet > 23) px(packet - 2, 11, amber)
        }
    }

    /** Code runs through a terminal, and a key approves it. */
    private fun terminal(frame: Int) {
        box(5, 4, 26, 18, ink, surface)
        px(7, 6, accent)
        px(9, 6, amber)
        px(11, 6, green)
        px(6, 8, dim, 24, 1)
        px(8, 11, accent, 2, 1)
        px(11, 11, ink, 6 + (frame * 2) % 11, 1)
        px(8, 14, blue, 2, 1)
        px(11, 14, muted, 4 + ((frame + 3) * 2) % 13, 1)
        px(8, 17, green, 2, 1)
        px(11, 17, green, if (frame % 8 >= 4) 12 else 5, 1)

        val pressed = (frame % 12) in 6..9
        val y = if (pressed) 9 else 8
        if (!pressed) px(36, 19, dim, 12, 1)
        box(35, y, 14, 10, if (pressed) green else accent, surface)
        check(39, y + 3, if (pressed) green else ink)
        if (pressed) {
            px(34, 7, green)
            px(49, 7, green)
            px(49, 19, amber)
        }
    }

    /** A steaming cup, and a phone that only wants a yes. */
    private fun coffee(frame: Int) {
        val shift = frame % 4
        for (s in 0 until 3) {
            val x = 10 + s * 4
            val wave = (frame + s) % 2
            px(x + wave, 3 + (3 - shift + s) % 3, muted)
            px(x + 1 - wave, 6 + (2 - shift + s) % 2, dim)
        }
        box(8, 10, 14, 9, ink, surface)
        px(9, 11, accent, 12, 2)
        px(22, 12, ink, 2, 1)
        px(24, 13, ink, 1, 3)
        px(22, 16, ink, 2, 1)
        px(6, 20, muted, 18, 1)

        val approved = frame >= 8
        phone(36, 6, !approved)
        if (!approved) {
            px(40, 10, accent, 1, 3)
            px(40, 14, accent)
            if (frame % 4 < 2) { px(46, 5, accent, 2, 2); px(33, 8, amber) }
        } else {
            check(38, 11, green)
            if (frame < 13) { px(34, 6, green); px(46, 7, green); px(46, 17, amber) }
        }
    }

    /** A train, and an idea on its way to the computer. */
    private fun train(frame: Int) {
        px(3, 21, dim, 50, 1)
        var x = 4 - frame % 4
        while (x < 52) { if (x >= 3) px(x, 22, muted, 2, 1); x += 4 }
        val y = 13 + (if (frame % 6 == 0) -1 else 0)
        px(6, y, ink, 21, 1)
        px(5, y + 1, ink, 24, 1)
        px(5, y + 2, surface, 25, 4)
        px(5, y + 2, ink, 1, 5)
        px(30, y + 2, ink, 1, 2)
        px(31, y + 4, ink, 1, 2)
        px(5, y + 6, ink, 27, 1)
        px(7, y + 5, accent, 23, 1)
        for (window in 8..20 step 4) px(window, y + 2, amber, 2, 2)
        px(25, y + 2, blue, 3, 2)

        box(35, 3, 16, 8, accent, surface)
        px(37, 6, accent, 2, 1)
        px(40, 6, ink, 4 + frame % 4, 1)
        px(37, 8, muted, 7, 1)
        val spark = 15 - frame % 4
        px(42, spark, accent)
        px(44, spark - 1, amber)
    }

    /** A sofa under the stars, and the computer's screen deploying. */
    private fun sofa(frame: Int) {
        px(8, 3, if (frame % 6 < 3) amber else dim)
        px(18, 2, if (frame % 8 < 4) ink else dim)
        px(27, 4, if (frame % 6 >= 3) accent else dim)
        box(7, 10, 18, 7, ink, surface)
        px(6, 14, ink, 3, 5)
        px(23, 14, ink, 3, 5)
        px(9, 16, accent, 14, 2)
        px(8, 19, muted, 16, 1)
        px(8, 20, dim, 2, 1)
        px(22, 20, dim, 2, 1)

        box(32, 6, 18, 12, ink, surface)
        px(38, 18, muted, 6, 1)
        px(36, 19, muted, 10, 1)
        val progress = minOf(12, 2 + frame)
        px(35, 10, dim, 12, 2)
        px(35, 10, green, progress, 2)
        if (progress >= 12) check(38, 13, green) else px(35, 14, muted, 7, 1)
    }

    /** A hub that reaches all eight agents. */
    private fun hub(frame: Int) {
        val cx = 28
        val cy = 13
        box(cx - 5, cy - 5, 11, 11, accent, surface)
        px(cx, cy, accent)
        val rays = listOf(0 to -3, 2 to -2, 3 to 0, 2 to 2, 0 to 3, -2 to 2, -3 to 0, -2 to -2)
        for ((i, ray) in rays.withIndex()) {
            val lit = if (i == frame % 8) amber else accent
            px(cx + Integer.signum(ray.first), cy + Integer.signum(ray.second), lit)
            px(cx + ray.first, cy + ray.second, lit)
        }
        val r = 8 + frame % 6
        for (x in intArrayOf(cx - r, cx + r)) if (x in 4..51) {
            px(x, cy - 2, muted)
            px(x, cy, accent)
            px(x, cy + 2, muted)
        }
        val points = listOf(Triple(10, 6, accent), Triple(44, 6, blue), Triple(10, 18, green), Triple(44, 18, amber))
        for ((i, p) in points.withIndex()) px(p.first, p.second, if ((frame + i * 2) % 8 < 3) p.third else dim, 2, 2)
    }

    companion object {
        const val WIDTH = 56
        const val HEIGHT = 26
        const val STEPS = 18
        fun step(progress: Double): Int = minOf(STEPS - 1, maxOf(0, (progress * STEPS).toInt()))
    }
}
