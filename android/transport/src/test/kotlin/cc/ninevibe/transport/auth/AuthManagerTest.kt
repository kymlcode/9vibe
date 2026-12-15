package cc.ninevibe.transport.auth

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class AuthManagerTest {
    private val backend = FakeBackend()
    private val storage = InMemoryAuthSecretStorage()
    private val changes = mutableListOf<Pair<String?, String?>>()
    private var clock = 1_000_000_000_000L
    @After fun stop() = backend.close()

    private fun manager(): AuthManager = AuthManager(AuthClient(backend.url), storage, { "dev-1" }, "android", { "Pixel" }, nowMs = { clock })
        .also { m -> m.onAccountChange = { a, b -> changes += a to b } }

    private fun signInReply(access: String = "access-1", refresh: String = "refresh-1", expires: Long = clock + 3_600_000, user: String = "u1") =
        backend.on("POST /api/auth/email/verify", 200, FakeBackend.authResponse(user, access, refresh, expires))

    @Test fun emailSignInStoresStateAndSealsItAway() = runBlocking {
        signInReply()
        val m = manager()
        assertFalse(m.isSignedIn)
        m.verifyEmailOtp(" a@b.co ", " 123456 ")
        assertTrue(m.isSignedIn); assertEquals("u1", m.user?.id)
        assertEquals(listOf<Pair<String?, String?>>(null to "u1"), changes)
        assertEquals("a@b.co", backend.requests.single().json.getString("email"))
        val saved = storage.items[AuthManager.DEFAULT_ACCOUNT]!!
        assertTrue(saved.contains("refresh-1"))
        // A new process reads the same account back without asking the server.
        val again = manager()
        assertTrue(again.isSignedIn); assertEquals("u1", again.user?.id)
        assertEquals(1, backend.requests.size)
        assertEquals("access-1", again.validAccessToken())
        assertEquals(1, backend.requests.size)
    }

    @Test fun anExpiringTokenIsRefreshedOnceForManyCallers() = runBlocking {
        signInReply(expires = clock + 30_000)       // within the 60 s margin
        backend.on("POST /api/auth/refresh") { Thread.sleep(150); FakeBackend.Reply(200, FakeBackend.authResponse(access = "access-2", refresh = "refresh-2", expiresAt = clock + 3_600_000).toString()) }
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        val tokens = (1..5).map { async(kotlinx.coroutines.Dispatchers.Default) { m.validAccessToken() } }.awaitAll()
        assertEquals(setOf("access-2"), tokens.toSet())
        assertEquals(1, backend.count("POST /api/auth/refresh"))
        assertEquals("refresh-1", backend.requests.last { it.path == "/api/auth/refresh" }.json.getString("refreshToken"))
        assertTrue(storage.items[AuthManager.DEFAULT_ACCOUNT]!!.contains("refresh-2"))
    }

    @Test fun refusedRefreshSignsOutLocally() = runBlocking {
        signInReply(expires = clock + 1_000)
        backend.on("POST /api/auth/refresh", 401, FakeBackend.error("revoked"))
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        try { m.validAccessToken(); fail() } catch (e: AuthError.Unauthorized) { assertEquals("Session expired. Please sign in again.", e.text) }
        assertFalse(m.isSignedIn); assertNull(storage.items[AuthManager.DEFAULT_ACCOUNT])
        assertEquals(listOf<Pair<String?, String?>>(null to "u1", "u1" to null), changes)
    }

    @Test fun a401RetriesOnceWithARotatedToken() = runBlocking {
        signInReply()
        var first = true
        backend.on("GET /api/me") { s ->
            if (s.header("authorization") == "Bearer access-1" && first) { first = false; FakeBackend.Reply(401, """{"error":"expired"}""") }
            else FakeBackend.Reply(200, FakeBackend.snapshot().toString())
        }
        backend.on("POST /api/auth/refresh", 200, FakeBackend.authResponse(access = "access-2", refresh = "refresh-2"))
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        m.refreshProfile()
        assertEquals(2, backend.count("GET /api/me")); assertEquals(1, backend.count("POST /api/auth/refresh"))
        assertEquals("Bearer access-2", backend.requests.last { it.path == "/api/me" }.header("authorization"))
    }

    @Test fun logoutClearsThePhoneEvenWhenTheServerIsGone() = runBlocking {
        signInReply()
        backend.on("POST /api/auth/logout", 503, FakeBackend.error("down"))
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        m.logout()
        assertFalse(m.isSignedIn); assertNull(storage.items[AuthManager.DEFAULT_ACCOUNT])
        assertEquals("Bearer access-1", backend.requests.last().header("authorization"))
    }

    @Test fun deleteAccountAndRevokingTheCurrentSessionSignOut() = runBlocking {
        signInReply()
        backend.on("DELETE /api/auth/account", 200, JSONObject().put("ok", true))
        backend.on("DELETE /api/auth/sessions/s1", 200, JSONObject().put("ok", true))
        val m = manager(); m.verifyEmailOtp("a@b.co", "1"); m.deleteAccount()
        assertFalse(m.isSignedIn)
        m.verifyEmailOtp("a@b.co", "1"); m.revokeSession("s1")
        assertFalse(m.isSignedIn)
    }

    @Test fun switchingAccountsIsReported() = runBlocking {
        val m = manager()
        signInReply(user = "u1"); m.verifyEmailOtp("a@b.co", "1")
        signInReply(user = "u2"); m.verifyEmailOtp("c@d.co", "1")
        assertEquals(listOf<Pair<String?, String?>>(null to "u1", "u1" to "u2"), changes)
    }

    // Google and GitHub

    private fun oauthReplies() {
        backend.on("POST /api/auth/oauth/google/start", 200, JSONObject().put("authorizeUrl", "https://accounts.google.com/x"))
        backend.on("POST /api/auth/oauth/exchange") { Thread.sleep(100); FakeBackend.Reply(200, FakeBackend.authResponse().toString()) }
    }

    @Test fun oauthDeliveredByDeepLinkAndPollExchangesOnce() = runBlocking {
        oauthReplies()
        val m = manager()
        val (url, pkce) = m.prepareOAuthLogin(AuthProviderKind.Google)
        assertEquals("https://accounts.google.com/x", url)
        assertEquals(pkce.state, m.state.value.pendingOAuth?.pkce?.state)
        val link = "ninevibe://auth/callback?code=abc&state=${pkce.state}"
        val a = async(kotlinx.coroutines.Dispatchers.Default) { m.handleIncomingOAuthCallbackUrl(link) }
        val b = async(kotlinx.coroutines.Dispatchers.Default) { m.completeOAuthCallback(OAuthCallback.synthetic("abc", pkce.state, null, "google"), pkce) }
        assertTrue(a.await()); b.await()
        assertEquals(1, backend.count("POST /api/auth/oauth/exchange"))
        assertTrue(m.isSignedIn); assertNull(m.state.value.pendingOAuth)
        assertEquals(pkce.codeVerifier, backend.requests.last { it.path.endsWith("exchange") }.json.getString("codeVerifier"))
        // A late delivery of the same state is already done.
        assertTrue(m.handleIncomingOAuthCallbackUrl(link))
        assertEquals(1, backend.count("POST /api/auth/oauth/exchange"))
    }

    @Test fun oauthRefusesAWrongStateAndOtherLinks() = runBlocking {
        oauthReplies()
        val m = manager()
        val (_, pkce) = m.prepareOAuthLogin(AuthProviderKind.Google)
        assertFalse(m.handleIncomingOAuthCallbackUrl("https://evil.example/auth/callback?code=x&state=${pkce.state}"))
        assertFalse(m.handleIncomingOAuthCallbackUrl("ninevibe://other/callback?code=x"))
        assertFalse(m.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback?code=x&state=someone-elses"))
        // No state at all, or an empty one, is refused even while a sign-in is waiting.
        assertFalse(m.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback?code=x"))
        assertFalse(m.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback?code=x&state="))
        assertFalse(m.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback"))
        assertNotNull(m.state.value.pendingOAuth)
        assertEquals(0, backend.count("POST /api/auth/oauth/exchange"))
        try { m.completeOAuthCallback(OAuthCallback.synthetic("x", "wrong", null, null), pkce); fail() } catch (e: AuthError.Unauthorized) { assertEquals("OAuth state mismatch", e.text) }
        assertFalse(m.isSignedIn)
    }

    @Test fun oauthDeniedIsACancelAndErrorsKeepTheProvidersWords() = runBlocking {
        oauthReplies()
        val m = manager()
        val (_, pkce) = m.prepareOAuthLogin(AuthProviderKind.Google)
        try { m.completeOAuthCallback(OAuthCallback(null, pkce.state, null, null, "access_denied", null), pkce); fail() } catch (_: AuthError.Cancelled) {}
        try { m.completeOAuthCallback(OAuthCallback(null, pkce.state, null, null, "server_error", "Bad+thing"), pkce); fail() } catch (e: AuthError.Unauthorized) { assertEquals("Bad thing", e.text) }
        try { m.completeOAuthCallback(OAuthCallback(null, pkce.state, null, null, null, null), pkce); fail() } catch (e: AuthError.Unauthorized) { assertEquals("Missing authorization code", e.text) }
    }

    @Test fun pollingFindsTheCodeWhenTheBrowserNeverReturns() = runBlocking {
        oauthReplies()
        var calls = 0
        backend.on("POST /api/auth/oauth/poll") { FakeBackend.Reply(200, (if (++calls < 3) JSONObject().put("status", "pending") else JSONObject().put("status", "ready").put("code", "zzz").put("mode", "login")).toString()) }
        val m = manager()
        val (_, pkce) = m.prepareOAuthLogin(AuthProviderKind.Google)
        val cb = m.waitForOAuthPoll(pkce, intervalMs = 10, graceMs = 10, timeoutMs = 5_000)
        assertEquals("zzz", cb.code)
        m.completeOAuthCallback(cb, pkce)
        assertTrue(m.isSignedIn)
    }

    @Test fun pollingReportsDenialExpiryAndConsumed() = runBlocking {
        val m = manager()
        val pkce = AuthPkce.generate()
        suspend fun with(status: JSONObject) = run { backend.on("POST /api/auth/oauth/poll", 200, status); m.waitForOAuthPoll(pkce, intervalMs = 5, graceMs = 1, timeoutMs = 2_000) }
        try { with(JSONObject().put("status", "error").put("error", "access_denied")); fail() } catch (_: AuthError.Cancelled) {}
        try { with(JSONObject().put("status", "expired")); fail() } catch (e: AuthError.Unauthorized) { assertEquals("Sign-in session expired. Please try again.", e.text) }
        assertEquals(AuthManager.CONSUMED, with(JSONObject().put("status", "consumed")).code)
    }

    @Test fun pendingPollOnForegroundAcceptsAConsumedSession() = runBlocking {
        oauthReplies()
        backend.on("POST /api/auth/oauth/poll", 200, JSONObject().put("status", "consumed"))
        backend.on("GET /api/me", 401, FakeBackend.error("x"))
        val m = manager()
        m.prepareOAuthLogin(AuthProviderKind.Google)
        assertTrue(m.pollPendingOAuthOnce())
        assertNull(m.state.value.pendingOAuth)
    }

    @Test fun cloudConnectSignsTheMintForTheHostsCheck() = runBlocking {
        signInReply()
        backend.on("POST /api/me/hosts/sk-aaaaaaaa-bbbbbbbb/connect", 200, JSONObject().put("ok", true).put("apiKeyHead", "sk-aaaaaaaa-bbbbbbbb").put("label", "Mac")
            .put("tunnelUrl", "https://t.example").put("hostKeys", JSONObject().put("ed", "E").put("x", "X")).put("bootstrapToken", "boot").put("expiresAt", clock + 60_000).put("requiresApproval", false))
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        val (mint, boot) = m.connectCloudHost("sk-aaaaaaaa-bbbbbbbb")
        assertEquals("boot", boot.token); assertEquals(clock, boot.ts)
        assertEquals(m.cloudProofIdentity().publicKeyBase64, boot.clientPublicKey)
        assertEquals(m.cloudProofIdentity().publicKeyBase64, backend.requests.last().json.getString("clientPublicKey"))
        assertEquals("https://t.example", mint.tunnelUrl)
        // The same install keeps the same identity.
        assertEquals(m.cloudProofIdentity().publicKeyBase64, manager().cloudProofIdentity().publicKeyBase64)
    }

    @Test fun linkHostAndConfirmQrPairUpdateTheListAndFirstPairedDate() = runBlocking {
        signInReply()
        backend.on("POST /api/me/hosts", 200, JSONObject().put("ok", true).put("hosts", org.json.JSONArray().put(FakeBackend.host())))
        backend.on("POST /api/me/hosts/sk-aaaaaaaa-bbbbbbbb/confirm-qr-pair", 200, JSONObject().put("ok", true).put("firstMobilePairedAt", 42).put("hosts", org.json.JSONArray().put(FakeBackend.host())))
        val m = manager()
        m.linkHost("sk-x", "Mac")                 // not signed in: nothing is sent
        assertEquals(0, backend.count("POST /api/me/hosts"))
        m.verifyEmailOtp("a@b.co", "1")
        m.linkHost("sk-aaaaaaaa-bbbbbbbb", "Mac")
        assertEquals(1, m.state.value.hosts.size)
        assertNotNull(m.user?.firstMobilePairedAt)
        m.confirmQrPair("sk-aaaaaaaa-bbbbbbbb")
        assertTrue(m.state.value.hosts.single().isAutoConnectEnabled)
    }
}
