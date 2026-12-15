package cc.ninevibe.transport

import java.util.Base64

/**
 * The bodies of the page's own requests (forms, `fetch`, `XMLHttpRequest`), which an Android web view does not hand to a request
 * handler. A script that runs first in every page of the port ([PortBodyShim]) records each body here under a one-time id and puts
 * the id on the request (a header, or for a form a query parameter); [PortProxy] takes the body back by that id, strips the id and
 * forwards the body to the computer.
 *
 * Everything that crosses from the page is bounded: an id has a fixed shape, a body is at most [maxBodyBytes] (the computer's own
 * request limit), the store holds at most [maxEntries] bodies and [maxTotalBytes] bytes, and an entry that nobody took expires after
 * [ttlMillis]. An id is spent by the first [take]. Thread-safe: the page's bridge thread puts, the web view's request threads take.
 */
class BodyStore(
    private val now: () -> Long = System::currentTimeMillis,
    val maxBodyBytes: Int = MAX_BODY_BYTES,
    val maxEntries: Int = 64,
    val maxTotalBytes: Int = 16 * 1024 * 1024,
    val ttlMillis: Long = 120_000,
) {
    class Body(val bytes: ByteArray, val contentType: String)

    private class Entry(val body: Body, val expires: Long)

    private val entries = LinkedHashMap<String, Entry>()
    private var total = 0

    /** Records a body. False (nothing kept) for a bad id, a repeated id, a body that does not decode or is too big, or a full store. */
    fun put(id: String, contentType: String, base64: String): Boolean {
        if (!ID.matches(id)) return false
        if (base64.length > (maxBodyBytes.toLong() * 4 / 3 + 8)) return false
        val bytes = try { Base64.getDecoder().decode(base64) } catch (_: IllegalArgumentException) { return false }
        if (bytes.size > maxBodyBytes) return false
        val type = contentType.take(MAX_TYPE_CHARS).filter { it != '\r' && it != '\n' && it != '\u0000' }
        synchronized(this) {
            expire()
            if (entries.containsKey(id) || entries.size >= maxEntries || total + bytes.size > maxTotalBytes) return false
            entries[id] = Entry(Body(bytes, type), now() + ttlMillis)
            total += bytes.size
            return true
        }
    }

    /** The body recorded under [id], once; null for an id that is unknown, spent or expired. */
    fun take(id: String): Body? = synchronized(this) {
        expire()
        entries.remove(id)?.also { total -= it.body.bytes.size }?.body
    }

    val size: Int get() = synchronized(this) { expire(); entries.size }
    val totalBytes: Int get() = synchronized(this) { expire(); total }

    fun clear() = synchronized(this) { entries.clear(); total = 0 }

    private fun expire() {
        val t = now()
        val it = entries.entries.iterator()
        while (it.hasNext()) { val e = it.next(); if (e.value.expires <= t) { total -= e.value.body.bytes.size; it.remove() } }
    }

    companion object {
        /** The computer refuses a request body above 1 MiB (`MAX_REQUEST_BODY_BYTES`). */
        const val MAX_BODY_BYTES = 1024 * 1024
        const val MAX_TYPE_CHARS = 256
        val ID = Regex("^[A-Za-z0-9]{16,64}$")

        /** The request header that carries an id (a form has no header: its id is the query parameter [PortBodyShim.PARAM]). */
        const val HEADER = "x-9vibe-body"

        /**
         * A request path without the id parameter, and the id (null when there was none). The parameter is taken out wherever it
         * stands in the query, and the rest of the query is left exactly as it was.
         */
        fun stripId(path: String): Pair<String?, String> {
            val q = path.indexOf('?')
            if (q < 0) return null to path
            var found: String? = null
            val keep = path.substring(q + 1).split('&').filter { part ->
                val isId = part == PortBodyShim.PARAM || part.startsWith(PortBodyShim.PARAM + "=")
                if (isId && found == null) found = part.substringAfter('=', "")
                !isId
            }
            if (found == null) return null to path
            val query = keep.joinToString("&")
            return found to path.substring(0, q) + if (query.isEmpty()) "" else "?$query"
        }
    }
}

/**
 * The one door from the page to the app: [put] records a body in [bodies], but only while the page itself (the main frame) is on
 * the open port's origin. [onUrl] is told every address the main frame is on or is going to; any other address closes the door, so
 * a page that is not the port's (a blank page, a refused navigation) cannot record anything. Note what the door does not know:
 * the web view does not say WHICH frame calls [put], so while the main frame is on the port a frame of another site (or a page
 * script, when the page's own policy kept the shim from running and the bridge is still on `window`) can call it as well. Its
 * calls are as bounded as any ([BodyStore]); see the A10 notes for what that allows. Thread-safe: the web view calls [put] on
 * its own thread and [onUrl] on the main one.
 */
class PortBodyGate(private val bodies: BodyStore, private val scope: () -> String, private val activePort: () -> Int) {
    @Volatile private var open = false

    fun onUrl(url: String?) { open = url != null && RemotePort.parseCustomUrl(url, scope())?.port == activePort() }

    fun put(id: String, contentType: String, base64: String): Boolean = open && bodies.put(id, contentType, base64)
}
