package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.SyncVaultKey
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.URI

/**
 * The vault client against the REAL self-hosted backend in a sandbox (the signature, the compare-and-set and the size
 * rules are the backend's, not ours):
 *   node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'
 * Skipped without VIBE_BACKEND_URL; never pointed at the production backend.
 */
class LiveVaultTest {
    private fun backend(): URI {
        val u = System.getenv("VIBE_BACKEND_URL")
        assumeTrue("needs the sandbox backend: run through shared/tools/run-with-host.mjs --backend", u != null)
        val uri = URI(u!!)
        assertTrue("only a loopback backend", uri.host == "127.0.0.1" || uri.host == "localhost")
        return uri
    }

    @Test fun signedPutGetConflictAndDeleteAgainstTheRealBackend() = runBlocking {
        val client = VaultSyncClient(backend())
        val key = SyncVaultKey.generate()
        assertFalse(client.fetch(key).exists)
        val first = client.push("""{"v":1}""".toByteArray(), 0, key) as VaultSyncClient.PushOutcome.Saved
        assertEquals(1, first.revision)
        val fetched = client.fetch(key)
        assertTrue(fetched.exists); assertEquals(1, fetched.revision); assertEquals("""{"v":1}""", String(fetched.plaintext!!))
        // Another device that still thinks the vault is empty gets the latest bundle back.
        val stale = client.push("""{"v":"other"}""".toByteArray(), 0, key) as VaultSyncClient.PushOutcome.Conflict
        assertEquals(1, stale.revision); assertEquals("""{"v":1}""", String(stale.plaintext!!))
        val second = client.push("""{"v":2}""".toByteArray(), 1, key) as VaultSyncClient.PushOutcome.Saved
        assertEquals(2, second.revision)
        // A key never sees another vault.
        assertFalse(client.fetch(SyncVaultKey.generate()).exists)
        assertTrue(client.delete(key))
        assertFalse(client.fetch(key).exists)
    }

    @Test fun aStaleClockIsRefused() = runBlocking {
        val client = VaultSyncClient(backend(), nowMs = { System.currentTimeMillis() - 10 * 60 * 1000 })
        try { client.fetch(SyncVaultKey.generate()); fail() } catch (_: VaultSyncClient.VaultError.Unauthorized) {}
    }
}
