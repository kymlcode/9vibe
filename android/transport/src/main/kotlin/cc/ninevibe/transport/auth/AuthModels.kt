package cc.ninevibe.transport.auth

import org.json.JSONArray
import org.json.JSONObject

/** `null` for a missing or JSON-null value (`optString` would turn it into the text "null"). */
internal fun JSONObject.str(key: String): String? = if (isNull(key)) null else opt(key) as? String
internal fun JSONObject.long(key: String): Long? = if (isNull(key)) null else (opt(key) as? Number)?.toLong()
internal fun JSONObject.bool(key: String): Boolean? = if (isNull(key)) null else opt(key) as? Boolean
private fun <T> JSONArray?.mapObjects(f: (JSONObject) -> T?): List<T> =
    if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it)?.let(f) }
private fun JSONObject.putOpt2(key: String, v: Any?): JSONObject = put(key, v ?: JSONObject.NULL)

/** The sign-in methods the backend knows (`GET /api/auth/providers`). */
enum class AuthProviderKind(val wire: String) {
    EmailOtp("email_otp"), Apple("apple"), Google("google"), Github("github");

    companion object { fun fromWire(s: String?): AuthProviderKind? = entries.firstOrNull { it.wire == s } }
}

data class AuthProvidersInfo(
    val issuer: String,
    val entitlementPublicKey: String,
    val cloudMintPublicKey: String?,
    val requireAuth: Boolean,
    val requireSubscription: Boolean,
    val emailOtp: Boolean, val apple: Boolean, val google: Boolean, val github: Boolean,
) {
    val effectiveCloudMintPublicKey: String get() = cloudMintPublicKey ?: entitlementPublicKey

    companion object {
        fun parse(o: JSONObject): AuthProvidersInfo? {
            val flags = o.optJSONObject("providers") ?: return null
            return AuthProvidersInfo(
                issuer = o.str("issuer") ?: return null,
                entitlementPublicKey = o.str("entitlementPublicKey") ?: return null,
                cloudMintPublicKey = o.str("cloudMintPublicKey"),
                requireAuth = o.bool("requireAuth") ?: false,
                requireSubscription = o.bool("requireSubscription") ?: false,
                emailOtp = flags.bool("emailOtp") ?: false, apple = flags.bool("apple") ?: false,
                google = flags.bool("google") ?: false, github = flags.bool("github") ?: false,
            )
        }
    }
}

data class AuthUser(
    val id: String,
    val email: String?,
    val emailVerified: Boolean,
    val displayName: String?,
    val avatarUrl: String?,
    val status: String,
    val createdAt: Long,
    val firstMobilePairedAt: Long? = null,
) {
    /** What the person is called on screen; never empty. */
    val primaryLabel: String
        get() {
            displayName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
            email?.takeIf { it.isNotEmpty() }?.let { return it }
            return "TAO User"
        }

    /** Two letters for the avatar circle. */
    val initials: String
        get() {
            val parts = primaryLabel.split(Regex("[\\s@.\\-_]+")).filter { it.isNotEmpty() }
            if (parts.size >= 2) return (parts[0].take(1) + parts[1].take(1)).uppercase()
            return primaryLabel.take(2).uppercase()
        }

    fun toJson(): JSONObject = JSONObject().put("id", id).putOpt2("email", email).put("emailVerified", emailVerified)
        .putOpt2("displayName", displayName).putOpt2("avatarUrl", avatarUrl).put("status", status).put("createdAt", createdAt)
        .putOpt2("firstMobilePairedAt", firstMobilePairedAt)

    companion object {
        fun parse(o: JSONObject): AuthUser? = AuthUser(
            id = o.str("id") ?: return null, email = o.str("email"), emailVerified = o.bool("emailVerified") ?: false,
            displayName = o.str("displayName"), avatarUrl = o.str("avatarUrl"), status = o.str("status") ?: "active",
            createdAt = o.long("createdAt") ?: 0, firstMobilePairedAt = o.long("firstMobilePairedAt"),
        )
    }
}

data class AuthIdentity(
    val provider: AuthProviderKind,
    val email: String?, val displayName: String?, val avatarUrl: String?,
    val linkedAt: Long, val lastUsedAt: Long,
) {
    fun toJson(): JSONObject = JSONObject().put("provider", provider.wire).putOpt2("email", email).putOpt2("displayName", displayName)
        .putOpt2("avatarUrl", avatarUrl).put("linkedAt", linkedAt).put("lastUsedAt", lastUsedAt)

    companion object {
        fun parse(o: JSONObject): AuthIdentity? = AuthIdentity(
            AuthProviderKind.fromWire(o.str("provider")) ?: return null,
            o.str("email"), o.str("displayName"), o.str("avatarUrl"), o.long("linkedAt") ?: 0, o.long("lastUsedAt") ?: 0,
        )
    }
}

data class AuthEntitlement(
    val tier: String, val status: String, val provider: String?, val planId: String?,
    val autoRenew: Boolean, val isEntitled: Boolean, val trialEligible: Boolean,
    val trialStartedAt: Long?, val trialEndsAt: Long?, val currentPeriodStart: Long?, val currentPeriodEnd: Long?,
) {
    /** Milliseconds since the epoch when the plan or trial ends, if it does. */
    val effectiveExpirationMs: Long? get() = if (status == "trialing") (trialEndsAt ?: currentPeriodEnd) else currentPeriodEnd

    fun toJson(): JSONObject = JSONObject().put("tier", tier).put("status", status).putOpt2("provider", provider).putOpt2("planId", planId)
        .put("autoRenew", autoRenew).put("isEntitled", isEntitled).put("trialEligible", trialEligible)
        .putOpt2("trialStartedAt", trialStartedAt).putOpt2("trialEndsAt", trialEndsAt)
        .putOpt2("currentPeriodStart", currentPeriodStart).putOpt2("currentPeriodEnd", currentPeriodEnd)

    companion object {
        fun parse(o: JSONObject): AuthEntitlement? = AuthEntitlement(
            tier = o.str("tier") ?: return null, status = o.str("status") ?: return null,
            provider = o.str("provider"), planId = o.str("planId"),
            autoRenew = o.bool("autoRenew") ?: false, isEntitled = o.bool("isEntitled") ?: false, trialEligible = o.bool("trialEligible") ?: false,
            trialStartedAt = o.long("trialStartedAt"), trialEndsAt = o.long("trialEndsAt"),
            currentPeriodStart = o.long("currentPeriodStart"), currentPeriodEnd = o.long("currentPeriodEnd"),
        )
    }
}

data class AuthHostKeys(val ed: String, val x: String) {
    fun toJson(): JSONObject = JSONObject().put("ed", ed).put("x", x)
    companion object { fun parse(o: JSONObject?): AuthHostKeys? = if (o == null) null else AuthHostKeys(o.str("ed") ?: return null, o.str("x") ?: return null) }
}

data class AuthLinkedHost(
    val apiKeyHead: String, val label: String?, val linkedAt: Long, val lastSeenAt: Long,
    val firstQrPairedAt: Long? = null, val online: Boolean? = null, val canAutoConnect: Boolean? = null, val hostKeys: AuthHostKeys? = null,
) {
    val id: String get() = apiKeyHead
    val isOnline: Boolean get() = online ?: false
    val isAutoConnectEnabled: Boolean get() = canAutoConnect ?: (firstQrPairedAt != null)

    fun toJson(): JSONObject = JSONObject().put("apiKeyHead", apiKeyHead).putOpt2("label", label).put("linkedAt", linkedAt).put("lastSeenAt", lastSeenAt)
        .putOpt2("firstQrPairedAt", firstQrPairedAt).putOpt2("online", online).putOpt2("canAutoConnect", canAutoConnect).putOpt2("hostKeys", hostKeys?.toJson())

    companion object {
        fun parse(o: JSONObject): AuthLinkedHost? = AuthLinkedHost(
            o.str("apiKeyHead") ?: return null, o.str("label"), o.long("linkedAt") ?: 0, o.long("lastSeenAt") ?: 0,
            o.long("firstQrPairedAt"), o.bool("online"), o.bool("canAutoConnect"), AuthHostKeys.parse(o.optJSONObject("hostKeys")),
        )
    }
}

/** `POST /api/me/hosts/<head>/connect`: where the computer is and the single-use bootstrap token. The token is never logged. */
data class CloudConnectMint(
    val apiKeyHead: String, val label: String?, val tunnelUrl: String, val hostKeys: AuthHostKeys,
    val bootstrapToken: String, val expiresAt: Long, val requiresApproval: Boolean,
) {
    override fun toString() = "CloudConnectMint(apiKeyHead=$apiKeyHead, expiresAt=$expiresAt)"

    companion object {
        fun parse(o: JSONObject): CloudConnectMint? = CloudConnectMint(
            o.str("apiKeyHead") ?: return null, o.str("label"), o.str("tunnelUrl") ?: return null,
            AuthHostKeys.parse(o.optJSONObject("hostKeys")) ?: return null, o.str("bootstrapToken") ?: return null,
            o.long("expiresAt") ?: 0, o.bool("requiresApproval") ?: false,
        )
    }
}

data class AuthDeviceSession(
    val id: String, val deviceId: String, val platform: String, val deviceName: String?, val ipAddress: String?,
    val createdAt: Long, val lastUsedAt: Long, val expiresAt: Long, val current: Boolean,
) {
    companion object {
        fun parse(o: JSONObject): AuthDeviceSession? = AuthDeviceSession(
            o.str("id") ?: return null, o.str("deviceId") ?: "", o.str("platform") ?: "", o.str("deviceName"), o.str("ipAddress"),
            o.long("createdAt") ?: 0, o.long("lastUsedAt") ?: 0, o.long("expiresAt") ?: 0, o.bool("current") ?: false,
        )
    }
}

data class AuthSessionTokens(val id: String, val accessToken: String, val refreshToken: String, val expiresIn: Int, val expiresAt: Long) {
    /** Never the tokens. */
    override fun toString() = "AuthSessionTokens(id=$id, expiresAt=$expiresAt)"

    companion object {
        fun parse(o: JSONObject?): AuthSessionTokens? = if (o == null) null else AuthSessionTokens(
            o.str("id") ?: return null, o.str("accessToken") ?: return null, o.str("refreshToken") ?: return null,
            (o.opt("expiresIn") as? Number)?.toInt() ?: 0, o.long("expiresAt") ?: return null,
        )
    }
}

/** The account as the backend shows it (`GET /api/me`, link replies). */
data class AuthAccountSnapshot(
    val user: AuthUser, val identities: List<AuthIdentity>, val entitlement: AuthEntitlement,
    val entitlementToken: String, val hosts: List<AuthLinkedHost>,
) {
    companion object {
        fun parse(o: JSONObject): AuthAccountSnapshot? = AuthAccountSnapshot(
            AuthUser.parse(o.optJSONObject("user") ?: return null) ?: return null,
            o.optJSONArray("identities").mapObjects(AuthIdentity::parse),
            AuthEntitlement.parse(o.optJSONObject("entitlement") ?: return null) ?: return null,
            o.str("entitlementToken") ?: return null,
            o.optJSONArray("hosts").mapObjects(AuthLinkedHost::parse),
        )
    }
}

/** A snapshot plus the new session (sign-in and refresh). */
data class AuthResponse(val snapshot: AuthAccountSnapshot, val session: AuthSessionTokens) {
    companion object {
        fun parse(o: JSONObject): AuthResponse? = AuthResponse(AuthAccountSnapshot.parse(o) ?: return null, AuthSessionTokens.parse(o.optJSONObject("session")) ?: return null)
    }
}

data class AuthHostsResponse(val firstMobilePairedAt: Long?, val hosts: List<AuthLinkedHost>) {
    companion object {
        fun parse(o: JSONObject) = AuthHostsResponse(o.long("firstMobilePairedAt"), o.optJSONArray("hosts").mapObjects(AuthLinkedHost::parse))
    }
}

data class EmailOtpStart(val email: String, val expiresInSeconds: Int, val resendAfterSeconds: Int, val devCode: String?) {
    companion object {
        fun parse(o: JSONObject): EmailOtpStart? = EmailOtpStart(
            o.str("email") ?: return null, (o.opt("expiresInSeconds") as? Number)?.toInt() ?: 0,
            (o.opt("resendAfterSeconds") as? Number)?.toInt() ?: 0, o.str("devCode"),
        )
    }
}

data class OAuthPoll(val status: String, val code: String?, val mode: String?, val provider: String?, val error: String?, val errorDescription: String?) {
    companion object {
        fun parse(o: JSONObject) = OAuthPoll(o.str("status") ?: "", o.str("code"), o.str("mode"), o.str("provider"), o.str("error"), o.str("errorDescription"))
    }
}

/** What the screens show for a failed call; the text is the backend's own `error` field or ours. */
sealed class AuthError(val text: String) : Exception(text) {
    class InvalidInput(m: String) : AuthError(m)
    class Unauthorized(m: String) : AuthError(m)
    class Forbidden(m: String, val code: String? = null) : AuthError(m)
    class RateLimited(m: String, val retryAfter: Int?) : AuthError(m)
    class Conflict(m: String) : AuthError(m)
    class ServiceUnavailable(m: String) : AuthError(m)
    class SubscriptionRequired(m: String) : AuthError(m)
    class Network(m: String) : AuthError(m)
    class Server(val status: Int, m: String) : AuthError(m)
    /** The person closed the browser or refused at the provider. */
    object Cancelled : AuthError("Sign-in was cancelled.")
}
