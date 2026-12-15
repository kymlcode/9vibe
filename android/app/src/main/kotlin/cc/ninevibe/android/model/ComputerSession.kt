package cc.ninevibe.android.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.android.term.TerminalController
import cc.ninevibe.transport.BackendClient
import cc.ninevibe.transport.ErrorText
import cc.ninevibe.transport.BackendError
import cc.ninevibe.transport.Credentials
import cc.ninevibe.transport.DeviceIdentity
import cc.ninevibe.transport.DirectRoute
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.HostEndpoint
import cc.ninevibe.transport.HostError
import cc.ninevibe.transport.HostKeys
import cc.ninevibe.transport.PairingError
import cc.ninevibe.transport.PairingFlow
import cc.ninevibe.transport.RejectReason
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.GitWorktree
import cc.ninevibe.transport.RemoteFiles
import cc.ninevibe.transport.RemoteGit
import cc.ninevibe.transport.WorktreeLosses
import cc.ninevibe.transport.removeWorktree
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.conversation.ConversationModel
import cc.ninevibe.conversation.ConversationStyle
import cc.ninevibe.conversation.RemoteSkill
import cc.ninevibe.transport.RemoteWorkspaceSync
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.auth.AuthError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.URI

/** Why a connection is not up. */
sealed class Failure {
    object Unreachable : Failure()
    object HostOffline : Failure()
    /** The backend does not know the computer any more (its key was made anew, or it was removed). */
    object ComputerGone : Failure()
    /** The backend names other keys than the ones pinned at pairing. Nothing was sent. */
    object HostKeyChanged : Failure()
    /** The one-time code was refused by the computer (wrong or used). */
    object CodeRefused : Failure()
    data class Rejected(val reason: RejectReason) : Failure()
    /** Nobody answered at the computer in time. */
    object TimedOut : Failure()
    /** Was connected; the link went. */
    object Lost : Failure()
    /** No stored key for this computer. */
    object NoKey : Failure()
    data class Other(val text: String) : Failure()

    /** Only a new pairing helps: the key or the computer's identity is gone or changed. */
    val needsPairing: Boolean get() = this == HostKeyChanged || this == ComputerGone || this == CodeRefused || this == NoKey ||
        (this is Rejected && reason == RejectReason.Mismatch)

    /** Worth trying again by itself: a refusal or a missing key will not fix itself. */
    val retryable: Boolean get() = this == Lost || this == Unreachable || this == HostOffline
}

sealed class Phase {
    object Idle : Phase()
    object Connecting : Phase()
    /** Key proven; the person at the computer has not allowed this phone yet. */
    object AwaitingApproval : Phase()
    object Connected : Phase()
    data class Failed(val failure: Failure) : Phase()
}

/**
 * The phone's side of one computer: connect (resolve by HEAD, pinned keys), wait for approval, keep the terminals,
 * reconnect with back-off. Main thread only; the connection's callbacks are moved here.
 */
class ComputerSession(
    computer: Computer,
    private val secrets: Secrets,
    val deviceId: String,
    private val scope: CoroutineScope,
    private val onComputerChanged: (Computer) -> Unit,
    private val makeBackend: (URI) -> BackendClient = { BackendClient(it) },
    /** The direct connection (WebRTC); null where there is none (tests). */
    private val directSupport: DirectSupport? = null,
    /** Whether text the computer copies is written to the phone's clipboard: the setting is on and this is the active computer (text of one computer never reaches another). */
    private val isClipboardAutoSyncEnabled: () -> Boolean = { false },
    /** Writes text the computer copied to the phone's clipboard (automatic sync only). */
    private val writeLocalClipboard: (String) -> Unit = {},
) {
    var computer by mutableStateOf(computer)
        private set
    var phase by mutableStateOf<Phase>(Phase.Idle)
        private set
    /** The back-off loop is running (the failed card says so instead of offering Retry). */
    var reconnecting by mutableStateOf(false)
        private set
    /** The terminals of this computer as the host lists them (companions left out), in the host's own order. */
    var hostTerminals by mutableStateOf<List<TerminalSession.Summary>>(emptyList())
        private set
    /** What the computer says about itself (`serverInfo`): version, platform, PTY daemon and Artifact MCP switch. */
    var hostServerInfo by mutableStateOf<cc.ninevibe.transport.HostServerInfo?>(null)
        private set
    /** The computer's workspace folders (named groups of terminals). */
    var folders by mutableStateOf<List<TerminalSession.HostWorkspace>>(emptyList())
        private set
    /** True once the terminal list came from the host at least once on the current or an earlier link (the hub shows it dimmed while reconnecting). */
    var hasLoadedTerminals by mutableStateOf(false)
        private set
    var busy by mutableStateOf(false)
        private set
    /** The host's terminals changed (or the link came up): the workspace on screen follows. */
    var onTerminalsChanged: (() -> Unit)? = null
    /** The link was admitted and the terminals loaded. */
    var onConnected: (() -> Unit)? = null
    /** Another device saved the workspace (`workspace:updated`). */
    var onWorkspaceUpdate: ((RemoteWorkspaceSync.LiveUpdate) -> Unit)? = null
    /** A terminal action that failed, shown once. */
    var notice by mutableStateOf<String?>(null)

    /** What each agent in a terminal is doing (`statusState` / `statusChange`), by terminal id. */
    val agentStatuses = mutableStateMapOf<String, TerminalSession.AgentStatus>()
    private var hasHydratedStatus = false
    /** Past and external agent conversations by workspace folder id (or the key of a stray terminal's folder), as the host lists them. */
    val agentHistoryByWorkspace = mutableStateMapOf<String, List<TerminalSession.AgentHistoryItem>>()
    /** The history item a live terminal took over, by terminal id: it leaves the history list at once. */
    private val claimedHistoryByTerminal = mutableMapOf<String, String>()
    /** A launch line typed into a new terminal once it is joined. */
    private val pendingLaunchCommands = mutableMapOf<String, String>()
    private val conversationModels = mutableMapOf<String, ConversationState>()

    private var connection: HostConnection? = null
    private var subscriptions = listOf<HostConnection.Subscription>()
    private var attempt = 0
    private var connectJob: Job? = null
    private var reconnectJob: Job? = null
    private var reconnectLoop = 0
    private var refreshJob: Job? = null

    /**
     * Cloud Connect: the single-use proof the account minted for the first dial, before this computer has a stored key. Used
     * once; the computer answers with the real key (`device:keyIssued`), which is stored, and the proof is gone.
     */
    var pendingCloudBootstrap: Credentials.CloudBootstrap? = null
    /** Mints a fresh proof (and where the computer is now) when a dial without a stored key has to be tried again. */
    var requestCloudBootstrap: (suspend () -> CloudGrant)? = null
    /** A computer paired by a one-time code handed over its key: the account may now record that the first phone pairing is done. */
    var onPairingCompleted: ((Computer) -> Unit)? = null

    class CloudGrant(val tunnelUrl: String?, val bootstrap: Credentials.CloudBootstrap)

    /** The admitted connection, null while there is none (the remote desktop asks for it on every start). */
    val liveConnection: HostConnection? get() = connection?.takeIf { phase == Phase.Connected }

    /** The connection past the relay, made while a desktop is on screen. Everything else stays on [connection]. */
    private val direct: DirectRoute? = directSupport?.let { support ->
        DirectRoute(
            scope,
            relay = { connection },
            makeLink = { relay -> support.makeLink(relay, computer.hostEd25519) },
            makeConnection = { endpoint ->
                val tail = withContext(Dispatchers.IO) { secrets.get(computer.secretAccount) }
                HostConnection(endpoint, DeviceIdentity.fresh(deviceId, "direct"), Credentials(computer.apiKeyHead, tail, computer.hostX25519))
            },
        ).also { route ->
            route.isInUse = { desktopModel?.session?.isRunning(it) == true }
            route.onChange = {
                directLive = route.connection?.state == HostConnection.State.Admitted
                desktopModel?.connectionChanged()
            }
        }
    }
    /** The direct connection is admitted (observable, for the screen that decides whether the desktop stays up while the relay is away). */
    var directLive by mutableStateOf(false)
        private set
    /** The remote desktop has a connection to run on: the relay, or the direct one when the relay is away. */
    val hasDesktopConnection: Boolean get() = phase == Phase.Connected || directLive
    private val directUsers = mutableSetOf<Any>()
    private var stopWatchingNetwork: (() -> Unit)? = null

    /** What the remote desktop runs on: the direct connection if there is one, else the relay. */
    val desktopConnection: HostConnection?
        get() = direct?.connection?.takeIf { it.state == HostConnection.State.Admitted } ?: liveConnection

    /** The computer's screen; made on first use and kept with this computer. */
    val desktop: cc.ninevibe.android.desktop.RemoteDesktopModel
        get() = desktopModel ?: cc.ninevibe.android.desktop.RemoteDesktopModel(
            connection = { desktopConnection },
            directPath = { direct?.path },
            wantDirect = ::setDirectWanted,
        ).also { desktopModel = it }
    private var desktopModel: cc.ninevibe.android.desktop.RemoteDesktopModel? = null

    /** A desktop on screen wants the direct connection; nobody else does, and the radio may rest without it. */
    fun setDirectWanted(wanted: Boolean, by: Any) {
        if (wanted) directUsers += by else directUsers -= by
        updateDirect()
    }

    private fun updateDirect() {
        val route = direct ?: return
        // Only with a pinned key can the answer be checked, and a computer reached by its own address needs no other way.
        // While a one-time code is being redeemed there is no key to prove yet.
        route.isWanted = directUsers.isNotEmpty() && computer.hostEd25519.isNotEmpty() && computer.backendUrl != null && computer.pendingTempKey == null
        if (route.isWanted) {
            route.relayReady()
            if (stopWatchingNetwork == null) stopWatchingNetwork = directSupport?.watchNetwork { scope.launch { direct?.networkChanged() } }
        } else {
            stopWatchingNetwork?.invoke(); stopWatchingNetwork = null
        }
    }

    /** A rename (or any change made outside) of the stored entry; the keys and the code state stay the session's own. */
    fun updateComputer(changed: Computer) {
        if (changed.id != computer.id) return
        computer = computer.copy(name = changed.name, nameUpdatedAt = changed.nameUpdatedAt, serverUrl = changed.serverUrl)
    }

    // connecting

    /** From a button or the screen opening: does nothing while an attempt runs or the link is up. */
    fun connect() {
        if (connectJob?.isActive == true) return
        reconnectJob?.cancel()
        reconnecting = false
        connectJob = scope.launch { connectNow(keepFailure = false) }
    }

    private suspend fun connectNow(keepFailure: Boolean) {
        when (phase) { Phase.Connecting, Phase.AwaitingApproval, Phase.Connected -> return; else -> {} }
        if (!(keepFailure && phase is Phase.Failed)) phase = Phase.Connecting
        val mine = ++attempt
        val c = computer
        val stored = try { withContext(Dispatchers.IO) { secrets.get(c.secretAccount) } } catch (e: Exception) {
            if (mine == attempt) fail(Failure.Other(ErrorText.UNEXPECTED))
            return
        }
        if (mine != attempt) return
        val tail = stored?.takeIf { it.isNotEmpty() }
        var cloud: Credentials.CloudBootstrap? = null
        var cloudAddress: URI? = null
        if (tail == null) {
            val pre = pendingCloudBootstrap
            val minter = requestCloudBootstrap
            if (pre != null) {
                pendingCloudBootstrap = null
                cloud = pre
                cloudAddress = runCatchingUri(c.serverUrl)
            } else if (minter != null) {
                try {
                    val grant = minter()
                    if (mine != attempt) return
                    cloud = grant.bootstrap
                    cloudAddress = grant.tunnelUrl?.let { BackendClient.acceptableAddress(it) }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: AuthError.ServiceUnavailable) {
                    if (mine == attempt) fail(Failure.HostOffline)
                    return
                } catch (e: AuthError.Forbidden) {
                    if (mine == attempt) fail(Failure.Other(e.text))
                    return
                } catch (e: CloudKeysChangedException) {
                    if (mine == attempt) fail(Failure.HostKeyChanged)
                    return
                } catch (e: Exception) {
                    if (mine == attempt) fail(if (e is AuthError.Network) Failure.Unreachable else Failure.Other((e as? AuthError)?.text ?: ErrorText.UNEXPECTED))
                    return
                }
            } else { fail(Failure.NoKey); return }
        }

        val backend = c.backendUrl?.let { runCatchingUri(it) }
        var address = cloudAddress ?: runCatchingUri(c.serverUrl) ?: run { fail(Failure.Other("bad address")); return }
        // The mint already named where the computer is, so there is nothing to resolve.
        if (backend != null && cloudAddress == null) {
            when (val r = resolve(backend, c)) {
                is Resolved.At -> address = r.address
                is Resolved.Failed -> { if (mine == attempt) fail(r.failure); return }
            }
            if (mine != attempt) return          // the person left while the backend answered
        }
        try {
            val conn = dial(address, backend, c, tail, cloud)
            if (connection !== conn) return
            finishConnected(conn)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (mine != attempt) return
            fail(failureFor(e, wasWaitingForPerson = phase == Phase.AwaitingApproval, pendingCode = computer.pendingTempKey != null))
        }
    }

    private sealed class Resolved {
        data class At(val address: URI) : Resolved()
        data class Failed(val failure: Failure) : Resolved()
    }

    /** Where the computer is now, accepted only if the backend names exactly the pinned keys. */
    private suspend fun resolve(backend: URI, c: Computer): Resolved = try {
        val r = makeBackend(backend).resolveHead(c.apiKeyHead)
        PairingFlow.confirmPinned(r, HostKeys(c.hostEd25519, c.hostX25519))
        Resolved.At(r.address)
    } catch (e: BackendError) {
        Resolved.Failed(failureFor(e))
    } catch (_: PairingError) {
        Resolved.Failed(Failure.HostKeyChanged)
    }

    private suspend fun dial(address: URI, backend: URI?, c: Computer, tail: String?, cloud: Credentials.CloudBootstrap?): HostConnection {
        val endpoint = HostEndpoint.resolved(address, backend, c.apiKeyHead)
        val credentials = Credentials(c.apiKeyHead, tail, c.hostX25519, tempKey = c.pendingTempKey, cloudBootstrap = cloud)
        val conn = HostConnection(endpoint, DeviceIdentity.fresh(deviceId), credentials)
        conn.onStateChange = { s -> scope.launch { stateChanged(s, conn) } }
        val account = c.secretAccount
        conn.onKeyIssued = { issued ->
            // On the wire thread, before admission completes: stored before anything can use the old code again.
            val saved = try { secrets.set(account, issued); true } catch (_: Exception) { false }
            if (saved) scope.launch { pairingCompleted() }
        }
        connection = conn
        // Any dial may go this long without a word from the computer; waiting for the person there may take minutes.
        val silence = scope.launch { delay(SILENT_DIAL_MS); if (conn.state == HostConnection.State.Connecting) conn.close() }
        try {
            conn.open(OPEN_TIMEOUT_MS)
            return conn
        } catch (e: Throwable) {
            if (connection === conn) { conn.close(); connection = null }
            throw e
        } finally {
            silence.cancel()
        }
    }

    private suspend fun finishConnected(conn: HostConnection) {
        subscriptions.forEach { it.cancel() }
        subscriptions = listOf("sessionsChanged", "sessionClosed", "session-renamed").map { event ->
            conn.on(event) { scope.launch { if (connection === conn && phase == Phase.Connected) refreshTerminals(conn) } }
        } + conn.on("serverInfo") { items ->
            val info = cc.ninevibe.transport.HostServerInfo.parse(items)
            scope.launch { if (connection === conn) { if (info != null && info != hostServerInfo) hostServerInfo = info; direct?.relayReady() } }
        } +
            conn.on("workspace:updated") { items ->
                val update = RemoteWorkspaceSync.parseUpdate(items) ?: return@on
                scope.launch { if (connection === conn && phase == Phase.Connected) onWorkspaceUpdate?.invoke(update) }
            } +
            conn.on("statusState") { items ->
                val parsed = TerminalSession.parseStatusState(items)
                scope.launch { if (connection === conn) applyStatusState(parsed) }
            } +
            conn.on("statusChange") { items ->
                val change = TerminalSession.parseStatusChange(items) ?: return@on
                scope.launch { if (connection === conn) applyStatusChange(change.first, change.second) }
            } +
            conn.on("clipboard:sync") { items ->
                val text = cc.ninevibe.transport.RemoteClipboard.parseSync(items)?.takeIf { it.isNotEmpty() } ?: return@on
                scope.launch {
                    if (connection !== conn) return@launch
                    if (lastRemoteClipboardText != text) lastRemoteClipboardText = text
                    if (isClipboardAutoSyncEnabled() && clipboardGate.acceptFromHost(text)) writeLocalClipboard(text)
                }
            } +
            listOf("statusCleared", "notificationCleared").map { event ->
                conn.on(event) { items ->
                    val sid = (items.firstOrNull() as? String)?.takeIf { it.isNotEmpty() } ?: return@on
                    scope.launch { if (connection === conn) applyStatusCleared(sid) }
                }
            }
        conn.lastServerInfo?.let { hostServerInfo = it }
        val ok = loadTerminals(conn)
        if (connection !== conn) return
        if (!ok || conn.state != HostConnection.State.Admitted) { connectionLost(); return }
        try { TerminalSession.requestStatusState(conn) } catch (_: Exception) {}
        phase = Phase.Connected
        bindWanted(conn)
        direct?.relayReady()
        onConnected?.invoke()
    }

    private fun stateChanged(state: HostConnection.State, conn: HostConnection) {
        if (conn !== connection) return
        when (state) {
            HostConnection.State.AwaitingHostApproval ->
                if (phase == Phase.Connecting || phase is Phase.Failed) phase = Phase.AwaitingApproval
            is HostConnection.State.Closed -> if (phase == Phase.Connected) connectionLost()
            else -> {}
        }
    }

    private fun connectionLost() {
        agentStatuses.clear()
        hostServerInfo = null
        clipboardGate.reset()
        subscriptions.forEach { it.cancel() }
        subscriptions = emptyList()
        unbindAll()
        val old = connection
        connection = null                // first: its close callback must find itself stale
        old?.close()
        fail(Failure.Lost)
    }

    private fun fail(failure: Failure) {
        phase = Phase.Failed(failure)
        if (reconnectJob?.isActive != true) scheduleReconnect()
    }

    private fun scheduleReconnect() {
        reconnectJob?.cancel()
        if ((phase as? Phase.Failed)?.failure?.retryable != true) return
        reconnecting = true
        val mine = ++reconnectLoop
        reconnectJob = scope.launch {
            try {
                for (wait in RECONNECT_DELAYS_MS) {
                    delay(wait)
                    if (!shouldRetry()) return@launch
                    connectNow(keepFailure = true)
                    if (!shouldRetry()) return@launch
                }
            } finally {
                if (reconnectLoop == mine) reconnecting = false
            }
        }
    }

    private fun shouldRetry() = (phase as? Phase.Failed)?.failure?.retryable == true

    /** The computer handed over the real key (already stored): a reconnect must not send the code again. */
    private fun pairingCompleted() {
        pendingCloudBootstrap = null
        if (computer.pendingTempKey == null) return
        computer = computer.copy(pendingTempKey = null)
        onComputerChanged(computer)
        updateDirect()
        onPairingCompleted?.invoke(computer)
    }

    /**
     * The app came back to the foreground. A link that looks up may have died while the phone slept (the relay or a NAT
     * dropped it): a short probe tells, as on iOS, and only a live link fetches what the terminal missed.
     */
    fun resumed() {
        when (val p = phase) {
            is Phase.Failed -> if ((p.failure.retryable || p.failure == Failure.TimedOut) && !reconnecting) connect()
            Phase.Connected -> {
                val conn = connection ?: return
                scope.launch {
                    val alive = try { conn.request("getSessions", null, RESUME_PROBE_MS); true }
                        catch (e: CancellationException) { throw e } catch (_: Exception) { false }
                    if (connection !== conn || phase != Phase.Connected) return@launch
                    if (!alive) { connectionLost(); return@launch }
                    bound.values.toList().forEach { b -> try { b.session.catchUp() } catch (e: CancellationException) { throw e } catch (_: Exception) {} }
                }
            }
            else -> {}
        }
    }

    /** The person leaves this computer: drop the link, keep nothing running. */
    fun disconnect() {
        desktopModel?.pause()                // the goodbye goes over whichever connection carries the screen, before it is closed
        attempt++
        connectJob?.cancel(); connectJob = null
        reconnectJob?.cancel(); reconnectJob = null
        reconnecting = false
        refreshJob?.cancel()
        agentStatuses.clear()
        hostServerInfo = null
        clipboardGate.reset()
        hasHydratedStatus = false
        subscriptions.forEach { it.cancel() }
        subscriptions = emptyList()
        unbindAll()
        val old = connection
        connection = null
        old?.close()
        directUsers.clear()
        updateDirect()
        phase = Phase.Idle
    }

    fun dispose() {
        disconnect()
        controllers.values.forEach { it.close() }
        controllers.clear()
        conversationModels.values.forEach { it.model.stopLive() }
        conversationModels.clear()
        desktopModel?.release(); desktopModel = null
    }

    // terminals

    /** One emulator per terminal that a block shows; kept across reconnects so the screen stays while the link comes back. */
    private val controllers = mutableMapOf<String, TerminalController>()
    /** The terminals a canvas wants joined right now (the blocks showing them), set by the screen. */
    private var wanted = emptySet<String>()
    private class Bound(val session: TerminalSession, val conn: HostConnection)
    private val bound = mutableMapOf<String, Bound>()

    /** The emulator of a terminal that was opened on this phone, without making one; null when none was. */
    fun openedController(id: String): TerminalController? = controllers[id]

    /** The emulator of a terminal the host lists, made on first ask; null for an id the host does not know. */
    fun controller(id: String): TerminalController? {
        controllers[id]?.let { return it }
        val row = hostTerminals.firstOrNull { it.id == id } ?: return null
        return TerminalController(id, row.name).also { controllers[id] = it; connection?.takeIf { phase == Phase.Connected }?.let(::bindWanted) }
    }

    fun summary(id: String?): TerminalSession.Summary? = id?.let { i -> hostTerminals.firstOrNull { it.id == i } }

    /** Joins the terminals of `ids` (and lets go of the others). Main thread. */
    fun setWanted(ids: Set<String>) {
        if (ids == wanted) return
        wanted = ids
        connection?.takeIf { phase == Phase.Connected }?.let(::bindWanted)
    }

    private suspend fun loadTerminals(conn: HostConnection): Boolean {
        val rows = try { TerminalSession.list(conn).filter { it.companionOf == null } } catch (_: Exception) { return false }
        // An older host may not know folders: the list stays as it was.
        val groups = try { TerminalSession.listWorkspaces(conn) } catch (e: CancellationException) { throw e } catch (_: Exception) { folders }
        if (connection !== conn) return false
        folders = groups
        sync(rows)
        return true
    }

    private fun sync(rows: List<TerminalSession.Summary>) {
        hostTerminals = rows
        hasLoadedTerminals = true
        val ids = rows.map { it.id }.toSet()
        claimedHistoryByTerminal.keys.retainAll(ids)
        conversationModels.keys.filter { it !in ids }.forEach(::dropConversation)
        controllers.keys.filter { it !in ids }.forEach { gone ->
            bound.remove(gone)?.let { controllers[gone]?.unbind() }
            controllers.remove(gone)?.close()
        }
        for (row in rows) controllers[row.id]?.name = row.name
        onTerminalsChanged?.invoke()
    }

    /** Asks the computer for its terminals and folders again (the hub's Refresh). */
    fun refresh() { connection?.takeIf { phase == Phase.Connected }?.let(::refreshTerminals) }

    private fun refreshTerminals(conn: HostConnection) {
        refreshJob?.cancel()
        refreshJob = scope.launch {
            if (!loadTerminals(conn)) return@launch
            bindWanted(conn)
        }
    }

    private fun bindWanted(conn: HostConnection) {
        bound.keys.filter { it !in wanted || bound[it]?.conn !== conn }.forEach { id ->
            bound.remove(id)
            controllers[id]?.unbind()
        }
        for (id in wanted) {
            val ctrl = controller(id) ?: continue
            if (bound[id]?.conn === conn) continue
            val session = TerminalSession.attach(id, conn)
            bound[id] = Bound(session, conn)
            ctrl.bind(session) { cols, rows ->
                scope.launch {
                    try {
                        session.join(cols, rows)
                        // Give the fresh shell a beat to finish sizing and show its prompt before launching the CLI.
                        pendingLaunchCommands.remove(id)?.let { cmd -> delay(LAUNCH_DELAY_MS); if (connection === conn) session.input("$cmd\r") }
                    } catch (_: CancellationException) {} catch (_: Exception) {
                        if (connection === conn) notice = JOIN_FAILED
                    }
                }
            }
        }
    }

    private fun unbindAll() {
        bound.keys.toList().forEach { controllers[it]?.unbind() }
        bound.clear()
    }

    /**
     * A new terminal on the computer, in a folder when given, with an agent tag and the line that starts it, and with the
     * history conversation it takes over. Its id, or null (and a notice) when it could not be made.
     */
    suspend fun createTerminal(
        workspaceId: String? = null, cwd: String? = null, name: String? = null, agent: String? = null, launchCommand: String? = null,
        claim: Pair<String, String>? = null,
    ): String? {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return null
        busy = true
        return try {
            val label = name?.trim()?.takeIf { it.isNotEmpty() } ?: nextName()
            val made = TerminalSession.create(conn, label, cwd, workspaceId, agent, claim)
            if (connection !== conn) return null
            if (claim != null) claimedHistoryByTerminal[made.id] = "${claim.first}:${claim.second}"
            if (!launchCommand.isNullOrEmpty()) pendingLaunchCommands[made.id] = launchCommand
            loadTerminals(conn)
            made.id
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            notice = CREATE_FAILED
            null
        } finally {
            busy = false
        }
    }

    /** Ends the terminal on the computer (its shell too). */
    fun closeTerminal(id: String) {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        scope.launch {
            try {
                TerminalSession.attach(id, conn).destroy()
                loadTerminals(conn)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                notice = CLOSE_FAILED
            }
        }
    }

    /**
     * Deletes the folder that was made for the session's task, and the session with it. When the computer refuses, the session
     * goes on. [losses] is what the person was shown.
     */
    suspend fun destroyTerminal(item: TerminalSession.Summary, folder: GitWorktree, losses: WorktreeLosses) {
        git.removeWorktree(folder.path, folder.main, item.git?.branch, losses)
        // Ending the folder ends the sessions in it: an answer that says the session is gone already is fine.
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        try { TerminalSession.attach(item.id, conn).destroy() } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        loadTerminals(conn)
    }

    /** Ends every terminal except `keepId` (the hub's "Close all other terminals"). */
    fun closeOthers(keepId: String?, ids: List<String>) { ids.filter { it != keepId }.forEach(::closeTerminal) }

    fun renameTerminal(id: String, name: String) = hostCall { TerminalSession.renameSession(it, id, name) }

    fun createFolder(name: String, path: String?, then: (TerminalSession.HostWorkspace) -> Unit = {}) {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        scope.launch {
            try { val ws = TerminalSession.createWorkspace(conn, name, path); loadTerminals(conn); then(ws) }
            catch (e: CancellationException) { throw e } catch (_: Exception) { notice = CREATE_FAILED }
        }
    }

    /** The same, for a sheet that waits for the answer and shows why it failed (the iPhone's `createWorkspace`). */
    suspend fun createFolderChecked(name: String, path: String?): TerminalSession.HostWorkspace {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: throw HostError.NotAdmitted
        val made = TerminalSession.createWorkspace(conn, name, path)
        loadTerminals(conn)
        return made
    }

    fun renameFolder(id: String, name: String) = hostCall { TerminalSession.renameWorkspace(it, id, name) }
    fun deleteFolder(id: String) = hostCall { TerminalSession.deleteWorkspace(it, id) }

    private fun hostCall(call: suspend (HostConnection) -> Unit) {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        scope.launch {
            try { call(conn); loadTerminals(conn) } catch (e: CancellationException) { throw e } catch (_: Exception) { notice = CLOSE_FAILED }
        }
    }

    /** Persists a new terminal order on the host. */
    suspend fun reorderTerminals(ids: List<String>) {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        TerminalSession.reorder(conn, ids)
    }

    private fun nextName(): String {
        val taken = hostTerminals.map { it.name }.toSet()
        if (DEFAULT_NAME !in taken) return DEFAULT_NAME
        return (2..999).map { "$DEFAULT_NAME $it" }.first { it !in taken }
    }

    // agents: live status, conversations, history

    /** An agent of a terminal moved to a new state (not the first full list after connecting): what the task alerts listen to. */
    var onAgentTransition: ((terminalId: String, previous: TerminalSession.AgentStatus.State?, next: TerminalSession.AgentStatus) -> Unit)? = null

    private fun applyStatusState(parsed: Map<String, TerminalSession.AgentStatus>) {
        val previous = agentStatuses.toMap()
        val shouldNotify = hasHydratedStatus
        hasHydratedStatus = true
        if (previous != parsed) {
            agentStatuses.clear()
            agentStatuses.putAll(parsed)
        }
        if (shouldNotify) for ((sid, next) in parsed) {
            val before = previous[sid]?.state
            if (before != next.state) onAgentTransition?.invoke(sid, before, next)
        }
    }

    private fun applyStatusChange(sessionId: String, status: TerminalSession.AgentStatus) {
        val prev = agentStatuses[sessionId]
        var next = status
        if (next.state != TerminalSession.AgentStatus.State.Idle) {
            if (next.tool == null) next = next.copy(tool = prev?.tool)
            if (next.conversationId == null) next = next.copy(conversationId = prev?.conversationId)
        }
        if (next.state == TerminalSession.AgentStatus.State.Idle && next.tool == null && next.conversationId == null) {
            if (prev != null) agentStatuses.remove(sessionId)
        } else if (prev != next) {
            agentStatuses[sessionId] = next
        }
        hasHydratedStatus = true
        if (prev?.state != next.state) onAgentTransition?.invoke(sessionId, prev?.state, next)
    }

    private fun applyStatusCleared(sessionId: String) {
        val cur = agentStatuses[sessionId] ?: return
        if (cur.state != TerminalSession.AgentStatus.State.Done) return
        agentStatuses[sessionId] = cur.copy(state = TerminalSession.AgentStatus.State.Idle, message = null)
    }

    fun agentStatus(id: String?): TerminalSession.AgentStatus? = id?.let { agentStatuses[it] }

    /** Terminals working, waiting for the person, or freshly done on this computer. */
    val agentActivityCounts: Triple<Int, Int, Int>
        get() {
            var working = 0; var blocked = 0; var done = 0
            for (t in hostTerminals) when (agentStatuses[t.id]?.state) {
                TerminalSession.AgentStatus.State.Working -> working++
                TerminalSession.AgentStatus.State.Blocked -> blocked++
                TerminalSession.AgentStatus.State.Done -> done++
                else -> {}
            }
            return Triple(working, blocked, done)
        }

    /** Marks a finished agent as seen here and on the host. Working and blocked stay. */
    fun clearDoneStatus(id: String?) {
        val tid = id ?: return
        val cur = agentStatuses[tid] ?: return
        if (cur.state != TerminalSession.AgentStatus.State.Done) return
        agentStatuses[tid] = cur.copy(state = TerminalSession.AgentStatus.State.Idle, message = null)
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        try { TerminalSession.clearStatus(conn, tid) } catch (_: Exception) {}
    }

    /** The latest text seen on the computer's clipboard (`clipboard:sync`). */
    var lastRemoteClipboardText by mutableStateOf<String?>(null)

    private val clipboardGate = cc.ninevibe.transport.ClipboardSyncGate()

    /** Sends text to the computer's clipboard. With [respectGate] (automatic sync) text the computer just sent, or already sent, is skipped. */
    fun pushClipboardToHost(text: String, respectGate: Boolean = false) {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        if (respectGate) { if (!clipboardGate.shouldPushToHost(text)) return } else clipboardGate.shouldPushToHost(text)
        cc.ninevibe.transport.RemoteClipboard.push(text, conn)
        lastRemoteClipboardText = text
    }

    /** The conversation of a terminal, made on first ask and kept with the computer. */
    fun conversation(terminalId: String): ConversationState = conversationModels.getOrPut(terminalId) {
        ConversationState(ConversationModel(SessionConversationHost(this), terminalId, ConversationStyle.phone, scope))
    }

    fun conversationIfOpen(terminalId: String): ConversationState? = conversationModels[terminalId]

    /** The terminal is gone: its conversation too. */
    private fun dropConversation(terminalId: String) { conversationModels.remove(terminalId)?.model?.stopLive() }

    /** Replaces the agent tags of a terminal at once, before the host's list says so. */
    fun applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: List<String>?) {
        val idx = hostTerminals.indexOfFirst { it.id == sessionId }
        if (idx < 0) return
        val t = hostTerminals[idx]
        hostTerminals = hostTerminals.toMutableList().also {
            it[idx] = t.copy(agent = agent?.takeIf { a -> a.isNotEmpty() } ?: t.agent, agentsUsed = agentsUsed ?: t.agentsUsed)
        }
    }

    suspend fun transcript(terminalId: String, maxItems: Int, beforeIndex: Int?): TerminalSession.SessionTranscript {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        return TerminalSession.attach(terminalId, conn).fetchTranscript(maxItems, beforeIndex)
    }

    suspend fun setSessionMode(terminalId: String, mode: String) {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        // The host resumes or launches the agent CLI itself when the terminal is a bare shell: never type its command twice.
        if (mode == "terminal") pendingLaunchCommands.remove(terminalId)
        TerminalSession.setSessionMode(conn, terminalId, mode)
    }

    fun sendInput(text: String, terminalId: String) {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        clearDoneStatus(terminalId)
        TerminalSession.attach(terminalId, conn).input(text)
    }

    suspend fun attachFile(filename: String, mimeType: String, data: ByteArray, terminalId: String) {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        clearDoneStatus(terminalId)
        TerminalSession.attach(terminalId, conn).attachFile(filename, mimeType, data)
    }

    /** "Re-fit agent TUI": restarts the agent at the terminal's current width. */
    fun resumeTUI(terminalId: String) {
        val conn = liveConnection ?: return
        try { TerminalSession.attach(terminalId, conn).resumeTUI() } catch (_: Exception) {}
    }

    /** Switches the host's Artifact MCP integration. */
    suspend fun setArtifactEnabled(enabled: Boolean): Boolean {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        val value = TerminalSession.setArtifactEnabled(conn, enabled)
        hostServerInfo = hostServerInfo?.copy(artifactEnabled = value)
        return value
    }

    /** Graceful restart of the host agent; running terminals stay alive in the PTY daemon. */
    fun requestHostRestart() {
        val conn = liveConnection ?: throw HostError.NotAdmitted
        TerminalSession.requestHostRestart(conn)
    }

    /** Waits for a connection the person asked for. */
    suspend fun retryNow() {
        connect()
        var waited = 0
        while (phase !is Phase.Connected && phase !is Phase.Failed && waited < 300) { delay(100); waited++ }
    }

    val files = RemoteFiles { liveConnection }
    val git = RemoteGit { liveConnection }
    /** Loopback port forwarding for the port pages (A10). */
    val ports = cc.ninevibe.transport.RemotePort { liveConnection }
    val quota = cc.ninevibe.transport.RemoteQuota { liveConnection }
    val usage = cc.ninevibe.transport.RemoteUsage { liveConnection }

    private val cachedSkills = mutableMapOf<String, List<RemoteSkill>>()

    /** The skills of a project and of the person on the computer; the last answer while the link is away. */
    suspend fun remoteSkills(workspaceRoot: String?): List<RemoteSkill> {
        val key = workspaceRoot.orEmpty()
        if (phase != Phase.Connected) return cachedSkills[key] ?: emptyList()
        val scanned = RemoteSkill.scanRemote(files, workspaceRoot)
        cachedSkills[key] = scanned
        return scanned
    }

    /** Past and external agent conversations of every folder of this computer (the hub's history). */
    fun refreshAllWorkspaceHistory() {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        scope.launch {
            val targets = folders.filter { !it.path.isNullOrEmpty() }.map { it.id to it.path!! }.toMutableList()
            if (targets.isEmpty()) hostTerminals.firstNotNullOfOrNull { it.cwd?.takeIf { c -> c.isNotEmpty() } }?.let { targets += HubGrouping.OTHER_ID to it }
            if (targets.isEmpty()) { agentHistoryByWorkspace.clear(); return@launch }
            val next = LinkedHashMap<String, List<TerminalSession.AgentHistoryItem>>()
            for ((key, cwd) in targets) {
                next[key] = try { TerminalSession.listAgentSessions(conn, cwd, limit = 20) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
            }
            if (phase != Phase.Connected || connection !== conn) return@launch
            agentHistoryByWorkspace.clear()
            agentHistoryByWorkspace.putAll(next)
        }
    }

    fun refreshHistoryAsync(key: String, cwd: String?) { scope.launch { refreshHistory(key, cwd) } }

    /** Asks again for one folder's history, past the host's cache. */
    suspend fun refreshHistory(key: String, cwd: String?) {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return
        val target = cwd?.takeIf { it.isNotEmpty() } ?: hostTerminals.firstNotNullOfOrNull { it.cwd?.takeIf { c -> c.isNotEmpty() } } ?: return
        val items = try { TerminalSession.listAgentSessions(conn, target, limit = 20, fresh = true) } catch (e: CancellationException) { throw e } catch (_: Exception) { return }
        if (phase != Phase.Connected || connection !== conn) return
        agentHistoryByWorkspace[key] = items
    }

    suspend fun listAgentSessions(cwd: String?): List<TerminalSession.AgentHistoryItem> {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return emptyList()
        return try { TerminalSession.listAgentSessions(conn, cwd, fresh = true) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
    }

    /** Searches the conversations of every folder of this computer. */
    suspend fun searchAgentSessions(query: String): TerminalSession.AgentSearchResult {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return TerminalSession.AgentSearchResult(emptyList())
        return TerminalSession.searchAgentSessions(conn, query)
    }

    /** Whether a history item is already open in a live terminal here. */
    fun isHistoryItemClaimed(item: TerminalSession.AgentHistoryItem): Boolean {
        val liveIds = hostTerminals.map { it.id }.toSet()
        val claimed = claimedHistoryByTerminal.filterKeys { it in liveIds }.values.toSet()
        if (item.id in claimed) return true
        if (!item.openSessionId.isNullOrEmpty() && item.openSessionId in liveIds) return true
        if (item.sessionId.isNotEmpty()) {
            for ((tid, st) in agentStatuses) if (tid in liveIds && st.conversationId == item.sessionId) return true
        }
        val itemEngine = RemoteAI.normalizedEngine(item.agent) ?: item.agent.lowercase()
        val itemBrand = AgentBrand.from(item.agent, item.title)
        val itemTitle = normalizeCompareTitle(AgentBrand.cleanTitle(item.title, itemBrand))
        if (itemTitle.length >= 4) {
            for (t in hostTerminals) {
                if (isGenericDefaultName(t.name)) continue
                val termEngine = RemoteAI.normalizedEngine(t.agent) ?: RemoteAI.normalizedEngine(agentStatuses[t.id]?.tool) ?: t.agent?.lowercase()
                if (termEngine != null && termEngine != itemEngine) continue
                val itemCwd = item.cwd
                if (!itemCwd.isNullOrEmpty()) {
                    val tCwd = t.cwd ?: t.workspacePath ?: ""
                    if (tCwd.isNotEmpty() && tCwd != itemCwd && !tCwd.startsWith("$itemCwd/") && !itemCwd.startsWith("$tCwd/")) continue
                }
                val termTitle = normalizeCompareTitle(AgentBrand.cleanTitle(displayTitleOf(t), AgentBrand.from(t.agent, displayTitleOf(t))))
                if (termTitle == itemTitle || (termTitle.length >= 14 && itemTitle.length >= 14 && (termTitle.startsWith(itemTitle) || itemTitle.startsWith(termTitle)))) return true
            }
        }
        return false
    }

    private fun displayTitleOf(t: TerminalSession.Summary): String = t.name.trim().ifEmpty { DEFAULT_NAME }

    /** The history of a folder without what is open in a terminal already, so a resumed conversation leaves the list. */
    fun visibleHistory(key: String): List<TerminalSession.AgentHistoryItem> {
        if (phase != Phase.Connected) return emptyList()
        return (agentHistoryByWorkspace[key] ?: emptyList()).filter { !isHistoryItemClaimed(it) }
    }

    /**
     * Resumes a past conversation in a folder: reuses the live terminal the host names (`openSessionId`), else makes one with the
     * conversation's title, claims the conversation on the host so it leaves the history on every device, and queues the resume line.
     */
    suspend fun resumeHistoryItem(item: TerminalSession.AgentHistoryItem, workspaceId: String?, cwd: String?): String? {
        val cleanName = item.title.trim()
        val exactTitle = if (cleanName.isEmpty()) item.agent.replaceFirstChar { it.uppercase() } else cleanName.take(120)
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return null
        val openSid = item.openSessionId
        val existing = openSid?.let { sid -> hostTerminals.firstOrNull { it.id == sid } }
        if (openSid != null && existing != null) {
            claimedHistoryByTerminal[openSid] = item.id
            try {
                if (workspaceId != null && existing.workspaceId != workspaceId) TerminalSession.moveSession(conn, openSid, workspaceId)
                if (cleanName.isNotEmpty() && (isGenericDefaultName(existing.name) || existing.name.trim() != exactTitle)) {
                    TerminalSession.renameSession(conn, openSid, exactTitle, skipConversationSync = true)
                }
                TerminalSession.attach(openSid, conn).syncSessionHistory(force = false)
            } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            loadTerminals(conn)
            return openSid
        }
        val cmd = item.resume?.takeIf { it.isNotEmpty() } ?: return null
        val tag = if (item.agent == "tmux") null else item.agent
        val created = createTerminal(workspaceId, item.cwd ?: cwd, exactTitle, tag, cmd, item.agent to item.sessionId) ?: return null
        claimedHistoryByTerminal[created] = item.id
        try { TerminalSession.claimAgentSession(conn, created, item.agent, item.sessionId) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        return created
    }

    companion object {
        const val DEFAULT_NAME = "Terminal"
        const val JOIN_FAILED = "join"
        const val CREATE_FAILED = "create"
        const val CLOSE_FAILED = "close"
        private const val SILENT_DIAL_MS = 8_000L
        private const val LAUNCH_DELAY_MS = 350L
        /** iOS HostSession waits as long for its foreground probe. */
        private const val RESUME_PROBE_MS = 1_200L
        private const val OPEN_TIMEOUT_MS = 180_000L
        /** The same steps as the iPhone app (HostSession.Timing). */
        private val RECONNECT_DELAYS_MS = longArrayOf(50, 350, 1_000, 2_500, 5_000, 10_000)

        fun isGenericDefaultName(name: String): Boolean {
            val lower = name.trim().lowercase()
            if (lower.isEmpty()) return true
            for (prefix in listOf("term ", "terminal ")) if (lower.startsWith(prefix)) {
                val rest = lower.substring(prefix.length)
                if (rest.isNotEmpty() && rest.all { it.isDigit() }) return true
            }
            return lower == "term" || lower == "terminal"
        }

        private fun normalizeCompareTitle(raw: String): String =
            raw.trim().replace("\u2026", "").split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ").lowercase()

        private fun runCatchingUri(text: String): URI? = try { URI(text) } catch (_: Exception) { null }

        fun failureFor(error: BackendError): Failure = when (error) {
            is BackendError.Unreachable, BackendError.TooManyAttempts -> Failure.Unreachable
            BackendError.HostOffline, BackendError.NotReady -> Failure.HostOffline
            BackendError.NoSession, BackendError.InvalidCode, BackendError.ExpiredCode -> Failure.ComputerGone
            is BackendError.BadReply -> Failure.Other(error.message ?: "bad reply")
        }

        fun failureFor(error: Throwable, wasWaitingForPerson: Boolean, pendingCode: Boolean): Failure {
            val host = error as? HostError ?: return Failure.Other(ErrorText.UNEXPECTED)
            return when (host) {
                is HostError.Rejected ->
                    if (host.reason == RejectReason.Mismatch && pendingCode) Failure.CodeRefused else Failure.Rejected(host.reason)
                HostError.Timeout -> if (wasWaitingForPerson) Failure.TimedOut else Failure.Unreachable
                is HostError.ConnectionLost -> Failure.Unreachable
                HostError.NotAdmitted, is HostError.BadReply -> Failure.Other(host.message ?: "error")
            }
        }
    }
}
