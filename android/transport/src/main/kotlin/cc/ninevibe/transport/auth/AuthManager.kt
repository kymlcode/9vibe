package cc.ninevibe.transport.auth

import cc.ninevibe.transport.Credentials
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.concurrent.Executor

/** Where the sensitive auth values are kept: the Keystore-sealed store on the phone, memory in tests. Values are never logged. */
interface AuthSecretStorage {
    fun get(account: String): String?
    fun set(account: String, value: String)
    fun remove(account: String)
}

class InMemoryAuthSecretStorage : AuthSecretStorage {
    val items = mutableMapOf<String, String>()
    override fun get(account: String) = items[account]
    override fun set(account: String, value: String) { items[account] = value }
    override fun remove(account: String) { items.remove(account) }
}

/** What the screens observe. Tokens are not in here. */
data class AuthState(
    val user: AuthUser? = null,
    val identities: List<AuthIdentity> = emptyList(),
    val entitlement: AuthEntitlement? = null,
    val hosts: List<AuthLinkedHost> = emptyList(),
    val sessions: List<AuthDeviceSession> = emptyList(),
    val providers: AuthProvidersInfo? = null,
    val isBusy: Boolean = false,
    val pendingOAuth: AuthPendingOAuth? = null,
) {
    val isSignedIn: Boolean get() = user != null
}

/** What the browser (or the poll) hands back after a Google or GitHub sign-in. */
data class OAuthCallback(val code: String?, val state: String?, val mode: String?, val provider: String?, val error: String?, val errorDescription: String?) {
    companion object {
        private const val SCHEME = "ninevibe"

        /** Reads `ninevibe://auth/callback?...`; null when the URL is not ours. */
        fun parse(url: String): OAuthCallback? {
            val uri = try { URI(url) } catch (_: Exception) { return null }
            if (uri.scheme?.lowercase() != SCHEME || uri.host?.lowercase() != "auth") return null
            if (!(uri.path == "/callback" || uri.path.isNullOrEmpty())) return null
            val q = HashMap<String, String>()
            uri.rawQuery?.split('&')?.forEach { pair ->
                val i = pair.indexOf('=')
                if (i <= 0) return@forEach
                q[URLDecoder.decode(pair.substring(0, i), "UTF-8")] = URLDecoder.decode(pair.substring(i + 1), "UTF-8")
            }
            return OAuthCallback(q["code"], q["state"], q["mode"], q["provider"], q["error"], q["error_description"])
        }

        fun synthetic(code: String, state: String, mode: String?, provider: String?) = OAuthCallback(code, state, mode, provider, null, null)
    }
}

/**
 * Sign-in state and tokens, shared by every screen; port of `AuthManager.swift`: one refresh at a time and 60 s before the
 * access token ends, one retry after a 401, the local state cleared when the refresh itself is refused, and Google/GitHub
 * through the backend's double-PKCE flow with three delivery channels (browser redirect, deep link, poll) that may all arrive.
 *
 * Storage (the Keystore on the phone) is slow, so the app passes [storageExecutor] (one background thread: writes stay in
 * order) and sets [restoreOnInit] false to read the saved account with [restore] off the main thread; tests leave both at
 * their defaults and everything runs inline. A sign-out wins over any reply that was still on its way ([generation]).
 * A Google or GitHub sign-in that is waiting for the browser is kept in the same sealed storage for [pendingTtlMs], so a
 * callback that starts the app cold can still finish it.
 */
class AuthManager(
    val client: AuthClient,
    private val storage: AuthSecretStorage,
    private val deviceId: () -> String,
    private val platform: String,
    private val deviceName: () -> String? = { null },
    private val storageAccount: String = DEFAULT_ACCOUNT,
    private val nowMs: () -> Long = System::currentTimeMillis,
    private val storageExecutor: Executor? = null,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    restoreOnInit: Boolean = true,
    private val pendingTtlMs: Long = PENDING_TTL_MS,
) {
    private val _state = MutableStateFlow(AuthState())
    val state: StateFlow<AuthState> = _state

    /** The signed-in user changed (`null` to a user, one user to another, a user to `null`). */
    var onAccountChange: ((previousUserId: String?, newUserId: String?) -> Unit)? = null

    private val lock = Any()
    private var sessionId: String? = null
    private var accessToken: String? = null
    private var accessExpiresAt = 0L
    private var refreshToken: String? = null
    private var entitlementToken: String? = null
    private var entitlementPublicKey: String? = null
    private var issuer: String? = null
    private var cachedIdentity: CloudProofIdentity? = null
    private val refreshLock = Mutex()
    private val completedStates = HashSet<String>()
    private val inFlight = HashMap<String, CompletableDeferred<Unit>>()
    /** Counts sign-outs: a reply that was on its way when one happened is dropped instead of restoring the account. */
    private var generation = 0L
    private val pendingAccount = "$storageAccount.pendingOAuth"
    private val restored = CompletableDeferred<Unit>()

    init { if (restoreOnInit) { applyStored(readStored()); restored.complete(Unit) } }

    /** True once the saved account (and a waiting browser sign-in) has been read. */
    val isRestored: Boolean get() = restored.isCompleted

    /** Reads the saved account off the calling thread (a no-op when [restoreOnInit] already did). */
    suspend fun restore() {
        if (restored.isCompleted) return
        val stored = withContext(io) { readStored() }
        applyStored(stored)
        restored.complete(Unit)
    }

    suspend fun awaitRestored() { restored.await() }

    val isSignedIn: Boolean get() = _state.value.user != null && synchronized(lock) { refreshToken != null }
    val user: AuthUser? get() = _state.value.user

    /** Key and issuer a local host needs to check Cloud Connect mints. */
    val effectiveCloudMintPublicKey: String? get() = _state.value.providers?.effectiveCloudMintPublicKey ?: entitlementPublicKey
    val effectiveIssuer: String? get() = _state.value.providers?.issuer ?: issuer

    fun cloudProofIdentity(): CloudProofIdentity = synchronized(lock) {
        cachedIdentity ?: CloudProofIdentity.loadOrCreate(storage).also { cachedIdentity = it }
    }

    /** Offline-checked entitlement claims, or null when the token does not verify. */
    fun verifiedEntitlement(): VerifiedEntitlementClaims? {
        val token = entitlementToken ?: return null
        val pub = entitlementPublicKey ?: _state.value.providers?.entitlementPublicKey ?: return null
        val uid = _state.value.user?.id ?: return null
        return EntitlementVerifier.verify(token, pub, issuer ?: _state.value.providers?.issuer, uid, nowMs())
    }

    /**
     * The plan the screens show: only what the backend's signature vouches for (an unsigned or expired claim reads as no
     * plan). The raw [AuthState.entitlement] is kept for the sign-in flow but is not shown as the plan.
     */
    fun verifiedPlan(): AuthEntitlement? = verifiedEntitlement()?.let { c ->
        AuthEntitlement(c.tier, c.status, c.provider, c.planId, c.autoRenew, c.isEntitled, c.trialEligible, null, c.trialEndsAt, null, c.currentPeriodEnd)
    }

    // discovery

    suspend fun loadProviders() {
        val info = try { client.fetchProviders() } catch (e: AuthError) { return }    // offline: keep what was cached
        synchronized(lock) { entitlementPublicKey = info.entitlementPublicKey; issuer = info.issuer }
        _state.update { it.copy(providers = info) }
        persistIfSignedIn()
    }

    /** Provider list and, when signed in, a check and refresh of the session and the account. */
    suspend fun bootstrap() {
        loadProviders()
        if (isSignedIn) try { refreshProfile() } catch (_: AuthError) {}
    }

    // email code

    suspend fun startEmailOtp(email: String, linkToCurrentAccount: Boolean = false): EmailOtpStart {
        val token = if (linkToCurrentAccount) validAccessToken() else null
        return client.startEmailOtp(email.trim(), if (linkToCurrentAccount) "link" else "login", token)
    }

    suspend fun verifyEmailOtp(email: String, code: String, linkToCurrentAccount: Boolean = false) = busy {
        val e = email.trim(); val c = code.trim()
        if (linkToCurrentAccount) {
            applySnapshot(client.linkEmailOtp(e, c, validAccessToken()))
        } else {
            applyAuthResponse(client.verifyEmailOtp(e, c, deviceId(), platform, deviceName()))
        }
    }

    // Google and GitHub: OAuth 2.0 with PKCE on both legs

    /** The authorize URL to open in the browser; remembers what the return must match. */
    suspend fun prepareOAuthLogin(provider: AuthProviderKind, redirectUri: String = AuthClient.OAUTH_REDIRECT): Pair<String, AuthPkce> {
        val pkce = AuthPkce.generate()
        val url = client.oauthStartUrl(provider, pkce, redirectUri, deviceId(), platform, deviceName())
        setPending(AuthPendingOAuth(provider, pkce, false, nowMs()))
        return url to pkce
    }

    suspend fun prepareOAuthLink(provider: AuthProviderKind, redirectUri: String = AuthClient.OAUTH_REDIRECT): Pair<String, AuthPkce> {
        val pkce = AuthPkce.generate()
        val url = client.oauthLinkStartUrl(provider, pkce, redirectUri, deviceId(), platform, deviceName(), validAccessToken())
        setPending(AuthPendingOAuth(provider, pkce, true, nowMs()))
        return url to pkce
    }

    fun clearPendingOAuth(state: String? = null) {
        var cleared = false
        _state.update { s -> if (state == null || s.pendingOAuth?.pkce?.state == state) { cleared = true; s.copy(pendingOAuth = null) } else { cleared = false; s } }
        if (cleared) store { try { storage.remove(pendingAccount) } catch (_: Exception) {} }
    }

    private fun setPending(p: AuthPendingOAuth) {
        _state.update { it.copy(pendingOAuth = p) }
        val json = JSONObject().put("provider", p.provider.wire).put("codeVerifier", p.pkce.codeVerifier).put("state", p.pkce.state)
            .put("link", p.linkToCurrentAccount).put("createdAtMs", p.createdAtMs).toString()
        store { try { storage.set(pendingAccount, json) } catch (_: Exception) {} }
    }

    /** The waiting sign-in, or null when none is (an old one is dropped here). */
    private fun livePending(): AuthPendingOAuth? {
        val p = _state.value.pendingOAuth ?: return null
        if (nowMs() - p.createdAtMs > pendingTtlMs) { clearPendingOAuth(p.pkce.state); return null }
        return p
    }

    /** A `ninevibe://auth/callback?...` link the system delivered. True when it was ours and finished (or had finished) the pending sign-in. */
    suspend fun handleIncomingOAuthCallbackUrl(url: String): Boolean {
        val cb = OAuthCallback.parse(url) ?: return false
        // A link without a state cannot be ours (any app on the phone can send this scheme): refused, not even looked at.
        val state = cb.state?.takeIf { it.isNotEmpty() } ?: return false
        awaitRestored()
        if (synchronized(lock) { state in completedStates }) return true
        val pending = livePending() ?: return false
        if (state != pending.pkce.state) return false
        completeOAuthCallback(cb, pending.pkce, pending.linkToCurrentAccount)
        return true
    }

    /** One look at the poll for the pending sign-in (when the app comes back to the foreground). True when it finished cleanly. */
    suspend fun pollPendingOAuthOnce(): Boolean {
        awaitRestored()
        val pending = livePending() ?: return false
        if (synchronized(lock) { pending.pkce.state in completedStates }) { clearPendingOAuth(); return true }
        val res = client.pollOAuth(pending.pkce.state, pending.pkce.codeVerifier)
        when (res.status) {
            "ready" -> {
                val code = res.code?.takeIf { it.isNotEmpty() } ?: return false
                completeOAuthCallback(OAuthCallback.synthetic(code, pending.pkce.state, res.mode, res.provider), pending.pkce, pending.linkToCurrentAccount)
                return true
            }
            "consumed" -> {
                synchronized(lock) { completedStates += pending.pkce.state }
                clearPendingOAuth()
                try { refreshProfile() } catch (_: AuthError) {}
                return true
            }
            "error" -> {
                clearPendingOAuth()
                if (res.error == "access_denied") throw AuthError.Cancelled
                throw AuthError.Unauthorized((res.errorDescription ?: res.error ?: "Authentication failed").replace("+", " "))
            }
            "expired" -> { clearPendingOAuth(); return false }
            else -> return false
        }
    }

    /**
     * Polls until the backend records a ready code, an error or the time runs out. It races the browser redirect and the
     * deep link, so a browser that blocks the custom scheme still ends in the app.
     */
    suspend fun waitForOAuthPoll(pkce: AuthPkce, intervalMs: Long = 1_200, graceMs: Long = 1_500, timeoutMs: Long = 900_000): OAuthCallback {
        val deadline = nowMs() + timeoutMs
        delay(graceMs)      // the direct redirect usually wins with no extra request
        while (currentCoroutineContext().isActive && nowMs() < deadline) {
            if (synchronized(lock) { pkce.state in completedStates }) throw AuthError.Cancelled
            val res = try { client.pollOAuth(pkce.state, pkce.codeVerifier) } catch (_: AuthError) { null }
            if (res != null) when (res.status) {
                "ready" -> res.code?.takeIf { it.isNotEmpty() }?.let { return OAuthCallback.synthetic(it, pkce.state, res.mode, res.provider) }
                "error" -> {
                    if (res.error == "access_denied") throw AuthError.Cancelled
                    throw AuthError.Unauthorized((res.errorDescription ?: res.error ?: "Authentication failed").replace("+", " "))
                }
                "expired" -> throw AuthError.Unauthorized("Sign-in session expired. Please try again.")
                // Another channel already exchanged the code.
                "consumed" -> return OAuthCallback.synthetic(CONSUMED, pkce.state, res.mode, res.provider)
            }
            delay(intervalMs)
        }
        throw AuthError.Unauthorized("Sign-in timed out. Please try again.")
    }

    /** Finishes a sign-in or a link from the code in `cb`. The browser, the deep link and the poll may all deliver: one exchange runs. */
    suspend fun completeOAuthCallback(cb: OAuthCallback, pkce: AuthPkce, linkToCurrentAccount: Boolean = false) {
        if (synchronized(lock) { pkce.state in completedStates }) { clearPendingOAuth(pkce.state); return }
        val mine = CompletableDeferred<Unit>()
        val existing = synchronized(lock) { inFlight[pkce.state] ?: run { inFlight[pkce.state] = mine; null } }
        if (existing != null) return existing.await()
        try {
            busy { exchange(cb, pkce, linkToCurrentAccount) }
            mine.complete(Unit)
        } catch (e: Throwable) {
            mine.completeExceptionally(e)
            throw e
        } finally {
            synchronized(lock) { inFlight.remove(pkce.state) }
        }
    }

    private suspend fun exchange(cb: OAuthCallback, pkce: AuthPkce, link: Boolean) {
        if (cb.state != pkce.state) throw AuthError.Unauthorized("OAuth state mismatch")
        cb.error?.let { err ->
            if (err == "access_denied") throw AuthError.Cancelled
            throw AuthError.Unauthorized((cb.errorDescription ?: err).replace("+", " "))
        }
        val code = cb.code?.takeIf { it.isNotEmpty() } ?: throw AuthError.Unauthorized("Missing authorization code")
        if (code == CONSUMED) {
            synchronized(lock) { completedStates += pkce.state }
            clearPendingOAuth(pkce.state)
            if (isSignedIn) try { refreshProfile() } catch (_: AuthError) {}
            return
        }
        if (link || cb.mode == "link") applySnapshot(client.exchangeOAuthLinkCode(code, pkce.codeVerifier))
        else applyAuthResponse(client.exchangeOAuthCode(code, pkce.codeVerifier, deviceId(), platform, deviceName()))
        synchronized(lock) { completedStates += pkce.state }
        clearPendingOAuth(pkce.state)
    }

    // tokens

    /** A token good for at least a minute; refreshed first when it is not. */
    suspend fun validAccessToken(): String {
        synchronized(lock) { accessToken?.takeIf { accessExpiresAt > nowMs() + 60_000 } }?.let { return it }
        return refreshTokensSingleFlight().accessToken
    }

    private suspend fun refreshTokensSingleFlight(): AuthSessionTokens {
        val used = synchronized(lock) { refreshToken } ?: throw AuthError.Unauthorized("Not signed in")
        return refreshLock.withLock {
            // A caller ahead of this one may have rotated the token already.
            val now = synchronized(lock) { refreshToken }
            if (now == null) throw AuthError.Unauthorized("Not signed in")
            if (now != used) {
                val current = synchronized(lock) { accessToken?.let { t -> AuthSessionTokens(sessionId ?: "", t, now, 0, accessExpiresAt) } }
                if (current != null) return@withLock current
            }
            val gen = synchronized(lock) { generation }
            try {
                val res = client.refresh(used, deviceName())
                // A sign-out while the server was answering wins: the new tokens are dropped, not stored.
                if (!applyAuthResponse(res, gen)) throw AuthError.Unauthorized("Not signed in")
                res.session
            } catch (e: AuthError.Unauthorized) {
                // Another sign-out or sign-in came first: that account is not this reply's to end.
                if (clearLocalAccountState(gen)) throw AuthError.Unauthorized("Session expired. Please sign in again.")
                throw AuthError.Unauthorized("Not signed in")
            }
        }
    }

    /** An account call whose answer is applied only if nobody signed out meanwhile. */
    private suspend fun snapshotOp(op: suspend (String) -> AuthAccountSnapshot) {
        val gen = synchronized(lock) { generation }
        val snap = withFreshToken(op)
        applySnapshot(snap, gen)
    }

    private suspend fun <T> withFreshToken(op: suspend (String) -> T): T {
        val token = validAccessToken()
        return try { op(token) } catch (e: AuthError.Unauthorized) { op(refreshTokensSingleFlight().accessToken) }
    }

    // account

    suspend fun refreshProfile() { snapshotOp { client.fetchMe(it) } }

    suspend fun updateDisplayName(name: String) = busy { snapshotOp { client.updateDisplayName(name, it) } }

    suspend fun refreshSessions() { val list = withFreshToken { client.listSessions(it) }; _state.update { it.copy(sessions = list) } }

    suspend fun revokeSession(id: String) = busy {
        withFreshToken { client.revokeSession(id, it) }
        if (id == synchronized(lock) { sessionId }) clearLocalAccountState() else _state.update { s -> s.copy(sessions = s.sessions.filterNot { it.id == id }) }
    }

    suspend fun unlinkIdentity(provider: AuthProviderKind) = busy { snapshotOp { client.unlinkIdentity(provider, it) } }

    suspend fun refreshHosts(): List<AuthLinkedHost> {
        val gen = synchronized(lock) { generation }
        val res = withFreshToken { client.fetchHosts(it) }
        if (isCurrent(gen)) {
            _state.update { it.copy(hosts = res.hosts) }
            applyFirstMobilePairedAt(res.firstMobilePairedAt)
            persistIfSignedIn()
        }
        return res.hosts
    }

    /** Best effort, as on the iPhone: a failure here never blocks the connection that triggered it. */
    suspend fun linkHost(apiKeyHead: String, label: String?, hasPairedPhone: Boolean? = null) {
        if (!isSignedIn) return
        val gen = synchronized(lock) { generation }
        val updated = try { withFreshToken { client.linkHost(apiKeyHead, label, hasPairedPhone, it) } } catch (_: AuthError) { return }
        if (!isCurrent(gen)) return
        _state.update { it.copy(hosts = updated) }
        if (updated.any { it.isAutoConnectEnabled } && _state.value.user?.firstMobilePairedAt == null) applyFirstMobilePairedAt(nowMs())
        persistIfSignedIn()
    }

    /** The first QR pairing of this account is done on a phone: later devices of the account may connect on their own. */
    suspend fun confirmQrPair(apiKeyHead: String, label: String? = null) {
        if (!isSignedIn) return
        val gen = synchronized(lock) { generation }
        val res = try { withFreshToken { client.confirmQrPair(apiKeyHead, label, it) } } catch (_: AuthError) { return }
        if (!isCurrent(gen)) return
        _state.update { it.copy(hosts = res.hosts) }
        applyFirstMobilePairedAt(res.firstMobilePairedAt)
        persistIfSignedIn()
    }

    /** A single-use bootstrap for a linked computer: the mint (where it is, its keys) and the signed proof for the handshake. */
    suspend fun connectCloudHost(apiKeyHead: String): Pair<CloudConnectMint, Credentials.CloudBootstrap> {
        val identity = withContext(io) { cloudProofIdentity() }       // the first call reads or makes a key in the Keystore
        val id = deviceId(); val name = deviceName()
        val mint = withFreshToken { client.connectCloudHost(apiKeyHead, id, name, identity.publicKeyBase64, it) }
        return mint to identity.makeRedeemBootstrap(mint.apiKeyHead, id, mint.bootstrapToken, nowMs())
    }

    suspend fun unlinkHost(apiKeyHead: String) {
        val gen = synchronized(lock) { generation }
        val updated = withFreshToken { client.unlinkHost(apiKeyHead, it) }
        if (!isCurrent(gen)) return
        _state.update { it.copy(hosts = updated) }
        persistIfSignedIn()
    }

    /** Clears the phone first, then tells the server (which may be unreachable). */
    suspend fun logout() = busy {
        val access: String?; val refresh: String?
        synchronized(lock) { access = accessToken; refresh = refreshToken }
        clearLocalAccountState()
        try { client.logout(access, refresh) } catch (_: AuthError) {}
    }

    suspend fun logoutAll(keepCurrent: Boolean) = busy {
        withFreshToken { client.logoutAll(keepCurrent, it) }
        if (keepCurrent) try { refreshSessions() } catch (_: AuthError) {} else clearLocalAccountState()
    }

    suspend fun deleteAccount() = busy {
        withFreshToken { client.deleteAccount(it) }
        clearLocalAccountState()
    }

    private suspend fun <T> busy(block: suspend () -> T): T {
        _state.update { it.copy(isBusy = true) }
        try { return block() } finally { _state.update { it.copy(isBusy = false) } }
    }

    // persistence and clean transitions

    /** False (and nothing stored) when [expectedGeneration] is given and a sign-out happened since. */
    private fun applyAuthResponse(res: AuthResponse, expectedGeneration: Long? = null): Boolean {
        val prev: String?
        synchronized(lock) {
            if (expectedGeneration != null && generation != expectedGeneration) return false
            prev = _state.value.user?.id
            sessionId = res.session.id; accessToken = res.session.accessToken; accessExpiresAt = res.session.expiresAt; refreshToken = res.session.refreshToken
            applyAccount(res.snapshot)
            persistIfSignedIn()
        }
        if (prev != res.snapshot.user.id) {
            _state.update { it.copy(sessions = emptyList()) }
            onAccountChange?.invoke(prev, res.snapshot.user.id)
        }
        return true
    }

    private fun applySnapshot(snap: AuthAccountSnapshot, expectedGeneration: Long? = null) {
        val prev: String?
        synchronized(lock) {
            if (expectedGeneration != null && generation != expectedGeneration) return
            prev = _state.value.user?.id
            applyAccount(snap)
            persistIfSignedIn()
        }
        if (prev != snap.user.id) onAccountChange?.invoke(prev, snap.user.id)
    }

    private fun isCurrent(gen: Long) = synchronized(lock) { generation == gen }

    private fun applyAccount(s: AuthAccountSnapshot) {
        synchronized(lock) { entitlementToken = s.entitlementToken }
        _state.update { it.copy(user = s.user, identities = s.identities, entitlement = s.entitlement, hosts = s.hosts) }
    }

    private fun applyFirstMobilePairedAt(ts: Long?) {
        val u = _state.value.user ?: return
        if (ts == null || u.firstMobilePairedAt != null) return
        _state.update { it.copy(user = u.copy(firstMobilePairedAt = ts)) }
    }

    /** Signs out on this phone. With [onlyIfGeneration] it does nothing (false) when another sign-out or sign-in came first. */
    private fun clearLocalAccountState(onlyIfGeneration: Long? = null): Boolean {
        val prev: String?
        synchronized(lock) {
            if (onlyIfGeneration != null && generation != onlyIfGeneration) return false
            generation++
            prev = _state.value.user?.id
            sessionId = null; accessToken = null; accessExpiresAt = 0; refreshToken = null; entitlementToken = null
            _state.update { it.copy(user = null, identities = emptyList(), entitlement = null, hosts = emptyList(), sessions = emptyList()) }
            store { try { storage.remove(storageAccount) } catch (_: Exception) {} }
        }
        if (prev != null) onAccountChange?.invoke(prev, null)
        return true
    }

    private fun persistIfSignedIn() {
        synchronized(lock) {
            val s = _state.value
            val user = s.user ?: return
            val text = JSONObject()
                .put("sessionId", sessionId ?: return).put("accessToken", accessToken ?: return).put("accessExpiresAt", accessExpiresAt)
                .put("refreshToken", refreshToken ?: return).put("user", user.toJson())
                .put("identities", JSONArray(s.identities.map { it.toJson() }))
                .put("entitlement", (s.entitlement ?: return).toJson()).put("entitlementToken", entitlementToken ?: return)
                .put("entitlementPublicKey", entitlementPublicKey ?: s.providers?.entitlementPublicKey ?: JSONObject.NULL)
                .put("issuer", issuer ?: s.providers?.issuer ?: JSONObject.NULL)
                .put("hosts", JSONArray(s.hosts.map { it.toJson() }))
                .toString()
            store { try { storage.set(storageAccount, text) } catch (_: Exception) {} }
        }
    }

    /** Runs a storage write now, or on the storage thread in the order it was asked (called under [lock], so writes follow state changes). */
    private fun store(op: () -> Unit) { storageExecutor?.execute(op) ?: op() }

    /** What was saved: the account and, when one is still fresh, the sign-in that was waiting for the browser. */
    private class Stored(val o: JSONObject?, val pending: AuthPendingOAuth?)

    private fun readStored(): Stored {
        val raw = try { storage.get(storageAccount) } catch (_: Exception) { null }
        val account = raw?.let { try { JSONObject(it) } catch (_: Exception) { null } }
        val pendingRaw = try { storage.get(pendingAccount) } catch (_: Exception) { null }
        var pending: AuthPendingOAuth? = null
        if (pendingRaw != null) {
            pending = try {
                val p = JSONObject(pendingRaw)
                val kind = AuthProviderKind.fromWire(p.str("provider"))
                val verifier = p.str("codeVerifier"); val state = p.str("state"); val at = p.long("createdAtMs")
                if (kind != null && verifier != null && state != null && at != null && nowMs() - at <= pendingTtlMs && nowMs() >= at - 60_000)
                    AuthPendingOAuth(kind, AuthPkce(verifier, state), p.bool("link") ?: false, at) else null
            } catch (_: Exception) { null }
            if (pending == null) try { storage.remove(pendingAccount) } catch (_: Exception) {}
        }
        return Stored(account, pending)
    }

    private fun applyStored(stored: Stored) {
        val o = stored.o
        if (o != null && _state.value.user == null) {
            val user = AuthUser.parse(o.optJSONObject("user") ?: JSONObject())
            val entitlement = o.optJSONObject("entitlement")?.let(AuthEntitlement::parse)
            val refresh = o.str("refreshToken")
            if (user != null && entitlement != null && refresh != null) {
                synchronized(lock) {
                    sessionId = o.str("sessionId"); accessToken = o.str("accessToken"); accessExpiresAt = o.long("accessExpiresAt") ?: 0
                    refreshToken = refresh; entitlementToken = o.str("entitlementToken")
                    entitlementPublicKey = o.str("entitlementPublicKey"); issuer = o.str("issuer")
                }
                val identities = o.optJSONArray("identities")?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it)?.let(AuthIdentity::parse) } } ?: emptyList()
                val hosts = o.optJSONArray("hosts")?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it)?.let(AuthLinkedHost::parse) } } ?: emptyList()
                _state.update { it.copy(user = user, identities = identities, entitlement = entitlement, hosts = hosts) }
            }
        }
        stored.pending?.let { p -> _state.update { if (it.pendingOAuth == null) it.copy(pendingOAuth = p) else it } }
    }

    companion object {
        const val DEFAULT_ACCOUNT = "auth.session.v1"
        /** How long a sign-in that left for the browser may still be finished (the poll gives up at the same time). */
        const val PENDING_TTL_MS = 15 * 60_000L
        /** Stands for a code another delivery channel already used. */
        const val CONSUMED = "__consumed__"
        fun urlEncode(s: String): String = URLEncoder.encode(s, "UTF-8")
    }
}
