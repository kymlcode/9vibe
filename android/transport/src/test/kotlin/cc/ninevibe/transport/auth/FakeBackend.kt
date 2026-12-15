package cc.ninevibe.transport.auth

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import org.json.JSONArray
import org.json.JSONObject
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.URI
import java.util.concurrent.CopyOnWriteArrayList

/** A loopback HTTP server that answers like the backend: tests set a handler per "METHOD /path" and read what arrived. */
class FakeBackend : AutoCloseable {
    class Seen(val method: String, val path: String, val headers: Map<String, String>, val body: ByteArray) {
        val json: JSONObject get() = JSONObject(String(body, Charsets.UTF_8))
        fun header(name: String): String? = headers[name.lowercase()]
    }
    class Reply(val status: Int, val body: String, val headers: Map<String, String> = emptyMap())

    private val server = HttpServer.create(InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0)
    val requests = CopyOnWriteArrayList<Seen>()
    private val handlers = HashMap<String, (Seen) -> Reply>()
    val url: URI = URI("http://127.0.0.1:${server.address.port}")

    init {
        server.createContext("/") { ex -> handle(ex) }
        server.executor = java.util.concurrent.Executors.newCachedThreadPool()
        server.start()
    }

    fun on(route: String, handler: (Seen) -> Reply) { handlers[route] = handler }
    fun on(route: String, status: Int, body: JSONObject) = on(route) { Reply(status, body.toString()) }
    fun count(route: String): Int = requests.count { "${it.method} ${it.path}" == route }

    private fun handle(ex: HttpExchange) {
        val body = ex.requestBody.readBytes()
        val seen = Seen(ex.requestMethod, ex.requestURI.path, ex.requestHeaders.entries.associate { it.key.lowercase() to it.value.first() }, body)
        requests += seen
        val reply = handlers["${seen.method} ${seen.path}"]?.invoke(seen) ?: Reply(404, """{"error":"not found"}""")
        val bytes = reply.body.toByteArray()
        reply.headers.forEach { (k, v) -> ex.responseHeaders.add(k, v) }
        ex.responseHeaders.add("Content-Type", "application/json")
        ex.sendResponseHeaders(reply.status, if (bytes.isEmpty()) -1 else bytes.size.toLong())
        if (bytes.isNotEmpty()) ex.responseBody.use { it.write(bytes) }
        ex.close()
    }

    override fun close() { server.stop(0) }

    companion object {
        fun user(id: String = "u1", email: String? = "a@b.co", name: String? = null, firstMobile: Long? = null) = JSONObject()
            .put("id", id).put("email", email ?: JSONObject.NULL).put("emailVerified", true).put("displayName", name ?: JSONObject.NULL)
            .put("avatarUrl", JSONObject.NULL).put("status", "active").put("createdAt", 1_700_000_000_000L).put("firstMobilePairedAt", firstMobile ?: JSONObject.NULL)

        fun entitlement() = JSONObject().put("tier", "free").put("status", "none").put("provider", JSONObject.NULL).put("planId", JSONObject.NULL)
            .put("autoRenew", false).put("isEntitled", false).put("trialEligible", true)

        fun snapshot(userId: String = "u1", hosts: List<JSONObject> = emptyList()) = JSONObject()
            .put("user", user(userId)).put("identities", JSONArray().put(JSONObject().put("provider", "email_otp").put("email", "a@b.co").put("linkedAt", 1L).put("lastUsedAt", 2L)))
            .put("entitlement", entitlement()).put("entitlementToken", "tok").put("hosts", JSONArray(hosts))

        fun authResponse(userId: String = "u1", access: String = "access-1", refresh: String = "refresh-1", expiresAt: Long = System.currentTimeMillis() + 3_600_000, hosts: List<JSONObject> = emptyList()) =
            snapshot(userId, hosts).put("session", JSONObject().put("id", "s1").put("accessToken", access).put("refreshToken", refresh).put("expiresIn", 3600).put("expiresAt", expiresAt))

        fun host(head: String = "sk-aaaaaaaa-bbbbbbbb", online: Boolean = true, firstQr: Long? = 5L) = JSONObject()
            .put("apiKeyHead", head).put("label", "Mac").put("linkedAt", 1L).put("lastSeenAt", 2L).put("online", online)
            .put("firstQrPairedAt", firstQr ?: JSONObject.NULL)

        fun error(msg: String, extra: JSONObject = JSONObject()) = extra.put("error", msg)
    }
}
