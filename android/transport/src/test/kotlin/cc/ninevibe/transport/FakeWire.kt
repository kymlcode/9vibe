package cc.ninevibe.transport

/** A [WireSocket] the test drives by hand; everything runs on the test's thread. */
class FakeWire : WireSocket {
    override var onConnect: (() -> Unit)? = null
    override var onDisconnect: ((String) -> Unit)? = null
    override var onEvent: ((String, List<Any?>) -> Unit)? = null
    val auths = mutableListOf<Map<String, Any>>()
    val emitted = mutableListOf<Pair<String, List<Any?>>>()
    val acks = mutableListOf<Triple<String, List<Any?>, (List<Any?>?) -> Unit>>()
    var disconnects = 0
    /** Answers acks at once when it returns non-null (a scripted host); otherwise they wait in [acks]. */
    var ackReply: ((String, List<Any?>) -> List<Any?>?)? = null
    private var live = false
    private val acksSent = mutableListOf<Pair<String, List<Any?>>>()
    private val timers = mutableListOf<Pair<Long, () -> Unit>>()

    override fun connect(auth: Map<String, Any>) { auths += auth; live = true }
    /** Like the real wire: a teardown is reported as a disconnect. */
    override fun disconnect() { disconnects++; if (live) { live = false; onDisconnect?.invoke("io client disconnect") } }
    override fun emit(event: String, items: List<Any?>) { emitted += event to items }
    override fun emitWithAck(event: String, items: List<Any?>, timeoutMillis: Long, completion: (List<Any?>?) -> Unit) {
        acksSent += event to items
        ackReply?.invoke(event, items)?.let { return completion(it) }
        acks += Triple(event, items, completion)
        timers += timeoutMillis to { completion(null) }
    }
    override fun post(block: () -> Unit) = block()
    override fun postDelayed(delayMillis: Long, block: () -> Unit): () -> Unit {
        val t = delayMillis to block
        timers += t
        return { timers.remove(t) }
    }

    /** Fires every timer (as if a long time passed). */
    fun elapse() { val all = timers.toList(); timers.clear(); all.forEach { it.second() } }
    fun up() = onConnect?.invoke()
    fun host(event: String, vararg items: Any?) = onEvent?.invoke(event, items.toList())
    fun drop(reason: String = "transport close") { live = false; onDisconnect?.invoke(reason) }
    /** What was emitted under `event`, oldest first. */
    fun emitted(event: String) = emitted.filter { it.first == event }.map { it.second } + acksSent.filter { it.first == event }.map { it.second }
}
