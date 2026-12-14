package cc.ninevibe.transport

import io.socket.client.Ack
import io.socket.client.IO
import io.socket.client.Socket
import io.socket.engineio.client.transports.WebSocket
import io.socket.thread.EventThread
import io.socket.client.Manager
import org.json.JSONObject

/**
 * The Socket.IO connection under a [HostConnection]. All callbacks arrive on one thread ([post] runs a block there), so
 * the connection's state needs no lock. Everything the host sends is handed over as received: `JSONObject`,
 * `JSONArray`, `String`, numbers, `Boolean`, `ByteArray`, `JSONObject.NULL`.
 */
interface WireSocket {
    var onConnect: (() -> Unit)?
    var onDisconnect: ((String) -> Unit)?
    var onEvent: ((String, List<Any?>) -> Unit)?
    fun connect(auth: Map<String, Any>)
    fun disconnect()
    fun emit(event: String, items: List<Any?>)
    /** `completion(null)` when no answer came within `timeoutMillis`. */
    fun emitWithAck(event: String, items: List<Any?>, timeoutMillis: Long, completion: (List<Any?>?) -> Unit)
    /** Runs `block` on the callback thread. */
    fun post(block: () -> Unit)
    /** Runs `block` on the callback thread after `delayMillis`; the returned function cancels it. */
    fun postDelayed(delayMillis: Long, block: () -> Unit): () -> Unit
}

/** [WireSocket] on socket.io-client-java (Socket.IO v4): WebSocket only, no reconnection of its own (the app decides). */
class SocketIoWire(private val endpoint: HostEndpoint) : WireSocket {
    override var onConnect: (() -> Unit)? = null
    override var onDisconnect: ((String) -> Unit)? = null
    override var onEvent: ((String, List<Any?>) -> Unit)? = null
    private var socket: Socket? = null

    private companion object {
        /** One timer thread for every connection; a cancelled timer leaves the queue at once. */
        val timer = java.util.concurrent.ScheduledThreadPoolExecutor(1) { r -> Thread(r, "vibe-wire-timer").apply { isDaemon = true } }
            .apply { removeOnCancelPolicy = true }
    }

    override fun connect(auth: Map<String, Any>) {
        // Origin as the iOS socket library sends it (`ws://host:port`, shared/protocol.md 11c2): without one, a loopback
        // client presenting the host's own key is taken for the host's local workspace (host/transport/server.js).
        val options = IO.Options.builder()
            .setPath(endpoint.path)
            .setTransports(arrayOf(WebSocket.NAME))
            .setReconnection(false)
            .setForceNew(true)
            .setExtraHeaders((mapOf("Origin" to endpoint.origin) + endpoint.extraHeaders).mapValues { listOf(it.value) })
            .build()
        // The library types `auth` as Map<String, String>, but sends it through JSONObject, which takes nested maps
        // (the sealed tail is an object). Erased generics make the cast safe at run time.
        @Suppress("UNCHECKED_CAST")
        options.auth = auth as Map<String, String>
        val s = IO.socket(endpoint.url, options)
        socket = s
        s.on(Socket.EVENT_CONNECT) { onConnect?.invoke() }
        s.on(Socket.EVENT_DISCONNECT) { args -> onDisconnect?.invoke(args.firstOrNull()?.toString() ?: "") }
        s.on(Socket.EVENT_CONNECT_ERROR) { args ->
            val detail = (args.firstOrNull() as? Exception)?.message ?: args.firstOrNull()?.toString() ?: "connect error"
            onEvent?.invoke("wire:error", listOf(detail))
            onDisconnect?.invoke(detail)
        }
        s.onAnyIncoming { args ->
            val name = args.firstOrNull() as? String ?: return@onAnyIncoming
            onEvent?.invoke(name, args.drop(1))
        }
        s.connect()
    }

    override fun disconnect() {
        val s = socket ?: return
        socket = null
        s.off(); s.disconnect(); s.io().off(Manager.EVENT_CLOSE)
        // off() removed our listeners, so the library's own "io client disconnect" reaches nobody: tell the owner here,
        // after the current wire-thread task, as the library would.
        val told = onDisconnect
        EventThread.nextTick { told?.invoke("io client disconnect") }
    }

    override fun emit(event: String, items: List<Any?>) {
        socket?.emit(event, *items.map(::toWire).toTypedArray())
    }

    override fun emitWithAck(event: String, items: List<Any?>, timeoutMillis: Long, completion: (List<Any?>?) -> Unit) {
        val s = socket ?: return post { completion(null) }
        var done = false
        val cancel = postDelayed(timeoutMillis) { if (!done) { done = true; completion(null) } }
        s.emit(event, items.map(::toWire).toTypedArray(), Ack { reply ->
            post { if (!done) { done = true; cancel(); completion(reply.toList()) } }
        })
    }

    override fun post(block: () -> Unit) = EventThread.exec(block)

    override fun postDelayed(delayMillis: Long, block: () -> Unit): () -> Unit {
        val f = timer.schedule({ EventThread.exec(block) }, delayMillis, java.util.concurrent.TimeUnit.MILLISECONDS)
        return { f.cancel(false) }
    }

    /** Maps and lists become JSON objects and arrays; bytes stay bytes (sent as binary attachments). */
    private fun toWire(value: Any?): Any? = when (value) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject().also { o -> value.forEach { (k, v) -> o.put(k.toString(), toWire(v)) } }
        is List<*> -> org.json.JSONArray().also { a -> value.forEach { a.put(toWire(it)) } }
        else -> value
    }
}
