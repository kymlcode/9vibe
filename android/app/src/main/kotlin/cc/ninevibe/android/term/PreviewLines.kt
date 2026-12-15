package cc.ninevibe.android.term

import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CodingErrorAction

/**
 * The last readable lines of a terminal's output for the cards of the hub's grid (the iPhone's `recordPreview`): control sequences cut out,
 * blank lines dropped, the last [MAX_LINES] kept. Output arrives in chunks cut anywhere, so [Stream] keeps what a cut leaves open:
 * the first bytes of a multi-byte character, a control sequence not finished yet, and a line not ended yet.
 */
object PreviewLines {
    const val MAX_LINES = 3

    /** A line longer than this loses its oldest characters (a card shows a few dozen). */
    private const val MAX_LINE = 300

    /** [previous] and the lines of [text], at most [MAX_LINES] of them, the newest last; [previous] when the text has none. */
    fun merge(previous: List<String>, text: String): List<String> {
        val lines = strip(text).split('\n', '\r').map { it.trim() }.filter { it.isNotEmpty() }
        if (lines.isEmpty()) return previous
        return (previous + lines).takeLast(MAX_LINES)
    }

    /** Text without escape sequences (CSI up to its final byte, OSC up to BEL or ST) and without other control characters. */
    fun strip(s: String): String {
        val out = StringBuilder()
        val machine = Machine()
        s.forEach { c -> machine.accept(c)?.let(out::append) }
        return out.toString()
    }

    /** One character in, the character to show out (or null): remembers where in an escape sequence the last chunk stopped. */
    private class Machine {
        private enum class S { Text, Esc, EscIntermediate, Csi, Osc, OscEsc }
        private var state = S.Text

        fun accept(c: Char): Char? = when (state) {
            S.Text -> when {
                c == '\u001B' -> { state = S.Esc; null }
                c >= ' ' || c == '\n' || c == '\r' || c == '\t' -> c
                else -> null
            }
            S.Esc -> {
                when {
                    c == '[' -> state = S.Csi
                    c == ']' -> state = S.Osc
                    c in ' '..'/' -> state = S.EscIntermediate      // ESC ( B and the like: more bytes before the final one
                    c == '\u001B' -> {}                              // a fresh start
                    else -> state = S.Text                           // ESC 7, ESC =, ESC M: two characters
                }
                null
            }
            S.EscIntermediate -> { if (c !in ' '..'/') state = S.Text; null }
            S.Csi -> { if (c in '@'..'~') state = S.Text; null }
            S.Osc -> {
                if (c == '\u0007') state = S.Text else if (c == '\u001B') state = S.OscEsc
                null
            }
            S.OscEsc -> {
                state = when { c == '\\' -> S.Text; c == '\u0007' -> S.Text; c == '[' -> S.Csi; else -> S.Osc }
                null
            }
        }
    }

    /**
     * The preview of one terminal over its whole life: [feed] the bytes as they come, in any cuts, and read the lines back.
     * Used from one thread (the one the output arrives on).
     */
    class Stream {
        private val decoder = Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPLACE).onUnmappableCharacter(CodingErrorAction.REPLACE)
        private var carry = ByteArray(0)
        private val machine = Machine()
        private val finished = ArrayDeque<String>()
        private val open = StringBuilder()

        /** The lines now: the finished ones and, last, the one still being written; at most [MAX_LINES], none of them blank. */
        var lines: List<String> = emptyList()
            private set

        fun feed(bytes: ByteArray): List<String> {
            val input = ByteBuffer.wrap(if (carry.isEmpty()) bytes else carry + bytes)
            val chars = CharBuffer.allocate(input.remaining() + 1)
            decoder.decode(input, chars, false)       // stops before a character whose bytes are not all here yet
            carry = ByteArray(input.remaining()).also { input.get(it) }
            chars.flip()
            while (chars.hasRemaining()) {
                val c = machine.accept(chars.get()) ?: continue
                if (c == '\n' || c == '\r') endLine() else {
                    open.append(c)
                    if (open.length > MAX_LINE) open.delete(0, open.length - MAX_LINE)
                }
            }
            val partial = open.toString().trim()
            lines = (if (partial.isEmpty()) finished.toList() else finished + partial).takeLast(MAX_LINES)
            return lines
        }

        private fun endLine() {
            val line = open.toString().trim()
            open.setLength(0)
            if (line.isEmpty()) return
            finished.addLast(line)
            while (finished.size > MAX_LINES) finished.removeFirst()
        }
    }
}
