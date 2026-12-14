package cc.ninevibe.android.model

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.ComputerStore
import cc.ninevibe.android.store.DeviceId
import cc.ninevibe.android.store.KeystoreSecrets
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.transport.BackendClient
import cc.ninevibe.transport.PairingFlow
import cc.ninevibe.workspace.ScopeStore
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.WorkspaceStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URI
import java.util.UUID

/** Thrown by [AppModel.pair] when the key could not be stored: nothing was added. */
/** The tabs of the hub: sessions, the remote desktop, settings (the canvas is a screen over them). */
enum class HubTab { Sessions, Desktop, Settings }

class PairingStorageError : Exception("the key could not be stored")

class AppModel(app: Application) : AndroidViewModel(app) {
    private val store = ComputerStore(app.filesDir)
    private val secrets: Secrets = KeystoreSecrets(app)
    private val deviceId: String = DeviceId.get(app)
    private val prefs = app.getSharedPreferences("settings", 0)
    private val direct: DirectSupport = AndroidDirectSupport(app)

    var computers by mutableStateOf(store.load())
        private set

    /** The backend that turns codes and HEADs into addresses. Changeable in debug builds only (tests through `adb reverse`). */
    var backendUrl by mutableStateOf(prefs.getString("backendUrl", null)?.takeIf { BuildConfig.DEBUG } ?: DEFAULT_BACKEND)
        private set

    fun setBackend(text: String) {
        if (!BuildConfig.DEBUG) return
        val t = text.trim().trimEnd('/')
        val u = try { URI(t) } catch (_: Exception) { return }
        if (u.scheme !in setOf("http", "https") || u.host.isNullOrEmpty()) return
        backendUrl = t
        prefs.edit().putString("backendUrl", t).apply()
    }

    /**
     * Pairs with a one-time code (typed, or the QR code's link). The backend only routes: the host keys it names must
     * pass the check inside the code, else nothing is stored and nothing is sent to the computer.
     */
    suspend fun pair(code: String, name: String): Computer {
        val backend = backendUrl
        val paired = PairingFlow.pair(code, BackendClient(URI(backend)))
        val reuse = computers.firstOrNull { it.apiKeyHead == paired.apiKeyHead }
        val trimmed = name.trim()
        val computer = Computer(
            id = reuse?.id ?: UUID.randomUUID().toString(),
            name = trimmed.ifEmpty { reuse?.name ?: "" },
            serverUrl = paired.address.toString(),
            apiKeyHead = paired.apiKeyHead,
            hostX25519 = paired.hostKeys.x25519,
            hostEd25519 = paired.hostKeys.ed25519,
            backendUrl = backend,
            pendingTempKey = paired.tempKey,
            addedAt = reuse?.addedAt ?: (System.currentTimeMillis() / 1000 * 1000),
        )
        // The secret first: a failure must not leave a half-added computer. Until the computer hands over the real key,
        // what is stored is the code's 2-character tail. Once the secret is written the entry must follow, even if the
        // person leaves the screen meanwhile: else a re-paired computer would keep its old entry with the code's tail.
        withContext(NonCancellable) {
            try { withContext(Dispatchers.IO) { secrets.set(computer.secretAccount, paired.codeTail) } } catch (_: Exception) { throw PairingStorageError() }
            // A session to the old entry would carry the old key and code state.
            if (reuse != null) { sessions.remove(reuse.id)?.dispose(); workspaceModels.remove(reuse.id)?.tearDown() }
            replace(computer)
        }
        return computer
    }

    // sessions: one per computer, made when it is first used

    private val sessions = mutableStateMapOf<String, ComputerSession>()
    private val workspaceModels = mutableMapOf<String, WorkspaceModel>()
    private val workspaceStore = WorkspaceStore(File(app.filesDir, "workspaces"))

    /** The computer the hub and the canvas work on (the workspace's primary computer). */
    var activeId by mutableStateOf(prefs.getString("activeComputerId", null))
        private set
    var tab by mutableStateOf(HubTab.Sessions)
    /** The canvas is on screen. */
    var showCanvas by mutableStateOf(false)
    /** Grid or list in the hub (the iPhone's `hubViewMode`; list is the default). */
    var gridMode by mutableStateOf(prefs.getBoolean("hubGrid", false))
        private set
    /** Counts every change of the active workspace, so a screen that reads it redraws. */
    var workspaceTick by mutableIntStateOf(0)
        private set

    val active: Computer? get() = computers.firstOrNull { it.id == activeId }
    fun session(id: String): ComputerSession? = sessions[id]
    val activeSession: ComputerSession? get() = activeId?.let { sessions[it] }
    val workspace: WorkspaceModel? get() = activeId?.let { workspaceModels[it] }

    /**
     * Mirror copied text between the computer and this phone automatically (off by default: it moves text between devices).
     * Like the iPhone: text from the ACTIVE computer is written to the phone's clipboard, and the terminal's own Copy key sends
     * the copied text to the computer of that terminal.
     */
    var clipboardSyncEnabled by mutableStateOf(prefs.getBoolean("clipboardSyncEnabled", false))
        private set
    fun chooseClipboardSync(on: Boolean) { clipboardSyncEnabled = on; prefs.edit().putBoolean("clipboardSyncEnabled", on).apply() }

    private val clipboardManager = app.getSystemService(android.content.ClipboardManager::class.java)

    /** Whether a drag on a tiled border moves all borders together (the iPhone's "Sync all borders"). */
    var syncAllBorders by mutableStateOf(prefs.getBoolean("syncAllBorders", true))
        private set

    fun chooseSyncAllBorders(on: Boolean) { syncAllBorders = on; prefs.edit().putBoolean("syncAllBorders", on).apply() }

    /** Joins exactly the terminals the blocks of the canvas on screen show, on each computer they belong to; nothing when no canvas is shown. */
    fun refreshWanted() {
        val ws = if (showCanvas) workspace else null
        val byComputer = mutableMapOf<String, MutableSet<String>>()
        ws?.workspace?.blocks?.forEach { b ->
            b.kind.terminalSessionId?.let { byComputer.getOrPut(ws.effectiveComputerId(b)) { mutableSetOf() } += it }
        }
        sessions.forEach { (id, s) -> s.setWanted(byComputer[id] ?: emptySet()) }
    }

    /** The sync menu's "Sync now". */
    fun syncWorkspaceNow() { viewModelScope.launch { workspace?.syncNow() } }

    fun clearWanted() { sessions.values.forEach { it.setWanted(emptySet()) } }

    fun workspaceIn(id: String): WorkspaceModel? = workspaceModels[id]

    fun chooseGridMode(grid: Boolean) { gridMode = grid; prefs.edit().putBoolean("hubGrid", grid).apply() }

    private val scopeStore = object : ScopeStore {
        override fun get(key: String): String? = prefs.getString(key, null)
        override fun set(key: String, value: String) { prefs.edit().putString(key, value).apply() }
    }

    /** The session of a computer, made (not connected) on first ask. */
    fun ensureSession(c: Computer): ComputerSession = sessions[c.id] ?: ComputerSession(c, secrets, deviceId, viewModelScope, onComputerChanged = { changed ->
        computers.firstOrNull { it.id == changed.id }?.let { replace(it.copy(pendingTempKey = changed.pendingTempKey)) }
    }, directSupport = direct,
        isClipboardAutoSyncEnabled = { clipboardSyncEnabled && activeId == c.id },
        writeLocalClipboard = { text -> clipboardManager?.setPrimaryClip(android.content.ClipData.newPlainText(null, text)) },
    ).also { session ->
        sessions[c.id] = session
        session.onTerminalsChanged = { terminalsChanged(c.id) }
        session.onConnected = { connected(c.id) }
        session.onWorkspaceUpdate = { update -> workspaceModels[c.id]?.applyRemoteUpdate(update.revision, update.originDeviceId, update.doc) }
    }

    /** Connects a computer from the hub (does nothing while it is connecting or up). */
    fun connect(c: Computer) { ensureSession(c).connect() }

    /** Makes `c` the primary computer, with its session connecting and its workspace loaded. */
    fun activate(c: Computer, connect: Boolean = true): WorkspaceModel {
        val session = ensureSession(c)
        if (activeId != c.id) { activeId = c.id; prefs.edit().putString("activeComputerId", c.id).apply() }
        val model = workspaceModels[c.id] ?: WorkspaceModel(
            computer = c.id,
            host = SessionWorkspaceHost(session),
            store = workspaceStore,
            scope = viewModelScope,
            scopes = scopeStore,
            hostFor = { id -> computers.firstOrNull { it.id == id }?.let { other -> ensureSession(other).also { it.connect() } }?.let(::SessionWorkspaceHost) },
            existingHostFor = { id -> sessions[id]?.let(::SessionWorkspaceHost) },
            defaultDisplayMode = cc.ninevibe.workspace.WorkspaceModel.TerminalDisplayMode.Gui,
        ).also { m ->
            workspaceModels[c.id] = m
            m.onChange = { if (activeId == c.id) workspaceTick++ }
        }
        if (connect) session.connect()
        workspaceTick++
        return model
    }

    /** At start: reconnects the computer that was open last (or the only one), as the iPhone does for its pinned ones. */
    fun restoreActive() {
        if (activeSession != null) return
        val c = active ?: computers.singleOrNull() ?: return
        activate(c)
    }

    private fun connected(id: String) {
        val model = workspaceModels[id]
        val session = sessions[id]
        if (model != null && session != null) viewModelScope.launch {
            model.syncNow()
            model.syncWithHost(SessionWorkspaceHost(session).terminals)
            // A terminal is only made for a blank block while the canvas is open: the hub alone never starts shells.
            if (CanvasRules.mayFillBlankTerminals(showCanvas, activeId, model.computer)) model.fillPlaceholders(null)
        }
        // Another workspace may hold blocks of this computer.
        workspaceModels.values.filter { it.computer != id && it.usesComputer(id) }.forEach { other ->
            // Same rule as above: blank blocks of another computer start shells only while this workspace is the open canvas.
            if (CanvasRules.mayFillBlankTerminals(showCanvas, activeId, other.computer)) viewModelScope.launch { other.fillPlaceholders(id) }
        }
    }

    private fun terminalsChanged(id: String) {
        val session = sessions[id] ?: return
        val list = SessionWorkspaceHost(session).terminals
        workspaceModels[id]?.syncWithHost(list)
        workspaceModels.values.filter { it.computer != id && it.usesComputer(id) }.forEach { it.syncSecondaryHost(id, list) }
    }

    /** The hub opens a terminal of `c` in the canvas (the terminal's block is made or focused). */
    fun openTerminal(c: Computer, terminalId: String) {
        sessions[c.id]?.clearDoneStatus(terminalId)
        activate(c).openTerminal(terminalId)
        showCanvas = true
    }

    /** A new-terminal sheet the screen shows: which computer, which folder, and what to do with the terminal made. */
    class NewTerminalRequest(val computer: Computer, val workspaceId: String?, val workspaceName: String?, val cwd: String?, val onCreated: (String) -> Unit)

    var newTerminalRequest by mutableStateOf<NewTerminalRequest?>(null)

    /** The hub folders whose past conversations are listed, and those listed in full (not only the first five). */
    class TranscriptRequest(val computerId: String, val terminalId: String, val title: String)

    var transcriptRequest by mutableStateOf<TranscriptRequest?>(null)
    /** The computer whose usage and quota sheet is open. */
    var usageComputerId by mutableStateOf<String?>(null)
    var showGlobalSearch by mutableStateOf(false)
    var historyShown by mutableStateOf(setOf<String>())
    var historyExpanded by mutableStateOf(setOf<String>())

    /** Asks what a new terminal on `c` should be (a shell or an agent, or a past conversation), in the folder `group` names when given. */
    fun newTerminal(c: Computer, group: HubGrouping.Group?) {
        ensureSession(c)
        newTerminalRequest = NewTerminalRequest(c, group?.workspaceId, group?.title, group?.path) { id -> openTerminal(c, id) }
    }

    /** Opens a files block of `c` (at `path` when given) in the canvas. */
    fun openFiles(c: Computer, path: String? = null) {
        activate(c).openFiles(path)
        showCanvas = true
    }

    /** Opens the canvas of `c` as it is. */
    fun openCanvas(c: Computer) { activate(c); showCanvas = true }

    /** The hub adds a terminal to the canvas without leaving the hub. */
    fun addTerminalToCanvas(c: Computer, terminalId: String) { activate(c).openTerminal(terminalId) }

    /** Leaves the link of a computer and drops its live state; its saved layout stays. */
    fun disconnect(c: Computer) { sessions[c.id]?.disconnect() }

    fun rename(c: Computer, name: String) {
        val t = name.trim()
        replace(c.copy(name = t))
    }

    fun delete(c: Computer) {
        sessions.remove(c.id)?.dispose()
        workspaceModels.remove(c.id)?.tearDown()
        workspaceModels.values.forEach { it.removeBlocks(c.id) }
        try { workspaceStore.remove(c.id) } catch (_: Exception) {}
        if (activeId == c.id) {
            activeId = null; showCanvas = false
            prefs.edit().remove("activeComputerId").apply()
        }
        computers = computers.filter { it.id != c.id }
        persist()
        try { secrets.remove(c.secretAccount) } catch (_: Exception) {}
        workspaceTick++
    }

    fun resumed() { sessions.values.forEach { it.resumed() } }

    private fun replace(c: Computer) {
        computers = if (computers.any { it.id == c.id }) computers.map { if (it.id == c.id) c else it } else computers + c
        persist()
        sessions[c.id]?.updateComputer(c)
    }

    private fun persist() {
        try { store.save(computers) } catch (_: Exception) {}
    }

    override fun onCleared() {
        workspaceModels.values.forEach { it.tearDown() }
        sessions.values.forEach { it.dispose() }
        sessions.clear()
    }

    companion object {
        const val DEFAULT_BACKEND = "https://9vibe.cc"
    }
}
