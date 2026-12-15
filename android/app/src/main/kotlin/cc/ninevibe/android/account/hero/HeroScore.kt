package cc.ninevibe.android.account.hero

/** What the login animation shows: six scenes of 3.6 s, then from the start again without a seam (the iPhone's `HeroScore`). */
object HeroScore {
    const val BEAT_SECONDS = 3.6
    const val BEAT_COUNT = 6
    const val LOOP = BEAT_COUNT * BEAT_SECONDS

    /** Fully typed, the phone just out of the pocket: for people who asked for less motion. */
    const val STILL = 1.65

    /** The agents each scene lights (the logo strip's order: Claude, Kimi, OpenAI, Z.ai, Claude Code, Grok, Antigravity, opencode). */
    val agents: List<List<Int>> = listOf(listOf(0, 4), listOf(2, 6), listOf(0, 1), listOf(3, 7), listOf(5, 2), listOf(0, 1, 2, 3, 4, 5, 6, 7))

    fun wrap(t: Double): Double { val r = t % LOOP; return if (r < 0) r + LOOP else r }
}

/** A colour 0 to 255 per channel, with an alpha for blending (not premultiplied). */
data class HeroColor(val r: Int, val g: Int, val b: Int, val a: Double = 1.0) {
    constructor(hex: Int) : this(hex shr 16 and 255, hex shr 8 and 255, hex and 255)
    val argb: Int get() = (255 shl 24) or (r shl 16) or (g shl 8) or b
}

/** The welcome screen's colours (`WelcomeAuthPalette`). */
class HeroPalette(val light: Boolean) {
    val bg = if (light) HeroColor(250, 249, 245) else HeroColor(20, 20, 19)
    val ink = if (light) HeroColor(24, 24, 23) else HeroColor(245, 244, 240)
    val muted = if (light) HeroColor(115, 114, 108) else HeroColor(142, 141, 137)
    val surface = if (light) HeroColor(255, 255, 255) else HeroColor(31, 31, 29)
    val accent = HeroColor(0xD97757)

    companion object {
        val agents: List<HeroColor> = listOf(0xD97757, 0x1783FF, 0x19C37D, 0x5B7CFF, 0xE39A6F, 0xC9D1DE, 0x8E7CFF, 0xF0C27A).map { HeroColor(it) }
    }
}
