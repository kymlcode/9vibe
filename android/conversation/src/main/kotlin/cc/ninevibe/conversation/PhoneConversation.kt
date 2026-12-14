package cc.ninevibe.conversation

import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.RemoteFiles
import kotlinx.coroutines.CancellationException

// What the phone adds to the conversation it shares with the other apps.

/** Which AI agent (if any) runs in a terminal, for the right icon (never an emoji). */
enum class AgentBrand(val engineId: String?, val displayName: String) {
    Claude("claude", "Claude Code"), Codex("codex", "Codex"), Antigravity("antigravity", "Antigravity"), OpenCode("opencode", "OpenCode"),
    Omp("omp", "Oh My Pi"), Pi("pi", "Pi"), Devin("devin", "Devin"), Hermes("hermes", "Hermes"), Cursor("cursor", "Cursor"),
    Grok("grok", "Grok"), Gemini("gemini", "Gemini"), Kimi("kimi", "Kimi"), Terminal(null, "Terminal");

    companion object {
        /** Infers the agent from the host's `agent` tag, falling back to OSC title prefixes when untagged. */
        fun from(agent: String?, title: String? = null): AgentBrand {
            val raw = agent?.trim()?.lowercase().orEmpty()
            if (raw.isNotEmpty()) {
                if (raw.startsWith("claude")) return Claude
                if (raw.startsWith("codex") || raw.startsWith("openai")) return Codex
                if (raw.startsWith("antigravity") || raw == "agy") return Antigravity
                if (raw.startsWith("opencode")) return OpenCode
                if (raw == "omp" || raw.startsWith("omp-") || raw.startsWith("oh-my-pi")) return Omp
                if (raw == "pi" || raw.startsWith("pi-")) return Pi
                if (raw.startsWith("devin")) return Devin
                if (raw.startsWith("hermes")) return Hermes
                if (raw.startsWith("cursor")) return Cursor
                if (raw.startsWith("grok") || raw == "xai") return Grok
                if (raw.startsWith("gemini")) return Gemini
                if (raw.startsWith("kimi") || raw.startsWith("moonshot")) return Kimi
            }
            if (title != null) {
                val trimmed = title.trim()
                if (trimmed.startsWith("✳") || trimmed.startsWith("✻") || trimmed.startsWith("✴")) return Claude
                val lower = trimmed.lowercase()
                if (lower == "claude" || lower.startsWith("claude ") || lower.startsWith("claude-")) return Claude
                if (lower == "codex" || lower.startsWith("codex ")) return Codex
                if (lower == "antigravity" || lower.startsWith("antigravity ") || lower == "agy") return Antigravity
                if (lower == "opencode" || lower.startsWith("opencode ")) return OpenCode
                if (lower == "omp" || lower.startsWith("omp ")) return Omp
                if (lower == "pi" || lower.startsWith("pi ")) return Pi
                if (lower == "devin" || lower.startsWith("devin ")) return Devin
                if (lower == "hermes" || lower.startsWith("hermes ")) return Hermes
                if (lower == "cursor" || lower.startsWith("cursor ")) return Cursor
                if (lower == "grok" || lower.startsWith("grok ")) return Grok
                if (lower == "gemini" || lower.startsWith("gemini ")) return Gemini
                if (lower == "kimi" || lower.startsWith("kimi ")) return Kimi
            }
            return Terminal
        }

        /** Strips leading dingbats/emoji that Claude Code sets in OSC titles, so no colour emoji is drawn next to the mascot. */
        fun cleanTitle(title: String, brand: AgentBrand): String =
            AgentKind.cleanTitle(title, if (brand == Claude) AgentKind.claude else null)

        /**
         * The unique non-shell AI providers that ACTUALLY sent conversation turns in a session, falling back to the current active
         * agent only when no conversed history exists yet.
         */
        fun resolveAll(agentsUsed: List<String>?, agent: String?, title: String? = null): List<AgentBrand> {
            val out = ArrayList<AgentBrand>()
            fun append(raw: String?) {
                val kind = from(raw, null)
                if (kind != Terminal && kind !in out) out.add(kind)
            }
            agentsUsed?.forEach { append(it) }
            if (out.isEmpty()) append(agent)
            if (out.isEmpty()) {
                val inferred = from(agent, title)
                if (inferred != Terminal) out.add(inferred)
            }
            return out
        }
    }
}

/** The agent as the phone's icons and menus know it. */
val ConversationModel.agentBrand: AgentBrand
    get() = AgentBrand.from(activeEngineOverride ?: summary?.agent ?: status?.tool, summary?.name)

/** `claude-opus-4-6` as "Claude Opus 4 6": the id read as words, for a model the host gave no label for. */
fun prettyModelName(id: String): String {
    val stripped = id.substringAfterLast('/')
    return stripped.replace("-", " ").split(" ").filter { it.isNotEmpty() }.joinToString(" ") { part ->
        val lower = part.lowercase()
        when {
            lower == "gpt" -> "GPT"
            lower == "o1" || lower == "o3" || lower == "o4" -> lower
            else -> part.substring(0, 1).uppercase() + part.substring(1)
        }
    }
}

/** Completed `@file` or `#skill` inline token inside the draft text. */
data class InlineMention(val kind: Kind, val value: String, val start: Int, val length: Int) {
    enum class Kind { File, Skill }

    val id: String get() = "${kind.name.lowercase()}:$start:$value"

    companion object {
        fun extract(text: String): List<InlineMention> {
            val len = text.length
            if (len < 2) return emptyList()
            val out = ArrayList<InlineMention>()
            var i = 0
            while (i < len) {
                val ch = text[i]
                val atStart = i == 0 || isBoundary(text[i - 1])
                if (atStart && (ch == '@' || ch == '#')) {
                    val kind = if (ch == '@') Kind.File else Kind.Skill
                    var end = i + 1
                    while (end < len && !isWhitespace(text[end])) end += 1
                    val tokenLen = end - i
                    if (tokenLen >= 2) {
                        val trimmed = trimTrailingPunctuation(text.substring(i + 1, i + tokenLen))
                        if (trimmed.isNotEmpty()) out.add(InlineMention(kind, trimmed, i, 1 + trimmed.length))
                    }
                    i = end
                } else {
                    i += 1
                }
            }
            return out
        }

        private fun isWhitespace(u: Char) = u == ' ' || u == '\t' || u == '\n' || u == '\r' || u == '　'
        private fun isBoundary(u: Char) = isWhitespace(u) || u == '(' || u == '[' || u == ',' || u == ':' || u == '，' || u == '。'
        private val trailing = setOf(',', ';', ':', ')', ']', '}', '，', '。', '；', '：', '）', '】')
        private fun trimTrailingPunctuation(s: String): String = s.trimEnd { it in trailing }
    }
}

/** CLI slash command catalog matching the desktop workbench's composer commands. */
data class SlashCommand(val id: String, val command: String, val description: String) {
    companion object {
        private fun c(id: String, description: String) = SlashCommand(id, "/$id", AppText.string(description))

        fun catalog(agent: AgentBrand): List<SlashCommand> = when (agent) {
            AgentBrand.Claude -> listOf(
                c("model", "Switch active model"), c("compact", "Compact conversation context"), c("clear", "Clear conversation history"),
                c("plan", "Switch to plan mode"), c("review", "Review recent code changes"), c("cost", "Show session token usage & cost"),
                c("status", "Show CLI session status"), c("doctor", "Check CLI installation & health"),
            )
            AgentBrand.Codex -> listOf(
                c("model", "Switch Codex model & reasoning effort"), c("compact", "Compact conversation context"), c("clear", "Start a fresh conversation"),
                c("review", "Review working tree diff"), c("plan", "Toggle planning mode"), c("status", "Show active session status"),
                c("doctor", "Check Codex environment"),
            )
            AgentBrand.Antigravity -> listOf(
                c("model", "Switch Antigravity model"), c("plan", "Plan changes before executing"), c("compact", "Compact conversation context"),
                c("clear", "Start a fresh conversation"), c("status", "Show active session status"), c("doctor", "Check Antigravity CLI health"),
            )
            AgentBrand.Terminal -> listOf(c("clear", "Clear conversation output"), c("status", "Show session status"))
            else -> listOf(
                c("model", "Switch active model"), c("compact", "Compact conversation context"), c("clear", "Start a fresh conversation"),
                c("status", "Show active session status"),
            )
        }
    }
}

/** A `SKILL.md` on the computer, found through [RemoteFiles]. */
data class RemoteSkill(val id: String, val name: String, val description: String, val source: Source, val path: String) {
    enum class Source {
        Project, Personal;

        val label: String get() = AppText.string(if (this == Project) "Project" else "Personal")
    }

    companion object {
        private fun join(dir: String, child: String) = (if (dir.endsWith("/")) dir else "$dir/") + child
        private fun standard(path: String) = if (path.length > 1) path.trimEnd('/') else path

        /** Looks through the skill folders of the project and of the person. */
        suspend fun scanRemote(files: RemoteFiles, workspaceRoot: String?): List<RemoteSkill> {
            val roots = ArrayList<Pair<String, Source>>()
            if (!workspaceRoot.isNullOrEmpty()) {
                val norm = standard(workspaceRoot)
                roots.add(join(norm, ".agents/skills") to Source.Project)
                roots.add(join(norm, ".claude/skills") to Source.Project)
            }
            val homeListing = try { files.list(null, false) } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            if (homeListing != null) {
                val home = standard(homeListing.path)
                roots.add(join(home, ".claude/skills") to Source.Personal)
                roots.add(join(home, ".agents/skills") to Source.Personal)
                roots.add(join(home, ".codex/skills") to Source.Personal)
            }
            val seen = HashSet<String>()
            val results = ArrayList<RemoteSkill>()
            for ((rootPath, source) in roots) {
                val listing = try { files.list(rootPath, false) } catch (e: CancellationException) { throw e } catch (_: Exception) { continue }
                val folders = listing.entries.filter { it.kind == RemoteFiles.Kind.Folder && !it.name.startsWith(".") }.take(60)
                for (folder in folders) {
                    val skillPath = join(folder.path, "SKILL.md")
                    val text = try { files.readText(skillPath) } catch (e: CancellationException) { throw e } catch (_: Exception) { continue }
                    val meta = SkillFrontmatter.parse(text.content, folder.name)
                    if (!seen.add(meta.name.lowercase())) continue
                    results.add(RemoteSkill("${source.name.lowercase()}:${meta.name}", meta.name, meta.description, source, skillPath))
                }
            }
            return results.sortedWith { a, b -> a.name.compareTo(b.name, ignoreCase = true) }
        }
    }
}
