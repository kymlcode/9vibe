package cc.ninevibe.android.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import cc.ninevibe.conversation.ConversationHost
import cc.ninevibe.conversation.ConversationModel
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession

/** A conversation model with a counter a screen reads to redraw when the model changes. */
class ConversationState(val model: ConversationModel) {
    var tick by mutableIntStateOf(0)
        private set

    init { model.onChange = { tick++ } }
}

/** One [ComputerSession] as the conversation sees its computer. */
class SessionConversationHost(private val session: ComputerSession) : ConversationHost {
    override val isConnected: Boolean get() = session.phase == Phase.Connected
    override val liveConnection: HostConnection? get() = session.liveConnection
    override val ai = RemoteAI { session.liveConnection }
    override val computerId: String get() = session.computer.id
    override val computerName: String get() = session.computer.name

    override fun agentStatus(terminalId: String?) = session.agentStatus(terminalId)
    override fun summary(terminalId: String?): TerminalSession.Summary? = session.summary(terminalId)
    override fun inferredAgent(terminalId: String): String? =
        cc.ninevibe.conversation.AgentBrand.from(null, summary(terminalId)?.name).engineId

    override suspend fun transcript(terminalId: String, maxItems: Int, beforeIndex: Int?) = session.transcript(terminalId, maxItems, beforeIndex)
    override suspend fun setSessionMode(terminalId: String, mode: String) = session.setSessionMode(terminalId, mode)
    override fun applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: List<String>?) = session.applyLocalAgentUpdate(sessionId, agent, agentsUsed)
    override fun sendInput(text: String, terminalId: String) = session.sendInput(text, terminalId)
    override suspend fun attachFile(filename: String, mimeType: String, data: ByteArray, terminalId: String) = session.attachFile(filename, mimeType, data, terminalId)
    override suspend fun retry() = session.retryNow()
}
