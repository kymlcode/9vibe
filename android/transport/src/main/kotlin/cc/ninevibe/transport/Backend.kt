package cc.ninevibe.transport

import cc.ninevibe.protocol.B64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit

/** The two public keys a host registered with the backend, raw 32 bytes each, base64. */
data class HostKeys(val ed25519: String, val x25519: String) {
    val isWellFormed: Boolean get() = B64.decode(ed25519).size == 32 && B64.decode(x25519).size == 32
}

/** What `POST /api/connect` answers (shared/protocol.md section 8). */
data class ResolvedHost(
    /** Where the host answers right now. It changes, so it is never an identity: the keys are. */
    val address: URI,
    val apiKeyHead: String,
    val tempKey: String?,
    /** What the backend CLAIMS the keys are. Untrusted until checked against a pairing check or a pin. */
    val hostKeys: HostKeys?,
)

sealed class BackendError(message: String) : Exception(message) {
    /** 401: unknown, used or malformed code. */
    object InvalidCode : BackendError("invalid code")
    /** 410 */
    object ExpiredCode : BackendError("expired code")
    /** 404: no such computer (key regenerated, or the session expired). */
    object NoSession : BackendError("no session")
    /** 503 "Server not ready": registered, but no address published yet. */
    object NotReady : BackendError("not ready")
    /** 503 `agent-offline` */
    object HostOffline : BackendError("host offline")
    /** 429 */
    object TooManyAttempts : BackendError("too many attempts")
    class Unreachable(detail: String) : BackendError("unreachable: $detail")
    class BadReply(detail: String) : BackendError("bad reply: $detail")
}

/**
 * Turns a one-time code or a key HEAD into "where is it, which keys does it have" through the backend. It carries
 * only the 6-character temp key or the HEAD: never a tail, never the pairing check.
 */
class BackendClient(
    val baseUrl: URI,
    private val http: OkHttpClient = defaultHttp,
    private val accessToken: (suspend () -> String?)? = null,
) {
    /** First pairing: the 6-character part of a one-time code. */
    suspend fun resolve(tempKey: String): ResolvedHost = post(JSONObject().put("token", tempKey.uppercase()))

    /** Later logins: the key HEAD of a paired computer. */
    suspend fun resolveHead(apiKeyHead: String): ResolvedHost = post(JSONObject().put("apiKey", apiKeyHead))

    private suspend fun post(body: JSONObject): ResolvedHost {
        val builder = Request.Builder()
            .url(baseUrl.toString().trimEnd('/') + "/api/connect")
            .post(body.toString().toRequestBody("application/json".toMediaType()))
        accessToken?.invoke()?.takeIf { it.isNotEmpty() }?.let { builder.header("Authorization", "Bearer $it") }
        val (status, text) = withContext(Dispatchers.IO) {
            try {
                http.newCall(builder.build()).execute().use { it.code to (it.body?.string() ?: "") }
            } catch (e: IOException) {
                throw BackendError.Unreachable(e.message ?: e.javaClass.simpleName)
            }
        }
        val json = try { JSONObject(text) } catch (_: Exception) { null }
        if (status !in 200..299) {
            throw when (status) {
                401 -> BackendError.InvalidCode
                410 -> BackendError.ExpiredCode
                404 -> BackendError.NoSession
                429 -> BackendError.TooManyAttempts
                503 -> if (json?.optString("error") == "agent-offline") BackendError.HostOffline else BackendError.NotReady
                else -> BackendError.BadReply("HTTP $status")
            }
        }
        // The real backend answers 200 with a null address for a computer that has not published one yet.
        if (json != null && json.opt("apiKey") is String && json.has("tunnelUrl") && json.isNull("tunnelUrl")) throw BackendError.NotReady
        val urlText = json?.opt("tunnelUrl") as? String
        val head = json?.opt("apiKey") as? String
        if (urlText == null || head == null) throw BackendError.BadReply("missing tunnelUrl or apiKey")
        val address = acceptableAddress(urlText) ?: throw BackendError.BadReply("unusable address")
        val keys = json.optJSONObject("hostKeys")?.let { k ->
            val ed = k.opt("ed") as? String; val x = k.opt("x") as? String
            if (ed != null && x != null) HostKeys(ed, x) else null
        }
        return ResolvedHost(address, head, json.opt("tempKey") as? String, keys)
    }

    companion object {
        val defaultHttp: OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .callTimeout(15, TimeUnit.SECONDS)
            .build()

        /**
         * The backend is only trusted to route, so the address it names is checked: `https` anywhere, `http` only for a
         * computer on this network. No credentials, query, fragment or path. Scheme and host lower-cased.
         */
        fun acceptableAddress(text: String): URI? {
            val u = try { URI(text.trim()) } catch (_: Exception) { return null }
            val scheme = u.scheme?.lowercase() ?: return null
            val host = u.host?.takeIf { it.isNotEmpty() } ?: return null
            if (u.rawUserInfo != null || u.rawQuery != null || u.rawFragment != null) return null
            if (!(u.rawPath.isNullOrEmpty() || u.rawPath == "/")) return null
            when (scheme) {
                "https" -> {}
                "http" -> if (!LocalNetwork.isLocal(host)) return null
                else -> return null
            }
            return URI(scheme, null, host.lowercase(), u.port, null, null, null)
        }
    }
}

/** Addresses that can only be reached from this network. */
object LocalNetwork {
    /** Loopback, private IPv4 ranges, link-local, `localhost` and `.local` names, IPv6 literals. */
    fun isLocal(host: String): Boolean {
        val h = host.lowercase()
        if (h == "localhost" || h.endsWith(".local") || h.startsWith("[") || h.contains(":")) return true
        val p = h.split(".").mapNotNull { it.toIntOrNull() }
        if (p.size != 4 || p.any { it !in 0..255 } || h.split(".").size != 4) return false
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && p[1] in 16..31) || (p[0] == 169 && p[1] == 254)
    }
}
