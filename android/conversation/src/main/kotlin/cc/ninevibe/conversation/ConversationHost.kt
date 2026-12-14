package cc.ninevibe.conversation

import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession

/**
 * What a conversation needs from the app's session with a computer. The session outlives its connections: [liveConnection] is
 * another one after every reconnect. All members are called on the main thread.
 */
interface ConversationHost {
    val isConnected: Boolean
    val liveConnection: HostConnection?
    val ai: RemoteAI
    val computerId: String
    val computerName: String

    fun agentStatus(terminalId: String?): TerminalSession.AgentStatus?
    fun summary(terminalId: String?): TerminalSession.Summary?
    /** The agent of a terminal the host names none for, when the app can tell from something else (its title). */
    fun inferredAgent(terminalId: String): String? = null

    suspend fun transcript(terminalId: String, maxItems: Int, beforeIndex: Int?): TerminalSession.SessionTranscript
    suspend fun setSessionMode(terminalId: String, mode: String)
    fun applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: List<String>?)
    fun sendInput(text: String, terminalId: String)
    suspend fun attachFile(filename: String, mimeType: String, data: ByteArray, terminalId: String)
    /** Connects again now, for a person who asked for it. */
    suspend fun retry()
}

/** What differs between the apps. Pauses are in seconds. */
data class ConversationStyle(
    val timeline: Timeline,
    /** Reads again soon after the terminal printed something, not only at the next poll. */
    val followsTerminalOutput: Boolean,
    /** Pauses between two reads of a conversation that has no live events. */
    val afterSending: Double,
    val whileWorking: Double,
    val whileBlocked: Double,
    val whileConfirming: Double,
    val atRest: Double,
) {
    enum class Timeline {
        /** Reasoning and tools of a stretch of work as one work log, proposed plans as cards. */
        ActivityFeed,
        /** Only consecutive tool steps are folded. */
        ToolGroups,
    }

    companion object {
        val desktop = ConversationStyle(Timeline.ActivityFeed, true, 0.35, 0.75, 1.2, 0.8, 3.5)
        /** A mobile connection, where every read costs. */
        val phone = ConversationStyle(Timeline.ToolGroups, false, 0.45, 1.0, 1.6, 1.0, 5.0)
    }
}
