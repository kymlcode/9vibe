package cc.ninevibe.conversation

/** The name and description at the top of a `SKILL.md`. */
object SkillFrontmatter {
    data class Parsed(val name: String, val description: String)

    /**
     * Parses top-level YAML frontmatter (`name`, `description`, including `|` / `>` multiline scalars) without letting
     * indented nested keys overwrite skill metadata.
     */
    fun parse(raw: String, fallbackName: String): Parsed {
        val content = raw.replace("\r\n", "\n").replace("\r", "\n")
        var name = fallbackName
        var desc = ""
        var bodyStart = 0
        val lines = content.split("\n")

        if (lines.firstOrNull()?.trim(' ', '\t') == "---") {
            var closing: Int? = null
            for (i in 1 until lines.size) {
                if (lines[i].trim(' ', '\t') == "---" || lines[i].trim(' ', '\t') == "...") { closing = i; break }
            }
            if (closing != null) {
                bodyStart = closing + 1
                var i = 1
                while (i < closing) {
                    val line = lines[i]
                    val topLevel = line.isNotEmpty() && !line.startsWith(" ") && !line.startsWith("\t")
                    if (topLevel) {
                        val nameRes = parseTopLevelScalar(lines, i, closing, "name")
                        if (nameRes != null) {
                            i = nameRes.second
                            if (nameRes.first.isNotEmpty()) name = nameRes.first
                            continue
                        }
                        val descRes = parseTopLevelScalar(lines, i, closing, "description")
                        if (descRes != null) {
                            i = descRes.second
                            if (descRes.first.isNotEmpty()) desc = descRes.first
                            continue
                        }
                    }
                    i += 1
                }
            }
        }

        if (desc.isEmpty()) {
            val paragraph = ArrayList<String>()
            for (rawLine in lines.drop(bodyStart)) {
                val trimmed = rawLine.trim(' ', '\t')
                if (trimmed.isEmpty()) { if (paragraph.isNotEmpty()) break else continue }
                if (trimmed.startsWith("#") || trimmed.startsWith("```")) { if (paragraph.isNotEmpty()) break else continue }
                paragraph.add(trimmed)
                if (paragraph.joinToString(" ").length >= 240) break
            }
            desc = paragraph.joinToString(" ")
        }
        return Parsed(name, desc)
    }

    /** The scalar for [key] on line [index] and the index of the next unread line, or null when the line is another key. */
    private fun parseTopLevelScalar(lines: List<String>, index: Int, endIdx: Int, key: String): Pair<String, Int>? {
        val line = lines[index]
        if (!line.lowercase().startsWith("$key:")) return null
        val afterColon = line.substring(key.length + 1).trim(' ', '\t')
        var i = index + 1

        if (afterColon.isEmpty() || afterColon in setOf("|", "|-", "|+", ">", ">-", ">+")) {
            val collected = ArrayList<String>()
            while (i < endIdx) {
                val next = lines[i]
                if (next.trim(' ', '\t').isEmpty()) { i += 1; continue }
                if (!next.startsWith(" ") && !next.startsWith("\t")) break
                collected.add(next.trim(' ', '\t'))
                i += 1
            }
            return collected.joinToString(" ").trim() to i
        }

        val parts = arrayListOf(afterColon)
        while (i < endIdx) {
            val next = lines[i]
            if (next.trim(' ', '\t').isEmpty()) break
            if (!next.startsWith(" ") && !next.startsWith("\t")) break
            parts.add(next.trim(' ', '\t'))
            i += 1
        }
        return unquote(parts.joinToString(" ")) to i
    }

    private fun unquote(s: String): String {
        val t = s.trim()
        if (t.length >= 2 && ((t.startsWith("\"") && t.endsWith("\"")) || (t.startsWith("'") && t.endsWith("'")))) return t.substring(1, t.length - 1)
        return t
    }
}
