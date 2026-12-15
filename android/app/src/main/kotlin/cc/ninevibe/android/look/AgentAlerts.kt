package cc.ninevibe.android.look

import androidx.compose.runtime.mutableStateListOf
import cc.ninevibe.transport.TerminalSession.AgentStatus.State

/** When a change of an agent's state is worth a notification: the iPhone's `AgentNotificationPolicy`. */
class AgentNotificationPolicy(val notifyOnDone: Boolean = true, val notifyOnBlocked: Boolean = true) {
    /** True only for a new move into `done` or `blocked`, and not while the person looks at that very terminal. */
    fun shouldNotify(previous: State?, next: State, isViewingSameTerminal: Boolean): Boolean {
        if (isViewingSameTerminal) return false
        if (previous == next) return false
        return when (next) {
            State.Done -> notifyOnDone
            State.Blocked -> notifyOnBlocked
            State.Idle, State.Working, State.Sleep -> false
        }
    }

    companion object {
        /** One notification per terminal, so a new one replaces the old and seeing the terminal can take it away. */
        fun identifier(computerId: String, terminalId: String) = "9vibe.agent.$computerId.$terminalId"
    }
}

/** One finished turn or one question of an agent, kept for the list in Settings. */
data class AgentAlertRecord(
    val id: String = java.util.UUID.randomUUID().toString(),
    val computerId: String,
    val computerName: String,
    val terminalId: String,
    val terminalTitle: String,
    val agent: String?,
    val state: State,
    val message: String?,
    val timestampMs: Long,
)

/** The words of a notification, in the app's language. */
interface AlertTexts {
    fun neededInput(terminalTitle: String): String
    fun taskCompleted(terminalTitle: String): String
    fun waitingForConfirmation(agent: String, computer: String): String
    fun finishedItsTurn(agent: String, computer: String): String
    fun genericAgent(): String
}

/** What one notification says and how loudly. */
data class AlertContent(val identifier: String, val title: String, val body: String, val subtitle: String, val blocked: Boolean, val playSound: Boolean)

/** The recent alerts list and the notification text: the iPhone's `AgentNotificationManager` without the system calls. */
class AgentAlertFeed {
    val recent = mutableStateListOf<AgentAlertRecord>()

    /** Adds `record` at the top, unless it repeats the newest within two seconds. Returns whether it was added. */
    fun append(record: AgentAlertRecord): Boolean {
        val latest = recent.firstOrNull()
        if (latest != null && latest.computerId == record.computerId && latest.terminalId == record.terminalId &&
            latest.state == record.state && kotlin.math.abs(record.timestampMs - latest.timestampMs) < COALESCE_MS) return false
        recent.add(0, record)
        while (recent.size > MAX_RECENT) recent.removeAt(recent.size - 1)
        return true
    }

    fun clear() = recent.clear()

    companion object {
        const val MAX_RECENT = 30
        const val COALESCE_MS = 2_000L

        /** The name an agent is shown under in a notification. */
        fun agentDisplayName(raw: String?, texts: AlertTexts): String {
            val lower = raw?.trim()?.lowercase().orEmpty()
            if (lower.isEmpty()) return texts.genericAgent()
            return when {
                lower.startsWith("claude") -> "Claude Code"
                lower.startsWith("codex") || lower.startsWith("openai") -> "Codex"
                lower.startsWith("antigravity") || lower == "agy" -> "Antigravity"
                lower.startsWith("opencode") -> "OpenCode"
                else -> raw!!
            }
        }

        fun content(record: AgentAlertRecord, playSound: Boolean, texts: AlertTexts): AlertContent {
            val agentLabel = agentDisplayName(record.agent, texts)
            val blocked = record.state == State.Blocked
            val said = record.message?.trim().orEmpty()
            val title = if (blocked) texts.neededInput(record.terminalTitle) else texts.taskCompleted(record.terminalTitle)
            val body = when {
                said.isNotEmpty() -> record.message!!
                blocked -> texts.waitingForConfirmation(agentLabel, record.computerName)
                else -> texts.finishedItsTurn(agentLabel, record.computerName)
            }
            return AlertContent(AgentNotificationPolicy.identifier(record.computerId, record.terminalId), title, body, record.computerName, blocked, playSound)
        }

        /** "Just now", minutes, hours, or the date: the age of an alert in the list. */
        fun relativeTime(thenMs: Long, nowMs: Long, justNow: String): String {
            val seconds = maxOf(0L, (nowMs - thenMs) / 1000)
            if (seconds < 60) return justNow
            if (seconds < 3600) return "${seconds / 60}m"
            if (seconds < 86400) return "${seconds / 3600}h"
            return java.text.SimpleDateFormat("MM/dd HH:mm", java.util.Locale.getDefault()).format(java.util.Date(thenMs))
        }
    }
}
