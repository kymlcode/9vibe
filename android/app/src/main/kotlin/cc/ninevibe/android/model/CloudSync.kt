package cc.ninevibe.android.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.protocol.SyncVaultKey
import cc.ninevibe.transport.BackendClient
import cc.ninevibe.transport.ErrorText
import cc.ninevibe.transport.auth.VaultSyncClient
import cc.ninevibe.workspace.CloudComputerRecord
import cc.ninevibe.workspace.CloudWorkspaceBundle
import cc.ninevibe.workspace.CloudWorkspaceSync
import cc.ninevibe.workspace.Workspace
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.WorkspaceStore
import cc.ninevibe.workspace.WorkspaceSyncState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.UUID

/** What the engine needs of the app: the computers, their secrets, and the live workspaces. */
interface CloudSyncHost {
    val computers: List<Computer>
    val deviceId: String
    /** The long-term key tail of a computer, null when none is stored. */
    fun tailOf(c: Computer): String?
    /** Keeps the tail of a computer about to be added (Keystore: called off the main thread); false when it could not be kept. */
    fun storeTail(c: Computer, tail: String): Boolean
    /** Adds a computer whose tail [storeTail] kept (main thread). */
    fun addComputer(c: Computer)
    /** A newer name from another device. */
    fun applyRename(c: Computer, name: String, nameUpdatedAt: Long)
    /** Removes a computer from this phone only (no tombstone: the vault already has one). */
    fun deleteLocally(c: Computer)
    /** The workspace model of a computer when one is open in memory. */
    fun liveWorkspace(computerId: String): WorkspaceModel?
}

sealed class CloudSyncStatus {
    object Disabled : CloudSyncStatus()
    object Idle : CloudSyncStatus()
    object Syncing : CloudSyncStatus()
    data class Synced(val revision: Int, val atMs: Long?) : CloudSyncStatus()
    data class Error(val kind: CloudError, val detail: String? = null) : CloudSyncStatus()
}

/** [Unreadable]: the vault decrypts but holds a bundle this version cannot read, so nothing is pushed over it. */
enum class CloudError { Unauthorized, PayloadTooLarge, RateLimited, DecryptFailed, Unreachable, BadReply, Unreadable, Other }

class CloudSyncKeyException(val kind: Kind) : Exception(kind.name) {
    enum class Kind { InvalidKey, StorageFailed, NoComputers }
}

/**
 * End-to-end encrypted cloud sync of the computer list and every workspace; a port of the cloud part of the iPhone's
 * `AppModel`. A 9VSYNC key (kept only in the Keystore-sealed store) derives everything: the backend holds a signed, sealed
 * blob it cannot read. A pass fetches, merges per computer and per block, applies what is new to this phone and pushes
 * what is newer here, with up to three compare-and-set attempts when another device saves in between.
 */
class CloudSyncEngine(
    private val host: CloudSyncHost,
    private val secrets: Secrets,
    private val workspaces: WorkspaceStore,
    private val makeVault: () -> VaultSyncClient,
    private val scope: CoroutineScope,
    var nowMs: () -> Long = System::currentTimeMillis,
    var debounceMs: Long = 750,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    loadOnInit: Boolean = true,
) {
    var key by mutableStateOf<SyncVaultKey?>(null)
        private set
    var status by mutableStateOf<CloudSyncStatus>(CloudSyncStatus.Disabled)
        private set
    var workspaceCount by mutableIntStateOf(0)
        private set
    var computerCount by mutableIntStateOf(0)
        private set

    val isEnabled: Boolean get() = key != null
    val fingerprint: String? get() = key?.shortFingerprint

    /** The debounce timer of a push still to come (never a pass: a pass cancels it, so it must not be one). */
    private var pushJob: Job? = null
    private var inFlight: Job? = null
    private var needsReplay = false
    private var replaySilent = true
    private val flightLock = Any()
    /** Held by a pass, and by the changes that rewrite the cached bundle, so they never interleave. */
    private val gate = Mutex()

    init { if (loadOnInit) applyLoaded(readSaved()) }

    private class Saved(val key: SyncVaultKey?, val meta: WorkspaceStore.CloudVaultMetadata?)

    private fun readSaved(): Saved {
        val raw = try { secrets.get(VAULT_ACCOUNT) } catch (_: Exception) { null }
        val k = SyncVaultKey.parse(raw ?: "") ?: return Saved(null, null)
        return Saved(k, workspaces.loadCloudMetadata())
    }

    private fun applyLoaded(saved: Saved) {
        val k = saved.key ?: return
        if (key != null) return
        key = k
        val meta = saved.meta ?: return
        workspaceCount = meta.bundle.entries.size
        computerCount = meta.bundle.computers.size
        status = if (meta.revision > 0) CloudSyncStatus.Synced(meta.revision, meta.lastSyncedAt) else CloudSyncStatus.Idle
    }

    /** Reads the saved key and cached bundle off the calling thread (when [loadOnInit] was false). */
    suspend fun restore() { applyLoaded(withContext(io) { readSaved() }) }

    /** A new random key for this person's devices. Refuses with no computers: an empty vault has nothing to give another phone. */
    suspend fun enableNew(): SyncVaultKey {
        if (host.computers.isEmpty()) throw CloudSyncKeyException(CloudSyncKeyException.Kind.NoComputers)
        return adopt(SyncVaultKey.generate())
    }

    /** Joins a vault with the key typed, pasted or scanned (`9VSYNC-...`, or a link carrying it). */
    suspend fun join(text: String): SyncVaultKey = adopt(SyncVaultKey.parse(text) ?: throw CloudSyncKeyException(CloudSyncKeyException.Kind.InvalidKey))

    private suspend fun adopt(k: SyncVaultKey): SyncVaultKey {
        withContext(io) {
            try { secrets.set(VAULT_ACCOUNT, k.formatted) } catch (_: Exception) { throw CloudSyncKeyException(CloudSyncKeyException.Kind.StorageFailed) }
            workspaces.removeCloudMetadata()
        }
        key = k
        status = CloudSyncStatus.Idle
        scope.launch { syncNow() }
        return k
    }

    /** Turns sync off on this phone; with [wipeRemote] the sealed copy on the backend is deleted too. */
    suspend fun disable(wipeRemote: Boolean = false) {
        pushJob?.cancel(); pushJob = null
        synchronized(flightLock) { needsReplay = false }
        inFlight?.join()
        gate.withLock {
            val k = key
            if (wipeRemote && k != null) try { makeVault().delete(k) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            withContext(io) {
                try { secrets.remove(VAULT_ACCOUNT) } catch (_: Exception) {}
                workspaces.removeCloudMetadata()
            }
            key = null; workspaceCount = 0; computerCount = 0
            status = CloudSyncStatus.Disabled
        }
    }

    /**
     * A debounced push after a local change. The timer is its own job and the pass it starts is another, so the pass
     * (which clears a pending timer) can never cancel the code that is waiting for it.
     */
    fun schedulePush() {
        if (!isEnabled) return
        pushJob?.cancel()
        val wait = debounceMs
        pushJob = scope.launch {
            if (wait > 0) delay(wait)
            scope.launch { syncNow(silent = true) }
        }
    }

    /** A computer was deleted on this phone: the vault learns it with a tombstone newer than anything done to the entry. */
    fun recordDeletion(c: Computer) {
        if (!isEnabled) return
        scope.launch {
            val bundle = gate.withLock {
                withContext(io) {
                    val meta = workspaces.loadCloudMetadata()
                    val b = meta.bundle.copy(
                        computers = meta.bundle.computers - c.apiKeyHead,
                        entries = meta.bundle.entries - c.apiKeyHead,
                        computerTombstones = meta.bundle.computerTombstones + (c.apiKeyHead to maxOf(nowMs(), c.touchedAt + 1000)),
                    )
                    try { workspaces.saveCloudMetadata(meta.copy(bundle = b)) } catch (_: Exception) {}
                    b
                }
            }
            computerCount = bundle.computers.size; workspaceCount = bundle.entries.size
            schedulePush()
        }
    }

    /** A computer was added or changed here while sync is on: what the vault holds is projected again, then pushed. */
    fun computersChanged() {
        if (!isEnabled) return
        scope.launch {
            gate.withLock { applyBundleLocally(withContext(io) { workspaces.loadCloudMetadata().bundle }) }
            schedulePush()
        }
    }

    /**
     * Pulls, decrypts, merges across every paired computer and pushes what is newer here. [silent] (the poll and the
     * debounced push) keeps the status calm, so the screen does not flash. One pass runs at a time: a call that comes
     * while one is running asks it for one more round and waits for it; a caller that is cancelled leaves the pass running.
     */
    suspend fun syncNow(silent: Boolean = false) {
        if (!isEnabled) { status = CloudSyncStatus.Disabled; return }
        val running: Job
        val mine: Job?
        synchronized(flightLock) {
            val current = inFlight
            if (current != null) {
                needsReplay = true
                replaySilent = replaySilent && silent
                running = current; mine = null
            } else {
                val job = scope.launch(start = CoroutineStart.LAZY) { runPasses(silent) }
                inFlight = job
                running = job; mine = job
            }
        }
        mine?.start()
        running.join()
    }

    private suspend fun runPasses(firstSilent: Boolean) {
        try {
            gate.withLock {
                var passSilent = firstSilent
                while (true) {
                    synchronized(flightLock) { needsReplay = false; replaySilent = true }
                    pass(passSilent)
                    // Decided together with letting go of the flight, so a request cannot arrive in between and be lost.
                    val again = synchronized(flightLock) {
                        val more = needsReplay && isEnabled
                        if (more) passSilent = replaySilent
                        more
                    }
                    if (!again) break
                }
            }
        } finally {
            synchronized(flightLock) { inFlight = null }
        }
    }

    /** What a pass reads before it starts: the cached bundle, the tails and the saved workspaces (disk and Keystore, off the main thread). */
    private class Prefetch(val meta: WorkspaceStore.CloudVaultMetadata, val tails: Map<String, String?>, val stored: Map<String, Pair<Workspace, WorkspaceSyncState>?>)

    private class UnreadableVault : Exception()

    private suspend fun pass(silent: Boolean) {
        val k = key ?: run { status = CloudSyncStatus.Disabled; return }
        pushJob?.cancel(); pushJob = null
        if (!silent) status = CloudSyncStatus.Syncing
        val client = makeVault()
        val now = nowMs()
        val computersNow = host.computers.toList()
        val liveIds = computersNow.filter { host.liveWorkspace(it.id) != null }.map { it.id }.toSet()
        val pre = withContext(io) {
            Prefetch(
                workspaces.loadCloudMetadata(),
                computersNow.filter { it.pendingTempKey == null }.associate { it.id to host.tailOf(it) },
                computersNow.filter { it.id !in liveIds }.associate { c -> c.id to workspaces.load(c.id)?.let { w -> w to workspaces.loadSyncState(c.id) } },
            )
        }
        val meta = pre.meta
        val local = buildLocalBundle(meta.bundle, now, computersNow, pre)
        try {
            val fetched = client.fetch(k)
            var remoteRev = fetched.revision
            var merged = local
            var shouldPush = !fetched.exists && (local.entries.isNotEmpty() || local.computers.isNotEmpty())
            var changed = false
            val remote = if (fetched.exists) fetched.plaintext?.let { decode(it) ?: throw UnreadableVault() } else null
            if (remote != null) {
                val m = CloudWorkspaceSync.merge(local, remote, now)
                merged = m.bundle
                if (m.changedLocally) { applyBundleLocally(m.bundle); changed = true }
                shouldPush = m.needsPush
            }
            if (shouldPush) {
                var attempt = 0
                while (attempt < MAX_PUSH_ATTEMPTS) {
                    attempt++
                    merged = merged.copy(updatedAt = nowMs(), updatedBy = host.deviceId)
                    when (val out = client.push(merged.toJson().toString().toByteArray(Charsets.UTF_8), remoteRev, k)) {
                        is VaultSyncClient.PushOutcome.Saved -> { remoteRev = out.revision; changed = true; attempt = MAX_PUSH_ATTEMPTS }
                        is VaultSyncClient.PushOutcome.Conflict -> {
                            remoteRev = out.revision
                            // Another device saved first. What it saved must be read before anything goes over it.
                            val server = out.plaintext?.let { decode(it) ?: throw UnreadableVault() }
                            if (server != null) {
                                val resolved = CloudWorkspaceSync.merge(merged, server, nowMs())
                                merged = resolved.bundle
                                if (resolved.changedLocally) { applyBundleLocally(merged); changed = true }
                                if (!resolved.needsPush) attempt = MAX_PUSH_ATTEMPTS
                            }
                        }
                    }
                }
            }
            val countsChanged = workspaceCount != merged.entries.size || computerCount != merged.computers.size
            if (!silent || changed || remoteRev != meta.revision || countsChanged || status == CloudSyncStatus.Idle) {
                val at = nowMs()
                withContext(io) { try { workspaces.saveCloudMetadata(WorkspaceStore.CloudVaultMetadata(remoteRev, at, merged.redactingSecrets())) } catch (_: Exception) {} }
                workspaceCount = merged.entries.size; computerCount = merged.computers.size
                status = CloudSyncStatus.Synced(remoteRev, at)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: UnreadableVault) {
            // Never calm: nothing of this phone can reach the vault until the app can read what is in it.
            status = CloudSyncStatus.Error(CloudError.Unreadable)
        } catch (e: VaultSyncClient.VaultError) {
            if (!silent || status == CloudSyncStatus.Idle) status = CloudSyncStatus.Error(errorKind(e), (e as? VaultSyncClient.VaultError.BadReply)?.message)
        } catch (e: Exception) {
            if (!silent || status == CloudSyncStatus.Idle) status = CloudSyncStatus.Error(CloudError.Other, ErrorText.UNEXPECTED)
        }
    }

    private fun errorKind(e: VaultSyncClient.VaultError) = when (e) {
        VaultSyncClient.VaultError.Unauthorized -> CloudError.Unauthorized
        VaultSyncClient.VaultError.PayloadTooLarge -> CloudError.PayloadTooLarge
        VaultSyncClient.VaultError.RateLimited -> CloudError.RateLimited
        VaultSyncClient.VaultError.DecryptFailed -> CloudError.DecryptFailed
        is VaultSyncClient.VaultError.Unreachable -> CloudError.Unreachable
        is VaultSyncClient.VaultError.BadReply -> CloudError.BadReply
    }

    /** The bundle, or null when it cannot be read: not a bundle, or one of a newer schema (saving over it would drop what this version does not know). */
    private fun decode(plain: ByteArray): CloudWorkspaceBundle? =
        try { CloudWorkspaceBundle.fromJson(JSONObject(String(plain, Charsets.UTF_8))).takeIf { it.schemaVersion <= CloudWorkspaceBundle.CURRENT_SCHEMA_VERSION } } catch (_: Exception) { null }

    // this phone as a bundle

    private fun buildLocalBundle(base: CloudWorkspaceBundle, now: Long, computers: List<Computer>, pre: Prefetch): CloudWorkspaceBundle {
        val idToKey = computers.associate { it.id to it.apiKeyHead }
        val pairedKeys = computers.map { it.apiKeyHead }.toSet()
        val entries = LinkedHashMap(base.entries)
        val records = LinkedHashMap(base.computers)
        val tombs = LinkedHashMap(base.computerTombstones)
        for (c in computers) {
            // Only a computer that has its real key: the code's 2-character tail is never uploaded.
            if (c.pendingTempKey == null) {
                val tail = pre.tails[c.id]?.takeIf { it.isNotEmpty() }
                val updated = maxOf(records[c.apiKeyHead]?.updatedAt ?: 0, maxOf(c.addedAt, c.touchedAt))
                tombs[c.apiKeyHead]?.let { if (updated > it) tombs.remove(c.apiKeyHead) }
                records[c.apiKeyHead] = CloudComputerRecord(c.apiKeyHead, c.name, c.touchedAt, c.serverUrl, c.hostX25519, c.hostEd25519, c.backendUrl, tail, updated)
            }
            val live = host.liveWorkspace(c.id)
            val ws: Workspace; val state: WorkspaceSyncState
            if (live != null) { ws = live.workspace; state = live.syncState }
            else {
                val (w, st) = pre.stored[c.id] ?: continue
                ws = w; state = st
            }
            val entry = CloudWorkspaceSync.exportEntry(ws, state, idToKey, now)
            // Blocks of a computer that is not paired on this phone stay in the vault as they were.
            val prev = entries[c.apiKeyHead]
            val unmapped = prev?.workspace?.blocks?.filter { b ->
                val ck = b.computerId?.let { prev.secondaryComputerKeys[b.id.toString().lowercase()] } ?: return@filter false
                ck !in pairedKeys && entry.tombstones[b.id.toString().lowercase()] == null
            }.orEmpty()
            if (prev != null && unmapped.isNotEmpty()) {
                val w = entry.workspace
                val secondary = LinkedHashMap(entry.secondaryComputerKeys)
                val stamps = LinkedHashMap(entry.blockTimestamps)
                for (b in unmapped) {
                    val k = b.id.toString().lowercase()
                    w.add(b.kind, b.computerId, b.id)
                    prev.secondaryComputerKeys[k]?.let { secondary[k] = it }
                    prev.blockTimestamps[k]?.let { stamps[k] = it }
                }
                entries[c.apiKeyHead] = entry.copy(secondaryComputerKeys = secondary, blockTimestamps = stamps, workspace = w)
            } else entries[c.apiKeyHead] = entry
        }
        return CloudWorkspaceBundle(CloudWorkspaceBundle.CURRENT_SCHEMA_VERSION, now, host.deviceId, entries, records, tombs)
    }

    /** What the vault holds, onto this phone: new computers (with their tails), newer names, deletions, then the workspaces. */
    suspend fun applyBundleLocally(bundle: CloudWorkspaceBundle) {
        for (existing in host.computers.toList()) {
            val del = bundle.computerTombstones[existing.apiKeyHead] ?: continue
            if (del >= existing.touchedAt) host.deleteLocally(existing)
        }
        for (rec in bundle.computers.values.sortedWith(compareBy<CloudComputerRecord> { it.updatedAt }.thenBy { it.apiKeyHead })) {
            val existing = host.computers.firstOrNull { it.apiKeyHead == rec.apiKeyHead }
            if (existing != null) {
                if (rec.nameUpdatedAt > existing.touchedAt && rec.name.isNotEmpty() && existing.name != rec.name) host.applyRename(existing, rec.name, rec.nameUpdatedAt)
                continue
            }
            importable(rec)?.let { (computer, tail) -> if (withContext(io) { host.storeTail(computer, tail) }) host.addComputer(computer) }
        }
        val keyToLocal = host.computers.associate { it.apiKeyHead to it.id }
        val toDisk = ArrayList<Triple<String, Workspace, WorkspaceSyncState>>()
        for (c in host.computers.toList()) {
            val entry = bundle.entries[c.apiKeyHead] ?: continue
            val (workspace, state) = CloudWorkspaceSync.importEntry(entry, keyToLocal)
            val live = host.liveWorkspace(c.id)
            if (live != null) live.applyCloudWorkspace(workspace, state) else toDisk += Triple(c.id, workspace, state)
        }
        if (toDisk.isNotEmpty()) withContext(io) {
            for ((id, workspace, state) in toDisk) try {
                workspaces.save(workspace, id)
                workspaces.saveSyncState(state.copy(revision = workspaces.loadSyncState(id).revision), id)
            } catch (_: Exception) {}
        }
    }

    /**
     * A vault record as a computer of this phone, or null when it cannot be one: no tail, or no pinned host keys (this app
     * pairs only with keys it can check), or an address that is not acceptable (the vault is the person's own, but an address
     * of another scheme or with credentials is never dialled).
     */
    private fun importable(rec: CloudComputerRecord): Pair<Computer, String>? {
        val tail = rec.apiKeyTail?.takeIf { it.isNotEmpty() } ?: return null
        val x = rec.hostX25519?.takeIf { it.isNotEmpty() } ?: return null
        val ed = rec.hostEd25519?.takeIf { it.isNotEmpty() } ?: return null
        val server = BackendClient.acceptableAddress(rec.serverUrl) ?: return null
        val backend = rec.backendUrl?.takeIf { it.isNotEmpty() }?.let { BackendClient.acceptableAddress(it) ?: return null }
        val added = rec.updatedAt / 1000 * 1000
        return Computer(
            id = UUID.randomUUID().toString(), name = rec.name.ifEmpty { server.host ?: rec.apiKeyHead }, serverUrl = server.toString(),
            apiKeyHead = rec.apiKeyHead, hostX25519 = x, hostEd25519 = ed, backendUrl = backend?.toString(), pendingTempKey = null,
            addedAt = added, nameUpdatedAt = rec.nameUpdatedAt / 1000 * 1000,
        ) to tail
    }

    companion object {
        const val VAULT_ACCOUNT = "cloud-sync.vault-key"
        private const val MAX_PUSH_ATTEMPTS = 3
    }
}
