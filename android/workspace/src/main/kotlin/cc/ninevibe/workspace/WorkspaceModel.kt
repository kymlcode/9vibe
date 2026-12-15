package cc.ninevibe.workspace

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.util.UUID

/** A live terminal of a computer, as far as the workspace needs to know. */
data class HostTerminal(val id: String, val workspaceId: String? = null, val workspacePath: String? = null, val cwd: String? = null)

/** A workspace folder of a computer: a named group of terminals. */
data class HostFolder(val id: String, val name: String, val path: String? = null)

data class FetchedDocument(val exists: Boolean, val revision: Int, val doc: JSONObject?)
data class PushedDocument(val revision: Int, val doc: JSONObject)

/** Why a sync attempt did not happen; any other exception is treated as an older host or a dropped link. */
sealed class HostSyncFailure(message: String) : Exception(message) {
    object NotConnected : HostSyncFailure("Not connected to the computer.")
    object InvalidPayload : HostSyncFailure("Malformed workspace sync payload.")
    class Refused(message: String) : HostSyncFailure(message)
}

/** What the model needs from one computer's live connection (the app's session implements it; tests script it). */
interface WorkspaceHost {
    val isConnected: Boolean
    /** This device's id, sent as `updatedBy` so a broadcast of our own push is recognised. */
    val deviceId: String
    /** The computer's live terminals (companions left out), in the host's own order. */
    val terminals: List<HostTerminal>
    val folders: List<HostFolder>
    suspend fun fetch(): FetchedDocument
    suspend fun push(baseRevision: Int, doc: JSONObject): PushedDocument
    /** A new terminal, in a workspace folder when given; its id, or null when the computer refused. */
    suspend fun createTerminal(workspaceId: String?, folderPath: String?): String?
    suspend fun reorderTerminals(ids: List<String>)
}

/** Where the model keeps small per-computer choices (the app uses its settings file). */
interface ScopeStore {
    fun get(key: String): String?
    fun set(key: String, value: String)
}

/**
 * A workspace on screen: the saved layout ([Workspace], rules and geometry in this module) tied to one or more
 * computers. Terminals, files, remote desktops, port pages and notes live side by side in one workspace; blocks of the
 * primary computer stay synced across connected devices (`workspace:get` / `workspace:set` / `workspace:updated`).
 * A port of the iPhone `WorkspaceModel`, with the terminal panes left to the screen: a terminal block only names a
 * terminal, and the app joins whatever the blocks name. Main thread only.
 */
class WorkspaceModel(
    /** The primary computer's id (blocks with no computer id belong to it). */
    val computer: String,
    private val host: WorkspaceHost,
    private val store: WorkspaceStore?,
    private val scope: CoroutineScope,
    private val scopes: ScopeStore? = null,
    /** The live connection of another computer, when the workspace holds blocks of it. */
    private val hostFor: (String) -> WorkspaceHost? = { null },
    private val existingHostFor: (String) -> WorkspaceHost? = hostFor,
    /** What a terminal block shows on its first appearance. The app passes Gui (Chat) like the iPhone; the module default stays Cli. */
    private val defaultDisplayMode: TerminalDisplayMode = TerminalDisplayMode.Cli,
    var nowMs: () -> Long = { System.currentTimeMillis() },
    /** Delay before pushing local edits, so typing in a note does not send on every key. */
    var syncDebounceMs: Long = 350,
) {
    sealed class SyncStatus {
        /** Stored on this device only (offline, or the host does not sync workspaces). */
        object LocalOnly : SyncStatus()
        object Syncing : SyncStatus()
        data class Synced(val revision: Int) : SyncStatus()
        data class Error(val message: String) : SyncStatus()
    }

    /** Which workspace folder's terminals the canvas shows on the primary computer. */
    sealed class FolderScope {
        /** All of them (the default while the computer has no folders). */
        object All : FolderScope()
        /** Only the folder `id`; null is the ungrouped "Other terminals". */
        data class Folder(val id: String?) : FolderScope()
    }

    enum class TerminalDisplayMode { Gui, Cli }

    var workspace: Workspace = Workspace(Workspace.Mode.Tabs)
        private set
    var folderScope: FolderScope = FolderScope.All
        private set
    var syncStatus: SyncStatus = SyncStatus.LocalOnly
        private set
    var lastSyncedAtMs: Long? = null
        private set
    /** Set when the layout could not be saved; shown once. */
    var storageProblem: String? = null
    var syncState: WorkspaceSyncState
        private set
    private val terminalDisplayModes = mutableMapOf<UUID, TerminalDisplayMode>()
    /** Terminals the user removed from the canvas (still running on the computer; opening one from the hub brings it back). */
    private val dismissedTerminalIds = mutableSetOf<String>()
    private var lastRecorded: Workspace
    private var pushJob: Job? = null
    private var syncJob: Job? = null
    private var applyingRemote = false
    /** A user-made change was saved (the app's cloud sync, later, hangs here). */
    var onLocalWorkspaceChanged: (() -> Unit)? = null
    /** Anything the screen shows changed: the layout, the sync state, the folder scope. */
    var onChange: (() -> Unit)? = null
    /** Counts every change, for a screen that observes by value. */
    var version = 0
        private set

    init {
        val loaded = store?.load(computer) ?: firstLayout()
        workspace = loaded
        lastRecorded = loaded.copy()
        syncState = store?.loadSyncState(computer) ?: WorkspaceSyncState()
        if (store != null) loadSavedFolderScope()?.let { folderScope = it }
        if (host.isConnected) {
            pruneDeadPrimaryTerminalsBeforeAttach()
            scope.launch { syncNow() }
        }
    }

    private fun touch() { version++; onChange?.invoke() }

    /** Removes primary terminal blocks whose saved id no longer exists on an already connected host. */
    private fun pruneDeadPrimaryTerminalsBeforeAttach() {
        val live = host.terminals.map { it.id }.toSet()
        workspace.blocks.filter { b -> b.computerId == null && b.kind.terminalSessionId?.let { it !in live } == true }
            .forEach { workspace.remove(it.id) }
    }

    fun tearDown() {
        pushJob?.cancel(); pushJob = null
    }

    // multi-computer lookup

    /** Resolves a block's computer id (null -> the primary computer). */
    fun effectiveComputerId(block: Block): String = block.computerId ?: computer

    /** Normalises a computer id for storage (the primary one is stored as null). */
    fun storedComputerId(computerId: String?): String? = computerId?.takeIf { it != computer }

    val isMultiComputer: Boolean get() = workspace.distinctComputers(computer).size > 1

    fun usesComputer(computerId: String) = computerId == computer || workspace.blocks.any { it.computerId == computerId }

    fun hostFor(computerId: String): WorkspaceHost? = if (computerId == computer) host else hostFor.invoke(computerId)

    fun hostFor(block: Block): WorkspaceHost? = hostFor(effectiveComputerId(block))

    // display mode of a terminal block

    fun displayMode(blockId: UUID): TerminalDisplayMode = terminalDisplayModes[blockId] ?: defaultDisplayMode

    fun setDisplayMode(mode: TerminalDisplayMode, blockId: UUID) {
        if (terminalDisplayModes[blockId] == mode) return
        terminalDisplayModes[blockId] = mode
        touch()
    }

    fun toggleDisplayMode(blockId: UUID) =
        setDisplayMode(if (displayMode(blockId) == TerminalDisplayMode.Gui) TerminalDisplayMode.Cli else TerminalDisplayMode.Gui, blockId)

    // folder scoping

    val activeFolderWorkspaceId: String? get() = (folderScope as? FolderScope.Folder)?.id

    private fun knownFolders(): List<HostFolder> = host.folders

    /** The active folder's name; `otherTerminalsName` stands for the ungrouped one. Null while showing everything. */
    fun activeFolderName(otherTerminalsName: String): String? {
        val s = folderScope as? FolderScope.Folder ?: return null
        val id = s.id ?: return otherTerminalsName
        return knownFolders().firstOrNull { it.id == id }?.name ?: id
    }

    val activeFolderPath: String?
        get() {
            val id = (folderScope as? FolderScope.Folder)?.id ?: return null
            return knownFolders().firstOrNull { it.id == id }?.path
        }

    /** Whether a host terminal belongs to the active folder scope. */
    fun matchesScope(t: HostTerminal): Boolean {
        val s = folderScope
        if (s !is FolderScope.Folder) return true
        val known = knownFolders()
        val knownIds = known.map { it.id }.toSet()
        val target = s.id
        if (target != null) {
            if (t.workspaceId == target) return true
            val folderPath = known.firstOrNull { it.id == target }?.path
            val path = t.workspacePath ?: t.cwd
            if (!folderPath.isNullOrEmpty() && path != null && (path == folderPath || path.startsWith("$folderPath/")) && t.workspaceId.isNullOrEmpty()) return true
            // Self-heal: the saved folder was deleted on the computer and no terminal names it.
            if (knownIds.isNotEmpty() && target !in knownIds && host.terminals.none { it.workspaceId == target }) return true
            return false
        }
        val wsId = t.workspaceId
        if (wsId.isNullOrEmpty()) return true
        return wsId !in knownIds
    }

    /** Whether the hub may add this terminal to the canvas by itself (in scope, and not one the user removed). */
    fun canAutoAssign(t: HostTerminal) = matchesScope(t) && t.id !in dismissedTerminalIds

    /**
     * Stamps `blockTimestamps` for every primary block present in `target` without adding tombstones for the blocks of
     * out-of-scope folders (so switching folders does not tombstone another folder's terminals).
     */
    private fun stampPresentBlocks(target: Workspace, state: WorkspaceSyncState, now: Long): WorkspaceSyncState {
        val stamps = state.blockTimestamps.toMutableMap()
        val tombstones = state.tombstones.toMutableMap()
        for (b in target.blocks) if (b.computerId == null) {
            if (stamps[b.id] == null) stamps[b.id] = maxOf(state.layoutUpdatedAt, now)
            tombstones.remove(b.id)
        }
        return state.copy(blockTimestamps = stamps, tombstones = tombstones)
    }

    /**
     * Shows only the primary terminals of `newScope` on the canvas. Terminal blocks outside it leave the canvas (their
     * terminals keep running); other blocks and the blocks of other computers stay.
     */
    fun setFolderScope(newScope: FolderScope, preservingFocusOn: String? = null) {
        val priorFocus = workspace.activeTabId ?: workspace.focused
        folderScope = newScope
        if (store != null) saveFolderScope(newScope)
        val scoped = host.terminals.filter { matchesScope(it) }
        val allowed = scoped.map { it.id }.toMutableSet()
        preservingFocusOn?.let { allowed.add(it) }

        // 1. Remove primary terminal blocks outside this folder (and stale blank placeholders).
        val toRemove = workspace.blocks.filter { b ->
            if (b.computerId != null) return@filter false
            val k = b.kind as? BlockKind.Terminal ?: return@filter false
            val sid = k.sessionId ?: return@filter allowed.isNotEmpty()
            sid !in allowed
        }
        toRemove.forEach { workspace.remove(it.id) }

        // 2. Add in-scope live terminals up to the limit (one slot kept for the preferred terminal if it is not there yet).
        val needReserve = preservingFocusOn?.let { pid -> workspace.holder(pid, null) == null && scoped.none { it.id == pid } } ?: false
        val limit = if (needReserve) maxOf(0, Workspace.MAX_BLOCKS - 1) else Workspace.MAX_BLOCKS
        for (item in scoped) {
            if (item.id in dismissedTerminalIds || workspace.holder(item.id, null) != null) continue
            if (workspace.blocks.size >= limit) break
            workspace.add(BlockKind.Terminal(item.id), null)
        }

        // 3. Focus the preferred terminal if present, else keep the earlier focus.
        val preferred = preservingFocusOn?.let { workspace.holder(it, null) }
        val prior = priorFocus?.takeIf { workspace.block(it) != null }
        val current = workspace.focused?.takeIf { workspace.block(it) != null }
        when {
            preferred != null -> workspace.focus(preferred)
            prior != null -> workspace.focus(prior)
            current != null -> workspace.focus(current)
            else -> workspace.blocks.firstOrNull()?.let { workspace.focus(it.id) }
        }

        syncState = stampPresentBlocks(workspace, syncState, nowMs())
        saveSyncStateQuietly()
        saveWorkspaceFile()
        lastRecorded = workspace.copy()
        touch()
    }

    // host sync

    /**
     * Pulls the latest layout and notes from the primary host, merges per block, and pushes back if local changes won.
     * A call while one is running waits for it: connecting starts one by itself, and two at once both found no document
     * and both pushed, ending one revision later than either meant.
     */
    suspend fun syncNow() {
        syncJob?.let { it.join(); return }
        val job = scope.launch { try { syncOnce() } finally { syncJob = null } }
        syncJob = job
        job.join()
    }

    private suspend fun syncOnce() {
        if (!host.isConnected) { setStatus(SyncStatus.LocalOnly); return }
        pushJob?.cancel(); pushJob = null
        setStatus(SyncStatus.Syncing)
        try {
            val fetched = host.fetch()
            if (!host.isConnected) { setStatus(SyncStatus.LocalOnly); return }
            val remote = if (fetched.exists) fetched.doc?.let { runCatching { WorkspaceSyncDocument.fromJson(it) }.getOrNull() } else null
            if (remote != null) applyRemoteDocument(remote, allowPushBack = true) else pushNow()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            // An older host without workspace:get, or a dropped link: the local file keeps working.
            setStatus(SyncStatus.LocalOnly)
        }
    }

    /** Sends this computer's primary blocks and notes (`workspace:set`) and takes the canonical merged reply. */
    suspend fun pushNow() {
        if (!host.isConnected) { setStatus(SyncStatus.LocalOnly); return }
        setStatus(SyncStatus.Syncing)
        val doc = WorkspaceSync.extractPrimaryDocument(workspace, syncState, host.deviceId, nowMs())
        try {
            val result = host.push(syncState.revision, doc.toJson())
            val canonical = runCatching { WorkspaceSyncDocument.fromJson(result.doc) }.getOrNull()
            if (canonical != null) applyRemoteDocument(canonical, allowPushBack = false)
            else { syncState = syncState.copy(revision = maxOf(syncState.revision, result.revision)); saveSyncStateQuietly() }
            lastSyncedAtMs = nowMs()
            setStatus(SyncStatus.Synced(syncState.revision))
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: HostSyncFailure) {
            setStatus(when (e) {
                HostSyncFailure.NotConnected -> SyncStatus.LocalOnly
                HostSyncFailure.InvalidPayload -> SyncStatus.Error(e.message ?: "")
                is HostSyncFailure.Refused -> SyncStatus.Error(e.message ?: "")
            })
        } catch (_: Exception) {
            setStatus(SyncStatus.LocalOnly)
        }
    }

    /** A live `workspace:updated` from another admitted device on the same computer. */
    fun applyRemoteUpdate(revision: Int, originDeviceId: String?, doc: JSONObject) {
        if (originDeviceId == host.deviceId && revision <= syncState.revision) return
        val remote = runCatching { WorkspaceSyncDocument.fromJson(doc) }.getOrNull() ?: return
        applyRemoteDocument(remote, allowPushBack = true)
    }

    /**
     * A workspace the cloud vault brought (already projected onto this phone's computer ids): taken as it is, after the
     * live terminals of the active scope are reconciled, and sent on to the computer when it is connected. The revision
     * of the computer's own document stays as it was: the vault has no say in it.
     */
    fun applyCloudWorkspace(next: Workspace, state: WorkspaceSyncState) {
        val sanitized = sanitizePrimaryTerminalsForLiveState(next)
        syncState = stampPresentBlocks(sanitized, state.copy(revision = syncState.revision), nowMs())
        saveSyncStateQuietly()
        if (sanitized == workspace) { touch(); return }
        applyingRemote = true
        try {
            workspace = sanitized
            lastRecorded = sanitized.copy()
            saveWorkspaceFile()
        } finally { applyingRemote = false }
        touch()
        if (folderScope == FolderScope.All) schedulePush()
    }

    private fun applyRemoteDocument(remote: WorkspaceSyncDocument, allowPushBack: Boolean) {
        val old = workspace.copy()
        val now = nowMs()
        val merged = WorkspaceSync.merge(workspace, syncState, remote, now)
        val sanitized = sanitizePrimaryTerminalsForLiveState(merged.workspace)
        syncState = stampPresentBlocks(sanitized, merged.state, now)
        saveSyncStateQuietly()
        if (sanitized != old) {
            applyingRemote = true
            try {
                workspace = sanitized
                lastRecorded = sanitized.copy()
                saveWorkspaceFile()
            } finally { applyingRemote = false }
        }
        lastSyncedAtMs = now
        syncStatus = SyncStatus.Synced(syncState.revision)
        touch()
        // Scoped to one folder, a push would hide the other folders' terminals from the host: do not echo.
        if (allowPushBack && merged.needsPush && folderScope == FolderScope.All) schedulePush(immediate = true)
    }

    private fun schedulePush(immediate: Boolean = false) {
        if (!host.isConnected) return
        pushJob?.cancel()
        val wait = if (immediate) 0 else syncDebounceMs
        pushJob = scope.launch {
            if (wait > 0) delay(wait)
            pushNow()
        }
    }

    /**
     * Reconciles a merged remote workspace with the live terminals of the active scope: strips dead or out-of-scope
     * primary terminal blocks (and remote-only empty placeholders), re-adds every live scoped terminal that was not
     * removed by the user (keeping the local block ids so screens do not remount), and keeps the active tab.
     */
    private fun sanitizePrimaryTerminalsForLiveState(candidate: Workspace): Workspace {
        if (!host.isConnected) return candidate
        val scoped = host.terminals.filter { matchesScope(it) }
        val allowed = scoped.map { it.id }.toSet()
        val localIds = workspace.blocks.map { it.id }.toSet()
        val priorActive = workspace.activeTabId ?: workspace.focused
        val priorActiveTerminal = priorActive?.let { workspace.block(it)?.kind?.terminalSessionId }
        val priorMaximised = workspace.maximised

        val result = candidate
        for (b in candidate.blocks.toList()) {
            if (b.computerId != null) continue
            val k = b.kind as? BlockKind.Terminal ?: continue
            if (k.sessionId != null) { if (k.sessionId !in allowed) result.remove(b.id) }
            else if (b.id !in localIds) result.remove(b.id)
        }
        // Every live scoped terminal comes back, so another folder's layout can never leave the canvas with only files and notes.
        for (item in scoped) {
            if (item.id in dismissedTerminalIds || result.holder(item.id, null) != null) continue
            val existingLocal = workspace.blocks.firstOrNull { it.computerId == null && it.kind.terminalSessionId == item.id }
            val placeholder = result.blocks.firstOrNull { it.computerId == null && it.kind == BlockKind.Terminal(null) }
            when {
                existingLocal != null && result.block(existingLocal.id) == null && result.blocks.size < Workspace.MAX_BLOCKS ->
                    result.add(BlockKind.Terminal(item.id), null, existingLocal.id)
                placeholder != null -> result.setTerminal(placeholder.id, item.id)
                result.blocks.size < Workspace.MAX_BLOCKS -> result.add(BlockKind.Terminal(item.id), null)
            }
        }
        if (scoped.isNotEmpty()) {
            for (p in result.blocks.filter { it.computerId == null && it.kind == BlockKind.Terminal(null) }) if (result.blocks.size > 1) result.remove(p.id)
        }
        result.alignPrimaryTerminalOrder(scoped.map { it.id })

        val active = priorActive?.takeIf { result.block(it) != null }
        val activeByTerminal = priorActiveTerminal?.let { result.holder(it, null) }
        val focused = result.focused?.takeIf { result.block(it) != null }
        when {
            active != null -> result.focus(active)
            activeByTerminal != null -> result.focus(activeByTerminal)
            focused != null -> result.focus(focused)
            else -> result.blocks.firstOrNull()?.let { result.focus(it.id) }
        }
        if (priorMaximised != null && result.block(priorMaximised) != null && result.maximised != priorMaximised) result.toggleMaximised(priorMaximised)
        return result
    }

    /**
     * Keeps the canvas terminal blocks of the primary computer in step with its live terminals in the active scope:
     * removes the blocks of ended terminals and of other folders, adds new in-scope terminals (unless the user removed
     * them), and keeps the tab order the host holds.
     */
    fun syncWithHost(list: List<HostTerminal>) {
        dismissedTerminalIds.retainAll(list.map { it.id }.toSet())
        val scoped = list.filter { matchesScope(it) }
        val scopedLive = scoped.map { it.id }.toSet()
        var changed = false

        // 1. Remove primary terminal blocks whose terminal ended or is outside the scope.
        workspace.blocks.filter { b -> b.computerId == null && b.kind.terminalSessionId?.let { it !in scopedLive } == true }.forEach {
            workspace.remove(it.id); changed = true
        }

        // 2. Add every in-scope live terminal that is not on the canvas yet; an empty placeholder takes the first one.
        val savedFocus = workspace.focused
        val savedMaximised = workspace.maximised
        for (item in scoped) {
            if (item.id in dismissedTerminalIds || workspace.holder(item.id, null) != null) continue
            val placeholder = workspace.blocks.firstOrNull { it.computerId == null && it.kind == BlockKind.Terminal(null) }
            if (placeholder != null) { workspace.setTerminal(placeholder.id, item.id); changed = true }
            else if (workspace.add(BlockKind.Terminal(item.id), null) != null) changed = true
        }

        // 3. Drop leftover empty placeholders once real in-scope terminals are there.
        if (scoped.isNotEmpty()) {
            for (p in workspace.blocks.filter { it.computerId == null && it.kind == BlockKind.Terminal(null) }) if (workspace.blocks.size > 1) {
                workspace.remove(p.id); changed = true
            }
        }

        // 4. Keep the tab order the host holds.
        if (workspace.alignPrimaryTerminalOrder(scoped.map { it.id })) changed = true

        savedFocus?.takeIf { workspace.block(it) != null }?.let { workspace.focus(it) }
        savedMaximised?.takeIf { workspace.block(it) != null && workspace.maximised != it }?.let { workspace.toggleMaximised(it) }
        if (changed) {
            syncState = stampPresentBlocks(workspace, syncState, nowMs())
            saveSyncStateQuietly()
            if (folderScope == FolderScope.All) persist(userInitiated = false)
            else { saveWorkspaceFile(); lastRecorded = workspace.copy() }
            touch()
        }
    }

    /** For another computer in the workspace: drops the blocks of ended terminals, without opening every unrelated one. */
    fun syncSecondaryHost(computerId: String, list: List<HostTerminal>) {
        val live = list.map { it.id }.toSet()
        val stale = workspace.blocks.filter { b -> b.computerId == computerId && b.kind.terminalSessionId?.let { it !in live } == true }
        if (stale.isEmpty()) return
        stale.forEach { workspace.remove(it.id) }
        persist()
    }

    /**
     * A terminal block that names no terminal yet takes a free live terminal of its computer, else makes a new one (the
     * iPhone's pane does the same when it is made).
     */
    suspend fun fillPlaceholders(computerId: String?) {
        val h = hostFor(computerId ?: computer) ?: return
        if (!h.isConnected) return
        val primary = computerId == null
        for (p in workspace.blocks.filter { it.computerId == computerId && it.kind == BlockKind.Terminal(null) }) {
            if (workspace.block(p.id)?.kind != BlockKind.Terminal(null)) continue
            val free = h.terminals.firstOrNull { t ->
                workspace.holder(t.id, computerId) == null && (!primary || (matchesScope(t) && t.id !in dismissedTerminalIds))
            }
            val id = free?.id ?: try {
                h.createTerminal(if (primary) activeFolderWorkspaceId else null, if (primary) activeFolderPath else null)
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null } ?: continue
            if (workspace.block(p.id)?.kind == BlockKind.Terminal(null) && workspace.setTerminal(p.id, id)) { persist(userInitiated = false); touch() }
        }
    }

    // changes

    /** Adds a block for `computerId` (null = the primary computer) next to the focused one. */
    fun add(kind: BlockKind, computerId: String? = null): Boolean {
        val stored = storedComputerId(computerId)
        workspace.add(kind, stored) ?: return false
        persist()
        touch()
        if (kind == BlockKind.Terminal(null)) scope.launch { fillPlaceholders(stored) }
        return true
    }

    fun remove(id: UUID) {
        val b = workspace.block(id)
        val sid = b?.kind?.terminalSessionId
        if (b != null && b.computerId == null && sid != null) dismissedTerminalIds.add(sid)
        workspace.remove(id)
        terminalDisplayModes.remove(id)
        persist()
        touch()
    }

    /** Reorders a canvas tab (drag and drop) and sends the new primary terminal order to the host. */
    fun reorderBlock(sourceId: UUID, before: UUID) {
        if (!workspace.moveBlock(sourceId, before)) return
        persist()
        touch()
        val ordered = workspace.blocks.filter { it.computerId == null }.mapNotNull { it.kind.terminalSessionId }
        if (ordered.size > 1) scope.launch { try { host.reorderTerminals(ordered) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) {} }
    }

    /** Removes every block of another computer that was deleted from this phone. */
    fun removeBlocks(on: String) {
        if (on == computer || workspace.blocks.none { it.computerId == on }) return
        workspace.removeBlocks(on)
        persist()
        touch()
    }

    /** Switches which computer a block connects to (the block's computer picker). */
    fun switchComputer(blockId: UUID, target: String): Boolean {
        val existing = workspace.block(blockId) ?: return false
        val stored = storedComputerId(target)
        if (existing.computerId == stored) return true
        if (!workspace.setComputer(blockId, stored)) return false
        persist()
        touch()
        if (existing.kind is BlockKind.Terminal) scope.launch { fillPlaceholders(stored) }
        return true
    }

    /** A new terminal inside the active workspace folder, opened on the canvas (so `+ Terminal` never lands in "Other terminals"). */
    suspend fun createTerminalInActiveScope(computerId: String? = null) {
        val target = computerId ?: computer
        val s = folderScope
        if (target == computer && host.isConnected && s is FolderScope.Folder) {
            val created = try { host.createTerminal(s.id, activeFolderPath) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
            if (created != null) openTerminal(created, computer)
            return
        }
        add(BlockKind.Terminal(null), computerId)
    }

    /**
     * Brings a terminal into view: focuses the block already showing it, or adds one (making room by dropping the
     * oldest unfocused terminal block at the limit, so an explicitly opened terminal always opens and takes focus).
     */
    fun openTerminal(terminalId: String, computerId: String? = null) {
        val stored = storedComputerId(computerId)
        if (stored == null) dismissedTerminalIds.remove(terminalId)
        fun reveal(id: UUID) = update {
            if (it.window(id)?.minimised == true) it.restore(id) else it.focus(id)
            it.maximised?.let { m -> if (m != id) it.toggleMaximised(id) }
        }
        workspace.holder(terminalId, stored)?.let { reveal(it); return }
        val placeholder = workspace.blocks.firstOrNull { it.computerId == stored && it.kind == BlockKind.Terminal(null) }
        if (placeholder != null && workspace.setTerminal(placeholder.id, terminalId)) { persist(); reveal(placeholder.id); return }
        if (workspace.blocks.size >= Workspace.MAX_BLOCKS) {
            val victim = workspace.blocks.firstOrNull { it.id != workspace.focused && it.kind.terminalSessionId != null }
                ?: workspace.blocks.firstOrNull { it.kind.terminalSessionId != null }
            victim?.let { workspace.remove(it.id) }
        }
        if (workspace.add(BlockKind.Terminal(terminalId), stored) != null) {
            persist()
            workspace.holder(terminalId, stored)?.let { reveal(it) }
            touch()
        }
    }

    /** Opens a files block on `computerId` at `path`, reusing the one that is there. */
    fun openFiles(path: String?, computerId: String? = null) {
        val stored = storedComputerId(computerId)
        val existing = workspace.blocks.firstOrNull { it.computerId == stored && it.kind is BlockKind.Files }
        if (existing != null) {
            update {
                if (path != null) it.setFilesPath(existing.id, path)
                if (it.window(existing.id)?.minimised == true) it.restore(existing.id) else it.focus(existing.id)
            }
            return
        }
        add(BlockKind.Files(path), computerId)
    }

    /** Adds a loopback port preview block for `computerId`. */
    fun openPort(number: Int? = null, path: String? = null, computerId: String? = null) { add(BlockKind.Port(number, path), computerId) }

    /** Adds a note block, stored locally and synced with the primary computer's host. */
    fun addNote(title: String = "", text: String = "") { add(BlockKind.Note(title, text), null) }

    /** Moves focus to the next (+1) or previous (-1) block; false when there is none that way. */
    fun selectAdjacentBlock(offset: Int): Boolean {
        if (workspace.blocks.size <= 1 || offset == 0) return false
        val current = workspace.activeTabId ?: workspace.blocks.first().id
        val index = workspace.blocks.indexOfFirst { it.id == current }
        if (index < 0) return false
        val next = workspace.blocks.getOrNull(index + offset)?.id ?: return false
        update {
            if (it.window(next)?.minimised == true) it.restore(next) else it.focus(next)
            it.maximised?.let { m -> if (m != next) it.toggleMaximised(next) }
        }
        return true
    }

    /** Any other change to the layout. `save` is false while a finger is still dragging; the end of the drag saves. */
    fun update(save: Boolean = true, change: (Workspace) -> Unit) {
        change(workspace)
        if (save) persist()
        touch()
    }

    fun persist(userInitiated: Boolean = true) {
        saveWorkspaceFile()
        if (applyingRemote) return
        if (workspace != lastRecorded) {
            if (userInitiated) syncState = syncState.copy(hasLocalEdits = true)
            if (userInitiated || syncState.revision > 0 || syncState.hasLocalEdits) {
                syncState = WorkspaceSync.recordChanges(lastRecorded, workspace, syncState, nowMs())
                saveSyncStateQuietly()
                schedulePush()
            }
            lastRecorded = workspace.copy()
            if (userInitiated) onLocalWorkspaceChanged?.invoke()
        }
    }

    private fun setStatus(s: SyncStatus) { syncStatus = s; touch() }

    private fun saveWorkspaceFile() {
        val st = store ?: return
        try { st.save(workspace, computer) } catch (e: Exception) { storageProblem = "could not save the workspace" }
    }

    private fun saveSyncStateQuietly() {
        try { store?.saveSyncState(syncState, computer) } catch (_: Exception) {}
    }

    private fun scopeKey() = "workspaceFolderScope.${computer.lowercase()}"

    private fun saveFolderScope(s: FolderScope) {
        scopes?.set(scopeKey(), when (s) {
            FolderScope.All -> "__all__"
            is FolderScope.Folder -> s.id?.let { "folder:$it" } ?: "__other__"
        })
    }

    private fun loadSavedFolderScope(): FolderScope? {
        val raw = scopes?.get(scopeKey()) ?: return null
        return when {
            raw == "__all__" -> FolderScope.All
            raw == "__other__" -> FolderScope.Folder(null)
            raw.startsWith("folder:") -> FolderScope.Folder(raw.removePrefix("folder:"))
            else -> null
        }
    }

    companion object {
        /** What a computer opened for the first time shows: one terminal in full-screen tabs mode. */
        fun firstLayout(): Workspace = Workspace(Workspace.Mode.Tabs).also { it.add(BlockKind.Terminal(null)) }
    }
}
