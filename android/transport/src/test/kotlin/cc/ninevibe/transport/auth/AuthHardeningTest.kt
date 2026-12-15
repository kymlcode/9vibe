package cc.ninevibe.transport.auth

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.Executor

/** The A11 review fixes of [AuthManager]: sign-out beats a late reply, a waiting browser sign-in survives a cold start, storage stays off the caller. */
class AuthHardeningTest {
    private val backend = FakeBackend()
    private val storage = InMemoryAuthSecretStorage()
    private var clock = 1_000_000_000_000L
    @After fun stop() = backend.close()

    private fun manager(
        restoreOnInit: Boolean = true, executor: Executor? = null,
        account: String = AuthManager.DEFAULT_ACCOUNT, user: () -> String = { "dev-1" },
    ) = AuthManager(AuthClient(backend.url), storage, user, "android", { "Pixel" }, storageAccount = account, nowMs = { clock }, storageExecutor = executor, restoreOnInit = restoreOnInit)

    private fun signIn(access: String = "access-1", refresh: String = "refresh-1", expires: Long = clock + 3_600_000, user: String = "u1") =
        backend.on("POST /api/auth/email/verify", 200, FakeBackend.authResponse(user, access, refresh, expires))

    private suspend fun waitFor(what: String, limitMs: Long = 5_000, cond: () -> Boolean) {
        val end = System.currentTimeMillis() + limitMs
        while (!cond()) { if (System.currentTimeMillis() > end) fail("timed out: $what"); delay(5) }
    }

    @Test fun logoutWinsOverARefreshThatIsStillOnItsWay() = runBlocking {
        signIn(expires = clock + 30_000)
        backend.on("POST /api/auth/refresh") { Thread.sleep(400); FakeBackend.Reply(200, FakeBackend.authResponse(access = "access-2", refresh = "refresh-2", expiresAt = clock + 3_600_000).toString()) }
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        val late = async(Dispatchers.Default) { try { m.validAccessToken(); "tokens" } catch (e: AuthError.Unauthorized) { "refused" } }
        waitFor("refresh started") { backend.count("POST /api/auth/refresh") == 1 }
        m.logout()
        assertEquals("refused", late.await())
        assertFalse(m.isSignedIn); assertNull(m.user)
        assertNull("the late tokens were not stored", storage.items[AuthManager.DEFAULT_ACCOUNT])
        assertFalse(manager().isSignedIn)
    }

    @Test fun aProfileAnswerThatArrivesAfterLogoutDoesNotBringTheAccountBack() = runBlocking {
        signIn()
        backend.on("GET /api/me") { Thread.sleep(300); FakeBackend.Reply(200, FakeBackend.snapshot().toString()) }
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        val late = async(Dispatchers.Default) { m.refreshProfile() }
        waitFor("profile asked") { backend.count("GET /api/me") == 1 }
        m.logout()
        late.await()
        assertFalse(m.isSignedIn); assertNull(m.user); assertTrue(m.state.value.hosts.isEmpty())
        assertNull(storage.items[AuthManager.DEFAULT_ACCOUNT])
    }

    @Test fun aRefusedRefreshOfAnOldSessionDoesNotSignOutTheNewOne() = runBlocking {
        signIn(expires = clock + 30_000)
        backend.on("POST /api/auth/refresh") { Thread.sleep(400); FakeBackend.Reply(401, FakeBackend.error("revoked").toString()) }
        val m = manager(); m.verifyEmailOtp("a@b.co", "1")
        val late = async(Dispatchers.Default) { try { m.validAccessToken(); "tokens" } catch (e: AuthError.Unauthorized) { e.text } }
        waitFor("refresh started") { backend.count("POST /api/auth/refresh") == 1 }
        m.logout()
        signIn(access = "access-9", refresh = "refresh-9", user = "u2")
        m.verifyEmailOtp("b@b.co", "1")
        assertEquals("Not signed in", late.await())
        assertTrue("the new sign-in is still there", m.isSignedIn); assertEquals("u2", m.user?.id)
        assertTrue(storage.items[AuthManager.DEFAULT_ACCOUNT]!!.contains("refresh-9"))
    }

    // a sign-in waiting for the browser

    private fun oauthReplies() {
        backend.on("POST /api/auth/oauth/google/start", 200, JSONObject().put("authorizeUrl", "https://accounts.google.com/x"))
        backend.on("POST /api/auth/oauth/exchange") { FakeBackend.Reply(200, FakeBackend.authResponse().toString()) }
    }

    @Test fun aSignInWaitingForTheBrowserSurvivesAColdStartAndIsClearedAfterUse() = runBlocking {
        oauthReplies()
        val first = manager()
        val (_, pkce) = first.prepareOAuthLogin(AuthProviderKind.Google)
        val saved = storage.items["${AuthManager.DEFAULT_ACCOUNT}.pendingOAuth"]!!
        assertTrue(saved.contains(pkce.codeVerifier))
        // The process died: the next one reads the same store.
        val second = manager()
        assertEquals(pkce.state, second.state.value.pendingOAuth?.pkce?.state)
        assertTrue(second.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback?code=abc&state=${pkce.state}"))
        assertTrue(second.isSignedIn)
        assertEquals(pkce.codeVerifier, backend.requests.last { it.path.endsWith("exchange") }.json.getString("codeVerifier"))
        assertNull(second.state.value.pendingOAuth)
        assertNull("the verifier is gone from the store", storage.items["${AuthManager.DEFAULT_ACCOUNT}.pendingOAuth"])
        assertFalse(manager().state.value.pendingOAuth != null)
    }

    @Test fun aWaitingSignInExpiresAndIsDroppedFromTheStore() = runBlocking {
        oauthReplies()
        val first = manager()
        val (_, pkce) = first.prepareOAuthLogin(AuthProviderKind.Google)
        // Still fresh a minute short of the limit, on this manager and after a restart.
        clock += AuthManager.PENDING_TTL_MS - 60_000
        assertNotNull(manager().state.value.pendingOAuth)
        clock += 2 * 60_000
        assertFalse("too old, on the running manager", first.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback?code=abc&state=${pkce.state}"))
        assertNull(first.state.value.pendingOAuth)
        assertNull(storage.items["${AuthManager.DEFAULT_ACCOUNT}.pendingOAuth"])
        assertEquals(0, backend.count("POST /api/auth/oauth/exchange"))
        // After a restart an old entry is not restored either.
        val third = manager(); val (_, p2) = third.prepareOAuthLogin(AuthProviderKind.Google)
        clock += AuthManager.PENDING_TTL_MS + 1
        assertNull(manager().state.value.pendingOAuth)
        assertNull(storage.items["${AuthManager.DEFAULT_ACCOUNT}.pendingOAuth"])
        assertNotNull(p2)
    }

    @Test fun theCallbackOfAColdStartWaitsForTheSavedStateToBeRead() = runBlocking {
        oauthReplies()
        val first = manager()
        val (_, pkce) = first.prepareOAuthLogin(AuthProviderKind.Google)
        val second = manager(restoreOnInit = false)
        assertFalse(second.isRestored); assertFalse(second.isSignedIn)
        val handled = async(Dispatchers.Default) { second.handleIncomingOAuthCallbackUrl("ninevibe://auth/callback?code=abc&state=${pkce.state}") }
        delay(150)
        assertFalse("still waiting for the read", handled.isCompleted)
        second.restore()
        assertTrue(handled.await())
        assertTrue(second.isRestored); assertTrue(second.isSignedIn)
    }

    @Test fun thePausedReadRestoresTheAccountOnItsOwn() = runBlocking {
        signIn()
        manager().verifyEmailOtp("a@b.co", "1")
        val again = manager(restoreOnInit = false)
        assertFalse(again.isSignedIn)
        again.restore()
        assertTrue(again.isSignedIn); assertEquals("u1", again.user?.id)
    }

    @Test fun eachBackendKeepsItsOwnSavedAccount() = runBlocking {
        signIn()
        manager(account = "auth.session.v1@other").verifyEmailOtp("a@b.co", "1")
        assertFalse(manager().isSignedIn)
        assertTrue(manager(account = "auth.session.v1@other").isSignedIn)
    }

    // storage on its own thread

    @Test fun writesFollowTheOrderTheyWereAskedInAndASignOutCannotBeUndone() = runBlocking {
        signIn()
        val queued = ArrayList<Runnable>()
        val m = manager(executor = Executor { queued += it })
        m.verifyEmailOtp("a@b.co", "1")
        assertNull("nothing was written on the calling thread", storage.items[AuthManager.DEFAULT_ACCOUNT])
        m.logout()
        queued.forEach { it.run() }
        assertNull("the sign-out is the last word", storage.items[AuthManager.DEFAULT_ACCOUNT])
        assertFalse(manager().isSignedIn)
    }

    // the plan shown

    private val seed = ByteArray(32).also(SecureRandom()::nextBytes)
    private val signKey = Ed25519PrivateKeyParameters(seed, 0)
    private fun b64u(b: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(b)
    private fun entitlementToken(sub: String = "u1", status: String = "active", entitled: Boolean = true): String {
        val h = b64u(JSONObject().put("alg", "EdDSA").put("typ", "JWT").toString().toByteArray())
        val p = b64u(JSONObject().put("iss", "https://9vibe.cc").put("aud", "9vibe-entitlement").put("typ", "entitlement").put("sub", sub)
            .put("tier", "pro").put("status", status).put("autoRenew", true).put("isEntitled", entitled).put("trialEligible", false)
            .put("currentPeriodEnd", 1_900_000_000_000L).put("iat", 1_000_000_000L).put("exp", 2_000_000_000L).toString().toByteArray())
        val input = "$h.$p".toByteArray()
        val s = Ed25519Signer().apply { init(true, signKey); update(input, 0, input.size) }.generateSignature()
        return "$h.$p.${b64u(s)}"
    }

    private fun signInWithToken(token: String) {
        val snap = FakeBackend.authResponse().put("entitlementToken", token)
        snap.put("entitlement", JSONObject().put("tier", "pro").put("status", "active").put("provider", JSONObject.NULL).put("planId", JSONObject.NULL)
            .put("autoRenew", true).put("isEntitled", true).put("trialEligible", false))
        backend.on("POST /api/auth/email/verify", 200, snap)
        backend.on("GET /api/auth/providers", 200, JSONObject().put("issuer", "https://9vibe.cc")
            .put("entitlementPublicKey", Base64.getEncoder().encodeToString(signKey.generatePublicKey().encoded)).put("requireAuth", true)
            .put("requireSubscription", false).put("providers", JSONObject().put("emailOtp", true).put("apple", false).put("google", true).put("github", true)))
    }

    @Test fun thePlanShownIsOnlyOneTheBackendSigned() = runBlocking {
        signInWithToken(entitlementToken())
        val m = manager(); m.loadProviders(); m.verifyEmailOtp("a@b.co", "1")
        val plan = m.verifiedPlan()!!
        assertEquals("active", plan.status); assertTrue(plan.isEntitled); assertEquals(1_900_000_000_000L, plan.effectiveExpirationMs)
        // The cached copy says the same, but its token is not signed by the backend: no plan at all.
        signInWithToken("not-a-token")
        val forged = manager(account = "other"); forged.loadProviders(); forged.verifyEmailOtp("a@b.co", "1")
        assertTrue(forged.state.value.entitlement!!.isEntitled)
        assertNull(forged.verifiedPlan())
        // A token of another account does not count either.
        signInWithToken(entitlementToken(sub = "someone-else"))
        val other = manager(account = "other2"); other.loadProviders(); other.verifyEmailOtp("a@b.co", "1")
        assertNull(other.verifiedPlan())
    }
}
