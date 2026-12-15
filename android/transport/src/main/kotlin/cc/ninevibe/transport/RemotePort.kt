package cc.ninevibe.transport

import java.util.Base64

/**
 * Loopback-only HTTP port forwarding (`host/features/portForward/portForwardSocket.js`, shared/protocol.md 11c1): the port of the
 * iPhone's `RemotePort`. Every request targets `127.0.0.1:<port>` on the computer, the computer enforces its port allow-list, and
 * off-machine or cross-port redirects are refused by the computer. Like [RemoteFiles] it holds a way to FIND the connection, not a
 * connection, because the app replaces its [HostConnection] on every reconnect.
 *
 * The host answers with `ok` (not `success`) in these events; the numbers come as `org.json` values and are read through
 * [JsonMaps].
 */
class RemotePort(internal val connection: () -> HostConnection?) {
    data class PortStatus(val port: Int, val listening: Boolean)

    /** A web or dev server the computer's port scanner found (`getLocalSites`). */
    data class LocalSite(val port: Int, val protocolName: String = "http", val url: String = "$protocolName://localhost:$port", val name: String, val status: Int? = null)

    data class PortListResult(val allowed: List<Int>, val statuses: List<PortStatus>, val hostPort: Int? = null)

    /** The computer's answer to one forwarded request: [body] is the raw bytes (the host sends them as base64). */
    class HttpResponse(
        val status: Int,
        val statusText: String = "",
        val headers: Map<String, String> = emptyMap(),
        val contentType: String = "application/octet-stream",
        val body: ByteArray = ByteArray(0),
        val redirectPath: String? = null,
    ) {
        override fun equals(other: Any?) = other is HttpResponse && status == other.status && statusText == other.statusText && headers == other.headers &&
            contentType == other.contentType && body.contentEquals(other.body) && redirectPath == other.redirectPath
        override fun hashCode() = listOf(status, statusText, headers, contentType, body.contentHashCode(), redirectPath).hashCode()
    }

    /** [message] is read when it is shown, so it follows the app's language at that moment. */
    sealed class PortError : Exception() {
        abstract override val message: String
        object NotConnected : PortError() { override val message: String get() = AppText.string("Not connected to the computer.") }
        object InvalidPort : PortError() { override val message: String get() = AppText.string("Port must be between 1024 and 65535.") }
        /** The computer refused a redirect that led off the machine or to another port (its text, verbatim). */
        class BlockedRedirect(override val message: String) : PortError()
        /** Any other refusal of the computer, verbatim. */
        class HostRefused(override val message: String) : PortError()
    }

    private fun requireConnection(): HostConnection = connection() ?: throw PortError.NotConnected

    /** The ports the computer allows, each with whether something listens on it, and the computer's own control port. */
    suspend fun list(timeoutMillis: Long = 10_000): PortListResult {
        val dict = JsonMaps.mapOf(requireConnection().request("port:list", emptyMap<String, Any?>(), timeoutMillis))
        if (dict == null || dict["ok"] != true) throw PortError.HostRefused(dict?.get("error") as? String ?: "port:list failed")
        return PortListResult(portNumbers(dict["ports"]), statuses(dict["statuses"]), JsonMaps.exactInt(dict["hostPort"]))
    }

    /** Asks the computer's port scanner for live local dev servers (Vite, Next.js, Flask...). */
    suspend fun discoverLocalSites(timeoutMillis: Long = 8_000): List<LocalSite> = parseLocalSites(requireConnection().request("getLocalSites", null, timeoutMillis))

    /** Adds [port] to the computer's allow-list; returns the list as it is now. */
    suspend fun allow(port: Int, timeoutMillis: Long = 10_000): List<Int> = changeAllowList("port:allow", port, timeoutMillis)

    /** Takes [port] off the allow-list; returns the list as it is now. */
    suspend fun disallow(port: Int, timeoutMillis: Long = 10_000): List<Int> = changeAllowList("port:disallow", port, timeoutMillis)

    private suspend fun changeAllowList(event: String, port: Int, timeoutMillis: Long): List<Int> {
        if (!isValidPort(port)) throw PortError.InvalidPort
        val dict = JsonMaps.mapOf(requireConnection().request(event, mapOf("port" to port), timeoutMillis))
        if (dict == null || dict["ok"] != true) throw PortError.HostRefused(dict?.get("error") as? String ?: "$event failed")
        return portNumbers(dict["ports"])
    }

    /** One forwarded request to `127.0.0.1:<port>` on the computer (it never follows redirects itself). */
    suspend fun fetch(
        port: Int,
        path: String,
        method: String = "GET",
        headers: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
        timeoutMillis: Long = 15_000,
    ): HttpResponse {
        if (!isValidPort(port)) throw PortError.InvalidPort
        val conn = requireConnection()
        val payload = linkedMapOf<String, Any?>("port" to port, "method" to method.uppercase(), "path" to normalizePath(path))
        if (headers.isNotEmpty()) payload["headers"] = headers
        if (body != null && body.isNotEmpty()) payload["bodyBase64"] = Base64.getEncoder().encodeToString(body)

        val dict = JsonMaps.mapOf(conn.request("port:fetch", payload, timeoutMillis)) ?: throw PortError.HostRefused("Malformed reply from host")
        if (dict["ok"] != true) {
            val message = dict["error"] as? String ?: "Request failed"
            throw if (dict["blocked"] == true) PortError.BlockedRedirect(message) else PortError.HostRefused(message)
        }
        val status = JsonMaps.exactInt(dict["status"]) ?: 200
        val cleanHeaders = LinkedHashMap<String, String>()
        JsonMaps.mapOf(dict["headers"])?.forEach { (k, v) -> if (v is String) cleanHeaders[k] = v }
        val contentType = dict["contentType"] as? String ?: cleanHeaders["content-type"] ?: "application/octet-stream"
        val bytes = try { Base64.getDecoder().decode(dict["bodyBase64"] as? String ?: "") } catch (_: IllegalArgumentException) { ByteArray(0) }
        return HttpResponse(status, dict["statusText"] as? String ?: "", cleanHeaders, contentType, bytes, dict["redirectPath"] as? String)
    }

    companion object {
        const val MIN_PORT = 1024
        const val MAX_PORT = 65535
        /** The computer allows at most this many (`MAX_ALLOWED_PORTS`). */
        const val MAX_ALLOWED_PORTS = 32

        /**
         * Where the page lives inside the web view: `https://port-<N>.<scope>.9vibe.invalid/<path>`. The iPhone uses its own
         * scheme (`vibe-port://port-<N>/`); Android's web view only gives a request handler the standard schemes properly
         * (relative links, storage and `fetch` need them), and the `.invalid` top-level domain never resolves, so a request that
         * was not answered by the app would end nowhere. Every port is its own origin, and so is every [scope]: the scope is a
         * random label chosen for one open page and one port (the iPhone gives each of its web views a non-persistent store; the
         * Android web views share one store, so the origin has to carry the separation). Two pages, whether of one computer or of
         * two, never share cookies or web storage, and what a page stored cannot be reached again once its scope is gone.
         */
        const val ORIGIN_SUFFIX = ".9vibe.invalid"

        private val scopeShape = Regex("^[a-z0-9]{8,32}$")

        /** A scope is one DNS-safe label of 8 to 32 lower-case letters and digits (never a dot, a dash or a port). */
        fun isScope(scope: String): Boolean = scopeShape.matches(scope)

        /** A fresh unguessable scope: `v` and 16 hex digits. */
        fun newScope(random: java.util.Random = java.security.SecureRandom()): String =
            "v" + (0 until 8).joinToString("") { (random.nextInt(256) + 256).toString(16).substring(1) }

        fun isValidPort(port: Int): Boolean = port in MIN_PORT..MAX_PORT

        /** What to tell the person about a failed call (the iPhone shows the error's own description). */
        fun describe(error: Throwable): String = when (error) {
            is PortError -> error.message
            is HostError.Timeout -> AppText.string("The computer did not answer in time.")
            is HostError.NotAdmitted, is HostError.ConnectionLost -> AppText.string("Not connected to the computer.")
            else -> error.message ?: AppText.string("Request failed")
        }

        /** A user-entered path as a safe relative path with exactly one leading slash. */
        fun normalizePath(raw: String?): String {
            var trimmed = raw?.trim { it.isWhitespace() } ?: return "/"
            if (trimmed.isEmpty()) return "/"
            trimmed = trimmed.replace("\r", "").replace("\n", "").replace("\u0000", "")
            while (trimmed.startsWith("//")) trimmed = trimmed.substring(1)
            if (!trimmed.startsWith("/")) trimmed = "/$trimmed"
            if (trimmed.startsWith("/\\")) trimmed = "/" + trimmed.substring(2)
            return if (trimmed.isEmpty()) "/" else trimmed
        }

        /** `https://port-3000.<scope>.9vibe.invalid/path?q=1`, or null for a port the computer would refuse or a bad scope. */
        fun customUrl(scope: String, port: Int, path: String?): String? =
            if (isScope(scope) && isValidPort(port)) "https://port-$port.$scope$ORIGIN_SUFFIX${normalizePath(path)}" else null

        data class ParsedUrl(val port: Int, val path: String, val scope: String)

        private val urlShape = Regex("^([A-Za-z][A-Za-z0-9+.\\-]*)://([^/?#]*)([^?#]*)(?:\\?([^#]*))?(?:#.*)?$", RegexOption.DOT_MATCHES_ALL)
        private val hostShape = Regex("^port-([0-9]{1,5})\\.([a-z0-9]{8,32})" + Regex.escape(ORIGIN_SUFFIX) + "(?::443)?$")

        /** [parseCustomUrl] that also needs the address to be of [scope] (an address of another scope is none of this page's). */
        fun parseCustomUrl(url: String, scope: String): ParsedUrl? = parseCustomUrl(url)?.takeIf { it.scope == scope }

        /**
         * Reads a page URL back into `(port, path, scope)`. Anything else gives null: another scheme, a user name, another host
         * (also one that only starts or ends like ours, or has a label that is no scope), another TCP port, a port the computer
         * would refuse, or a port written with leading zeros (that would be a second origin for the same port). The path stays as
         * the web view wrote it (percent-encoded): that is what an HTTP request line needs.
         */
        fun parseCustomUrl(url: String): ParsedUrl? {
            val m = urlShape.matchEntire(url) ?: return null
            if (m.groupValues[1].lowercase() != "https") return null
            val host = hostShape.matchEntire(m.groupValues[2].lowercase()) ?: return null
            val digits = host.groupValues[1]
            val scope = host.groupValues[2]
            if (digits.length > 1 && digits.startsWith("0")) return null
            val port = digits.toInt()
            if (!isValidPort(port)) return null
            var full = m.groupValues[3].ifEmpty { "/" }
            if (m.groupValues[4].isNotEmpty()) full += "?${m.groupValues[4]}"
            return ParsedUrl(port, normalizePath(full), scope)
        }

        /** The sites of a `getLocalSites` reply: valid ports only, each once, lowest port first. */
        fun parseLocalSites(reply: Any?): List<LocalSite> {
            val dict = JsonMaps.mapOf(reply) ?: throw PortError.HostRefused("Malformed getLocalSites reply")
            (dict["error"] as? String)?.takeIf { it.isNotEmpty() }?.let { throw PortError.HostRefused(it) }
            val rows = JsonMaps.rows(dict["sites"]) ?: emptyList()
            val seen = HashSet<Int>()
            val sites = ArrayList<LocalSite>()
            for (row in rows) {
                val port = JsonMaps.exactInt(row["port"]) ?: continue
                if (!isValidPort(port) || !seen.add(port)) continue
                val proto = (row["protocol"] as? String)?.lowercase() ?: "http"
                val name = (row["name"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "localhost:$port"
                val url = (row["url"] as? String)?.trim() ?: "$proto://localhost:$port"
                sites += LocalSite(port, proto, url, name, JsonMaps.exactInt(row["status"]))
            }
            return sites.sortedBy { it.port }
        }

        private fun portNumbers(v: Any?): List<Int> = (v as? List<*>)?.mapNotNull(JsonMaps::exactInt) ?: emptyList()

        private fun statuses(v: Any?): List<PortStatus> =
            (JsonMaps.rows(v) ?: emptyList()).mapNotNull { row -> JsonMaps.exactInt(row["port"])?.let { PortStatus(it, row["listening"] == true) } }
    }
}
