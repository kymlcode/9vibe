package cc.ninevibe.conversation

import cc.ninevibe.transport.Credentials
import cc.ninevibe.transport.DeviceIdentity
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.HostEndpoint
import cc.ninevibe.transport.HostError
import cc.ninevibe.transport.JsonMaps
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.WireSocket
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import java.net.URI

/** A [WireSocket] the test drives by hand; acks can be held back and released in any order. */
class ScriptedWire : WireSocket {
    override var onConnect: (() -> Unit)? = null
    override var onDisconnect: ((String) -> Unit)? = null
    override var onEvent: ((String, List<Any?>) -> Unit)? = null
    private val sent = mutableListOf<Pair<String, List<Any?>>>()
    var ackReply: ((String, List<Any?>) -> List<Any?>?)? = null
    var holdAcks = false
    private val held = mutableListOf<() -> Unit>()
    val heldAckCount: Int get() = held.size
    private val timers = mutableListOf<Pair<Long, () -> Unit>>()

    override fun connect(auth: Map<String, Any>) {}
    override fun disconnect() { onDisconnect?.invoke("io client disconnect") }
    override fun emit(event: String, items: List<Any?>) { sent += event to items }
    override fun emitWithAck(event: String, items: List<Any?>, timeoutMillis: Long, completion: (List<Any?>?) -> Unit) {
        sent += event to items
        val reply = ackReply?.invoke(event, items)
        if (holdAcks) held += { completion(reply) } else completion(reply)
    }
    override fun post(block: () -> Unit) = block()
    override fun postDelayed(delayMillis: Long, block: () -> Unit): () -> Unit {
        val t = delayMillis to block
        timers += t
        return { timers.remove(t) }
    }

    fun releaseHeldAcks(positions: List<Int>) {
        val picked = positions.sortedDescending().map { held.removeAt(it) }.reversed()
        picked.forEach { it() }
    }
    fun releaseAll() = releaseHeldAcks((0 until held.size).toList())

    fun up() = onConnect?.invoke()
    fun host(event: String, vararg items: Any?) = onEvent?.invoke(event, items.toList())
    fun drop(reason: String = "transport close") { onDisconnect?.invoke(reason) }
    fun deliver(event: String, payload: Any?) = host(event, JsonMaps.toJson(payload))
    /** The payloads sent under [event], oldest first. */
    fun emitted(event: String): List<List<Any?>> = sent.filter { it.first == event }.map { it.second }
    @Suppress("UNCHECKED_CAST")
    fun lastPayload(event: String): Map<String, Any?>? = JsonMaps.mapOf(emitted(event).lastOrNull()?.firstOrNull())
}

typealias Event = Map<String, Any?>

/** A computer whose connection can be exchanged, as the apps do after every reconnect. */
class FakeComputer(agent: String?) : ConversationHost {
    override val computerId = "computer-1"
    override val computerName = "Mac"
    override var liveConnection: HostConnection? = null
    var wire = ScriptedWire()
    override var isConnected = false
    val summaries = mutableMapOf("t" to TerminalSession.Summary("t", "Task", "/repo", agent, null))
    val typed = mutableListOf<String>()
    val attached = mutableListOf<String>()
    var answer: (String, Map<String, Any?>) -> Map<String, Any?>? = { _, _ -> mapOf("ok" to true, "success" to true) }
    override val ai = RemoteAI { liveConnection }

    suspend fun connect() = kotlinx.coroutines.coroutineScope {
        val w = ScriptedWire()
        wire = w
        w.ackReply = { event, items ->
            answer(event, JsonMaps.mapOf(items.firstOrNull()) ?: emptyMap())?.let { listOf(JsonMaps.toJson(it)) }
        }
        val connection = HostConnection(
            HostEndpoint(URI("http://10.0.0.2:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), w,
        )
        val open = async(start = CoroutineStart.UNDISPATCHED) { connection.open(2000) }
        w.up(); w.host("device:approved"); w.host("terminal:ready"); open.await()
        liveConnection = connection
        isConnected = true
    }

    fun drop() {
        isConnected = false
        wire.drop()
        liveConnection = null
    }

    override fun agentStatus(terminalId: String?): TerminalSession.AgentStatus? = null
    override fun summary(terminalId: String?): TerminalSession.Summary? = terminalId?.let { summaries[it] }
    override suspend fun transcript(terminalId: String, maxItems: Int, beforeIndex: Int?): TerminalSession.SessionTranscript {
        val c = liveConnection ?: throw HostError.NotAdmitted
        return TerminalSession.attach(terminalId, c).fetchTranscript(maxItems, beforeIndex)
    }
    override suspend fun setSessionMode(terminalId: String, mode: String) {
        val c = liveConnection ?: throw HostError.NotAdmitted
        TerminalSession.setSessionMode(c, terminalId, mode)
    }
    override fun applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: List<String>?) {
        summaries[sessionId]?.let { summaries[sessionId] = it.copy(agent = agent) }
    }
    override fun sendInput(text: String, terminalId: String) { typed += text }
    override suspend fun attachFile(filename: String, mimeType: String, data: ByteArray, terminalId: String) { attached += filename }
    override suspend fun retry() {}
}

/** A computer that is never connected: the events are given to the model directly. */
class OfflineComputer : ConversationHost {
    override val computerId = "computer-0"
    override val computerName = "Mac"
    /** Connected only to give transcripts: what the agent's own log says, read by polling. */
    override val isConnected: Boolean get() = transcript != null
    var transcript: TerminalSession.SessionTranscript? = null
    var agent = "claude-ui"
    override val liveConnection: HostConnection? = null
    override val ai = RemoteAI { null }
    override fun agentStatus(terminalId: String?): TerminalSession.AgentStatus? = null
    override fun summary(terminalId: String?) = TerminalSession.Summary("t", "Task", "/repo", agent, null)
    override suspend fun transcript(terminalId: String, maxItems: Int, beforeIndex: Int?): TerminalSession.SessionTranscript =
        transcript ?: throw HostError.NotAdmitted
    override suspend fun setSessionMode(terminalId: String, mode: String) {}
    override fun applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: List<String>?) {}
    override fun sendInput(text: String, terminalId: String) {}
    override suspend fun attachFile(filename: String, mimeType: String, data: ByteArray, terminalId: String) {}
    override suspend fun retry() {}
}

/**
 * Runs [block] on a single-threaded event loop, as the model runs on the main thread of the app: what the model launches runs
 * when the test waits ([until], [settle]), never in between.
 */
fun modelTest(block: suspend (CoroutineScope) -> Unit) = runBlocking {
    val job = SupervisorJob()
    val scope = CoroutineScope(coroutineContext.minusKey(Job) + job)
    try {
        block(scope)
    } finally {
        job.cancel()
    }
}

/** Lets what was launched run. */
suspend fun settle() { repeat(6) { yield() } }

suspend fun until(what: String, timeoutMillis: Long = 6000, check: () -> Boolean) {
    var waited = 0L
    while (!check() && waited < timeoutMillis) { delay(10); waited += 10 }
    org.junit.Assert.assertTrue(what, check())
}

fun event(seq: Int, name: String, data: Map<String, Any?> = emptyMap()): Event = mapOf("seq" to seq, "event" to name, "data" to data)

fun turn(n: Int): List<Event> = listOf(
    event(3 * n - 2, "user_message", mapOf("text" to "question $n")),
    event(3 * n - 1, "delta", mapOf("text" to "answer $n")),
    event(3 * n, "turn_complete"),
)

fun log(events: List<Event>, running: Boolean = false, hasMore: Boolean = false, epoch: Int = 1, permission: Map<String, Any?>? = null): Map<String, Any?> {
    val session = linkedMapOf<String, Any?>(
        "events" to events, "isTurnRunning" to running, "elapsedMs" to 5000, "hasMore" to hasMore,
        "fromSeq" to ((events.firstOrNull()?.get("seq") as? Int) ?: 0), "epoch" to epoch,
    )
    if (permission != null) session["activePermission"] = permission
    return mapOf("ok" to true, "engine" to "claude", "session" to session)
}
