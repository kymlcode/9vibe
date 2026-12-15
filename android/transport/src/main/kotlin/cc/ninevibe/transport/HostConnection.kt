package cc.ninevibe.transport

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONObject
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * One device's connection to one host: connect, prove the key, wait for the host's user, then carry events. The client
 * side of shared/protocol.md sections 4 and 6. One instance is one attempt; after a drop the owner makes a new one
 * (it knows about the app going to the background and about the network).
 *
 * Everything inside runs on the wire's callback thread; the public methods may be called from any thread.
 */
class HostConnection(
    endpoint: HostEndpoint,
    val identity: DeviceIdentity,
    private val credentials: Credentials,
    private val wire: WireSocket = SocketIoWire(endpoint),
) {
    sealed class State {
        object Idle : State() { override fun toString() = "Idle" }
        object Connecting : State() { override fun toString() = "Connecting" }
        /** Key proven; the host's user has not allowed this device yet. */
        object AwaitingHostApproval : State() { override fun toString() = "AwaitingHostApproval" }
        object Admitted : State() { override fun toString() = "Admitted" }
        data class Rejected(val reason: RejectReason) : State()
        data class Closed(val reason: String) : State()
    }

    @Volatile var state: State = State.Idle
        private set
    /** Called on the wire thread whenever [state] changes. */
    var onStateChange: ((State) -> Unit)? = null
    /** First pairing only: the long-term TAIL the host hands over. Store it with the pinned key. */
    var onKeyIssued: ((String) -> Unit)? = null
    /** Failures of the socket library, for the log. */
    var onWireError: ((List<Any?>) -> Unit)? = null
    /** The latest `serverInfo` of the host (sent during the handshake and again when it changes); null until one came. */
    @Volatile var lastServerInfo: HostServerInfo? = null
        private set

    private val listeners = mutableMapOf<String, MutableMap<Long, (List<Any?>) -> Unit>>()
    private val closeListeners = mutableMapOf<Long, (String) -> Unit>()
    private val ids = java.util.concurrent.atomic.AtomicLong()
    private var closeAnnounced = false
    private var sawApproved = false
    private var sawTerminalReady = false
    private var opening: CompletableDeferred<Unit>? = null
    /** The open() that connected this instance; only its cancellation may close. */
    private var started: CompletableDeferred<Unit>? = null
    private var cancelOpenTimer: (() -> Unit)? = null
    /** Requests waiting for an answer; failed at once when the link goes, instead of at their own timeout. */
    private val pending = mutableMapOf<Long, (String) -> Unit>()

    init {
        wire.onConnect = ::wireConnected
        wire.onDisconnect = ::wireDisconnected
        wire.onEvent = ::wireEvent
    }

    private fun set(newState: State) {
        if (newState == state) return
        state = newState
        onStateChange?.invoke(newState)
    }

    /**
     * Connects and returns once the host admits this device; throws [HostError] if the host refuses, the link drops or
     * `timeoutMillis` passes. While the host's user decides, [state] is [State.AwaitingHostApproval].
     */
    suspend fun open(timeoutMillis: Long = 120_000) {
        val done = CompletableDeferred<Unit>()
        onWire {
            if (state != State.Idle) { done.completeExceptionally(HostError.NotAdmitted); return@onWire }
            set(State.Connecting)
            started = done
            opening = done
            cancelOpenTimer = wire.postDelayed(timeoutMillis) { finishOpen(HostError.Timeout) }
            wire.connect(credentials.handshakeAuth(identity))
        }
        try { done.await() } catch (e: kotlinx.coroutines.CancellationException) {
            // Posted after the block above, so `started` is settled: only the open that started tears down.
            onWire { if (started === done) close() }
            throw e
        }
    }

    fun close() = onWire {
        when (state) { is State.Closed, is State.Rejected -> {} else -> set(State.Closed("closed by client")) }
        // Our reason first: tearing the socket down fires the disconnect callback, which would otherwise win.
        failPending("closed by client")
        announceClosed("closed by client")
        finishOpen(HostError.ConnectionLost("closed by client"))
        wire.disconnect()
    }

    private fun onWire(block: () -> Unit) = wire.post(block)

    /** Runs `block` on the wire thread after `delayMillis`; the result cancels it. */
    fun postLater(delayMillis: Long, block: () -> Unit): () -> Unit = wire.postDelayed(delayMillis, block)

    /** Runs `block` on the wire thread, where every event handler runs. */
    fun post(block: () -> Unit) = wire.post(block)

    /** Runs `block` on the wire thread and returns its result. */
    suspend fun <T> onWireThread(block: () -> T): T = suspendCancellableCoroutine { c ->
        wire.post { val r = runCatching(block); if (c.isActive) r.fold({ c.resume(it) }, { c.resumeWithException(it) }) }
    }

    private fun finishOpen(error: Throwable?) {
        cancelOpenTimer?.invoke(); cancelOpenTimer = null
        val d = opening ?: return
        opening = null
        if (error == null) d.complete(Unit) else {
            if (state != State.Admitted) wire.disconnect()      // no half-open socket behind a failed open
            d.completeExceptionally(error)
        }
    }

    private fun failPending(reason: String) {
        val all = pending.values.toList()
        pending.clear()
        all.forEach { it(reason) }
    }

    private fun announceClosed(reason: String) {
        if (closeAnnounced) return
        closeAnnounced = true
        val all = closeListeners.values.toList()
        closeListeners.clear()
        all.forEach { it(reason) }
    }

    // wire callbacks

    private fun wireConnected() {
        // Verified order against the live host: capabilities first (so output comes as bytes), then ready.
        wire.emit("caps", listOf(mapOf("binOut" to true)))
        wire.emit("device:clientReady", emptyList())
    }

    private fun wireDisconnected(reason: String) {
        val why = reason.ifEmpty { "disconnected" }
        when (state) { is State.Rejected, is State.Closed -> {} else -> set(State.Closed(why)) }
        finishOpen(HostError.ConnectionLost(reason))
        failPending(why)
        announceClosed(why)
    }

    private fun wireEvent(name: String, items: List<Any?>) {
        when (name) {
            "device:pendingApproval" -> if (state == State.Connecting) set(State.AwaitingHostApproval)
            "device:approved" -> { sawApproved = true; checkAdmitted() }
            "terminal:ready" -> { sawTerminalReady = true; checkAdmitted() }
            "device:tailRejected" -> reject(RejectReason.of((items.firstOrNull() as? JSONObject)?.opt("reason") as? String))
            "device:rejected" -> reject(RejectReason.DeviceRejected)
            "device:keyIssued" -> ((items.firstOrNull() as? JSONObject)?.opt("tail") as? String)?.let { onKeyIssued?.invoke(it) }
            "serverInfo" -> HostServerInfo.parse(items)?.let { lastServerInfo = it }
            "wire:error" -> onWireError?.invoke(items)
        }
        listeners[name]?.values?.toList()?.forEach { it(items) }
    }

    private fun checkAdmitted() {
        // terminal:ready and device:approved come in either order; both are needed.
        if (!sawApproved || !sawTerminalReady || (state != State.Connecting && state != State.AwaitingHostApproval)) return
        set(State.Admitted)
        finishOpen(null)
    }

    private fun reject(reason: RejectReason) {
        set(State.Rejected(reason))
        finishOpen(HostError.Rejected(reason))
    }

    // events

    fun interface Subscription { fun cancel() }

    /** Listens for a host event; the handler runs on the wire thread, in arrival order. */
    fun on(event: String, handler: (List<Any?>) -> Unit): Subscription {
        val id = ids.getAndIncrement()
        onWire { listeners.getOrPut(event) { mutableMapOf() }[id] = handler }
        return Subscription { onWire { listeners[event]?.remove(id) } }
    }

    /** Told once when the connection goes away. Not called if it is already gone: check [state]. */
    fun onClosed(handler: (String) -> Unit): Subscription {
        val id = ids.getAndIncrement()
        onWire { if (!closeAnnounced) closeListeners[id] = handler }
        return Subscription { onWire { closeListeners.remove(id) } }
    }

    /** Fire and forget. Only while admitted. */
    fun send(event: String, payload: Any? = null) {
        if (state != State.Admitted) throw HostError.NotAdmitted
        onWire { wire.emit(event, if (payload == null) emptyList() else listOf(payload)) }
    }

    /** Sends at once and hands over the host's first ack argument later on the wire thread (null on timeout or drop). */
    fun requestAsync(event: String, payload: Any? = null, timeoutMillis: Long = 5_000, onReply: (Any?) -> Unit) {
        if (state != State.Admitted) throw HostError.NotAdmitted
        onWire {
            val id = ids.getAndIncrement()
            var done = false
            fun finish(reply: Any?) { if (done) return; done = true; pending.remove(id); onReply(reply) }
            pending[id] = { finish(null) }
            wire.emitWithAck(event, if (payload == null) emptyList() else listOf(payload), timeoutMillis) { reply ->
                finish(reply?.let { it.firstOrNull() ?: JSONObject.NULL })
            }
        }
    }

    /** Sends and waits for the host's acknowledgement (its first argument; `JSONObject.NULL` for an empty ack). */
    suspend fun request(event: String, payload: Any? = null, timeoutMillis: Long = 10_000): Any {
        if (state != State.Admitted) throw HostError.NotAdmitted
        return suspendCancellableCoroutine { c ->
            onWire {
                val id = ids.getAndIncrement()
                var done = false
                fun finish(result: Result<Any>) {
                    if (done) return
                    done = true
                    pending.remove(id)
                    if (c.isActive) result.fold({ c.resume(it) }, { c.resumeWithException(it) })
                }
                pending[id] = { reason -> finish(Result.failure(HostError.ConnectionLost(reason))) }
                wire.emitWithAck(event, if (payload == null) emptyList() else listOf(payload), timeoutMillis) { reply ->
                    finish(if (reply == null) Result.failure(HostError.Timeout) else Result.success(reply.firstOrNull() ?: JSONObject.NULL))
                }
            }
        }
    }

    /** Requests waiting right now; for tests. */
    internal val pendingRequestCount: Int get() = pending.size

    /** Handlers registered right now (events and close notifications). For tests: a finished transfer must leave none. */
    internal val listenerCount: Int get() = listeners.values.sumOf { it.size } + closeListeners.size

    private val abandonedOrder = ArrayDeque<Long>()
    private val abandoned = HashSet<Long>()

    /**
     * Download ids this connection told the host to stop (bounded). Frames for them can still be in flight and must not be
     * mistaken for the next download's. Read and written on the wire thread.
     */
    val abandonedDownloadIds: Set<Long> get() = abandoned

    fun noteAbandoned(downloadId: Long) {
        if (!abandoned.add(downloadId)) return
        abandonedOrder.addLast(downloadId)
        if (abandonedOrder.size > 64) abandoned.remove(abandonedOrder.removeFirst())
    }
}
