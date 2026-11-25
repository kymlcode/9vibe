import Foundation
import Observation
import VibeProtocol
import VibeTransport

/// Where terminal bytes go. The terminal view implements this; the session only knows this much about it.
@MainActor
protocol TerminalSink: AnyObject {
    func feed(_ data: Data)
    /// Old output the host replays after a join. Show it, but do not send the host what the terminal answers to it:
    /// replayed queries ("which terminal are you?") would otherwise be answered again, into whatever runs now.
    func feedReplay(_ data: Data)
    /// Clear the screen: the host is about to replay the scrollback (every join, including after a reconnect).
    func reset()
}

/// One computer, from "user tapped it" to "user left": connect, wait for the host's user, list and open terminals (one
/// `TerminalPane` per terminal block), survive a flaky phone network. `HostConnection`/`TerminalSession` do the protocol; this decides what the app does.
@MainActor @Observable
final class HostSession {
    enum Failure: Error, Equatable {
        /// Nothing in the Keychain for this computer (removed, or restored from a backup onto another phone).
        case noKey
        case rejected(RejectReason)
        /// A first pairing the computer refused: the code was wrong or had already been used.
        case codeRefused
        /// The keys the backend names for this computer are not the ones pinned when it was added. Never retried.
        case hostKeyChanged
        /// The backend says the computer is not online (or has published no address yet).
        case hostOffline
        /// The backend no longer knows this computer (its key was regenerated, or the registration expired).
        case computerGone
        /// Could not establish a connection at all.
        case unreachable
        /// Connected and proven, but the person at the computer never allowed this device.
        case timedOut
        /// An established connection dropped.
        case lost
        case other(String)
    }

    enum Phase: Equatable {
        case idle
        case connecting
        case awaitingApproval
        case connected
        case failed(Failure)
    }

    struct Timing {
        /// How long to wait for the person at the computer (includes the connect itself).
        var openTimeout: TimeInterval = 180
        /// How long a "are you still there?" probe may take when the app returns to the foreground.
        var probeTimeout: TimeInterval = 1.2
        /// Pauses before each automatic reconnect attempt; first retry fires nearly instantaneously (50ms).
        var reconnectDelays: [TimeInterval] = [0.05, 0.35, 1.0, 2.5, 5.0, 10.0]
        /// Minimum duration to hold the calm progress bar on a manual Retry that still fails (prevents instant jitter).
        var minManualRetryDisplaySeconds: TimeInterval = 0.25
        /// Fast-path dial timeout when trying a cached tunnel URL before falling back to parallel backend resolution.
        var fastDirectTimeout: TimeInterval = 2.0
    }

    private(set) var profile: HostProfile
    private(set) var phase: Phase = .idle
    private(set) var terminals: [TerminalSession.Summary] = []
    private(set) var workspaces: [TerminalSession.HostWorkspace] = []
    /// Auto-discovered external live sessions (tmux) & AI CLI session history per workspace id (`ws.id` or `"__other__"`).
    private(set) var agentHistoryByWorkspace: [String: [TerminalSession.AgentHistoryItem]] = [:]
    /// Maps live terminal IDs on this host to the `AgentHistoryItem.id` they resumed/attached, so resumed sessions
    /// immediately disappear from "External & past sessions" and show inside the workspace folder instead.
    private(set) var claimedHistoryByTerminal: [String: String] = [:]
    /// Last-known sessions & workspaces loaded synchronously from local cache on cold start (0ms preview while connecting).
    private(set) var cachedTerminals: [TerminalSession.Summary] = []
    private(set) var cachedWorkspaces: [TerminalSession.HostWorkspace] = []
    /// How many automatic reconnects have been tried since the connection dropped (0 when none is pending).
    private(set) var reconnectAttempt = 0
    /// True while automatic reconnects are scheduled or running. When it turns false with the phase still failed,
    /// the app has given up and the user gets a Retry button.
    private(set) var isReconnecting = false
    /// True while an in-place retry/reconnect probe is actively running from a `.failed` state (keeps UI steady without flashing).
    private(set) var isRetrying = false
    /// Runs when a first pairing is complete (the computer handed over its key), with the updated profile, so the app can save it.
    var onProfileChanged: ((HostProfile) -> Void)?
    /// Runs once after the first terminal has been joined, with its pane. Used by the debug auto-connect to type a command.
    var afterFirstJoin: ((TerminalPane) -> Void)?
    /// Runs whenever the computer's live terminal list is refreshed, so the canvas stays in sync with the hub.
    @ObservationIgnored var onTerminalsUpdated: (([TerminalSession.Summary]) -> Void)?
    /// Runs whenever another admitted device updates this computer's synced workspace layout or notes (`workspace:updated`).
    @ObservationIgnored var onWorkspaceRemoteUpdated: ((RemoteWorkspaceSync.LiveUpdate) -> Void)?
    /// Runs once the session finishes connecting/reconnecting and binding terminals, so `WorkspaceModel` can pull/merge sync state.
    @ObservationIgnored var onConnectedForSync: (() -> Void)?
    /// Commands queued to run right after a newly created agent CLI session finishes joining (e.g. `claude` / `codex`).
    @ObservationIgnored private var pendingLaunchCommands: [String: String] = [:]

    @ObservationIgnored private let deviceId: String
    /// Device identifier presented to the host (used by workspace sync to tag writes and ignore self-echoes).
    var clientDeviceId: String { deviceId }
    /// What the computer shows when it asks to allow this device (host/lib/constants.js DEVICE_ID_DISPLAY_CHARS), so the
    /// person can tell this phone from another device asking at the same time. Not a security check: the id is chosen by
    /// the client and sent in the clear; only someone who already holds the key's TAIL reaches the prompt at all.
    var deviceCode: String { Self.deviceCode(for: deviceId) }
    static let deviceCodeLength = 12
    static func deviceCode(for deviceId: String) -> String { String(deviceId.prefix(deviceCodeLength)) }
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let makeWire: (HostEndpoint) -> WireSocket?
    @ObservationIgnored private let makeBackend: (URL) -> BackendClient
    @ObservationIgnored private let timing: Timing
    /// Bumped whenever a connect attempt starts or is abandoned, so an attempt that was waiting on the backend notices
    /// the user left (or retried) in the meantime and does nothing.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var connection: HostConnection?
    @ObservationIgnored private var hostSubscriptions: [HostConnection.Subscription] = []
    /// File browsing on this computer. It asks for the CURRENT connection on every call: `connection` is replaced on each
    /// reconnect, so anything holding the old object would be talking to a dead socket.
    @ObservationIgnored private(set) lazy var files = RemoteFiles(connection: { [weak self] in self?.connection })
    /// Remote desktop on this computer. Like `files` it finds the CURRENT connection on every call.
    @ObservationIgnored private(set) lazy var remoteDesktop = RemoteDesktopSession(connection: { [weak self] in self?.connection })
    /// Persistent Remote Desktop UI model & frame cache for the standalone Remote Desktop tab so switching
    /// between Workspaces, Canvas, and Remote Desktop is 0ms instant with zero blank/reconnecting flash.
    @ObservationIgnored private(set) lazy var tabDesktopModel = RemoteDesktopModel(host: self)
    /// Loopback-only HTTP port forwarding on this computer (Stage 3: Port pages).
    @ObservationIgnored private(set) lazy var ports = RemotePort(connection: { [weak self] in self?.connection })
    /// Host-side workspace layout & notes sync on this computer (Stage 4: Sync).
    @ObservationIgnored private(set) lazy var workspaceSync = RemoteWorkspaceSync(connection: { [weak self] in self?.connection })
    /// One per terminal block on screen, in the order they were made.
    @ObservationIgnored private(set) var panes: [TerminalPane] = []
    @ObservationIgnored private var creatingTerminal = false
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    /// True while the automatic reconnect loop is running, so a failed attempt inside it does not start a second loop
    /// (which would restart the delays and never run out).
    @ObservationIgnored private var inReconnectLoop = false
    /// Last tunnel URL verified against our pinned host keys during this session — lets in-session reconnects
    /// skip the backend `/api/connect` round-trip and re-dial directly in ~50ms, falling back cleanly if stale.
    @ObservationIgnored private var lastResolvedURL: URL?

    /// Calm status tone used across all UI indicators (avoids alarming red dots while connecting or reconnecting).
    enum CalmStatusTone: Equatable {
        case connected
        case connecting
        case offline
        case attention
        case idle
    }

    var calmStatusTone: CalmStatusTone {
        switch phase {
        case .connected:
            return .connected
        case .connecting, .awaitingApproval:
            return .connecting
        case .failed(let failure):
            if isReconnecting || isRetrying { return .connecting }
            switch failure {
            case .lost, .unreachable, .hostOffline, .timedOut:
                return .offline
            case .noKey, .rejected, .codeRefused, .hostKeyChanged, .computerGone, .other:
                return .attention
            }
        case .idle:
            return .idle
        }
    }

    /// True when local snapshot cache has prior sessions for this computer so Canvas can render a 0ms cached preview
    /// while the encrypted connection establishes in the background on cold launch.
    var hasCachedCanvasPreview: Bool {
        !cachedTerminals.isEmpty
    }

    init(profile: HostProfile, deviceId: String, secrets: SecretStore,
         makeWire: @escaping (HostEndpoint) -> WireSocket? = { _ in nil },
         makeBackend: @escaping (URL) -> BackendClient = { BackendClient(baseURL: $0) }, timing: Timing = Timing()) {
        self.profile = profile
        self.deviceId = deviceId
        self.secrets = secrets
        self.makeWire = makeWire
        self.makeBackend = makeBackend
        self.timing = timing
        if let snapshot = HostSessionSnapshotCache.load(for: profile.id) {
            self.cachedTerminals = snapshot.terminals
            self.cachedWorkspaces = snapshot.workspaces
            self.claimedHistoryByTerminal = snapshot.claimedHistory
            self.lastResolvedURL = snapshot.lastResolvedURL
        }
    }

    // MARK: connecting

    /// Connect and, once admitted, make sure there is a terminal to show. Safe to call from a button: it does
    /// nothing while a connection attempt is running or established.
    /// When `preserveFailure` is true and `phase` is already `.failed`, keeps the failed card steady in-place
    /// (showing `isRetrying`) instead of flipping to `.connecting` and back — eliminating screen flash when offline.
    func connect(preserveFailure: Bool = false) async {
        if isRetrying { return }
        switch phase {
        case .idle, .failed: break
        case .connecting, .awaitingApproval, .connected: return
        }
        let keepFailureVisible: Bool
        if preserveFailure, case .failed = phase {
            keepFailureVisible = true
            isRetrying = true
        } else {
            keepFailureVisible = false
            phase = .connecting
        }
        defer { if keepFailureVisible { isRetrying = false } }

        let tail: String
        do {
            guard let stored = try secrets.get(profile.secretAccount), !stored.isEmpty else { phase = .failed(.noKey); return }
            tail = stored
        } catch {
            phase = .failed(.other(String(describing: error)))
            return
        }

        attempt += 1
        let mine = attempt
        var address = profile.serverURL
        var usedFastCachedURL = false
        if let backendURL = profile.backendURL {
            if let cached = lastResolvedURL, profile.pendingTempKey == nil {
                // Fast-path cold start & reconnect: skip backend /api/connect round-trip using the tunnel URL already
                // verified against pinned host keys (persisted in snapshot cache; credentials remain sealed to hostX25519).
                address = cached
                usedFastCachedURL = true
            } else {
                switch await resolveAddress(via: backendURL) {
                case .success(let url):
                    lastResolvedURL = url
                    address = url
                case .failure(let failure):
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    phase = .failed(failure)
                    if !inReconnectLoop { scheduleReconnect() }
                    return
                }
                guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }     // the user left while the backend was answering
            }
        }

        let dialTimeout = usedFastCachedURL ? min(timing.openTimeout, timing.fastDirectTimeout) : timing.openTimeout
        do {
            let conn = try await dialHost(at: address, tail: tail, timeout: dialTimeout)
            guard connection === conn else { return }                  // the user left or a newer attempt took over
            await finishConnected(on: conn)
        } catch {
            let wasWaitingForPerson = phase == .awaitingApproval
            let mapped = Self.failure(for: error, wasWaitingForPerson: wasWaitingForPerson, pendingCode: profile.pendingTempKey != nil)
            // If fast-cached direct dial failed because the computer restarted on a new tunnel URL,
            // fall back seamlessly to backend resolution inside the SAME connect() attempt.
            if usedFastCachedURL, !wasWaitingForPerson,
               mapped == .unreachable || mapped == .lost || mapped == .hostOffline,
               mine == attempt,
               let backendURL = profile.backendURL {
                lastResolvedURL = nil
                switch await resolveAddress(via: backendURL) {
                case .success(let freshURL):
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    if freshURL != address {
                        lastResolvedURL = freshURL
                        do {
                            let freshConn = try await dialHost(at: freshURL, tail: tail, timeout: timing.openTimeout)
                            guard connection === freshConn else { return }
                            await finishConnected(on: freshConn)
                            return
                        } catch {
                            let stillWaiting = phase == .awaitingApproval
                            connection?.close()
                            connection = nil
                            guard mine == attempt else { return }
                            phase = .failed(Self.failure(for: error, wasWaitingForPerson: stillWaiting, pendingCode: profile.pendingTempKey != nil))
                            if !inReconnectLoop { scheduleReconnect() }
                            return
                        }
                    }
                case .failure(let resolveFailure):
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    phase = .failed(resolveFailure)
                    if !inReconnectLoop { scheduleReconnect() }
                    return
                }
            }
            guard mine == attempt else { return }
            phase = .failed(mapped)
            if !inReconnectLoop { scheduleReconnect() }
        }
    }

    private func dialHost(at address: URL, tail: String, timeout: TimeInterval) async throws -> HostConnection {
        let endpoint = HostEndpoint.resolved(address: address, backend: profile.backendURL, apiKeyHead: profile.apiKeyHead)
        let credentials = Credentials(apiKeyHead: profile.apiKeyHead, tail: tail, pinnedHostX25519: profile.hostX25519,
                                      tempKey: profile.pendingTempKey)
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: deviceId), credentials: credentials,
                                  wire: makeWire(endpoint))
        conn.onStateChange = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            self.connectionStateChanged(state, from: conn)
        }
        let account = profile.secretAccount
        conn.onKeyIssued = { [weak self, secrets] issued in
            try? secrets.set(issued, for: account)
            self?.pairingCompleted()
        }
        connection = conn
        do {
            try await conn.open(timeout: timeout)
            return conn
        } catch {
            if connection === conn {
                conn.close()
                connection = nil
            }
            throw error
        }
    }

    private func finishConnected(on conn: HostConnection) async {
        // Fetch live sessions & workspaces BEFORE flipping `phase = .connected` so Canvas views mount once with
        // authoritative folder scopes and live terminal IDs instead of churning through an empty-list frame and
        // triggering redundant joins.
        subscribeToHostChanges(on: conn)
        remoteDesktop.releaseOwed()                                // a mouse button the old connection left down on the computer
        await refreshTerminals(on: conn, markConnectedBeforeSync: true)
        guard connection === conn else { return }
        if phase != .connected {
            phase = .connected
            isRetrying = false
            reconnectAttempt = 0
        }
        await bindAll()
        onConnectedForSync?()
    }

    /// Where the computer is right now, according to the backend, accepted only if the keys it names are the pinned ones.
    private func resolveAddress(via backendURL: URL) async -> Result<URL, Failure> {
        guard let ed = profile.hostEd25519, let x = profile.hostX25519 else { return .failure(.hostKeyChanged) }
        do {
            let resolved = try await makeBackend(backendURL).resolve(apiKeyHead: profile.apiKeyHead)
            try PairingFlow.confirmPinned(resolved, pinned: HostKeys(ed25519: ed, x25519: x))
            return .success(resolved.tunnelURL)
        } catch let e as BackendError {
            return .failure(Self.failure(for: e))
        } catch {
            return .failure(.hostKeyChanged)           // PairingError: the keys are missing or are not the pinned ones
        }
    }

    static func failure(for error: BackendError) -> Failure {
        switch error {
        case .unreachable, .tooManyAttempts: .unreachable
        case .hostOffline, .notReady: .hostOffline
        case .noSession, .invalidCode, .expiredCode: .computerGone
        case .badReply(let text): .other(text)
        }
    }

    /// The computer redeemed the code and handed over the real key (already stored by the caller): from now on this is
    /// an ordinary paired computer, and a reconnect must not send the code again.
    private func pairingCompleted() {
        guard profile.pendingTempKey != nil else { return }
        profile.pendingTempKey = nil
        onProfileChanged?(profile)
    }

    /// The user leaves this computer.
    func disconnect() {
        attempt += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        inReconnectLoop = false
        isReconnecting = false
        isRetrying = false
        reconnectAttempt = 0
        lastResolvedURL = nil
        tabDesktopModel.resetCachedState()
        tearDown()
        phase = .idle
        terminals = []
        workspaces = []
        agentHistoryByWorkspace = [:]
        claimedHistoryByTerminal = [:]
    }

    /// Retry button. Keeps the failure card steady in-place (no screen flash!) while probing,
    /// and holds a brief calm indicator if the host is still offline so rapid failures don't jitter.
    func retry() async {
        guard !isRetrying else { return }
        let wasFailed: Bool
        if case .failed = phase { wasFailed = true } else { wasFailed = false }
        reconnectTask?.cancel()
        reconnectTask = nil
        inReconnectLoop = false
        isReconnecting = false
        reconnectAttempt = 0
        tearDown()
        if wasFailed {
            let startedAt = Date()
            await connect(preserveFailure: true)
            if case .failed = phase {
                let remaining = timing.minManualRetryDisplaySeconds - Date().timeIntervalSince(startedAt)
                if remaining > 0 {
                    isRetrying = true
                    try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                    isRetrying = false
                }
            }
        } else {
            phase = .idle
            await connect()
        }
    }

    private func tearDown() {
        for sub in hostSubscriptions { sub.cancel() }
        hostSubscriptions.removeAll()
        detachAll()
        let old = connection
        connection = nil                 // first: its close callback must find itself stale and be ignored
        old?.close()
    }

    private func subscribeToHostChanges(on conn: HostConnection) {
        for sub in hostSubscriptions { sub.cancel() }
        var subs = ["sessionsChanged", "workspacesChanged", "sessionClosed", "session-renamed"].map { event in
            conn.on(event) { [weak self, weak conn] _ in
                guard let self, let conn, self.connection === conn, self.phase == .connected else { return }
                Task { await self.refreshTerminals() }
            }
        }
        subs.append(conn.on("workspace:updated") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn, self.phase == .connected else { return }
            if let update = RemoteWorkspaceSync.parseUpdate(items) {
                self.onWorkspaceRemoteUpdated?(update)
            }
        })
        hostSubscriptions = subs
    }

    private func connectionStateChanged(_ state: HostConnection.State, from conn: HostConnection) {
        guard conn === connection else { return }
        switch state {
        case .awaitingHostApproval:
            if phase == .connecting || isRetrying { phase = .awaitingApproval }
        case .closed:
            if phase == .connected { connectionLost() }
        default:
            break
        }
    }

    private func connectionLost() {
        for sub in hostSubscriptions { sub.cancel() }
        hostSubscriptions.removeAll()
        detachAll()
        connection = nil
        phase = .failed(.lost)
        scheduleReconnect()
    }

    static func failure(for error: Error, wasWaitingForPerson: Bool, pendingCode: Bool = false) -> Failure {
        guard let host = error as? HostError else { return .other(String(describing: error)) }
        switch host {
        case .rejected(.mismatch) where pendingCode: return .codeRefused
        case .rejected(let reason): return .rejected(reason)
        case .timeout: return wasWaitingForPerson ? .timedOut : .unreachable
        case .connectionLost: return .unreachable
        case .notAdmitted, .badReply: return .other(String(describing: host))
        }
    }

    // MARK: staying connected

    private var shouldKeepRetrying: Bool {
        switch phase {
        case .failed(.lost), .failed(.unreachable), .failed(.hostOffline): return true
        default: return false      // a refusal or a missing key will not fix itself: do not hammer the host
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        guard shouldKeepRetrying else { return }
        let delays = timing.reconnectDelays
        // Set NOW, not inside the task: the task only starts at the next suspension point, and the screen reads this
        // flag right after the drop. Set late, it would flash "not reconnecting" and the Retry button for a moment.
        inReconnectLoop = true
        isReconnecting = true
        reconnectTask = Task { [weak self] in
            defer {
                self?.inReconnectLoop = false
                self?.isReconnecting = false      // succeeded, gave up, or was cancelled: either way it is over
                self?.reconnectAttempt = 0
            }
            for (index, delay) in delays.enumerated() {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.shouldKeepRetrying else { return }
                self.reconnectAttempt = index + 1
                await self.connect(preserveFailure: true)    // keeps offline card steady without flashing
                if Task.isCancelled { return }
                if !self.shouldKeepRetrying { return }   // connected, or refused: stop either way
            }
        }
    }

    /// Call when the app becomes active again. Phones suspend sockets: probe the link and patch up missed output,
    /// or reconnect at once if it is gone (no waiting for the next scheduled attempt).
    func resumeIfNeeded() async {
        switch phase {
        case .connected:
            // Probe the LINK first, whether or not a terminal is on screen: a user parked on the list or a status page
            // would otherwise never find out the connection died while the phone slept.
            guard let conn = connection else { await retry(); return }
            do { _ = try await conn.request("getSessions", nil, timeout: timing.probeTimeout) } catch { await retry(); return }
            for pane in panes {
                guard let terminal = pane.session else { await bindIfPossible(pane); continue }
                do { _ = try await terminal.catchUp(timeout: timing.probeTimeout) } catch { await retry(); return }
            }
        case .failed(.lost), .failed(.unreachable), .failed(.timedOut), .failed(.hostOffline):
            await retry()
        default:
            break
        }
    }

    // MARK: terminals

    /// The pane for a block, made on first use. `preferring` is the terminal the block showed last time; it is taken only
    /// if the computer still has it and no other pane shows it. When `autoCreate` is false (e.g. a saved/synced block
    /// pointing to a specific terminal ID), a missing terminal will never trigger spawning phantom blank terminals.
    func pane(_ id: UUID, preferring terminalID: String? = nil, autoCreate: Bool = true) -> TerminalPane {
        if let existing = panes.first(where: { $0.id == id }) { return existing }
        let pane = TerminalPane(id: id, host: self, autoCreate: autoCreate)
        if let terminalID, !panes.contains(where: { $0.terminalID == terminalID }) { pane.terminalID = terminalID }
        panes.append(pane)
        guard phase == .connected else { return pane }
        assignFreeTerminals()                       // now, so the view built for this pane already knows its terminal
        if Self.wantsNewTerminal(pane) { Task { await assignTerminals() } }
        return pane
    }

    /// The block is gone: stop its output. The terminal keeps running on the computer.
    func releasePane(_ id: UUID) {
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        panes[index].session?.detach()
        panes[index].session = nil            // a join still in flight for it then finds itself stale and does nothing
        panes.remove(at: index)
    }

    func renameProfile(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        profile.name = trimmed
    }

    func refreshTerminals() async {
        guard phase == .connected, let conn = connection else { return }
        await refreshTerminals(on: conn, markConnectedBeforeSync: false)
    }

    private func refreshTerminals(on conn: HostConnection, markConnectedBeforeSync: Bool) async {
        guard connection === conn else { return }
        async let sessionsReq = try? TerminalSession.list(on: conn)
        async let workspacesReq = try? TerminalSession.listWorkspaces(on: conn)
        guard let list = await sessionsReq else {
            if markConnectedBeforeSync && connection === conn {
                phase = .connected
                isRetrying = false
                reconnectAttempt = 0
            }
            return
        }
        let ws = await workspacesReq
        guard connection === conn else { return }
        terminals = list
        let liveIDs = Set(list.map(\.id))
        if !claimedHistoryByTerminal.isEmpty {
            let pruned = claimedHistoryByTerminal.filter { liveIDs.contains($0.key) }
            if pruned.count != claimedHistoryByTerminal.count {
                claimedHistoryByTerminal = pruned
            }
        }
        if let ws { workspaces = ws }
        cachedTerminals = list
        if let ws { cachedWorkspaces = ws }
        HostSessionSnapshotCache.save(
            terminals: list,
            workspaces: workspaces,
            claimedHistory: claimedHistoryByTerminal,
            lastResolvedURL: lastResolvedURL,
            for: profile.id
        )
        TerminalSnapshotCache.prune(keeping: liveIDs, computerID: profile.id)
        if markConnectedBeforeSync {
            phase = .connected
            isRetrying = false
            reconnectAttempt = 0
        }
        onTerminalsUpdated?(list)
        Task { [weak self] in await self?.refreshAllWorkspaceHistory() }
        await assignTerminals()
    }

    /// Auto-discovers external live sessions (tmux) & AI CLI session history in every workspace folder on this computer.
    func refreshAllWorkspaceHistory() async {
        guard phase == .connected, let conn = connection else { return }
        var targets: [(key: String, cwd: String)] = []
        for ws in workspaces {
            if let path = ws.path, !path.isEmpty {
                targets.append((key: ws.id, cwd: path))
            }
        }
        if targets.isEmpty, let fallbackCwd = terminals.compactMap(\.cwd).first(where: { !$0.isEmpty }) {
            targets.append((key: "__other__", cwd: fallbackCwd))
        }
        guard !targets.isEmpty else {
            if !agentHistoryByWorkspace.isEmpty { agentHistoryByWorkspace = [:] }
            return
        }
        var next: [String: [TerminalSession.AgentHistoryItem]] = [:]
        await withTaskGroup(of: (String, [TerminalSession.AgentHistoryItem]).self) { group in
            for target in targets {
                group.addTask { @MainActor in
                    let items = (try? await TerminalSession.listAgentSessions(on: conn, cwd: target.cwd, limit: 20)) ?? []
                    return (target.key, items)
                }
            }
            for await (key, items) in group {
                next[key] = items
            }
        }
        guard phase == .connected, connection === conn else { return }
        agentHistoryByWorkspace = next
    }

    /// Refreshes external & past AI CLI sessions for a single workspace folder on demand (always bypasses host cache).
    func refreshHistory(forWorkspaceKey key: String, cwd: String?) async {
        guard phase == .connected, let conn = connection else { return }
        let targetCwd: String? = if let cwd, !cwd.isEmpty {
            cwd
        } else {
            terminals.compactMap(\.cwd).first(where: { !$0.isEmpty })
        }
        guard let targetCwd else { return }
        let items = (try? await TerminalSession.listAgentSessions(on: conn, cwd: targetCwd, limit: 20, fresh: true)) ?? []
        guard phase == .connected, connection === conn else { return }
        agentHistoryByWorkspace[key] = items
    }

    /// Returns true if a history item is already claimed/open in a live terminal on this host.
    func isHistoryItemClaimed(_ item: TerminalSession.AgentHistoryItem) -> Bool {
        let liveIDs = Set(terminals.map(\.id))
        let claimedIDs = Set(claimedHistoryByTerminal.compactMap { liveIDs.contains($0.key) ? $0.value : nil })
        if claimedIDs.contains(item.id) { return true }
        if let openSid = item.openSessionId, liveIDs.contains(openSid) { return true }
        return false
    }

    /// External & past sessions for a workspace folder, excluding items already resumed/open in a live terminal
    /// so once entered or resumed they move cleanly out of history into the workspace folder.
    func visibleHistory(forWorkspaceKey key: String) -> [TerminalSession.AgentHistoryItem] {
        guard phase == .connected else { return [] }
        let items = agentHistoryByWorkspace[key] ?? []
        guard !items.isEmpty else { return [] }
        return items.filter { !isHistoryItemClaimed($0) }
    }

    /// Canonical display title for a terminal across Workspaces Hub and Canvas.
    /// Always keeps explicit/resumed/renamed host titles (such as the exact conversation title from external history)
    /// intact instead of letting transient shell or CLI OSC 0/2 titles (`zsh`, `user@host`, `✳ Claude Code`) overwrite them.
    static func displayTitle(hostName: String?, oscTitle: String?, agent: String?) -> String {
        let cleanHost = hostName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanOsc = oscTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosen: String
        if !cleanHost.isEmpty && !isGenericDefaultName(cleanHost) {
            chosen = cleanHost
        } else if !cleanOsc.isEmpty {
            chosen = cleanOsc
        } else if !cleanHost.isEmpty {
            chosen = cleanHost
        } else {
            chosen = String(localized: "Terminal")
        }
        let kind = AgentKind.from(agent: agent, title: chosen)
        return AgentKind.cleanTitle(chosen, kind: kind)
    }

    static func isGenericDefaultName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        for prefix in ["term ", "terminal "] {
            if lower.hasPrefix(prefix) {
                let rest = lower.dropFirst(prefix.count)
                if !rest.isEmpty && rest.allSatisfy(\.isNumber) { return true }
            }
        }
        return lower == "term" || lower == "terminal"
    }

    /// Resumes an external/historical session inside the workspace:
    /// - Reuses an already-open live terminal if the host reports `openSessionId` (moving it into `workspaceId`,
    ///   preserving its exact history title, and triggering an external transcript freshness check).
    /// - Otherwise creates one terminal in `workspaceId` with the exact history title, claims the conversation atomically
    ///   on the host (so it disappears from "External & past sessions" across all devices), and queues the resume command.
    func resumeHistoryItem(_ item: TerminalSession.AgentHistoryItem, workspaceId: String?, cwd: String?) async -> String? {
        let cleanName = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let exactTitle = cleanName.isEmpty ? item.agent.capitalized : String(cleanName.prefix(120))
        if let openSid = item.openSessionId, let existing = terminals.first(where: { $0.id == openSid }) {
            claimedHistoryByTerminal[openSid] = item.id
            if let conn = connection {
                if let workspaceId, existing.workspaceId != workspaceId {
                    try? await TerminalSession.moveSession(on: conn, sessionId: openSid, workspaceId: workspaceId)
                }
                if !cleanName.isEmpty && (Self.isGenericDefaultName(existing.name) || existing.name.trimmingCharacters(in: .whitespacesAndNewlines) != exactTitle) {
                    try? await TerminalSession.rename(on: conn, id: openSid, name: exactTitle, skipConversationSync: true)
                    if let idx = terminals.firstIndex(where: { $0.id == openSid }) { terminals[idx].name = exactTitle }
                    if let pane = panes.first(where: { $0.terminalID == openSid }) { pane.title = exactTitle }
                }
                if let pane = panes.first(where: { $0.terminalID == openSid }), let termSession = pane.session {
                    _ = try? await termSession.syncSessionHistory(force: false)
                } else {
                    _ = try? await TerminalSession.attach(to: openSid, on: conn).syncSessionHistory(force: false)
                }
            }
            await refreshTerminals()
            return openSid
        }
        guard let cmd = item.resume, !cmd.isEmpty else { return nil }
        let agentTag: String? = item.agent == "tmux" ? nil : item.agent
        guard let createdID = await createTerminal(
            name: exactTitle,
            workspaceId: workspaceId,
            cwd: item.cwd ?? cwd,
            agent: agentTag,
            launchCommand: cmd,
            claim: (agent: item.agent, conversationId: item.sessionId)
        ) else { return nil }
        claimedHistoryByTerminal[createdID] = item.id
        if let conn = connection {
            try? await TerminalSession.claimAgentSession(on: conn, sessionId: createdID, agent: item.agent, conversationId: item.sessionId)
        }
        HostSessionSnapshotCache.save(terminals: terminals, workspaces: workspaces, claimedHistory: claimedHistoryByTerminal, lastResolvedURL: lastResolvedURL, for: profile.id)
        return createdID
    }

    func summary(for terminalID: String?) -> TerminalSession.Summary? {
        guard let terminalID else { return nil }
        return terminals.first { $0.id == terminalID } ?? cachedTerminals.first { $0.id == terminalID }
    }

    func createWorkspace(name: String, path: String? = nil) async throws -> TerminalSession.HostWorkspace {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        let ws = try await TerminalSession.createWorkspace(on: conn, name: name, path: path)
        await refreshTerminals()
        return ws
    }

    func renameWorkspace(_ id: String, to name: String) async {
        guard phase == .connected, let conn = connection else { return }
        try? await TerminalSession.renameWorkspace(on: conn, id: id, name: name)
        await refreshTerminals()
    }

    func deleteWorkspace(_ id: String) async {
        guard phase == .connected, let conn = connection else { return }
        try? await TerminalSession.deleteWorkspace(on: conn, id: id)
        await refreshTerminals()
    }

    func listAgentSessions(cwd: String?) async -> [TerminalSession.AgentHistoryItem] {
        guard phase == .connected, let conn = connection else { return [] }
        return (try? await TerminalSession.listAgentSessions(on: conn, cwd: cwd, fresh: true)) ?? []
    }

    /// Creates a new terminal on the computer (optionally inside a host workspace, with an agent CLI command) and returns its id.
    func createTerminal(name: String? = nil, workspaceId: String? = nil, cwd: String? = nil, agent: String? = nil,
                        launchCommand: String? = nil,
                        claim: (agent: String, conversationId: String)? = nil) async -> String? {
        guard phase == .connected, let conn = connection else { return nil }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmed?.isEmpty == false ? trimmed! : "Terminal \(terminals.count + 1)")
        guard let created = try? await TerminalSession.create(on: conn, name: label, cwd: cwd, workspaceId: workspaceId, agent: agent, claim: claim) else { return nil }
        if let claim {
            claimedHistoryByTerminal[created.id] = "\(claim.agent):\(claim.conversationId)"
        }
        if let cmd = launchCommand, !cmd.isEmpty {
            if let joinedPane = panes.first(where: { $0.terminalID == created.id && $0.session != nil }) {
                Task { @MainActor [weak joinedPane] in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    joinedPane?.sendInput(Data((cmd + "\r").utf8))
                }
            } else {
                pendingLaunchCommands[created.id] = cmd
            }
        }
        await refreshTerminals()
        return created.id
    }

    /// Ends a terminal by id from outside a specific pane (e.g. from the sessions list).
    func destroyTerminal(_ id: String) async {
        guard phase == .connected, let conn = connection else { return }
        let existing = panes.first { $0.terminalID == id }
        let session = existing?.session ?? TerminalSession.attach(to: id, on: conn)
        existing?.session?.detach()
        existing?.session = nil
        try? await session.destroy()
        await refreshTerminals()
    }

    /// Ends multiple terminals concurrently (e.g. "Close all terminals outside workspaces") without spawning replacement blank terminals.
    func destroyTerminals(_ ids: [String]) async {
        guard !ids.isEmpty, phase == .connected, let conn = connection else { return }
        let idSet = Set(ids)
        var targets: [TerminalSession] = []
        for id in ids {
            let existing = panes.first { $0.terminalID == id }
            let session = existing?.session ?? TerminalSession.attach(to: id, on: conn)
            existing?.session?.detach()
            existing?.session = nil
            targets.append(session)
        }
        // Release panes whose terminals are being bulk-closed so `assignTerminals()` won't spawn blank replacements.
        panes.removeAll { pane in
            guard let tid = pane.terminalID else { return false }
            return idSet.contains(tid)
        }
        await withTaskGroup(of: Void.self) { group in
            for target in targets {
                group.addTask { @MainActor in
                    try? await target.destroy()
                }
            }
        }
        await refreshTerminals()
    }

    /// Renames a terminal on the host and updates local titles immediately.
    func renameTerminal(_ id: String, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, phase == .connected, let conn = connection else { return }
        try? await TerminalSession.rename(on: conn, id: id, name: trimmed)
        if let idx = terminals.firstIndex(where: { $0.id == id }) { terminals[idx].name = trimmed }
        if let pane = panes.first(where: { $0.terminalID == id }) { pane.title = trimmed }
        await refreshTerminals()
    }

    /// Every pane gets a terminal: the one it has if the computer still has it, else one no other pane shows, else a new
    /// one (a terminal block with nothing in it is useless).
    private func assignTerminals() async {
        assignFreeTerminals()
        // One creator at a time: two callers (the connect and a view binding) must not each start a terminal for the same pane.
        guard !creatingTerminal else { return }
        creatingTerminal = true
        defer { creatingTerminal = false }
        while phase == .connected, let conn = connection, panes.contains(where: Self.wantsNewTerminal) {
            guard let created = try? await TerminalSession.create(on: conn, name: "Terminal \(terminals.count + 1)") else { return }
            if let list = try? await TerminalSession.list(on: conn) { terminals = list }
            guard let pane = panes.first(where: Self.wantsNewTerminal) else { return }
            pane.show(created.id)
            await bindIfPossible(pane)
        }
    }

    /// Joins in a row that failed because the terminal was gone, after which a pane stops being given new ones (a
    /// computer whose new terminals end at once would otherwise get one more terminal per round, forever). Picking a
    /// terminal from the menu or starting one by hand clears it.
    static let maxFailedJoins = 3

    private static func wantsNewTerminal(_ pane: TerminalPane) -> Bool {
        pane.autoCreate && pane.terminalID == nil && pane.failedJoins < maxFailedJoins
    }

    private static func canTakeFreeTerminal(_ pane: TerminalPane) -> Bool {
        pane.terminalID == nil && pane.failedJoins < maxFailedJoins
    }

    private func assignFreeTerminals() {
        for pane in panes where pane.terminalID.map({ id in !terminals.contains { $0.id == id } }) ?? false {
            pane.show(nil)
        }
        for pane in panes where Self.canTakeFreeTerminal(pane) {
            guard let free = terminals.first(where: { t in !panes.contains { $0.terminalID == t.id } }) else { break }
            pane.show(free.id)
        }
    }

    func newTerminal(in pane: TerminalPane, workspaceId: String? = nil, cwd: String? = nil) async {
        guard phase == .connected, let conn = connection else { return }
        let name = "Terminal \(terminals.count + 1)"
        guard let created = try? await TerminalSession.create(on: conn, name: name, cwd: cwd, workspaceId: workspaceId) else { return }
        if let list = try? await TerminalSession.list(on: conn) { terminals = list }
        pane.failedJoins = 0
        select(created.id, in: pane)
    }

    /// Shows another terminal in this pane. Refused (false) when another pane shows it already.
    @discardableResult
    func select(_ terminalID: String, in pane: TerminalPane) -> Bool {
        guard terminalID != pane.terminalID else { return true }
        guard !panes.contains(where: { $0 !== pane && $0.terminalID == terminalID }) else { return false }
        pane.failedJoins = 0
        pane.show(terminalID)
        return true
    }

    /// Ends the pane's terminal on the computer; if other blocks exist its block is removed, else it gets another terminal.
    func closeTerminal(in pane: TerminalPane) async {
        guard let conn = connection, let id = pane.terminalID else { return }
        let session = pane.session ?? TerminalSession.attach(to: id, on: conn)
        pane.session?.detach()
        pane.session = nil
        try? await session.destroy()
        await refreshTerminals()
    }

    /// Joins every pane whose view is on screen and that is not joined yet (in parallel for faster startup);
    /// the others join when their view lays out.
    private func bindAll() async {
        let unbound = panes.filter { $0.session == nil }
        await withTaskGroup(of: Void.self) { group in
            for pane in unbound {
                group.addTask { @MainActor in
                    await self.bindIfPossible(pane)
                }
            }
        }
    }

    fileprivate func bind(_ pane: TerminalPane, sink: TerminalSink, cols: Int, rows: Int) async {
        let sizeChanged = pane.size != (cols, rows)
        pane.sink = sink
        pane.size = (cols, rows)
        if let conn = connection, phase == .connected,
           let id = pane.terminalID,
           let existing = pane.session,
           existing.id == id,
           existing.isBound(to: conn),
           pane.boundSink === sink {
            if sizeChanged { try? existing.resize(cols: cols, rows: rows) }
            return
        }
        await bindIfPossible(pane)
    }

    private func bindIfPossible(_ pane: TerminalPane) async {
        guard phase == .connected, let conn = connection, let id = pane.terminalID, let sink = pane.sink,
              panes.contains(where: { $0 === pane }) else { return }
        // Guard against concurrent double-joins (e.g. `bindAll()` racing `TerminalHost.laidOut()`): a second join
        // in flight for the same `(terminalID, connection, sink)` would otherwise trigger duplicate 256KB replays.
        if let existing = pane.session, existing.id == id, existing.isBound(to: conn), pane.boundSink === sink {
            return
        }
        pane.session?.detach()
        let session = TerminalSession.attach(to: id, on: conn)
        session.onData = { [weak sink, weak pane] data in
            pane?.recordOutput(data, isReplay: false)
            sink?.feed(data)
        }
        session.onReplayData = { [weak sink, weak pane] data in
            pane?.recordOutput(data, isReplay: true)
            sink?.feedReplay(data)
        }
        session.onReset = { [weak sink, weak pane] in
            pane?.resetOutputCacheForReplay()
            sink?.reset()
        }
        pane.session = session
        pane.boundSink = sink
        do {
            try await session.join(cols: pane.size.cols, rows: pane.size.rows)
            guard pane.session === session else { return }
            // Ensure the host PTY matches the real viewport dimensions BEFORE running any resume CLI command.
            try? session.resize(cols: pane.size.cols, rows: pane.size.rows)
            pane.failedJoins = 0
            if let cmd = pendingLaunchCommands.removeValue(forKey: id) {
                // Give the fresh shell a beat to finish sizing and show its prompt before launching the CLI.
                Task { @MainActor [weak pane] in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    pane?.sendInput(Data((cmd + "\r").utf8))
                }
            }
            if let hook = afterFirstJoin { afterFirstJoin = nil; hook(pane) }
        } catch {
            guard pane.session === session, panes.contains(where: { $0 === pane }) else { return }
            // The session may have been ended elsewhere (on the computer itself): pick another instead of failing. The
            // pane's view is rebuilt for the new terminal and joins it when it lays out.
            if case HostError.badReply = error {
                pane.session = nil
                pane.boundSink = nil
                pane.failedJoins += 1
                pane.show(nil)
                await refreshTerminals()
            } else if phase == .connected {
                connectionLost()
            }
        }
    }

    private func detachAll() {
        for pane in panes {
            pane.flushSnapshotNow()
            pane.session?.detach()
            pane.session = nil
            pane.boundSink = nil
        }
    }
}

/// One terminal shown in one block: which of the computer's terminals, the view it feeds, and the size that view has.
/// Panes do not share a size or a view, so two blocks can show two terminals at once. `HostSession` owns the panes and
/// joins each one again on every new connection.
@MainActor @Observable
final class TerminalPane {
    let id: UUID
    /// The computer's terminal shown here; nil while none is picked yet.
    fileprivate(set) var terminalID: String?
    /// Title the shell set (OSC 0/2), if any.
    var title: String?
    /// Last few plain-text output lines for the Hub's grid preview cards.
    private(set) var previewLines: [String] = []
    /// Runs when the pane shows another terminal (so a saved layout can remember it).
    @ObservationIgnored var onTerminalChanged: ((String?) -> Void)?

    @ObservationIgnored fileprivate weak var host: HostSession?
    @ObservationIgnored fileprivate weak var sink: TerminalSink?
    /// The sink that `session` is currently bound to (prevents concurrent double-joins while still allowing a freshly
    /// rebuilt SwiftUI view to bind cleanly).
    @ObservationIgnored fileprivate weak var boundSink: TerminalSink?
    @ObservationIgnored fileprivate var size: (cols: Int, rows: Int) = (80, 24)
    @ObservationIgnored fileprivate var session: TerminalSession?
    /// Joins in a row that failed because the terminal was gone (`HostSession.maxFailedJoins`).
    @ObservationIgnored fileprivate var failedJoins = 0
    /// Whether an unassigned pane may automatically spawn a brand-new blank terminal on the host.
    @ObservationIgnored fileprivate var autoCreate: Bool
    /// Rolling 48KB raw ANSI tail kept in memory and periodically persisted to `TerminalSnapshotCache` so cold-starting
    /// directly into Canvas renders the last terminal screen immediately on frame 0.
    @ObservationIgnored private var recentOutput = Data()
    @ObservationIgnored private var snapshotSaveTask: Task<Void, Never>?

    var computerID: UUID? { host?.profile.id }

    /// True when this pane has either live in-memory output or an on-disk cached terminal snapshot for instant cold start.
    var hasCachedPreview: Bool {
        if !recentOutput.isEmpty { return true }
        guard let cid = host?.profile.id, let tid = terminalID else { return false }
        return TerminalSnapshotCache.exists(computerID: cid, terminalID: tid)
    }

    /// Returns the most recent cached terminal bytes (in-memory or disk) for 0ms initial rendering before live join completes.
    func cachedSnapshot() -> Data? {
        if !recentOutput.isEmpty { return recentOutput }
        guard let cid = host?.profile.id, let tid = terminalID else { return nil }
        return TerminalSnapshotCache.load(computerID: cid, terminalID: tid)
    }

    fileprivate init(id: UUID, host: HostSession, autoCreate: Bool = true) {
        self.id = id
        self.host = host
        self.autoCreate = autoCreate
    }

    /// Another terminal (or none): the old one stops feeding this pane. The view is rebuilt for it (keyed on the id) and
    /// binds again from scratch, so nothing of the old terminal's screen state carries over.
    fileprivate func show(_ terminalID: String?) {
        guard terminalID != self.terminalID else { return }
        flushSnapshotNow()
        session?.detach()
        session = nil
        sink = nil
        boundSink = nil
        title = nil
        recentOutput.removeAll(keepingCapacity: false)
        self.terminalID = terminalID
        onTerminalChanged?(terminalID)
    }

    /// The terminal view is on screen and knows its size: start receiving output into it.
    func bind(sink: TerminalSink, cols: Int, rows: Int) async {
        await host?.bind(self, sink: sink, cols: cols, rows: rows)
    }

    func sendInput(_ data: Data) {
        // The host takes text. A terminal sends UTF-8; an invalid byte (rare legacy mouse reports) becomes U+FFFD.
        try? session?.input(String(decoding: data, as: UTF8.self))
    }

    func resize(cols: Int, rows: Int) {
        size = (cols, rows)
        try? session?.resize(cols: cols, rows: rows)
    }

    /// Checks whether the host produced any output we missed (e.g. while this tab was off-screen) and verifies
    /// external agent transcript freshness so Canvas never lags behind external turns.
    func catchUp() async {
        _ = try? await session?.catchUp(timeout: 3)
        _ = try? await session?.syncSessionHistory(force: false, timeout: 4)
    }

    fileprivate func resetOutputCacheForReplay() {
        recentOutput.removeAll(keepingCapacity: true)
    }

    fileprivate func recordOutput(_ data: Data, isReplay: Bool) {
        recordPreview(data)
        guard !data.isEmpty else { return }
        recentOutput.append(data)
        if recentOutput.count > TerminalSnapshotCache.maxBytes {
            recentOutput = TerminalSnapshotCache.trimmedTail(recentOutput, maxBytes: TerminalSnapshotCache.maxBytes)
        }
        scheduleSnapshotSave(delayNanoseconds: isReplay ? 300_000_000 : 1_500_000_000)
    }

    private func scheduleSnapshotSave(delayNanoseconds: UInt64) {
        guard host?.profile.id != nil, terminalID != nil else { return }
        snapshotSaveTask?.cancel()
        snapshotSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.flushSnapshotNow()
        }
    }

    func flushSnapshotNow() {
        snapshotSaveTask?.cancel()
        snapshotSaveTask = nil
        guard !recentOutput.isEmpty, let cid = host?.profile.id, let tid = terminalID else { return }
        TerminalSnapshotCache.save(recentOutput, computerID: cid, terminalID: tid)
    }

    /// Extracts up to 3 recent readable lines (ANSI escape codes stripped) for grid-card previews.
    fileprivate func recordPreview(_ data: Data) {
        let raw = String(decoding: data, as: UTF8.self)
        let stripped = Self.stripANSI(raw)
        let lines = stripped.components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        let merged = (previewLines + lines).suffix(3)
        previewLines = Array(merged)
    }

    private static func stripANSI(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\u{1B}" {
                i = s.index(after: i)
                if i < s.endIndex, s[i] == "[" {
                    i = s.index(after: i)
                    while i < s.endIndex {
                        let ch = s[i]
                        i = s.index(after: i)
                        if ch >= "@" && ch <= "~" { break }
                    }
                } else if i < s.endIndex, s[i] == "]" {
                    i = s.index(after: i)
                    while i < s.endIndex {
                        let ch = s[i]
                        i = s.index(after: i)
                        if ch == "\u{07}" { break }
                        if ch == "\u{1B}", i < s.endIndex, s[i] == "\\" { i = s.index(after: i); break }
                    }
                }
                continue
            }
            if c >= " " || c == "\n" || c == "\r" || c == "\t" { out.append(c) }
            i = s.index(after: i)
        }
        return out
    }
}

/// Lightweight local cache of each computer's last-known workspaces & sessions so cold launches render immediately
/// while the encrypted connection establishes in the background.
enum HostSessionSnapshotCache {
    struct Snapshot: Codable {
        struct CachedTerminal: Codable {
            let id: String
            let name: String
            let cwd: String?
            let workspaceId: String?
            let workspacePath: String?
            let agent: String?
            let createdAt: Double?
            let shellLabel: String?
        }
        struct CachedWorkspace: Codable {
            let id: String
            let name: String
            let path: String?
            let createdAt: Double?
        }
        let terminals: [CachedTerminal]
        let workspaces: [CachedWorkspace]
        let claimedHistory: [String: String]?
        let lastResolvedURL: String?
    }

    private static func url(for profileID: UUID) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("9vibe-hub-\(profileID.uuidString).json")
    }

    static func save(terminals: [TerminalSession.Summary], workspaces: [TerminalSession.HostWorkspace],
                     claimedHistory: [String: String] = [:], lastResolvedURL: URL? = nil, for profileID: UUID) {
        guard let dest = url(for: profileID) else { return }
        let snap = Snapshot(
            terminals: terminals.map {
                .init(id: $0.id, name: $0.name, cwd: $0.cwd, workspaceId: $0.workspaceId,
                      workspacePath: $0.workspacePath, agent: $0.agent, createdAt: $0.createdAt, shellLabel: $0.shellLabel)
            },
            workspaces: workspaces.map {
                .init(id: $0.id, name: $0.name, path: $0.path, createdAt: $0.createdAt)
            },
            claimedHistory: claimedHistory.isEmpty ? nil : claimedHistory,
            lastResolvedURL: lastResolvedURL?.absoluteString
        )
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: dest, options: .atomic)
        }
    }

    static func load(for profileID: UUID) -> (terminals: [TerminalSession.Summary], workspaces: [TerminalSession.HostWorkspace], claimedHistory: [String: String], lastResolvedURL: URL?)? {
        guard let src = url(for: profileID),
              let data = try? Data(contentsOf: src),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        return (
            terminals: snap.terminals.map {
                TerminalSession.Summary(id: $0.id, name: $0.name, cwd: $0.cwd, workspaceId: $0.workspaceId,
                                        workspacePath: $0.workspacePath, agent: $0.agent, createdAt: $0.createdAt,
                                        shellLabel: $0.shellLabel)
            },
            workspaces: snap.workspaces.map {
                TerminalSession.HostWorkspace(id: $0.id, name: $0.name, path: $0.path, createdAt: $0.createdAt)
            },
            claimedHistory: snap.claimedHistory ?? [:],
            lastResolvedURL: snap.lastResolvedURL.flatMap(URL.init(string:))
        )
    }
}

/// Disk-persisted 48KB raw ANSI tail per `(computerID, terminalID)` so cold-starting directly into Canvas renders
/// the terminal's recent conversation at 0ms while the encrypted link connects and live scrollback catches up.
enum TerminalSnapshotCache {
    static let maxBytes = 48 * 1024

    private static var cacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("9vibe-terminal-snapshots", isDirectory: true)
    }

    private static func filePrefix(for computerID: UUID) -> String {
        "\(computerID.uuidString.lowercased())-"
    }

    private static func sanitizedTerminalID(_ terminalID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = terminalID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(cleaned.prefix(80))
    }

    static func fileURL(computerID: UUID, terminalID: String) -> URL? {
        cacheDirectory?.appendingPathComponent("\(filePrefix(for: computerID))\(sanitizedTerminalID(terminalID)).bin")
    }

    /// Trims `data` to at most `maxBytes` from the tail, advancing past any broken UTF-8 continuation byte or split
    /// ANSI escape sequence fragment so replaying the cached tail renders cleanly without garbled head characters.
    static func trimmedTail(_ data: Data, maxBytes: Int = Self.maxBytes) -> Data {
        guard data.count > maxBytes else { return data }
        var slice = Data(data.suffix(maxBytes))
        // Skip leading UTF-8 continuation bytes (10xxxxxx).
        var start = 0
        while start < slice.count && start < 4 && (slice[start] & 0xC0) == 0x80 {
            start += 1
        }
        // If we sliced mid-CSI/OSC sequence (not already starting with ESC or newline), advance to the next ESC or LF
        // within a short 256-byte window so partial ANSI fragments never print as garbage text.
        if start < slice.count && slice[start] != 0x1B && slice[start] != 0x0A {
            let scanEnd = min(slice.count, start + 256)
            for idx in (start + 1)..<scanEnd {
                if slice[idx] == 0x1B || slice[idx] == 0x0A {
                    start = (slice[idx] == 0x0A) ? (idx + 1) : idx
                    break
                }
            }
        }
        if start > 0 && start < slice.count {
            slice = Data(slice.subdata(in: start..<slice.count))
        }
        return slice
    }

    static func save(_ data: Data, computerID: UUID, terminalID: String) {
        guard !data.isEmpty, let dir = cacheDirectory, let dest = fileURL(computerID: computerID, terminalID: terminalID) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bounded = trimmedTail(data, maxBytes: maxBytes)
        try? bounded.write(to: dest, options: .atomic)
    }

    static func exists(computerID: UUID, terminalID: String) -> Bool {
        guard let src = fileURL(computerID: computerID, terminalID: terminalID) else { return false }
        return FileManager.default.fileExists(atPath: src.path)
    }

    static func load(computerID: UUID, terminalID: String) -> Data? {
        guard let src = fileURL(computerID: computerID, terminalID: terminalID),
              let data = try? Data(contentsOf: src), !data.isEmpty else { return nil }
        return data
    }

    static func prune(keeping liveTerminalIDs: Set<String>, computerID: UUID) {
        guard let dir = cacheDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let prefix = filePrefix(for: computerID)
        let keepNames = Set(liveTerminalIDs.map { "\(prefix)\(sanitizedTerminalID($0)).bin" })
        for file in files where file.lastPathComponent.hasPrefix(prefix) && !keepNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func removeAll(computerID: UUID) {
        guard let dir = cacheDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let prefix = filePrefix(for: computerID)
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
