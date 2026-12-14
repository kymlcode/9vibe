package cc.ninevibe.conversation

/** The agent CLIs the workbench can start inside a terminal, and how their approval prompts are answered. */
data class AgentKind(
    val id: String,
    val displayName: String,
    /** What is typed into a fresh shell to start it; null for a plain shell. */
    val command: String?,
) {
    /** A selectable model option for the composer model picker. */
    data class ModelOption(
        val id: String,
        val displayName: String,
        val badge: String? = null,
        /** Command typed into the running TUI to switch to this model (e.g. `/model claude-opus-4-6`). */
        val switchCommand: String,
    )

    /** Reasoning / thinking effort level shown in the composer bar. */
    enum class ReasoningEffort(val raw: String, val title: String) {
        Low("low", "Low"), Medium("medium", "Medium"), High("high", "High"), XHigh("xhigh", "XHigh"), Max("max", "Max"),
    }

    /** Curated models per agent CLI. */
    val models: List<ModelOption>
        get() = when (id) {
            "claude" -> listOf(
                ModelOption("claude-opus-5-5", "Claude Opus 5.5", "Flagship", "/model claude-opus-5-5"),
                ModelOption("claude-sonnet-5-5", "Claude Sonnet 5.5", "Balanced", "/model claude-sonnet-5-5"),
                ModelOption("claude-fable-5-2", "Claude Fable 5.2", "Reasoning", "/model claude-fable-5-2"),
                ModelOption("claude-haiku-5-5", "Claude Haiku 5.5", "Fast", "/model claude-haiku-5-5"),
                ModelOption("default", "Default", null, "/model default"),
            )
            "codex" -> listOf(
                ModelOption("gpt-5.4", "GPT-5.4", "Flagship", "/model gpt-5.4"),
                ModelOption("gpt-5.3-codex", "GPT-5.3 Codex", "Coding", "/model gpt-5.3-codex"),
                ModelOption("gpt-5.4-mini", "GPT-5.4 Mini", "Fast", "/model gpt-5.4-mini"),
                ModelOption("o3", "o3", "Reasoning", "/model o3"),
            )
            "antigravity" -> listOf(
                ModelOption("claude-opus-4-6", "Claude Opus 4.6", "Flagship", "/model claude-opus-4-6"),
                ModelOption("gemini-2.5-pro", "Gemini 2.5 Pro", "Google", "/model gemini-2.5-pro"),
                ModelOption("claude-sonnet-4-6", "Claude Sonnet 4.6", "Balanced", "/model claude-sonnet-4-6"),
                ModelOption("gpt-5.4", "GPT-5.4", "OpenAI", "/model gpt-5.4"),
            )
            "gemini" -> listOf(
                ModelOption("gemini-2.5-pro", "Gemini 2.5 Pro", "Flagship", "/model gemini-2.5-pro"),
                ModelOption("gemini-2.5-flash", "Gemini 2.5 Flash", "Fast", "/model gemini-2.5-flash"),
            )
            "cursor" -> listOf(
                ModelOption("claude-4.6-opus", "Claude Opus 4.6", "Flagship", "/model claude-4.6-opus"),
                ModelOption("claude-4.6-sonnet", "Claude Sonnet 4.6", "Balanced", "/model claude-4.6-sonnet"),
                ModelOption("gpt-5.4", "GPT-5.4", "OpenAI", "/model gpt-5.4"),
                ModelOption("auto", "Auto", null, "/model auto"),
            )
            "opencode" -> listOf(
                ModelOption("claude-opus-4-6", "Claude Opus 4.6", null, "/models"),
                ModelOption("gpt-5.4", "GPT-5.4", null, "/models"),
                ModelOption("gemini-2.5-pro", "Gemini 2.5 Pro", null, "/models"),
            )
            "kimi" -> listOf(
                ModelOption("kimi-k2", "Kimi K2", "Flagship", "/model kimi-k2"),
                ModelOption("kimi-k2-thinking", "Kimi K2 Thinking", "Reasoning", "/model kimi-k2-thinking"),
            )
            "grok" -> listOf(
                ModelOption("grok-4", "Grok 4", "Flagship", "/model grok-4"),
                ModelOption("grok-3-mini", "Grok 3 Mini", "Fast", "/model grok-3-mini"),
            )
            else -> emptyList()
        }

    companion object {
        val shell = AgentKind("shell", "Shell", null)
        val claude = AgentKind("claude", "Claude Code", "claude")
        val codex = AgentKind("codex", "Codex", "codex")
        val antigravity = AgentKind("antigravity", "Antigravity", "agy")
        val gemini = AgentKind("gemini", "Gemini CLI", "gemini")
        val opencode = AgentKind("opencode", "OpenCode", "opencode")
        val cursor = AgentKind("cursor", "Cursor Agent", "cursor-agent")
        val kimi = AgentKind("kimi", "Kimi Code", "kimi")
        val grok = AgentKind("grok", "Grok CLI", "grok")
        val omp = AgentKind("omp", "OMP", "omp")
        val pi = AgentKind("pi", "Pi", "pi")
        val devin = AgentKind("devin", "Devin", "devin")
        val hermes = AgentKind("hermes", "Hermes", "hermes")

        val all: List<AgentKind> = listOf(claude, codex, antigravity, gemini, opencode, cursor, kimi, grok, omp, pi, devin, hermes, shell)

        /** Maps what the host reports (`agent` on a session, `tool` on a status, or `foregroundProcess`) to a known agent. */
        fun resolve(raw: String?): AgentKind? {
            val trimmed = raw?.lowercase()?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val base = trimmed.substringAfterLast('/')
            var normalized = if (base.endsWith("-ui")) base.dropLast(3) else base
            if (normalized.endsWith(".exe")) normalized = normalized.dropLast(4)
            return when (normalized) {
                "claude", "claude-code", "claudecode" -> claude
                "codex" -> codex
                "antigravity", "agy" -> antigravity
                "gemini", "gemini-cli" -> gemini
                "opencode" -> opencode
                "cursor", "cursor-agent" -> cursor
                "kimi", "kimi-code" -> kimi
                "grok" -> grok
                "omp" -> omp
                "pi" -> pi
                "devin" -> devin
                "hermes" -> hermes
                "shell", "zsh", "bash", "sh", "fish", "login" -> shell
                else -> all.firstOrNull { it.id == normalized }
            }
        }

        /**
         * The unique non-shell AI providers that ACTUALLY sent conversation turns in a session, falling back to the current
         * active agent or foreground process only when no conversed history exists yet.
         */
        fun resolveAll(agentsUsed: List<String>?, agent: String? = null, foregroundProcess: String? = null): List<AgentKind> {
            val out = ArrayList<AgentKind>()
            val seen = HashSet<String>()
            fun append(raw: String?) {
                val kind = resolve(raw) ?: return
                if (kind == shell) return
                if (seen.add(kind.id)) out.add(kind)
            }
            agentsUsed?.forEach { append(it) }
            // Merely switching to another provider without sending a message must NOT stack its logo.
            if (out.isEmpty()) {
                append(agent)
                if (out.isEmpty()) append(foregroundProcess)
            }
            return out
        }

        private val claudeStrip: Set<Int> = setOf(
            0x2733, 0x273B, 0x2734, 0x1F916, 0xFE0F, 0xFE0E,
            0x2802, 0x2810, 0x2808, 0x2820, 0x2804, 0x2801,
            0x2809, 0x280B, 0x2819, 0x2839, 0x2838, 0x283C,
            0x2834, 0x2826, 0x2827, 0x2807, 0x280F,
        )

        /** Strips leading dingbats/braille spinners that Claude Code puts in OSC titles. */
        fun cleanTitle(title: String, agent: AgentKind?): String {
            val trimmed = title.trim()
            if (agent != claude) return trimmed
            var i = 0
            while (i < trimmed.length) {
                val cp = trimmed.codePointAt(i)
                if (cp !in claudeStrip) break
                i += Character.charCount(cp)
            }
            if (i == 0) return trimmed
            val cleaned = trimmed.substring(i).trim()
            return if (cleaned.isEmpty()) trimmed else cleaned
        }
    }
}

/** Answering an agent's permission prompt (the TUI shows a numbered menu) with the keystroke that menu expects. */
enum class ApprovalDecision { AllowOnce, AllowAlways, Deny }

object ApprovalKeys {
    /** The bytes to type for a decision, or null when this agent has no such option (the UI hides that button). */
    fun keys(decision: ApprovalDecision, agent: AgentKind?): String? = when (decision) {
        ApprovalDecision.Deny -> "\u001b"   // Esc cancels every agent's permission menu
        ApprovalDecision.AllowOnce -> when (agent?.id) {
            "codex" -> "y"
            "claude", "antigravity", "gemini", "kimi" -> "1"
            else -> "\r"                    // the highlighted (first) option
        }
        ApprovalDecision.AllowAlways -> when (agent?.id) {
            "codex" -> "a"
            "claude", "antigravity", "gemini", "kimi" -> "2"
            else -> null
        }
    }

    /** Interrupting a running turn: agents stop on Esc, a plain shell needs Ctrl-C. */
    fun interrupt(agent: AgentKind?): String = if (agent == null || agent == AgentKind.shell) "\u0003" else "\u001b"
}
