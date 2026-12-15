package cc.ninevibe.transport.auth

import cc.ninevibe.transport.BackendClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit

/** HTTP client for the backend's account endpoints (the `/api/auth` and `/api/me` routes); the same calls the iPhone makes. */
class AuthClient(val baseUrl: URI, private val http: OkHttpClient = fastHttp) {

    suspend fun fetchProviders(): AuthProvidersInfo =
        AuthProvidersInfo.parse(call("GET", "api/auth/providers")) ?: throw badReply()

    suspend fun startEmailOtp(email: String, purpose: String = "login", accessToken: String? = null): EmailOtpStart =
        EmailOtpStart.parse(call("POST", "api/auth/email/start", JSONObject().put("email", email).put("purpose", purpose), accessToken)) ?: throw badReply()

    suspend fun verifyEmailOtp(email: String, code: String, deviceId: String, platform: String, deviceName: String?): AuthResponse =
        AuthResponse.parse(
            call("POST", "api/auth/email/verify", JSONObject().put("email", email).put("code", code).put("deviceId", deviceId)
                .put("platform", platform).put("purpose", "login").also { b -> deviceName?.takeIf { it.isNotEmpty() }?.let { b.put("deviceName", it) } })
        ) ?: throw badReply()

    suspend fun linkEmailOtp(email: String, code: String, accessToken: String): AuthAccountSnapshot =
        AuthAccountSnapshot.parse(call("POST", "api/auth/email/verify", JSONObject().put("email", email).put("code", code).put("purpose", "link"), accessToken)) ?: throw badReply()

    /** Pre-mints the Google/GitHub authorize URL (`POST /api/auth/oauth/<provider>/start`) so the browser opens at once. */
    suspend fun oauthStartUrl(provider: AuthProviderKind, pkce: AuthPkce, redirectUri: String = OAUTH_REDIRECT, deviceId: String, platform: String, deviceName: String?): String {
        requireOAuth(provider)
        return authorizeUrl(call("POST", "api/auth/oauth/${provider.wire}/start", oauthBody(pkce, redirectUri, deviceId, platform, deviceName)))
    }

    suspend fun oauthLinkStartUrl(provider: AuthProviderKind, pkce: AuthPkce, redirectUri: String = OAUTH_REDIRECT, deviceId: String, platform: String, deviceName: String?, accessToken: String): String {
        requireOAuth(provider)
        return authorizeUrl(call("POST", "api/auth/oauth/${provider.wire}/link-start", oauthBody(pkce, redirectUri, deviceId, platform, deviceName), accessToken))
    }

    suspend fun pollOAuth(clientState: String, codeVerifier: String): OAuthPoll =
        OAuthPoll.parse(call("POST", "api/auth/oauth/poll", JSONObject().put("clientState", clientState).put("codeVerifier", codeVerifier)))

    suspend fun exchangeOAuthCode(code: String, codeVerifier: String, deviceId: String, platform: String, deviceName: String?): AuthResponse =
        AuthResponse.parse(
            call("POST", "api/auth/oauth/exchange", JSONObject().put("code", code).put("codeVerifier", codeVerifier).put("deviceId", deviceId)
                .put("platform", platform).also { b -> deviceName?.takeIf { it.isNotEmpty() }?.let { b.put("deviceName", it) } })
        ) ?: throw badReply()

    suspend fun exchangeOAuthLinkCode(code: String, codeVerifier: String): AuthAccountSnapshot =
        AuthAccountSnapshot.parse(call("POST", "api/auth/oauth/exchange", JSONObject().put("code", code).put("codeVerifier", codeVerifier))) ?: throw badReply()

    suspend fun refresh(refreshToken: String, deviceName: String? = null): AuthResponse =
        AuthResponse.parse(call("POST", "api/auth/refresh", JSONObject().put("refreshToken", refreshToken).also { b -> deviceName?.takeIf { it.isNotEmpty() }?.let { b.put("deviceName", it) } })) ?: throw badReply()

    suspend fun logout(accessToken: String?, refreshToken: String?) {
        call("POST", "api/auth/logout", JSONObject().also { b -> refreshToken?.let { b.put("refreshToken", it) } }, accessToken)
    }

    suspend fun logoutAll(keepCurrent: Boolean, accessToken: String) {
        call("POST", "api/auth/logout-all", JSONObject().put("keepCurrent", keepCurrent), accessToken)
    }

    suspend fun fetchMe(accessToken: String): AuthAccountSnapshot = AuthAccountSnapshot.parse(call("GET", "api/me", accessToken = accessToken)) ?: throw badReply()

    suspend fun updateDisplayName(name: String, accessToken: String): AuthAccountSnapshot =
        AuthAccountSnapshot.parse(call("PATCH", "api/me", JSONObject().put("displayName", name), accessToken)) ?: throw badReply()

    suspend fun listSessions(accessToken: String): List<AuthDeviceSession> {
        val a = call("GET", "api/auth/sessions", accessToken = accessToken).optJSONArray("sessions") ?: return emptyList()
        return (0 until a.length()).mapNotNull { a.optJSONObject(it)?.let(AuthDeviceSession::parse) }
    }

    suspend fun revokeSession(sessionId: String, accessToken: String) { call("DELETE", "api/auth/sessions/${enc(sessionId)}", accessToken = accessToken) }

    suspend fun unlinkIdentity(provider: AuthProviderKind, accessToken: String): AuthAccountSnapshot =
        AuthAccountSnapshot.parse(call("DELETE", "api/auth/identities/${provider.wire}", accessToken = accessToken)) ?: throw badReply()

    suspend fun fetchHosts(accessToken: String): AuthHostsResponse = AuthHostsResponse.parse(call("GET", "api/me/hosts", accessToken = accessToken))

    suspend fun linkHost(apiKeyHead: String, label: String?, hasPairedPhone: Boolean? = null, accessToken: String): List<AuthLinkedHost> {
        val b = JSONObject().put("apiKeyHead", apiKeyHead)
        label?.takeIf { it.isNotEmpty() }?.let { b.put("label", it) }
        hasPairedPhone?.let { b.put("hasPairedPhone", it) }
        return AuthHostsResponse.parse(call("POST", "api/me/hosts", b, accessToken)).hosts
    }

    suspend fun confirmQrPair(apiKeyHead: String, label: String? = null, accessToken: String): AuthHostsResponse =
        AuthHostsResponse.parse(call("POST", "api/me/hosts/${enc(apiKeyHead)}/confirm-qr-pair", JSONObject().also { b -> label?.takeIf { it.isNotEmpty() }?.let { b.put("label", it) } }, accessToken))

    suspend fun connectCloudHost(apiKeyHead: String, deviceId: String, deviceName: String?, clientPublicKey: String, accessToken: String): CloudConnectMint =
        CloudConnectMint.parse(
            call("POST", "api/me/hosts/${enc(apiKeyHead)}/connect", JSONObject().put("deviceId", deviceId).put("clientPublicKey", clientPublicKey)
                .also { b -> deviceName?.takeIf { it.isNotEmpty() }?.let { b.put("deviceName", it) } }, accessToken)
        ) ?: throw badReply()

    suspend fun unlinkHost(apiKeyHead: String, accessToken: String): List<AuthLinkedHost> =
        AuthHostsResponse.parse(call("DELETE", "api/me/hosts/${enc(apiKeyHead)}", accessToken = accessToken)).hosts

    suspend fun deleteAccount(accessToken: String) { call("DELETE", "api/auth/account", JSONObject().put("confirm", "DELETE"), accessToken) }

    /** The avatar the backend serves for a user; null when there is none. Bytes only, size-capped by the caller. */
    suspend fun fetchBytes(url: String, maxBytes: Int): ByteArray? = withContext(Dispatchers.IO) {
        val httpUrl = try { url.toHttpUrl() } catch (_: IllegalArgumentException) { return@withContext null }
        if (httpUrl.scheme != "https" && httpUrl.scheme != "http") return@withContext null
        try {
            http.newCall(Request.Builder().url(httpUrl).build()).execute().use { r ->
                if (!r.isSuccessful) return@use null
                val body = r.body ?: return@use null
                if (body.contentLength() > maxBytes) return@use null
                val source = body.source()
                source.request(maxBytes.toLong() + 1)
                if (source.buffer.size > maxBytes) null else source.buffer.readByteArray()
            }
        } catch (_: IOException) { null }
    }

    // plumbing

    private fun requireOAuth(p: AuthProviderKind) { if (p != AuthProviderKind.Google && p != AuthProviderKind.Github) throw AuthError.InvalidInput("Unsupported OAuth provider") }

    private fun oauthBody(pkce: AuthPkce, redirectUri: String, deviceId: String, platform: String, deviceName: String?): JSONObject =
        JSONObject().put("clientChallenge", pkce.codeChallenge).put("clientState", pkce.state).put("redirectUri", redirectUri)
            .put("deviceId", deviceId).put("platform", platform).also { b -> deviceName?.takeIf { it.isNotEmpty() }?.let { b.put("deviceName", it) } }

    private fun authorizeUrl(o: JSONObject): String = o.str("authorizeUrl")?.takeIf { it.isNotEmpty() } ?: throw AuthError.Server(500, "Invalid authorizeUrl from backend")

    private fun enc(segment: String): String = java.net.URLEncoder.encode(segment, "UTF-8").replace("+", "%20")

    private fun badReply() = AuthError.Server(200, "Failed to decode auth response")

    private suspend fun call(method: String, path: String, body: JSONObject? = null, accessToken: String? = null): JSONObject {
        val builder = Request.Builder().url(baseUrl.toString().trimEnd('/') + "/" + path).header("Accept", "application/json")
        accessToken?.takeIf { it.isNotEmpty() }?.let { builder.header("Authorization", "Bearer $it") }
        val payload = body?.toString()?.toRequestBody("application/json".toMediaType())
        val needsBody = method == "POST" || method == "PATCH" || method == "PUT"
        builder.method(method, payload ?: if (needsBody) ByteArray(0).toRequestBody() else null)
        val (status, retryHeader, text) = withContext(Dispatchers.IO) {
            try {
                http.newCall(builder.build()).execute().use { Triple(it.code, it.header("Retry-After"), it.body?.string() ?: "") }
            } catch (e: IOException) {
                throw AuthError.Network(e.message ?: cc.ninevibe.transport.ErrorText.NETWORK)
            }
        }
        val json = try { JSONObject(text) } catch (_: Exception) { null }
        if (status !in 200..299) {
            val msg = json?.str("error") ?: "HTTP $status"
            val retry = (json?.opt("retryAfterSeconds") as? Number)?.toInt() ?: retryHeader?.toIntOrNull()
            throw when (status) {
                400 -> AuthError.InvalidInput(msg)
                401 -> AuthError.Unauthorized(msg)
                403 -> AuthError.Forbidden(msg, json?.str("code"))
                402 -> AuthError.SubscriptionRequired(msg)
                409 -> AuthError.Conflict(msg)
                429 -> AuthError.RateLimited(msg, retry)
                503 -> AuthError.ServiceUnavailable(msg)
                else -> AuthError.Server(status, msg)
            }
        }
        return json ?: JSONObject()
    }

    companion object {
        /** Where the backend sends the browser back to (the app's scheme; the backend allows only this and loopback). */
        const val OAUTH_REDIRECT = "ninevibe://auth/callback"
        val fastHttp: OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).callTimeout(15, TimeUnit.SECONDS).build()
    }
}
