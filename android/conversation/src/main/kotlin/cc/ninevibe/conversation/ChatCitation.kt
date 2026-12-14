package cc.ninevibe.conversation

import java.util.UUID

/** One quoted passage from a message, with an optional note of the person who quotes it. */
data class ChatCitation(
    val id: String = UUID.randomUUID().toString(),
    val entryID: String,
    /** Where the passage is in its message, for an app that marks it there. */
    val blockIndex: Int = 0,
    val quotedText: String,
    val prefixContext: String = "",
    val suffixContext: String = "",
    val rangeLocation: Int = 0,
    val rangeLength: Int = 0,
    val comment: String = "",
) {
    /** Short label for the chip in the composer. */
    fun chipLabel(quoteLimit: Int = 44, commentLimit: Int = 40): String {
        val quote = "“${short(quotedText, quoteLimit)}”"
        val note = short(comment, commentLimit)
        return if (note.isEmpty()) quote else "$note · $quote"
    }

    companion object {
        private val whitespace = Regex("\\s+")

        private fun short(text: String, limit: Int): String {
            val flat = text.replace(whitespace, " ").trim()
            val chars = flat.codePointCount(0, flat.length)
            return if (chars > limit) flat.substring(0, flat.offsetByCodePoints(0, limit)) + "…" else flat
        }

        /** The citations and the text of the composer as one prompt any agent understands. */
        fun composePrompt(citations: List<ChatCitation>, body: String): String {
            if (citations.isEmpty()) return body
            val sections = citations.mapIndexed { index, citation ->
                val header = if (citations.size > 1) "[Citation ${index + 1}]" else "[Citation]"
                val quote = citation.quotedText.split(Regex("\\r\\n|\\n|\\r")).joinToString("\n") { "> $it" }
                val note = citation.comment.trim()
                if (note.isEmpty()) "$header\n$quote" else "$header\n$quote\nNote: $note"
            }.toMutableList()
            val trimmedBody = body.trim()
            if (trimmedBody.isNotEmpty()) sections.add(trimmedBody)
            return sections.joinToString("\n\n")
        }
    }
}
