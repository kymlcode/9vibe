package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.B64
import cc.ninevibe.protocol.Hex
import cc.ninevibe.protocol.SyncVaultKey
import kotlinx.coroutines.runBlocking
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.security.MessageDigest

class VaultSyncClientTest {
    private val backend = FakeBackend()
    private val key = SyncVaultKey.generate()
    private val client = VaultSyncClient(backend.url, nowMs = { 1_760_000_000_000L })
    @After fun stop() = backend.close()

    private fun signatureIsValid(s: FakeBackend.Seen): Boolean {
        val ts = s.header("x-9vibe-vault-ts")!!
        val hash = Hex.encode(MessageDigest.getInstance("SHA-256").digest(s.body))
        val text = "9vibe-vault-v1\n${s.method}\n/api/vault/workspace\n${key.vaultId}\n$ts\n$hash".toByteArray()
        return Ed25519Signer().apply { init(false, Ed25519PublicKeyParameters(B64.decode(s.header("x-9vibe-vault-pub")!!), 0)); update(text, 0, text.size) }
            .verifySignature(B64.decode(s.header("x-9vibe-vault-sig")!!))
    }

    @Test fun fetchOfAnEmptyVault() = runBlocking {
        backend.on("GET /api/vault/workspace", 200, JSONObject().put("exists", false).put("revision", 0).put("vaultId", key.vaultId))
        val r = client.fetch(key)
        assertFalse(r.exists); assertNull(r.plaintext); assertEquals(0, r.revision)
        val s = backend.requests.single()
        assertTrue(signatureIsValid(s)); assertEquals(key.publicKeyBase64, s.header("x-9vibe-vault-pub")); assertEquals("1760000000000", s.header("x-9vibe-vault-ts"))
    }

    @Test fun fetchDecryptsAndAWrongKeyIsDecryptFailed() = runBlocking {
        val ct = key.seal("""{"a":1}""".toByteArray())
        backend.on("GET /api/vault/workspace", 200, JSONObject().put("exists", true).put("revision", 3).put("ciphertext", ct).put("updatedAt", 7))
        val r = client.fetch(key)
        assertEquals("""{"a":1}""", String(r.plaintext!!)); assertEquals(3, r.revision); assertEquals(7L, r.updatedAt)
        try { client.fetch(SyncVaultKey.generate()); fail() } catch (_: VaultSyncClient.VaultError.DecryptFailed) {}
    }

    @Test fun pushSendsTheSignedSortedBodyAndReadsTheRevision() = runBlocking {
        backend.on("PUT /api/vault/workspace", 200, JSONObject().put("revision", 4).put("updatedAt", 99))
        val out = client.push("hello".toByteArray(), 3, key) as VaultSyncClient.PushOutcome.Saved
        assertEquals(4, out.revision); assertEquals(99L, out.updatedAt)
        val s = backend.requests.single()
        assertTrue(signatureIsValid(s))
        val text = String(s.body)
        assertTrue(text.startsWith("""{"baseRevision":3,"ciphertext":""""))
        assertEquals("hello", String(key.open(s.json.getString("ciphertext"))))
    }

    @Test fun conflictCarriesTheLatestBundle() = runBlocking {
        val ct = key.seal("remote".toByteArray())
        backend.on("PUT /api/vault/workspace", 409, JSONObject().put("exists", true).put("revision", 8).put("ciphertext", ct).put("updatedAt", 5))
        val out = client.push("mine".toByteArray(), 7, key) as VaultSyncClient.PushOutcome.Conflict
        assertEquals(8, out.revision); assertEquals("remote", String(out.plaintext!!))
        backend.on("PUT /api/vault/workspace", 409, JSONObject().put("exists", false).put("revision", 0))
        assertNull((client.push("mine".toByteArray(), 7, key) as VaultSyncClient.PushOutcome.Conflict).plaintext)
    }

    @Test fun deleteAndErrors() = runBlocking {
        backend.on("DELETE /api/vault/workspace", 200, JSONObject().put("deleted", true))
        assertTrue(client.delete(key)); assertTrue(signatureIsValid(backend.requests.single()))
        for ((status, expect) in listOf(401 to VaultSyncClient.VaultError.Unauthorized::class, 403 to VaultSyncClient.VaultError.Unauthorized::class,
            413 to VaultSyncClient.VaultError.PayloadTooLarge::class, 429 to VaultSyncClient.VaultError.RateLimited::class)) {
            backend.on("GET /api/vault/workspace", status, JSONObject().put("error", "x"))
            try { client.fetch(key); fail() } catch (e: VaultSyncClient.VaultError) { assertEquals(expect, e::class) }
        }
        backend.on("GET /api/vault/workspace", 500, JSONObject().put("error", "boom"))
        try { client.fetch(key); fail() } catch (e: VaultSyncClient.VaultError.BadReply) { assertTrue(e.message!!.contains("boom")) }
        try { VaultSyncClient(java.net.URI("http://127.0.0.1:9")).fetch(key); fail() } catch (_: VaultSyncClient.VaultError.Unreachable) {}
    }
}
