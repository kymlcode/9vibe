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
import cc.ninevibe.android.R
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.ComputerStore
import cc.ninevibe.android.store.DeviceId
import cc.ninevibe.android.store.KeystoreSecrets
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.android.store.SecretsAuthStorage
import cc.ninevibe.transport.BackendClient
import cc.ninevibe.transport.PairingFlow
import cc.ninevibe.transport.auth.AuthClient
import cc.ninevibe.transport.auth.AuthError
import cc.ninevibe.transport.auth.AuthLinkedHost
import cc.ninevibe.transport.auth.AuthManager
import cc.ninevibe.transport.auth.AuthProviderKind
import cc.ninevibe.transport.auth.AuthState
import cc.ninevibe.transport.auth.AvatarCache
import cc.ninevibe.transport.auth.VaultSyncClient
import cc.ninevibe.workspace.ScopeStore
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.WorkspaceStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URI
import java.util.UUID
import cc.ninevibe.android.look.AgentNotifier
import cc.ninevibe.android.look.AppLanguage
import cc.ninevibe.android.look.LookSettings
import cc.ninevibe.android.look.PrefsSettingsStore

/** Thrown by [AppModel.pair] when the key could not be stored: nothing was added. */
/** The tabs of the hub: sessions, the remote desktop, settings (the canvas is a screen over them). */
enum class HubTab { Sessions, Desktop, Settings }

class PairingStorageError : Exception("the key could not be stored")

class AppModel(app: Application) : AndroidViewModel(app) {
    private val store = ComputerStore(app.filesDir)
    private val secrets: Secrets = KeystoreSecrets(app)
    private val deviceId: String = DeviceId.get(app)
    private val prefs = app.getSharedPreferences("settings", 0)
    private val settingsStore = PrefsSettingsStore(prefs)

    /** The look of the app (day or night, themes, terminal font) and the switches of the task alerts: the iPhone's `TerminalSettings`. */
    val look = LookSettings(settingsStore)
    /** The language the app is shown in. */
    val language = AppLanguage(
        settingsStore,
        readApplied = { androidx.appcompat.app.AppCompatDelegate.getApplicationLocales().let { l -> (0 until l.size()).mapNotNull { l.get(it)?.toLanguageTag() } } },
        apply = { id -> androidx.appcompat.app.AppCompatDelegate.setApplicationLocales(if (id == null) androidx.core.os.LocaleListCompat.getEmptyLocaleList() else androidx.core.os.LocaleListCompat.forLanguageTags(id)) },
        systemLanguages = { androidx.core.os.ConfigurationCompat.getLocales(android.content.res.Resources.getSystem().configuration).let { l -> (0 until l.size()).mapNotNull { l.get(it)?.toLanguageTag() } } },
    )
    /** Task alerts: a notification when an agent finishes or needs the person. */
    val alerts = AgentNotifier(app, look, settingsStore)
    private val direct: DirectSupport = AndroidDirectSupport(app)
    private val authStorage = SecretsAuthStorage(secrets)
    private val deviceLabel: String = run {
        val fromSettings = try { android.provider.Settings.Global.getString(app.contentResolver, "device_name") } catch (_: Exception) { null }
        fromSettings?.takeIf { it.isNotBlank() } ?: android.os.Build.MODEL
    }

    /** One background thread keeps the Keystore writes of the account in order, off the main thread. */
    private val authWriter = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "auth-storage").apply { isDaemon = true } }

    /** The saved account of each backend is its own: a debug build pointed at another backend never reads the tokens of this one. */
    private fun makeAuth(backend: String): AuthManager = AuthManager(
        AuthClient(URI(backend)), authStorage, { deviceId }, PLATFORM, { deviceLabel },
        storageAccount = accountKeyFor(backend), storageExecutor = authWriter, restoreOnInit = false,
    ).also { m ->
        m.onAccountChange = { previous, new ->
            if (new != null) completePostAuthTransition() else if (previous != null) disconnectAllSessionsForSignOut()
        }
    }

    var computers by mutableStateOf(store.load())
        private set

    // account: sign-in state, the gate in front of everything that connects, and Cloud Connect

    /** Debug builds only: the welcome screen and the sign-in gate are skipped (automated runs; the iPhone's `DevLaunch` does the same). */
    private var devBypassState by mutableStateOf(false)
    var devBypassAuth: Boolean
        get() = BuildConfig.DEBUG && devBypassState
        set(value) { devBypassState = value && BuildConfig.DEBUG }
    /** True after "Skip" on the first welcome page: the app can be looked at, but nothing connects until sign-in. */
    var hasSkippedAuthOnboarding by mutableStateOf(false)
        private set
    /** The sign-in gate is open as a sheet over the app (a gated action asked for it). */
    var showingAuthSheet by mutableStateOf(false)
        private set
    /** Why the gate is open ("Sign in first to ..."). */
    var authGatePrompt by mutableStateOf<String?>(null)
        private set
    /** The pairing screen is open (from the hub, the settings, or after sign-in). */
    var showPairing by mutableStateOf(false)
    /** Cloud Connect is minting and dialling the computers the account has linked. */
    var isAutoConnectingCloudHosts by mutableStateOf(false)
        private set
    var connectingCloudHostHead by mutableStateOf<String?>(null)
        private set
    var cloudConnectError by mutableStateOf<String?>(null)
        private set
    /** A Google or GitHub sign-in is waiting for the browser. */
    var oauthBusyProvider by mutableStateOf<AuthProviderKind?>(null)
        private set
    /** The text the last Google or GitHub attempt ended with (not a cancel), shown once. */
    var oauthMessage by mutableStateOf<String?>(null)
    var storageProblem by mutableStateOf<String?>(null)
    private var oauthJob: Job? = null
    private var pendingPostAuthAction: (() -> Unit)? = null
    private var pendingAddComputerAfterAuth = false
    private var cloudDiscoveryInFlight = false
    private var appActive = false

    /** The backend that turns codes and HEADs into addresses. Changeable in debug builds only (tests through `adb reverse`). */
    var backendUrl by mutableStateOf(prefs.getString("backendUrl", null)?.takeIf { BuildConfig.DEBUG } ?: DEFAULT_BACKEND)
        private set

    fun setBackend(text: String) {
        if (!BuildConfig.DEBUG) return
        val t = text.trim().trimEnd('/')
        val u = try { URI(t) } catch (_: Exception) { return }
        if (u.scheme !in setOf("http", "https") || u.host.isNullOrEmpty()) return
        if (t == backendUrl) return
        // The old account stops here: its listener is detached (a late change of it must not touch the app), what it had open is
        // closed, and its pictures are dropped. The new backend has its own saved account, read off the main thread.
        val old = auth
        old.onAccountChange = null
        val hadAccount = old.state.value.isSignedIn
        val oldAvatars = avatars
        oauthJob?.cancel(); oauthBusyProvider = null
        backendUrl = t
        prefs.edit().putString("backendUrl", t).apply()
        avatars = makeAvatars(t)
        viewModelScope.launch { oldAvatars.clear() }
        authRestored = false
        val next = makeAuth(t)
        bindAuth(next)
        if (hadAccount) disconnectAllSessionsForSignOut()
        startAccount(next)
    }

    private fun accountKeyFor(backend: String): String =
        if (backend == DEFAULT_BACKEND) AuthManager.DEFAULT_ACCOUNT else "${AuthManager.DEFAULT_ACCOUNT}@${backendTag(backend)}"

    private fun backendTag(backend: String): String =
        cc.ninevibe.protocol.Hex.encode(java.security.MessageDigest.getInstance("SHA-256").digest(backend.lowercase().toByteArray())).take(16)

    private fun makeAvatars(backend: String) =
        AvatarCache(AuthClient(URI(backend)), java.io.File(getApplication<Application>().cacheDir, if (backend == DEFAULT_BACKEND) "avatars" else "avatars-${backendTag(backend)}"))

    /** The account of this phone. Replaced only when a debug build points at another backend. */
    var auth: AuthManager = makeAuth(backendUrl)
        private set
    /** What the screens read: the signed-in user, identities, plan, linked computers and sessions. */
    var authState by mutableStateOf(auth.state.value)
        private set
    private var authWatch: Job? = null
    /** Profile pictures; rebuilt when a debug build points at another backend. */
    var avatars: AvatarCache = makeAvatars(backendUrl)
        private set
    /** True once the saved account has been read (off the main thread); until then the screens show nothing of it. */
    var authRestored by mutableStateOf(false)
        private set

    private fun bindAuth(next: AuthManager) {
        authWatch?.cancel()
        auth = next
        authState = next.state.value
        authWatch = viewModelScope.launch { next.state.collect { authState = it } }
    }

    /** Signed in now (the manager's own answer, which is never behind), read so that a screen using it also redraws on a change. */
    val isSignedIn: Boolean get() { authState; return auth.state.value.isSignedIn }
    /** True once signed in (or in a debug run that skips the gate): computers can be paired and connected. */
    val canUseConnectedFeatures: Boolean get() = isSignedIn || devBypassAuth
    /** The full-screen welcome page is the launch screen until the person signs in or skips. */
    val shouldShowWelcomeAuth: Boolean get() = authRestored && !isSignedIn && !hasSkippedAuthOnboarding && !devBypassAuth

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
            replace(computer, push = false)
        }
        cloud.computersChanged()
        return computer
    }

    // sessions: one per computer, made when it is first used

    private val sessions = mutableStateMapOf<String, ComputerSession>()
    private val workspaceModels = mutableMapOf<String, WorkspaceModel>()
    private val workspaceStore = WorkspaceStore(File(app.filesDir, "workspaces"))

    // cloud sync: the computer list and every workspace, end-to-end encrypted in the backend's vault

    private val cloudHost = object : CloudSyncHost {
        override val computers: List<Computer> get() = this@AppModel.computers
        override val deviceId: String get() = this@AppModel.deviceId
        override fun tailOf(c: Computer): String? = try { secrets.get(c.secretAccount) } catch (_: Exception) { null }
        override fun storeTail(c: Computer, tail: String): Boolean {
            try { secrets.set(c.secretAccount, tail) } catch (_: Exception) { return false }
            return true
        }
        override fun addComputer(c: Computer) { replace(c, push = false) }
        override fun applyRename(c: Computer, name: String, nameUpdatedAt: Long) {
            replace(c.copy(name = name, nameUpdatedAt = nameUpdatedAt), push = false)
        }
        override fun deleteLocally(c: Computer) = this@AppModel.deleteLocally(c)
        override fun liveWorkspace(computerId: String): WorkspaceModel? = workspaceModels[computerId]
    }
    val cloud = CloudSyncEngine(cloudHost, secrets, workspaceStore, { VaultSyncClient(URI(backendUrl)) }, viewModelScope, loadOnInit = false)
    private val cloudRestore = viewModelScope.launch { cloud.restore() }

    init {
        authWatch = viewModelScope.launch { auth.state.collect { authState = it } }
        // Every 10 s while the app is in front and sync is on, the vault is looked at (as on the iPhone); other devices' edits arrive that way.
        viewModelScope.launch {
            while (true) {
                delay(CLOUD_POLL_MS)
                if (appActive && cloud.isEnabled && canUseConnectedFeatures) cloud.syncNow(silent = true)
            }
        }
        startAccount(auth)
    }

    /**
     * As the iPhone does at launch: read the saved account (off the main thread), arm the calm "connecting" state for a signed-in
     * second phone with no computers yet, refresh the account, then find the computers it has linked.
     */
    private fun startAccount(manager: AuthManager) {
        viewModelScope.launch {
            manager.restore()
            cloudRestore.join()
            if (auth !== manager) return@launch
            authRestored = true
            pendingAlertOpen?.let { (c, t) -> pendingAlertOpen = null; openFromAlert(c, t) }
            beginInitialCloudDiscoveryIfNeeded()
            manager.bootstrap()
            if (auth !== manager) return@launch
            finishInitialCloudDiscoveryIfSignedOut()
            discoverCloudHosts(forceRefresh = true)
            if (cloud.isEnabled && canUseConnectedFeatures) cloud.syncNow(silent = true)
        }
    }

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
        session.onPairingCompleted = { paired -> viewModelScope.launch { auth.confirmQrPair(paired.apiKeyHead, paired.name) } }
        if (c.backendUrl != null) session.requestCloudBootstrap = {
            if (!auth.isSignedIn) throw AuthError.Unauthorized("Not signed in")
            val (mint, bootstrap) = auth.connectCloudHost(c.apiKeyHead)
            // The keys pinned now, not what the backend says: a mint for other keys is refused here as in connectCloudHostNow.
            AccountRules.cloudGrant(computers.firstOrNull { it.id == c.id } ?: c, mint, bootstrap)
        }
        session.onTerminalsChanged = { terminalsChanged(c.id) }
        session.onAgentTransition = { terminalId, previous, next ->
            val name = session.summary(terminalId)?.name
            alerts.handleTransition(
                computerId = c.id, computerName = session.computer.name.ifEmpty { text(R.string.default_computer_name) }, terminalId = terminalId,
                terminalTitle = HubGrouping.displayTitle(name, text(R.string.tab_terminal)), agent = session.summary(terminalId)?.agent ?: next.tool,
                previous = previous, next = next, isViewingSameTerminal = isActivelyViewingTerminal(c.id, terminalId),
            )
        }
        session.onConnected = { connected(c.id) }
        session.onWorkspaceUpdate = { update -> workspaceModels[c.id]?.applyRemoteUpdate(update.revision, update.originDeviceId, update.doc) }
    }

    /** Connects a computer from the hub (does nothing while it is connecting or up). */
    fun connect(c: Computer) {
        if (!canUseConnectedFeatures) { requireSignIn(text(R.string.ac_gate_connect)) { ensureSession(c).connect() }; return }
        ensureSession(c).connect()
    }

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
            m.onLocalWorkspaceChanged = { cloud.schedulePush() }
        }
        if (connect && canUseConnectedFeatures) session.connect()
        workspaceTick++
        return model
    }

    /** A computer paired on this phone: its keys are pinned (the iPhone's `isPinned`). */
    private fun isPinned(c: Computer) = c.hostX25519.isNotEmpty()

    /**
     * At start, as the iPhone's `preconnectPinnedProfiles`: with no computer open yet the first pinned one (the one worked on last if it is pinned) is opened,
     * and every pinned computer that is not connected (no session yet, or one that is idle or failed) connects, so switching to it is instant.
     */
    fun restoreActive() {
        if (!canUseConnectedFeatures) return
        val pinned = computers.filter(::isPinned)
        val first = pinned.firstOrNull { it.id == activeId } ?: pinned.firstOrNull() ?: return
        if (activeSession == null) activate(first)
        pinned.forEach { c ->
            val session = ensureSession(c)
            if (session.phase is Phase.Idle || session.phase is Phase.Failed) session.connect()
        }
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

    /** True when the app is in the front, the canvas is up and its focused block is this very terminal. */
    fun isActivelyViewingTerminal(computerId: String, terminalId: String): Boolean {
        if (!alerts.isAppActive || !showCanvas) return false
        val ws = workspace ?: return false
        val w = ws.workspace
        val block = (w.activeTabId ?: w.blocks.firstOrNull()?.id)?.let { w.block(it) } ?: return false
        if (block.kind.terminalSessionId == null) return false
        return ws.effectiveComputerId(block) == computerId && block.kind.terminalSessionId == terminalId
    }

    private var pendingAlertOpen: Pair<String, String>? = null

    /** A tap on a notification of the system: waits for the saved account to be read first (a cold start). */
    fun openFromNotification(computerId: String, terminalId: String) {
        if (authRestored) openFromAlert(computerId, terminalId) else pendingAlertOpen = computerId to terminalId
    }

    /** A tap on a task alert (or on its line in Settings): the terminal opens in the canvas and its notification goes. */
    fun openFromAlert(computerId: String, terminalId: String) {
        val c = computers.firstOrNull { it.id == computerId } ?: return
        requireSignIn(text(R.string.al_sign_in_open)) {
            openTerminal(c, terminalId)
            alerts.clearDelivered(computerId, terminalId)
        }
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
    fun openCanvas(c: Computer) {
        requireSignIn(text(R.string.ac_gate_canvas)) { activate(c); showCanvas = true }
    }

    /** The hub adds a terminal to the canvas without leaving the hub. */
    fun addTerminalToCanvas(c: Computer, terminalId: String) { activate(c).openTerminal(terminalId) }

    /** Leaves the link of a computer and drops its live state; its saved layout stays. */
    fun disconnect(c: Computer) { sessions[c.id]?.disconnect() }

    fun rename(c: Computer, name: String) {
        val t = name.trim()
        if (t.isEmpty()) return
        val current = computers.firstOrNull { it.id == c.id } ?: return
        // Seconds, and always later than the last change, so two devices renaming within a second still order.
        val next = maxOf(System.currentTimeMillis() / 1000, current.touchedAt / 1000 + 1) * 1000
        replace(current.copy(name = t, nameUpdatedAt = next))
    }

    fun delete(c: Computer) {
        deleteLocally(c)
        cloud.recordDeletion(c)
    }

    /** Removes the computer from this phone only; the cloud vault keeps it for the other devices. */
    suspend fun deleteLocallyAndDisconnectCloudSync(c: Computer) {
        cloud.disable(wipeRemote = false)
        deleteLocally(c)
    }

    private fun deleteLocally(c: Computer) {
        sessions.remove(c.id)?.dispose()
        workspaceModels.remove(c.id)?.tearDown()
        workspaceModels.values.forEach { it.removeBlocks(c.id) }
        if (activeId == c.id) {
            activeId = null; showCanvas = false
            prefs.edit().remove("activeComputerId").apply()
        }
        computers = computers.filter { it.id != c.id }
        persist()
        // The saved layout and the key go off the main thread; a computer added again gets a new id, so nothing here can reach it.
        val id = c.id; val account = c.secretAccount
        viewModelScope.launch(Dispatchers.IO) {
            try { workspaceStore.remove(id) } catch (_: Exception) {}
            try { secrets.remove(account) } catch (_: Exception) {}
        }
        workspaceTick++
    }

    /** Back in the front: a browser sign-in that finished meanwhile is picked up, every link is probed, and the vault is looked at. */
    fun resumed() {
        appActive = true
        alerts.isAppActive = true
        alerts.refreshAuthorization()
        if (!canUseConnectedFeatures) {
            checkPendingOAuthOnForeground()
            return
        }
        checkPendingOAuthOnForeground()
        sessions.values.forEach { it.resumed() }
        if (cloud.isEnabled) viewModelScope.launch { cloud.syncNow(silent = true) }
    }

    fun backgrounded() { appActive = false; alerts.isAppActive = false }

    private fun replace(c: Computer, push: Boolean = true) {
        computers = if (computers.any { it.id == c.id }) computers.map { if (it.id == c.id) c else it } else computers + c
        persist()
        sessions[c.id]?.updateComputer(c)
        if (push) cloud.schedulePush()
    }

    private fun persist() {
        try { store.save(computers) } catch (_: Exception) {}
    }

    // account: gating, sign-in with a browser, Cloud Connect

    private fun text(id: Int): String = getApplication<Application>().getString(id)

    /** The pane of Settings that is open (null: the list). */
    enum class SettingsPane { Account, Computers, Alerts, Themes, Language, Font, CloudSync, About }
    var settingsPane by mutableStateOf<SettingsPane?>(null)

    /** Opens Settings at [pane] from anywhere (the account button, the empty hub's "Join Cloud Sync" row). */
    fun openSettings(pane: SettingsPane?) { showCanvas = false; tab = HubTab.Settings; settingsPane = pane }
    fun openCloudSyncSettings() = openSettings(SettingsPane.CloudSync)

    /** Computers the account has linked that may be reached without a scan. */
    val cloudConnectableHosts: List<AuthLinkedHost> get() = AccountRules.connectable(authState.hosts)
    val unpairedCloudConnectableHosts: List<AuthLinkedHost> get() = AccountRules.unpaired(authState.hosts, computers)
    val isAccountPreviouslyPaired: Boolean get() = AccountRules.isAccountPreviouslyPaired(authState.user, authState.hosts)

    /** "Skip" on the first welcome page: the app can be looked at; nothing connects until sign-in. */
    fun skipAuthOnboarding() {
        hasSkippedAuthOnboarding = true
        tab = HubTab.Sessions
        showCanvas = false
    }

    /** Runs [action] now when signed in; otherwise opens the sign-in gate and runs it once sign-in has succeeded. */
    fun requireSignIn(reason: String? = null, then: (() -> Unit)? = null) {
        if (canUseConnectedFeatures) { then?.invoke(); return }
        authGatePrompt = reason
        pendingPostAuthAction = then
        showingAuthSheet = true
    }

    fun openAuthSheet(reason: String? = null) { authGatePrompt = reason; showingAuthSheet = true }

    /** Closes the gate without running anything that waited for it. */
    fun dismissAuthSheet() {
        showingAuthSheet = false
        authGatePrompt = null
        pendingPostAuthAction = null
        pendingAddComputerAfterAuth = false
    }

    /** Opens pairing when signed in; otherwise the gate first, and pairing right after sign-in. */
    fun requestAddComputer() {
        if (canUseConnectedFeatures) { showPairing = true; return }
        pendingAddComputerAfterAuth = true
        requireSignIn(text(R.string.ac_gate_add_computer)) { showPairing = true }
    }

    /** The first moments after a sign-in: the gate closes, a waiting action runs, and the account's computers are found. */
    private fun completePostAuthTransition() {
        showingAuthSheet = false
        authGatePrompt = null
        hasSkippedAuthOnboarding = false
        val wasAddComputer = pendingAddComputerAfterAuth
        pendingAddComputerAfterAuth = false
        val accountAlreadyPaired = AccountRules.isAccountPreviouslyPaired(auth.state.value.user, auth.state.value.hosts)
        // Armed before this returns, so the first-time install guide never flashes while the discovery starts.
        if (auth.isSignedIn && computers.isEmpty()) isAutoConnectingCloudHosts = true
        val deferred = pendingPostAuthAction
        pendingPostAuthAction = null
        if (deferred != null) {
            // An account that did its first scan elsewhere needs no scan here: its computers come by themselves.
            if (wasAddComputer && accountAlreadyPaired) { tab = HubTab.Sessions; showCanvas = false } else deferred()
        } else {
            tab = HubTab.Sessions
            showCanvas = false
            if (computers.isNotEmpty()) restoreActive()
        }
        viewModelScope.launch { discoverAndAutoConnectCloudHosts() }
        if (cloud.isEnabled) viewModelScope.launch { cloud.syncNow(silent = true) }
    }

    private fun beginInitialCloudDiscoveryIfNeeded() {
        if (auth.isSignedIn && computers.isEmpty()) isAutoConnectingCloudHosts = true
    }

    private fun finishInitialCloudDiscoveryIfSignedOut() {
        if (!auth.isSignedIn) isAutoConnectingCloudHosts = false
    }

    /**
     * Finds the computers the account has linked and connects every one that passed the first-phone scan, without a scan: a
     * single-use bootstrap is minted, proved with this install's key and exchanged for the computer's own key on the first dial.
     */
    fun discoverAndAutoConnectCloudHosts(forceRefresh: Boolean = true) { viewModelScope.launch { discoverCloudHosts(forceRefresh) } }

    private suspend fun discoverCloudHosts(forceRefresh: Boolean) {
        if (!auth.isSignedIn) { isAutoConnectingCloudHosts = false; return }
        if (cloudDiscoveryInFlight) return
        cloudDiscoveryInFlight = true
        val hadComputers = computers.isNotEmpty()
        if (!hadComputers) isAutoConnectingCloudHosts = true
        cloudConnectError = null
        try {
            val linked: List<AuthLinkedHost> = if (forceRefresh) {
                try { auth.refreshHosts() } catch (e: AuthError) {
                    if (auth.state.value.hosts.isEmpty()) {
                        // Once more after a pause: the app may just be back from the browser.
                        delay(600)
                        try { auth.refreshHosts() } catch (_: AuthError) { auth.state.value.hosts }
                    } else auth.state.value.hosts
                }
            } else auth.state.value.hosts
            val ordered = AccountRules.connectOrder(linked)
            if (ordered.isEmpty()) return
            if (!hadComputers) isAutoConnectingCloudHosts = true
            for (host in ordered) {
                // The key store is read off the main thread.
                val known = computers.firstOrNull { it.apiKeyHead == host.apiKeyHead }
                val tail = known?.let { withContext(Dispatchers.IO) { try { secrets.get(it.secretAccount) } catch (_: Exception) { null } } }
                if (!AccountRules.needsConnect(host, computers) { tail }) continue
                connectCloudHostNow(host, activateIfFirst = true)
            }
        } finally {
            cloudDiscoveryInFlight = false
            isAutoConnectingCloudHosts = false
        }
    }

    /** One tap on a linked computer: connect it through Cloud Connect. */
    fun connectCloudHost(host: AuthLinkedHost) { viewModelScope.launch { connectCloudHostNow(host, activateIfFirst = true) } }

    private suspend fun connectCloudHostNow(host: AuthLinkedHost, activateIfFirst: Boolean): Boolean {
        if (!auth.isSignedIn || !host.isAutoConnectEnabled) return false
        connectingCloudHostHead = host.apiKeyHead
        cloudConnectError = null
        try {
            val (mint, bootstrap) = auth.connectCloudHost(host.apiKeyHead)
            val address = BackendClient.acceptableAddress(mint.tunnelUrl) ?: run { cloudConnectError = text(R.string.ac_cloud_bad_address); return false }
            val reuse = computers.firstOrNull { it.apiKeyHead == mint.apiKeyHead }
            // Keys pinned on this phone are never replaced by what the backend says now: a computer whose keys changed is paired again.
            if (reuse != null && !AccountRules.mintMatchesPinned(reuse, mint)) {
                cloudConnectError = text(R.string.ac_cloud_keys_changed)
                return false
            }
            val label = (mint.label ?: host.label ?: "").trim()
            val computer = Computer(
                id = reuse?.id ?: UUID.randomUUID().toString(),
                name = label.ifEmpty { reuse?.name ?: "" },
                serverUrl = address.toString(), apiKeyHead = mint.apiKeyHead,
                hostX25519 = mint.hostKeys.x, hostEd25519 = mint.hostKeys.ed,
                backendUrl = backendUrl, pendingTempKey = null,
                addedAt = reuse?.addedAt ?: (System.currentTimeMillis() / 1000 * 1000),
                nameUpdatedAt = reuse?.nameUpdatedAt ?: 0,
            )
            replace(computer)
            val session = ensureSession(computer)
            session.pendingCloudBootstrap = bootstrap
            if (activateIfFirst && activeSession == null) activate(computer, connect = true) else session.connect()
            return true
        } catch (e: CancellationException) {
            throw e
        } catch (e: AuthError.ServiceUnavailable) {
            cloudConnectError = text(R.string.ac_cloud_offline)
            return false
        } catch (e: AuthError.Forbidden) {
            if (e.code != "first_qr_pairing_required") cloudConnectError = e.text
            return false
        } catch (e: AuthError) {
            cloudConnectError = e.text
            return false
        } finally {
            if (connectingCloudHostHead == host.apiKeyHead) connectingCloudHostHead = null
        }
    }

    suspend fun signOutAndResetSession() {
        disconnectAllSessionsForSignOut()
        tab = HubTab.Sessions
        hasSkippedAuthOnboarding = false
        auth.logout()
    }

    /** Deletes the account for good, then returns to the welcome page. Throws when the server refuses (nothing is signed out then). */
    suspend fun deleteAccountAndResetSession() {
        auth.deleteAccount()
        disconnectAllSessionsForSignOut()
        tab = HubTab.Sessions
        hasSkippedAuthOnboarding = false
    }

    private fun disconnectAllSessionsForSignOut() {
        workspaceModels.values.forEach { it.tearDown() }
        workspaceModels.clear()
        sessions.values.forEach { it.dispose() }
        sessions.clear()
        activeId = null
        showCanvas = false
        cloudConnectError = null
        connectingCloudHostHead = null
        isAutoConnectingCloudHosts = false
        workspaceTick++
    }

    /**
     * Google or GitHub sign-in, or linking one to the signed-in account: the page opens in [open] (a Custom Tab), and the
     * answer is waited for by every route at once: the browser's redirect to `ninevibe://auth/callback`, the link the system
     * hands to [handleIncomingUrl], and the backend's poll. The first that arrives does the single exchange.
     */
    fun startOAuth(provider: AuthProviderKind, link: Boolean, open: (String) -> Unit) {
        oauthJob?.cancel()
        oauthMessage = null
        oauthBusyProvider = provider
        oauthJob = viewModelScope.launch {
            try {
                val (url, pkce) = if (link) auth.prepareOAuthLink(provider) else auth.prepareOAuthLogin(provider)
                open(url)
                val callback = auth.waitForOAuthPoll(pkce)
                auth.completeOAuthCallback(callback, pkce, link)
                showingAuthSheet = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: AuthError.Cancelled) {
                auth.clearPendingOAuth()
            } catch (e: AuthError) {
                auth.clearPendingOAuth()
                oauthMessage = e.text
            } finally {
                if (oauthBusyProvider == provider) oauthBusyProvider = null
            }
        }
    }

    /** Closes the wait of a Google or GitHub sign-in (the person came back and closed the page). */
    fun cancelOAuth() {
        oauthJob?.cancel()
        oauthBusyProvider = null
        auth.clearPendingOAuth()
    }

    /** A `ninevibe://auth/callback?...` link the system handed to the app. */
    fun handleIncomingUrl(url: String) {
        viewModelScope.launch {
            try {
                if (auth.handleIncomingOAuthCallbackUrl(url)) { oauthJob?.cancel(); oauthBusyProvider = null; showingAuthSheet = false }
            } catch (e: CancellationException) {
                throw e
            } catch (e: AuthError.Cancelled) {
                oauthJob?.cancel(); oauthBusyProvider = null; auth.clearPendingOAuth()
            } catch (e: AuthError) {
                oauthMessage = e.text
            }
        }
    }

    /** A sign-in that finished in the browser while the app was away (a second factor, say) is picked up. */
    private fun checkPendingOAuthOnForeground() {
        // No look at the state here: a sign-in saved by an earlier run is read back first, inside the call.
        viewModelScope.launch {
            try {
                if (auth.pollPendingOAuthOnce()) { oauthJob?.cancel(); oauthBusyProvider = null; showingAuthSheet = false }
            } catch (e: CancellationException) {
                throw e
            } catch (e: AuthError.Cancelled) {
                oauthBusyProvider = null
            } catch (e: AuthError) {
                oauthMessage = e.text
            }
        }
    }

    override fun onCleared() {
        workspaceModels.values.forEach { it.tearDown() }
        sessions.values.forEach { it.dispose() }
        sessions.clear()
    }

    companion object {
        const val DEFAULT_BACKEND = "https://9vibe.cc"
        /** What the backend is told about this app. It does not know "android" yet and files such a session under "ios" (docs/android-app.md, A11). */
        const val PLATFORM = "android"
        private const val CLOUD_POLL_MS = 10_000L
    }
}
