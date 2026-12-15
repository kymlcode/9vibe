package cc.ninevibe.android.account.hero

/** The text under the picture: two lines typed letter by letter and deleted again, with a block cursor (what is typed is decided here, the drawing is in HeroView). */
object HeroTypewriter {
    /** In the units all positions of the drawing are in. */
    const val WIDTH = 740.0
    const val HEIGHT = 244.0
    const val HEADLINE_ROOM = 700.0
    const val CAPTION_ROOM = 720.0
    const val KICKER_ROOM = 690.0

    /** All that decides what the text looks like. */
    data class Moment(
        val beat: Int = 0,
        val typed1: Int = 0,
        val typed2: Int = 0,
        val cursorLine: Int = 1,
        val cursorOn: Boolean = true,
        /** How visible the small text is, 0 to 4. */
        val small: Int = 0,
    )

    fun moment(beat: Int, seconds: Double, line1: Int, line2: Int): Moment {
        val total = line1 + line2
        val typedAt = 0.72
        val deleteFrom = HeroScore.BEAT_SECONDS - 0.74
        val deletedAt = HeroScore.BEAT_SECONDS - 0.06
        fun unit(x: Double) = minOf(1.0, maxOf(0.0, x))
        var m = Moment(beat = beat, typed1 = line1, typed2 = line2, cursorLine = 2)
        var small = 1.0
        fun show(count: Int) {
            m = m.copy(typed1 = minOf(count, line1), typed2 = maxOf(0, count - line1), cursorLine = if (count <= line1) 1 else 2)
        }
        if (seconds < typedAt) {
            show((unit(seconds / typedAt) * total + 0.001).toInt())
            small = unit((seconds - 0.12) / 0.28)
        } else if (seconds >= deleteFrom) {
            show(total - Math.ceil(unit((seconds - deleteFrom) / (deletedAt - deleteFrom)) * total).toInt())
            small = unit(1 - (seconds - deleteFrom) / 0.28)
        } else {
            m = m.copy(cursorOn = ((seconds - typedAt) * 2.5).toInt() % 2 == 0)
        }
        return m.copy(small = Math.round(small * 4).toInt())
    }
}
