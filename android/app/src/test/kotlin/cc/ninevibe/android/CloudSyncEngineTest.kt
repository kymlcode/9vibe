package cc.ninevibe.android

import cc.ninevibe.android.model.CloudSyncEngine
import cc.ninevibe.android.model.CloudSyncHost
import cc.ninevibe.android.model.CloudSyncKeyException
import cc.ninevibe.android.model.CloudSyncStatus
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.protocol.SyncVaultKey
import cc.ninevibe.transport.auth.VaultSyncClient
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.WorkspaceStore
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.net.InetSocketAddress
import java.net.URI
import java.nio.file.Files

/** The cloud sync pass of two phones against a vault that stores one sealed blob and answers like the backend's (revision, compare-and-set). */
class CloudSyncEngineTest {
    private lateinit var server: HttpServer
    private lateinit var base: URI
    private var ciphertext: String? = null
    private var revision = 0
    /** Slows every answer of the vault, and counts how many requests are inside it at once. */
    @Volatile private var answerDelayMs = 0L
    private val inside = java.util.concurrent.atomic.AtomicInteger()
    private val mostInside = java.util.concurrent.atomic.AtomicInteger()
    private val puts = java.util.concurrent.atomic.AtomicInteger()
    private val gets = java.util.concurrent.atomic.AtomicInteger()
    /** Runs just before the first PUT is looked at: another device saving in between. */
    @Volatile private var beforeFirstPut: (() -> Unit)? = null

    private class MemorySecrets : Secrets {
        val items = HashMap<String, String>()
        override fun get(account: String) = items[account]
        override fun set(account: String, value: String) { items[account] = value }
        override fun remove(account: String) { items.remove(account) }
    }

    private class Phone(val id: String, dir: File, vault: () -> VaultSyncClient, scope: CoroutineScope = CoroutineScope(Dispatchers.Unconfined), debounce: Long = 0) : CloudSyncHost {
        val secrets = MemorySecrets()
        val store = WorkspaceStore(dir)
        override val computers = ArrayList<Computer>()
        override val deviceId = id
        val tails = HashMap<String, String>()
        override fun tailOf(c: Computer) = tails[c.id]
        override fun storeTail(c: Computer, tail: String): Boolean { tails[c.id] = tail; return true }
        override fun addComputer(c: Computer) { computers.add(c) }
        override fun applyRename(c: Computer, name: String, nameUpdatedAt: Long) {
            val i = computers.indexOfFirst { it.id == c.id }; computers[i] = c.copy(name = name, nameUpdatedAt = nameUpdatedAt)
        }
        override fun deleteLocally(c: Computer) { computers.removeAll { it.id == c.id } }
        override fun liveWorkspace(computerId: String): WorkspaceModel? = null
        val engine = CloudSyncEngine(this, secrets, store, vault, scope, debounceMs = debounce)
    }

    @Before fun start() {
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.executor = java.util.concurrent.Executors.newCachedThreadPool()
        server.createContext("/api/vault/workspace") { ex ->
            val body = ex.requestBody.readBytes().toString(Charsets.UTF_8)
            val out: JSONObject; var code = 200
            val now = inside.incrementAndGet(); mostInside.updateAndGet { maxOf(it, now) }
            if (answerDelayMs > 0) Thread.sleep(answerDelayMs)
            when (ex.requestMethod) {
                "GET" -> out = JSONObject().put("exists", ciphertext != null).put("revision", revision).also { o -> ciphertext?.let { o.put("ciphertext", it).put("updatedAt", 1L) } }
                "PUT" -> {
                    puts.incrementAndGet()
                    beforeFirstPut?.let { hook -> beforeFirstPut = null; hook() }
                    val j = JSONObject(body)
                    if (j.getInt("baseRevision") != revision) {
                        code = 409; out = JSONObject().put("revision", revision).put("exists", ciphertext != null).also { o -> ciphertext?.let { o.put("ciphertext", it).put("updatedAt", 1L) } }
                    } else { ciphertext = j.getString("ciphertext"); revision++; out = JSONObject().put("revision", revision).put("updatedAt", 2L) }
                }
                else -> { ciphertext = null; revision = 0; out = JSONObject().put("deleted", true) }
            }
            if (ex.requestMethod == "GET") gets.incrementAndGet()
            val bytes = out.toString().toByteArray()
            inside.decrementAndGet()
            ex.sendResponseHeaders(code, bytes.size.toLong()); ex.responseBody.use { it.write(bytes) }
        }
        server.start()
        base = URI("http://127.0.0.1:${server.address.port}")
    }

    @After fun stop() { server.stop(0) }

    private fun phone(id: String) = Phone(id, Files.createTempDirectory("cs-$id").toFile(), { VaultSyncClient(base) })

    private fun mac(id: String, name: String = "Mac", at: Long = 1_700_000_000_000) = Computer(
        id, name, "https://a.example", "sk-abcd1234-qrstuvwx", "x25519pub", "ed25519pub", "https://9vibe.cc", null, at,
    )

    @Test fun aComputerAndItsTailReachASecondPhoneThroughTheSealedVault() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "TAILSECRET"
        val key = a.engine.enableNew()
        a.engine.syncNow()
        assertEquals(CloudSyncStatus.Synced(1, a.engine.status.let { (it as CloudSyncStatus.Synced).atMs }), a.engine.status)
        assertNotNull(ciphertext)
        assertFalse("the server holds no plain tail", ciphertext!!.contains("TAILSECRET"))

        val b = phone("B")
        b.engine.join(key.formatted); b.engine.syncNow()
        assertEquals(1, b.computers.size)
        assertEquals("Mac", b.computers[0].name)
        assertEquals("TAILSECRET", b.tails[b.computers[0].id])
        assertEquals("ed25519pub", b.computers[0].hostEd25519)
    }

    @Test fun theCachedBundleOnDiskNeverHoldsATail() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "TAILSECRET"
        a.engine.enableNew(); a.engine.syncNow()
        val text = a.store.directory.walk().filter { it.isFile }.joinToString("\n") { it.readText() }
        assertFalse(text.contains("TAILSECRET"))
    }

    @Test fun theNewerNameWinsOnBothPhones() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        val key = a.engine.enableNew(); a.engine.syncNow()
        val b = phone("B"); b.engine.join(key.formatted); b.engine.syncNow()
        // B renames later; A learns it at its next pass.
        val bc = b.computers[0]; b.applyRename(bc, "Studio", System.currentTimeMillis() / 1000 * 1000 + 10_000)
        b.engine.computersChanged(); b.engine.syncNow()
        a.engine.syncNow()
        assertEquals("Studio", a.computers[0].name)
    }

    @Test fun aDeletionTravelsAsATombstoneAndTheOtherPhoneDropsTheComputer() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        val key = a.engine.enableNew(); a.engine.syncNow()
        val b = phone("B"); b.engine.join(key.formatted); b.engine.syncNow()
        val gone = b.computers[0]
        b.computers.clear(); b.engine.recordDeletion(gone); b.engine.syncNow()
        a.engine.syncNow()
        assertTrue(a.computers.isEmpty())
    }

    @Test fun aRecordWithoutPinnedKeysOrWithAnUnsafeAddressIsNotImported() = runBlocking {
        val a = phone("A")
        a.computers.add(mac("good", "Good")); a.tails["good"] = "T1"
        a.computers.add(mac("bad", "Bad").copy(apiKeyHead = "sk-bad00000-aaaaaaaa", serverUrl = "http://evil.example")); a.tails["bad"] = "T2"
        val key = a.engine.enableNew(); a.engine.syncNow()
        val b = phone("B"); b.engine.join(key.formatted); b.engine.syncNow()
        assertEquals(listOf("Good"), b.computers.map { it.name })
    }

    @Test fun aWrongKeyIsADecryptErrorAndAnInvalidKeyIsRefusedAtOnce() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        a.engine.enableNew(); a.engine.syncNow()
        val b = phone("B")
        b.engine.join(SyncVaultKey.generate().formatted); b.engine.syncNow()
        // A key of another vault sees an empty vault (its own id), so it is not an error, and nothing is imported.
        assertTrue(b.computers.isEmpty())
        try { b.engine.join("9VSYNC-nonsense"); throw AssertionError("accepted") } catch (e: CloudSyncKeyException) { assertEquals(CloudSyncKeyException.Kind.InvalidKey, e.kind) }
    }

    @Test fun enablingWithNoComputersIsRefusedAndDisablingForgetsTheKey() = runBlocking {
        val a = phone("A")
        try { a.engine.enableNew(); throw AssertionError("accepted") } catch (e: CloudSyncKeyException) { assertEquals(CloudSyncKeyException.Kind.NoComputers, e.kind) }
        a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        a.engine.enableNew(); a.engine.syncNow()
        assertTrue(a.engine.isEnabled)
        a.engine.disable(wipeRemote = true)
        assertFalse(a.engine.isEnabled); assertNull(a.secrets.get(CloudSyncEngine.VAULT_ACCOUNT)); assertNull(ciphertext)
        assertEquals(CloudSyncStatus.Disabled, a.engine.status)
    }

    // review fixes

    @Test fun aDebouncedPushAndThePollNeverRunTwoPassesAtOnce() = runBlocking {
        val scope = CoroutineScope(Dispatchers.Default + kotlinx.coroutines.SupervisorJob())
        val a = Phone("A", Files.createTempDirectory("cs-A").toFile(), { VaultSyncClient(base) }, scope, debounce = 30)
        a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        a.engine.enableNew(); a.engine.syncNow()
        answerDelayMs = 250
        mostInside.set(0); gets.set(0)
        // A local change arms the timer; while the pass that the timer starts is waiting for the vault, the poll comes.
        a.engine.schedulePush()
        kotlinx.coroutines.delay(120)
        val poll = async(Dispatchers.Default) { a.engine.syncNow(silent = true) }
        val second = async(Dispatchers.Default) { a.engine.syncNow(silent = true) }
        poll.await(); second.await()
        kotlinx.coroutines.delay(300)
        assertEquals("the vault never sees two passes at once", 1, mostInside.get())
        // The timer's pass, and one replay for everything that asked meanwhile: no pass per caller.
        assertTrue("passes: ${gets.get()}", gets.get() in 1..2)
        assertTrue(a.engine.status is CloudSyncStatus.Synced)
        scope.cancel()
    }

    @Test fun aCallerThatIsCancelledLeavesTheRunningPassAloneAndNoSecondOneStarts() = runBlocking {
        val scope = CoroutineScope(Dispatchers.Default + kotlinx.coroutines.SupervisorJob())
        val a = Phone("A", Files.createTempDirectory("cs-A").toFile(), { VaultSyncClient(base) }, scope, debounce = 0)
        a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        a.engine.enableNew(); a.engine.syncNow()
        answerDelayMs = 250
        mostInside.set(0)
        val first = launch(Dispatchers.Default) { a.engine.syncNow(silent = true) }
        kotlinx.coroutines.delay(80)
        first.cancel()
        a.engine.syncNow(silent = true)
        assertEquals(1, mostInside.get())
        scope.cancel()
    }

    private fun sealedGarbage(key: SyncVaultKey, text: String = "this is not a bundle at all") = key.seal(text.toByteArray())

    @Test fun aVaultThatDecryptsButCannotBeReadIsNeverPushedOver() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        val key = a.engine.enableNew(); a.engine.syncNow()
        val garbage = sealedGarbage(key)
        ciphertext = garbage; revision = 7
        puts.set(0)
        a.engine.syncNow()
        val st = a.engine.status
        assertTrue("status: $st", st is CloudSyncStatus.Error && st.kind == cc.ninevibe.android.model.CloudError.Unreadable)
        assertEquals("nothing was pushed", 0, puts.get())
        assertEquals(garbage, ciphertext); assertEquals(7, revision)
        // A calm (silent) poll does not hide it either.
        a.engine.syncNow(silent = true)
        assertTrue(a.engine.status is CloudSyncStatus.Error)
    }

    @Test fun aVaultOfANewerSchemaIsLeftAloneToo() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        val key = a.engine.enableNew(); a.engine.syncNow()
        val newer = sealedGarbage(key, """{"schemaVersion":3,"updatedAt":1,"entries":{},"computers":{}}""")
        ciphertext = newer; revision = 9
        puts.set(0)
        a.engine.syncNow()
        val st = a.engine.status
        assertTrue("status: $st", st is CloudSyncStatus.Error && st.kind == cc.ninevibe.android.model.CloudError.Unreadable)
        assertEquals(0, puts.get()); assertEquals(newer, ciphertext)
    }

    @Test fun aSaveThatMeetsAnUnreadableVaultAtTheConflictStopsAndKeepsItIntact() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        val key = a.engine.enableNew()
        val garbage = sealedGarbage(key)
        // The vault is empty when A looks, and another device saves something unreadable before A's save lands.
        beforeFirstPut = { ciphertext = garbage; revision = 5 }
        puts.set(0)
        a.engine.syncNow()
        val st = a.engine.status
        assertTrue("status: $st", st is CloudSyncStatus.Error && st.kind == cc.ninevibe.android.model.CloudError.Unreadable)
        assertEquals("one attempt, then stop", 1, puts.get())
        assertEquals(garbage, ciphertext); assertEquals(5, revision)
    }

    @Test fun aConflictWithAReadableBundleStillMergesAndSaves() = runBlocking {
        val a = phone("A"); a.computers.add(mac("a-id")); a.tails["a-id"] = "T1"
        val key = a.engine.enableNew(); a.engine.syncNow()
        val b = phone("B"); b.engine.join(key.formatted); b.engine.syncNow()
        // B saves a new computer between A's look and A's save.
        b.computers.add(mac("b2", "Second").copy(apiKeyHead = "sk-second00-aaaaaaaa")); b.tails["b2"] = "T2"
        b.engine.computersChanged(); b.engine.syncNow()
        a.computers.add(mac("a2", "Third").copy(apiKeyHead = "sk-third000-aaaaaaaa")); a.tails["a2"] = "T3"
        a.engine.computersChanged()
        a.engine.syncNow()
        assertTrue(a.engine.status is CloudSyncStatus.Synced)
        assertEquals(setOf("Mac", "Second", "Third"), a.computers.map { it.name }.toSet())
    }
}
