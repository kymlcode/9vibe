package cc.ninevibe.transport.auth

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class AuthClientTest {
    private val backend = FakeBackend()
    private val client = AuthClient(backend.url)
    @After fun stop() = backend.close()

    private fun providersJson() = JSONObject().put("issuer", "https://9vibe.cc").put("entitlementPublicKey", "pk").put("requireAuth", true)
        .put("requireSubscription", false).put("providers", JSONObject().put("emailOtp", true).put("apple", true).put("google", true).put("github", false))

    @Test fun providers() = runBlocking {
        backend.on("GET /api/auth/providers", 200, providersJson())
        val p = client.fetchProviders()
        assertTrue(p.emailOtp && p.apple && p.google && !p.github)
        assertTrue(p.requireAuth)
        assertEquals("pk", p.effectiveCloudMintPublicKey)
    }

    @Test fun emailStartAndVerifySendTheSameFieldsAsTheIphone() = runBlocking {
        backend.on("POST /api/auth/email/start", 200, JSONObject().put("ok", true).put("email", "a@b.co").put("expiresInSeconds", 600).put("resendAfterSeconds", 45).put("devCode", "123456"))
        backend.on("POST /api/auth/email/verify", 200, FakeBackend.authResponse())
        val start = client.startEmailOtp("a@b.co")
        assertEquals(45, start.resendAfterSeconds); assertEquals("123456", start.devCode)
        assertEquals("login", backend.requests[0].json.getString("purpose"))
        val res = client.verifyEmailOtp("a@b.co", "123456", "dev-1", "android", "Pixel")
        val sent = backend.requests[1].json
        assertEquals("login", sent.getString("purpose")); assertEquals("dev-1", sent.getString("deviceId")); assertEquals("android", sent.getString("platform")); assertEquals("Pixel", sent.getString("deviceName"))
        assertEquals("access-1", res.session.accessToken)
        assertEquals("u1", res.snapshot.user.id)
        assertEquals(AuthProviderKind.EmailOtp, res.snapshot.identities.single().provider)
        assertFalse(res.session.toString().contains("access-1"))
    }

    @Test fun linkSendsTheBearerAndNoDevice() = runBlocking {
        backend.on("POST /api/auth/email/verify", 200, FakeBackend.snapshot())
        client.linkEmailOtp("a@b.co", "000000", "tkn")
        val r = backend.requests.single()
        assertEquals("Bearer tkn", r.header("authorization"))
        assertEquals("link", r.json.getString("purpose")); assertFalse(r.json.has("deviceId"))
    }

    @Test fun errorsKeepTheBackendsWordsAndKinds() = runBlocking {
        fun status(code: Int, body: JSONObject, vararg headers: Pair<String, String>) =
            backend.on("POST /api/auth/email/start") { FakeBackend.Reply(code, body.toString(), headers.toMap()) }
        suspend fun fail(): AuthError = try { client.startEmailOtp("x@y.z"); fail("no error"); error("unreachable") } catch (e: AuthError) { e }
        status(400, FakeBackend.error("Invalid email")); assertTrue(fail() is AuthError.InvalidInput)
        status(401, FakeBackend.error("nope")); assertTrue(fail() is AuthError.Unauthorized)
        status(403, FakeBackend.error("scan first", JSONObject().put("code", "first_qr_pairing_required")))
        (fail() as AuthError.Forbidden).let { assertEquals("first_qr_pairing_required", it.code); assertEquals("scan first", it.text) }
        status(402, FakeBackend.error("pay")); assertTrue(fail() is AuthError.SubscriptionRequired)
        status(409, FakeBackend.error("x")); assertTrue(fail() is AuthError.Conflict)
        status(429, FakeBackend.error("slow", JSONObject().put("retryAfterSeconds", 30))); assertEquals(30, (fail() as AuthError.RateLimited).retryAfter)
        status(429, FakeBackend.error("slow"), "Retry-After" to "12"); assertEquals(12, (fail() as AuthError.RateLimited).retryAfter)
        status(503, FakeBackend.error("later")); assertTrue(fail() is AuthError.ServiceUnavailable)
        status(500, JSONObject()); (fail() as AuthError.Server).let { assertEquals(500, it.status); assertEquals("HTTP 500", it.text) }
    }

    @Test fun networkFailure() = runBlocking {
        val dead = AuthClient(java.net.URI("http://127.0.0.1:9"))
        try { dead.fetchProviders(); fail() } catch (e: AuthError) { assertTrue(e is AuthError.Network) }
    }

    @Test fun oauthStartAndLinkStart() = runBlocking {
        val pkce = AuthPkce.generate()
        backend.on("POST /api/auth/oauth/google/start", 200, JSONObject().put("authorizeUrl", "https://accounts.google.com/o/oauth2/v2/auth?x=1"))
        backend.on("POST /api/auth/oauth/github/link-start", 200, JSONObject().put("authorizeUrl", "https://github.com/login/oauth/authorize?x=1"))
        assertEquals("https://accounts.google.com/o/oauth2/v2/auth?x=1", client.oauthStartUrl(AuthProviderKind.Google, pkce, deviceId = "d", platform = "android", deviceName = null))
        client.oauthLinkStartUrl(AuthProviderKind.Github, pkce, deviceId = "d", platform = "android", deviceName = "Pixel", accessToken = "t")
        val start = backend.requests[0].json
        assertEquals(pkce.codeChallenge, start.getString("clientChallenge")); assertEquals(pkce.state, start.getString("clientState"))
        assertEquals("ninevibe://auth/callback", start.getString("redirectUri")); assertFalse(start.toString().contains(pkce.codeVerifier))
        assertEquals("Bearer t", backend.requests[1].header("authorization"))
        try { client.oauthStartUrl(AuthProviderKind.Apple, pkce, deviceId = "d", platform = "android", deviceName = null); fail() } catch (_: AuthError.InvalidInput) {}
    }

    @Test fun pollExchangeRefreshAndLogout() = runBlocking {
        backend.on("POST /api/auth/oauth/poll", 200, JSONObject().put("status", "ready").put("code", "c1").put("mode", "login").put("provider", "google"))
        backend.on("POST /api/auth/oauth/exchange", 200, FakeBackend.authResponse())
        backend.on("POST /api/auth/refresh", 200, FakeBackend.authResponse(access = "access-2", refresh = "refresh-2"))
        backend.on("POST /api/auth/logout", 200, JSONObject().put("ok", true))
        val poll = client.pollOAuth("state", "verifier")
        assertEquals("ready", poll.status); assertEquals("c1", poll.code)
        assertEquals("verifier", backend.requests[0].json.getString("codeVerifier"))
        client.exchangeOAuthCode("c1", "verifier", "d", "android", null)
        assertFalse(backend.requests[1].json.has("deviceName"))
        assertEquals("access-2", client.refresh("refresh-1").session.accessToken)
        client.logout(null, "refresh-2")
        assertNull(backend.requests[3].header("authorization"))
    }

    @Test fun accountRoutes() = runBlocking {
        backend.on("GET /api/auth/sessions", 200, JSONObject().put("sessions", org.json.JSONArray().put(JSONObject().put("id", "s1").put("deviceId", "d").put("platform", "ios").put("createdAt", 1).put("lastUsedAt", 2).put("expiresAt", 3).put("current", true))))
        backend.on("DELETE /api/auth/sessions/s%2F1", 200, JSONObject().put("ok", true))
        backend.on("DELETE /api/auth/account", 200, JSONObject().put("ok", true))
        backend.on("PATCH /api/me", 200, FakeBackend.snapshot())
        assertTrue(client.listSessions("t").single().current)
        client.updateDisplayName("Ann", "t")
        assertEquals("Ann", backend.requests.last().json.getString("displayName"))
        client.deleteAccount("t")
        assertEquals("DELETE", backend.requests.last().json.getString("confirm"))
    }

    @Test fun hostsAndCloudConnect() = runBlocking {
        backend.on("GET /api/me/hosts", 200, JSONObject().put("ok", true).put("firstMobilePairedAt", 9).put("hosts", org.json.JSONArray().put(FakeBackend.host())))
        backend.on("POST /api/me/hosts/sk-aaaaaaaa-bbbbbbbb/connect", 200, JSONObject().put("ok", true).put("apiKeyHead", "sk-aaaaaaaa-bbbbbbbb").put("label", "Mac")
            .put("tunnelUrl", "https://t.example").put("hostKeys", JSONObject().put("ed", "E").put("x", "X")).put("bootstrapToken", "boot").put("expiresAt", 5).put("requiresApproval", true))
        val hosts = client.fetchHosts("t")
        assertEquals(9L, hosts.firstMobilePairedAt)
        assertTrue(hosts.hosts.single().isOnline && hosts.hosts.single().isAutoConnectEnabled)
        val mint = client.connectCloudHost("sk-aaaaaaaa-bbbbbbbb", "dev", "Pixel", "PUB", "t")
        assertEquals("https://t.example", mint.tunnelUrl); assertTrue(mint.requiresApproval)
        assertFalse(mint.toString().contains("boot"))
        assertEquals("PUB", backend.requests.last().json.getString("clientPublicKey"))
    }

    @Test fun modelHelpers() {
        val u = AuthUser("1", "ann.lee@x.co", true, null, null, "active", 0)
        assertEquals("ann.lee@x.co", u.primaryLabel); assertEquals("AL", u.initials)
        assertEquals("Z", AuthUser("1", null, true, "Zed", null, "active", 0).initials.take(1))
        assertEquals("TAO User", AuthUser("1", null, true, "  ", null, "active", 0).primaryLabel)
        val h = AuthLinkedHost("h", null, 0, 0, firstQrPairedAt = 3)
        assertTrue(h.isAutoConnectEnabled); assertFalse(AuthLinkedHost("h", null, 0, 0, canAutoConnect = false, firstQrPairedAt = 3).isAutoConnectEnabled)
        val trial = AuthEntitlement("pro", "trialing", null, null, false, true, false, null, 77, null, 99)
        assertEquals(77L, trial.effectiveExpirationMs)
    }
}
