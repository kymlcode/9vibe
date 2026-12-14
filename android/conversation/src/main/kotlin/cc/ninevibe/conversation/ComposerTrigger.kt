package cc.ninevibe.conversation

/** Detects active `@` (file mention), `#` (skill) and `/` (slash command) triggers at the caret. */
object ComposerTriggerDetector {
    enum class Kind { File, Skill, Command }

    /** [start] and [end] are UTF-16 offsets in the text, including the leading `@`, `#` or `/`. */
    data class Match(val kind: Kind, val query: String, val start: Int, val end: Int) {
        val length: Int get() = end - start
    }

    /** Inspects the token immediately before [cursorUtf16] in [text]. */
    fun detect(text: String, cursorUtf16: Int): Match? {
        val clamped = cursorUtf16.coerceIn(0, text.length)
        if (clamped <= 0) return null
        var tokenStart = clamped
        while (tokenStart > 0) {
            if (isWhitespace(text[tokenStart - 1])) break
            tokenStart -= 1
        }
        val tokenLen = clamped - tokenStart
        if (tokenLen < 1) return null
        val token = text.substring(tokenStart, clamped)
        val query = token.substring(1)
        return when (token[0]) {
            '@' -> Match(Kind.File, query, tokenStart, clamped)
            '#' -> Match(Kind.Skill, query, tokenStart, clamped)
            '/' -> {
                // Only at the beginning of the prompt or of a line (no extra `/` in a path).
                if ((tokenStart == 0 || text[tokenStart - 1] == '\n') && !query.contains('/')) Match(Kind.Command, query, tokenStart, clamped) else null
            }
            else -> null
        }
    }

    private fun isWhitespace(c: Char) = c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '　'
}
