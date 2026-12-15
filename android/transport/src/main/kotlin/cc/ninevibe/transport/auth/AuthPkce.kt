package cc.ninevibe.transport.auth

import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/** Client-side OAuth 2.0 PKCE (RFC 7636): verifier, S256 challenge and the state that ties the browser return to this attempt. */
data class AuthPkce(val codeVerifier: String, val state: String) {
    val codeChallenge: String = s256Challenge(codeVerifier)

    /** Never the verifier. */
    override fun toString() = "AuthPkce(state=${state.take(4)}…)"

    companion object {
        private val random = SecureRandom()

        fun generate() = AuthPkce(randomBase64Url(48), randomBase64Url(24))

        fun s256Challenge(verifier: String): String =
            base64Url(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.UTF_8)))

        fun randomBase64Url(byteCount: Int): String = base64Url(ByteArray(maxOf(1, byteCount)).also(random::nextBytes))

        fun base64Url(data: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(data)
    }
}

/** A sign-in started and not finished: what the return from the browser is checked against. */
data class AuthPendingOAuth(val provider: AuthProviderKind, val pkce: AuthPkce, val linkToCurrentAccount: Boolean, val createdAtMs: Long = System.currentTimeMillis())
