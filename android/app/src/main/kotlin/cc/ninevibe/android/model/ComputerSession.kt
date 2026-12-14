package cc.ninevibe.android.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.store.Secrets
import cc.ninevibe.android.term.TerminalController
import cc.ninevibe.transport.BackendClient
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
import cc.ninevibe.transport.RemoteWorkspaceSync
import cc.ninevibe.transport.TerminalSession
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

    private var connection: HostConnection? = null
    private var subscriptions = listOf<HostConnection.Subscription>()
    private var attempt = 0
    private var connectJob: Job? = null
    private var reconnectJob: Job? = null
    private var reconnectLoop = 0
    private var refreshJob: Job? = null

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
        computer = computer.copy(name = changed.name)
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
        val tail = try { withContext(Dispatchers.IO) { secrets.get(c.secretAccount) } } catch (e: Exception) {
            if (mine == attempt) fail(Failure.Other(e.javaClass.simpleName))
            return
        }
        if (mine != attempt) return
        if (tail.isNullOrEmpty()) { fail(Failure.NoKey); return }

        val backend = c.backendUrl?.let { runCatchingUri(it) }
        var address = runCatchingUri(c.serverUrl) ?: run { fail(Failure.Other("bad address")); return }
        if (backend != null) {
            when (val r = resolve(backend, c)) {
                is Resolved.At -> address = r.address
                is Resolved.Failed -> { if (mine == attempt) fail(r.failure); return }
            }
            if (mine != attempt) return          // the person left while the backend answered
        }
        try {
            val conn = dial(address, backend, c, tail)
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

    private suspend fun dial(address: URI, backend: URI?, c: Computer, tail: String): HostConnection {
        val endpoint = HostEndpoint.resolved(address, backend, c.apiKeyHead)
        val credentials = Credentials(c.apiKeyHead, tail, c.hostX25519, tempKey = c.pendingTempKey)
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
        } + conn.on("serverInfo") { scope.launch { if (connection === conn) direct?.relayReady() } } +
            conn.on("workspace:updated") { items ->
                val update = RemoteWorkspaceSync.parseUpdate(items) ?: return@on
                scope.launch { if (connection === conn && phase == Phase.Connected) onWorkspaceUpdate?.invoke(update) }
            }
        val ok = loadTerminals(conn)
        if (connection !== conn) return
        if (!ok || conn.state != HostConnection.State.Admitted) { connectionLost(); return }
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
        if (computer.pendingTempKey == null) return
        computer = computer.copy(pendingTempKey = null)
        onComputerChanged(computer)
        updateDirect()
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
        desktopModel?.release(); desktopModel = null
    }

    // terminals

    /** One emulator per terminal that a block shows; kept across reconnects so the screen stays while the link comes back. */
    private val controllers = mutableMapOf<String, TerminalController>()
    /** The terminals a canvas wants joined right now (the blocks showing them), set by the screen. */
    private var wanted = emptySet<String>()
    private class Bound(val session: TerminalSession, val conn: HostConnection)
    private val bound = mutableMapOf<String, Bound>()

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
                    try { session.join(cols, rows) } catch (_: CancellationException) {} catch (_: Exception) {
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

    /** A new terminal on the computer, in a folder when given; its id, or null (and a notice) when it could not be made. */
    suspend fun createTerminal(workspaceId: String? = null, cwd: String? = null): String? {
        val conn = connection?.takeIf { phase == Phase.Connected } ?: return null
        busy = true
        return try {
            val made = TerminalSession.create(conn, nextName(), cwd, workspaceId)
            if (connection !== conn) return null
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

    companion object {
        const val DEFAULT_NAME = "Terminal"
        const val JOIN_FAILED = "join"
        const val CREATE_FAILED = "create"
        const val CLOSE_FAILED = "close"
        private const val SILENT_DIAL_MS = 8_000L
        /** iOS HostSession waits as long for its foreground probe. */
        private const val RESUME_PROBE_MS = 1_200L
        private const val OPEN_TIMEOUT_MS = 180_000L
        /** The same steps as the iPhone app (HostSession.Timing). */
        private val RECONNECT_DELAYS_MS = longArrayOf(50, 350, 1_000, 2_500, 5_000, 10_000)

        private fun runCatchingUri(text: String): URI? = try { URI(text) } catch (_: Exception) { null }

        fun failureFor(error: BackendError): Failure = when (error) {
            is BackendError.Unreachable, BackendError.TooManyAttempts -> Failure.Unreachable
            BackendError.HostOffline, BackendError.NotReady -> Failure.HostOffline
            BackendError.NoSession, BackendError.InvalidCode, BackendError.ExpiredCode -> Failure.ComputerGone
            is BackendError.BadReply -> Failure.Other(error.message ?: "bad reply")
        }

        fun failureFor(error: Throwable, wasWaitingForPerson: Boolean, pendingCode: Boolean): Failure {
            val host = error as? HostError ?: return Failure.Other(error.javaClass.simpleName)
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
