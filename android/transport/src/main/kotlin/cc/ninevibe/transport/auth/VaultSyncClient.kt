package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.SyncVaultKey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.io.IOException
import java.net.URI

/**
 * HTTP client of the backend's end-to-end encrypted workspace vault (`/api/vault/workspace`); port of `VaultSyncClient.swift`.
 * Every request is signed with the Ed25519 key derived from the vault key, and the payload is sealed here before it leaves.
 */
class VaultSyncClient(
    val baseUrl: URI,
    private val http: OkHttpClient = AuthClient.fastHttp,
    private val nowMs: () -> Long = System::currentTimeMillis,
) {
    class FetchResult(val exists: Boolean, val vaultId: String, val revision: Int, val plaintext: ByteArray?, val updatedAt: Long?)

    sealed class PushOutcome {
        data class Saved(val revision: Int, val updatedAt: Long) : PushOutcome()
        /** Another device saved first; [plaintext] is the latest bundle, decrypted, for the merge. */
        class Conflict(val revision: Int, val plaintext: ByteArray?, val updatedAt: Long?) : PushOutcome()
    }

    sealed class VaultError(m: String) : Exception(m) {
        object Unauthorized : VaultError("unauthorized")
        object PayloadTooLarge : VaultError("payload too large")
        object RateLimited : VaultError("rate limited")
        object DecryptFailed : VaultError("decrypt failed")
        class Unreachable(detail: String) : VaultError("unreachable: $detail")
        class BadReply(detail: String) : VaultError("bad reply: $detail")
    }

    suspend fun fetch(key: SyncVaultKey): FetchResult {
        val (status, text) = send("GET", null, key)
        if (status != 200) throw mapStatus(status, text)
        val json = parse(text) ?: throw VaultError.BadReply("malformed vault GET response")
        val exists = json.opt("exists") as? Boolean ?: throw VaultError.BadReply("malformed vault GET response")
        val revision = (json.opt("revision") as? Number)?.toInt() ?: throw VaultError.BadReply("malformed vault GET response")
        val vaultId = json.str("vaultId") ?: key.vaultId
        if (!exists) return FetchResult(false, vaultId, 0, null, null)
        val ct = json.str("ciphertext") ?: throw VaultError.BadReply("missing ciphertext")
        return FetchResult(true, vaultId, revision, open(key, ct), json.long("updatedAt"))
    }

    suspend fun push(plaintext: ByteArray, baseRevision: Int, key: SyncVaultKey): PushOutcome {
        val ct = key.seal(plaintext)
        // Built by hand: the signed bytes and the sent bytes are the same, with the keys in sorted order and no escaping of base64.
        val body = """{"baseRevision":$baseRevision,"ciphertext":"$ct"}""".toByteArray(Charsets.UTF_8)
        val (status, text) = send("PUT", body, key)
        val json = parse(text)
        if (status == 200) {
            val rev = (json?.opt("revision") as? Number)?.toInt() ?: throw VaultError.BadReply("missing revision")
            return PushOutcome.Saved(rev, json.long("updatedAt") ?: nowMs())
        }
        if (status == 409) {
            val rev = (json?.opt("revision") as? Number)?.toInt() ?: throw VaultError.BadReply("missing conflict revision")
            val exists = json.opt("exists") as? Boolean ?: (rev > 0)
            val remote = json.str("ciphertext")
            if (exists && remote != null) return PushOutcome.Conflict(rev, open(key, remote), json.long("updatedAt"))
            return PushOutcome.Conflict(rev, null, json.long("updatedAt"))
        }
        throw mapStatus(status, text)
    }

    suspend fun delete(key: SyncVaultKey): Boolean {
        val (status, text) = send("DELETE", null, key)
        if (status != 200) throw mapStatus(status, text)
        return parse(text)?.opt("deleted") as? Boolean ?: true
    }

    private fun open(key: SyncVaultKey, ct: String): ByteArray =
        try { key.open(ct) } catch (_: SyncVaultKey.DecryptFailed) { throw VaultError.DecryptFailed } catch (_: SyncVaultKey.InvalidCiphertext) { throw VaultError.DecryptFailed }

    private fun parse(text: String): JSONObject? = try { JSONObject(text) } catch (_: Exception) { null }

    private suspend fun send(method: String, body: ByteArray?, key: SyncVaultKey): Pair<Int, String> {
        val ts = nowMs()
        val sig = key.signRequest(method, ts, body ?: ByteArray(0))
        val builder = Request.Builder().url(baseUrl.toString().trimEnd('/') + SyncVaultKey.VAULT_PATH)
            .header(SyncVaultKey.PUB_HEADER, key.publicKeyBase64).header(SyncVaultKey.TS_HEADER, ts.toString()).header(SyncVaultKey.SIG_HEADER, sig)
        builder.method(method, body?.toRequestBody("application/json".toMediaType()))
        return withContext(Dispatchers.IO) {
            try {
                http.newCall(builder.build()).execute().use { it.code to (it.body?.string() ?: "") }
            } catch (e: IOException) {
                throw VaultError.Unreachable(e.message ?: cc.ninevibe.transport.ErrorText.NETWORK)
            }
        }
    }

    private fun mapStatus(status: Int, text: String): VaultError = when (status) {
        401, 403 -> VaultError.Unauthorized
        413 -> VaultError.PayloadTooLarge
        429 -> VaultError.RateLimited
        else -> VaultError.BadReply(parse(text)?.str("error") ?: "HTTP $status")
    }
}
