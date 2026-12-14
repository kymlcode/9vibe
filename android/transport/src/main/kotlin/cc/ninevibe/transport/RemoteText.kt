package cc.ninevibe.transport

/** The start of a text file as it is shown (the iPhone's `RemoteFiles.TextPreview`). */
data class TextPreview(val text: String, val shownBytes: Int, val totalBytes: Int) {
    val isTruncated: Boolean get() = shownBytes < totalBytes

    /**
     * Some bytes were not valid UTF-8 and were shown as U+FFFD (a text that really contains that character cannot be told apart).
     * Such a text must not be saved back: the write would replace the original bytes by the replacement characters.
     */
    val isLossy: Boolean get() = text.indexOf('\uFFFD') >= 0
}

/** A piece of a long text, small enough for one text view. */
data class TextPiece(val text: String, val endsLine: Boolean)

object RemoteText {
    /**
     * The start of a downloaded file as text. Bytes that are not valid UTF-8 become U+FFFD instead of failing; a cut through the
     * middle of a character is moved back so the last character is not mangled. A file that is not text (a NUL byte, or many
     * replacement characters) is refused with [RemoteFiles.FileError.Binary], as `readText` does.
     */
    fun textPreview(data: ByteArray, limit: Int = RemoteFiles.TEXT_PREVIEW_LIMIT): TextPreview {
        var end = minOf(data.size, maxOf(limit, 0))
        if (end < data.size) end = completeCharacterEnd(data, end)
        val text = String(data, 0, end, Charsets.UTF_8)
        if (RemoteFiles.looksBinary(text)) throw RemoteFiles.FileError.Binary
        return TextPreview(text, end, data.size)
    }

    /** [end], or earlier when `data[0 until end]` stops inside a multi-byte character. */
    fun completeCharacterEnd(data: ByteArray, end: Int): Int {
        var i = end - 1
        val floor = maxOf(end - 4, 0)
        while (i >= floor) {
            val b = data[i].toInt() and 0xFF
            if (b and 0xC0 == 0x80) { i -= 1; continue }          // a continuation byte: look further back for its lead
            val need = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else 1
            return if (end - i >= need) end else i
        }
        return end                                                 // four continuation bytes in a row: invalid anyway
    }

    /**
     * Cuts [text] into pieces of at most [maxLines] lines AND at most [maxChars] characters each, so a lazy list never has to
     * lay out one huge text (half a megabyte on one line is one text otherwise). A line longer than [maxChars] is cut into
     * several pieces. Nothing is added or lost: concatenating every piece's text plus "\n" where `endsLine` is true gives
     * [text] back exactly. An empty text is one empty piece. Characters are counted as code points.
     */
    fun textPieces(text: String, maxLines: Int = 200, maxChars: Int = 8000): List<TextPiece> {
        require(maxLines >= 1 && maxChars >= 1)
        val out = ArrayList<TextPiece>()
        val current = StringBuilder()
        var currentLines = 0
        var currentChars = 0
        for (line in text.split('\n')) {
            val n = line.codePointCount(0, line.length)
            // The newline before this line is the one between pieces when it starts a new piece.
            if (currentLines > 0 && (currentLines >= maxLines || currentChars + 1 + n > maxChars)) {
                out += TextPiece(current.toString(), true)
                current.setLength(0); currentLines = 0; currentChars = 0
            }
            if (n > maxChars) {
                var rest = line
                var restCount = n
                while (restCount > maxChars) {
                    val cut = rest.offsetByCodePoints(0, maxChars)
                    out += TextPiece(rest.substring(0, cut), false)
                    rest = rest.substring(cut)
                    restCount -= maxChars
                }
                current.setLength(0); current.append(rest); currentLines = 1; currentChars = restCount
                continue
            }
            if (currentLines > 0) { current.append('\n'); currentChars += 1 }
            current.append(line)
            currentChars += n
            currentLines += 1
        }
        out += TextPiece(current.toString(), false)
        return out
    }
}
