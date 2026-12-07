import Foundation
import Observation
import UIKit
import VibeProtocol
import VibeDirect
import VibeConversation
import VibeTransport

/// Where terminal bytes go. The terminal view implements this; the session only knows this much about it.
@MainActor
protocol TerminalSink: AnyObject {
    func feed(_ data: Data)
    /// Old output the host replays after a join. Show it, but do not send the host what the terminal answers to it:
    /// replayed queries ("which terminal are you?") would otherwise be answered again, into whatever runs now.
    func feedReplay(_ data: Data)
    /// Full mirrored scrollback after an older history chunk was prepended; replace the terminal buffer while
    /// preserving the user's current reading position.
    func feedHistoryPrepended(_ fullData: Data)
    /// Clear the screen: the host is about to replay the scrollback (every join, including after a reconnect).
    func reset()
}

extension TerminalSink {
    func feedHistoryPrepended(_ fullData: Data) {
        reset()
        feedReplay(fullData)
    }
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
        /// How long a dial to the remembered address may take once the backend has named another one (or knows none). When it
        /// confirms the address the dial goes on: a good one through the relay takes 1.3 s and more.
        var fastDirectTimeout: TimeInterval = 1.2
        /// How long any dial may go without a word from the computer. Waiting for the person there is `openTimeout`.
        var silentDialTimeout: TimeInterval = 8
    }

    private(set) var profile: HostProfile
    private(set) var phase: Phase = .idle
    /// The computer let this phone in. A little earlier than `phase` becomes `.connected`, which waits for the lists.
    var isAdmitted: Bool { connection?.state == .admitted }
    private(set) var terminals: [TerminalSession.Summary] = []
    private(set) var workspaces: [TerminalSession.HostWorkspace] = []
    /// Auto-discovered external live sessions (tmux) & AI CLI session history per workspace id (`ws.id` or `"__other__"`).
    private(set) var agentHistoryByWorkspace: [String: [TerminalSession.AgentHistoryItem]] = [:]
    /// Live AI agent activity status (`idle` / `working` / `blocked` / `done` / `sleep`) keyed by host terminal ID (Stage 7).
    private(set) var agentStatuses: [String: TerminalSession.AgentStatus] = [:]
    /// Latest host runtime info broadcast via `serverInfo` (version, platform, daemon mode, Artifact MCP; Stage 8).
    private(set) var hostServerInfo: TerminalSession.HostServerInfo?
    /// Most recent text observed from the remote computer's OS clipboard (`clipboard:sync`, Stage 7).
    private(set) var lastRemoteClipboardText: String?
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
    /// Runs once when a QR / one-time-code pairing completes (`device:keyIssued` after `pendingTempKey`),
    /// so `AppModel` can confirm the user's first QR pairing on the backend and unlock Cloud Connect for future devices.
    @ObservationIgnored var onQRPairingCompleted: ((HostProfile) -> Void)?
    /// Single-use DPoP-bound Cloud Connect bootstrap proof pre-minted by `AppModel` for the first dial before `tail` is stored.
    @ObservationIgnored var pendingCloudBootstrap: Credentials.CloudBootstrap?
    /// Mints a fresh single-use Cloud Connect bootstrap proof (and updated tunnel URL) when retrying before `tail` is stored.
    @ObservationIgnored var requestCloudBootstrap: (@MainActor () async throws -> (tunnelURL: URL?, bootstrap: Credentials.CloudBootstrap))?
    /// Runs once after the first terminal has been joined, with its pane. Used by the debug auto-connect to type a command.
    var afterFirstJoin: ((TerminalPane) -> Void)?
    /// Runs whenever the computer's live terminal list is refreshed, so the canvas stays in sync with the hub.
    @ObservationIgnored var onTerminalsUpdated: (([TerminalSession.Summary]) -> Void)?
    /// Runs whenever another admitted device updates this computer's synced workspace layout or notes (`workspace:updated`).
    @ObservationIgnored var onWorkspaceRemoteUpdated: ((RemoteWorkspaceSync.LiveUpdate) -> Void)?
    /// Runs once the session finishes connecting/reconnecting and binding terminals, so `WorkspaceModel` can pull/merge sync state.
    @ObservationIgnored var onConnectedForSync: (() -> Void)?
    /// Set by the open Canvas: which live terminals an empty pane may be handed automatically (its active workspace
    /// folder, minus dismissed ones). `nil` allows any terminal.
    @ObservationIgnored var autoAssignFilter: ((TerminalSession.Summary) -> Bool)?
    /// Set by the open Canvas: where a terminal auto-created for an empty pane goes (the active workspace folder and its
    /// path), so entering Canvas never spawns a stray terminal outside the workspace.
    @ObservationIgnored var autoCreateScope: (() -> (workspaceId: String?, cwd: String?))?
    /// Runs whenever an agent terminal transitions into a new live status (e.g. `working` -> `done` / `blocked`) after initial hydration (Stage 8).
    @ObservationIgnored var onAgentStatusTransition: ((_ terminalID: String, _ previous: TerminalSession.AgentStatus.State?, _ next: TerminalSession.AgentStatus) -> Void)?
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
    @ObservationIgnored private let makeDirectLink: (HostConnection, String) -> DirectLink
    @ObservationIgnored private let timing: Timing
    /// Bumped whenever a connect attempt starts or is abandoned, so an attempt that was waiting on the backend notices
    /// the user left (or retried) in the meantime and does nothing.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var connection: HostConnection?
    var liveConnection: HostConnection? { connection }
    @ObservationIgnored private var hostSubscriptions: [HostConnection.Subscription] = []
    /// File browsing on this computer. It asks for the CURRENT connection on every call: `connection` is replaced on each
    /// reconnect, so anything holding the old object would be talking to a dead socket.
    @ObservationIgnored private(set) lazy var files = RemoteFiles(connection: { [weak self] in self?.connection })
    /// Native Git source control on this computer (Stage 6).
    @ObservationIgnored private(set) lazy var git = RemoteGit(connection: { [weak self] in self?.connection })
    /// The connection past the relay, made while a desktop is on screen. Everything else stays on `connection`.
    @ObservationIgnored private(set) lazy var direct: DirectRoute = {
        let route = DirectRoute(
            relay: { [weak self] in self?.connection },
            makeLink: { [makeDirectLink, hostEd25519 = profile.hostEd25519] relay in makeDirectLink(relay, hostEd25519 ?? "") },
            makeConnection: { [unowned self] endpoint in
                let credentials = Credentials(apiKeyHead: profile.apiKeyHead, tail: (try? secrets.get(profile.secretAccount)) ?? nil,
                                              pinnedHostX25519: profile.hostX25519)
                return HostConnection(endpoint: endpoint, identity: DeviceIdentity.fresh(deviceId: deviceId, prefix: "direct"),
                                      credentials: credentials, wire: makeWire(endpoint))
            })
        route.isInUse = { [weak self] in self?.remoteDesktop.isRunning(on: $0) == true }
        route.onChange = { [weak self] in (self?.remoteDesktop.owner as? RemoteDesktopModel)?.connectionPhaseChanged() }
        return route
    }()
    @ObservationIgnored private var directUsers: Set<ObjectIdentifier> = []
    /// What the remote desktop runs on: direct if there is such a connection, else the relay.
    private var desktopConnection: HostConnection? {
        if let conn = direct.connection, conn.state == .admitted { return conn }
        return connection
    }
    var isDesktopAdmitted: Bool { desktopConnection?.state == .admitted }
    /// Remote desktop on this computer. Like `files` it finds the CURRENT connection on every call.
    @ObservationIgnored private(set) lazy var remoteDesktop = RemoteDesktopSession(connection: { [weak self] in self?.desktopConnection })
    /// Persistent Remote Desktop UI model & frame cache for the standalone Remote Desktop tab so switching
    /// between Workspaces, Canvas, and Remote Desktop is 0ms instant with zero blank/reconnecting flash.
    @ObservationIgnored private(set) lazy var tabDesktopModel = RemoteDesktopModel(host: self)
    /// The Canvas remote desktop block's model, kept per computer like `tabDesktopModel` so the block's stream, frame
    /// cache and ownership survive the block's view being rebuilt (cached preview -> connected, layout switches).
    @ObservationIgnored private(set) lazy var canvasDesktopModel = RemoteDesktopModel(host: self)
    /// True from the moment a (re)connect is admitted until its terminals have joined (capped at a few seconds). The
    /// remote desktop waits for it so its first frame does not compete with every terminal's history replay.
    private(set) var isWarmingUp = false
    /// Loopback-only HTTP port forwarding on this computer (Stage 3: Port pages).
    @ObservationIgnored private(set) lazy var ports = RemotePort(connection: { [weak self] in self?.connection })
    /// Host-side workspace layout & notes sync on this computer (Stage 4: Sync).
    @ObservationIgnored private(set) lazy var workspaceSync = RemoteWorkspaceSync(connection: { [weak self] in self?.connection })
    /// Live AI subscription quota tracker on this computer (Stage 8: `quota:get`).
    @ObservationIgnored private(set) lazy var quota = RemoteQuota(connection: { [weak self] in self?.connection })
    /// Live AI cost & token usage scanner on this computer (`usage:get`).
    @ObservationIgnored private(set) lazy var usage = RemoteUsage(connection: { [weak self] in self?.connection })
    /// Structured AI protocol client on this computer (`ai:create` / `ai:models` / `ai:options` / `ai:prompt` / `ai:stop` / `ai:event`).
    @ObservationIgnored private(set) lazy var ai = RemoteAI(connection: { [weak self] in self?.connection })
    /// Cached per-terminal GUI conversation models so switching tabs or toggling GUI ↔ CLI preserves drafts, citations & timeline state.
    @ObservationIgnored private var conversationsByTerminal: [String: ConversationModel] = [:]
    /// Cached remote `SKILL.md` catalog keyed by workspace root path (or `"__global__"`).
    @ObservationIgnored private var cachedRemoteSkills: [String: [IOSRemoteSkill]] = [:]
    /// One per terminal block on screen, in the order they were made.
    @ObservationIgnored private(set) var panes: [TerminalPane] = []
    @ObservationIgnored private var creatingTerminal = false
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    /// True while the automatic reconnect loop is running, so a failed attempt inside it does not start a second loop
    /// (which would restart the delays and never run out).
    @ObservationIgnored private var inReconnectLoop = false
    /// Counts the loops: one that a newer loop replaced must not report that one as over.
    @ObservationIgnored private var reconnectLoop = 0
    /// Last tunnel URL verified against our pinned host keys during this session — lets in-session reconnects
    /// skip the backend `/api/connect` round-trip and re-dial directly in ~50ms, falling back cleanly if stale.
    @ObservationIgnored private var lastResolvedURL: URL?
    @ObservationIgnored private var clipboardGate = ClipboardSyncGate()
    @ObservationIgnored private var hasHydratedInitialStatusState = false
    /// Injectable hooks for deterministic unit tests of Mac <-> iPhone clipboard sync.
    @ObservationIgnored var isClipboardAutoSyncEnabled: () -> Bool = { TerminalSettings.shared.clipboardSyncEnabled }
    @ObservationIgnored var writeLocalClipboard: (String) -> Void = { UIPasteboard.general.string = $0 }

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
         makeBackend: @escaping (URL) -> BackendClient = { BackendClient(baseURL: $0) },
         makeDirectLink: @escaping (HostConnection, String) -> DirectLink = { PunchingLink(relay: $0, hostEd25519: $1) },
         timing: Timing = Timing()) {
        self.profile = profile
        self.deviceId = deviceId
        self.secrets = secrets
        self.makeWire = makeWire
        self.makeBackend = makeBackend
        self.makeDirectLink = makeDirectLink
        self.timing = timing
        if let snapshot = HostSessionSnapshotCache.load(for: profile.id) {
            self.cachedTerminals = snapshot.terminals
            self.cachedWorkspaces = snapshot.workspaces
            self.claimedHistoryByTerminal = snapshot.claimedHistory
            self.lastResolvedURL = snapshot.lastResolvedURL
        }
    }

    // MARK: direct connection

    /// A desktop on screen wants the direct connection; nobody else does, and the radio may rest without it.
    func setDirectWanted(_ wanted: Bool, by user: AnyObject) {
        if wanted { directUsers.insert(ObjectIdentifier(user)) } else { directUsers.remove(ObjectIdentifier(user)) }
        updateDirect()
    }

    private func updateDirect() {
        // Only with a pinned key can the answer be checked, and a computer reached by its own address needs no other way.
        // While a one-time code is being redeemed there is no key to prove yet.
        direct.isWanted = !directUsers.isEmpty && profile.hostEd25519 != nil && profile.backendURL != nil && profile.pendingTempKey == nil
        if direct.isWanted { direct.relayReady() }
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

        let tail: String?
        do {
            let stored = try secrets.get(profile.secretAccount)
            tail = (stored?.isEmpty == false) ? stored : nil
        } catch {
            phase = .failed(.other(String(describing: error)))
            return
        }

        attempt += 1
        let mine = attempt

        var cloudBootstrap: Credentials.CloudBootstrap?
        var preResolvedCloudURL: URL?
        if tail == nil {
            if let preMinted = pendingCloudBootstrap {
                pendingCloudBootstrap = nil
                cloudBootstrap = preMinted
                preResolvedCloudURL = profile.serverURL
            } else if let mintBootstrap = requestCloudBootstrap {
                do {
                    let minted = try await mintBootstrap()
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    cloudBootstrap = minted.bootstrap
                    preResolvedCloudURL = minted.tunnelURL
                } catch AuthError.serviceUnavailable {
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    phase = .failed(.hostOffline)
                    if !inReconnectLoop { scheduleReconnect() }
                    return
                } catch AuthError.forbidden(let message, _) {
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    phase = .failed(.other(message))
                    return
                } catch {
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    phase = .failed(.unreachable)
                    if !inReconnectLoop { scheduleReconnect() }
                    return
                }
            } else {
                phase = .failed(.noKey)
                return
            }
        }

        var address = preResolvedCloudURL ?? profile.serverURL
        var usedFastCachedURL = false
        var parallelResolveTask: Task<Result<URL, Failure>, Never>?
        var parallelResolveStarted = false
        if let backendURL = profile.backendURL, preResolvedCloudURL == nil {
            if let cached = lastResolvedURL, profile.pendingTempKey == nil {
                // Fast-path cold start & reconnect: dial the cached verified tunnel URL immediately with a brief
                // head-start so healthy URLs never hit the backend at all, while slow/blackholed stale tunnels warm up
                // backend resolution in parallel before `fastDirectTimeout` elapses (0ms failover wait).
                address = cached
                usedFastCachedURL = true
                let resolveHeadStartNs = UInt64(min(0.35, timing.fastDirectTimeout * 0.4) * 1_000_000_000)
                parallelResolveTask = Task { @MainActor [weak self] in
                    if resolveHeadStartNs > 0 {
                        try? await Task.sleep(nanoseconds: resolveHeadStartNs)
                    }
                    guard !Task.isCancelled, let self else { return .failure(.unreachable) }
                    parallelResolveStarted = true
                    return await self.resolveAddress(via: backendURL)
                }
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
        } else if let preResolvedCloudURL {
            lastResolvedURL = preResolvedCloudURL
        }

        let dialWatch = parallelResolveTask.map { abandonDial(to: address, attempt: mine, whenOutdatedBy: $0) }
        defer { dialWatch?.cancel() }
        do {
            let conn = try await dialHost(at: address, tail: tail, cloudBootstrap: cloudBootstrap, timeout: timing.openTimeout)
            parallelResolveTask?.cancel()
            guard connection === conn else { return }                  // the user left or a newer attempt took over
            await finishConnected(on: conn)
        } catch {
            dialWatch?.cancel()
            let wasWaitingForPerson = phase == .awaitingApproval
            let mapped = Self.failure(for: error, wasWaitingForPerson: wasWaitingForPerson, pendingCode: profile.pendingTempKey != nil)
            // If fast-cached direct dial failed because the computer restarted on a new tunnel URL,
            // fall over immediately using the backend resolution already running in parallel.
            if usedFastCachedURL, !wasWaitingForPerson,
               mapped == .unreachable || mapped == .lost || mapped == .hostOffline,
               mine == attempt,
               let backendURL = profile.backendURL {
                lastResolvedURL = nil
                let resolved: Result<URL, Failure>
                if parallelResolveStarted, let task = parallelResolveTask {
                    resolved = await task.value
                } else {
                    parallelResolveTask?.cancel()
                    resolved = await resolveAddress(via: backendURL)
                }
                switch resolved {
                case .success(let freshURL):
                    guard mine == attempt, (keepFailureVisible || phase == .connecting) else { return }
                    if freshURL != address {
                        lastResolvedURL = freshURL
                        do {
                            let freshConn = try await dialHost(at: freshURL, tail: tail, cloudBootstrap: cloudBootstrap, timeout: timing.openTimeout)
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
            } else {
                parallelResolveTask?.cancel()
            }
            guard mine == attempt else { return }
            phase = .failed(mapped)
            if !inReconnectLoop { scheduleReconnect() }
        }
    }

    /// Closes the dial to a remembered address that gets no answer, so that the caller goes on with what the backend says.
    private func abandonDial(to address: URL, attempt mine: Int, whenOutdatedBy resolve: Task<Result<URL, Failure>, Never>) -> Task<Void, Never> {
        let startedAt = Date()
        return Task { [weak self, timing] in
            if case .success(address) = await resolve.value { return }
            let rest = timing.fastDirectTimeout - Date().timeIntervalSince(startedAt)
            if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
            // A computer that answered and waits for the person there is not given up.
            guard !Task.isCancelled, let self, mine == self.attempt, let conn = self.connection, conn.state == .connecting else { return }
            conn.close()
        }
    }

    private func dialHost(
        at address: URL,
        tail: String?,
        cloudBootstrap: Credentials.CloudBootstrap?,
        timeout: TimeInterval
    ) async throws -> HostConnection {
        let endpoint = HostEndpoint.resolved(address: address, backend: profile.backendURL, apiKeyHead: profile.apiKeyHead)
        let credentials = Credentials(
            apiKeyHead: profile.apiKeyHead,
            tail: tail,
            pinnedHostX25519: profile.hostX25519,
            tempKey: profile.pendingTempKey,
            cloudBootstrap: cloudBootstrap
        )
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity.fresh(deviceId: deviceId, prefix: "ios"), credentials: credentials,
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
        let silence = Task { [weak conn, timing] in
            try? await Task.sleep(nanoseconds: UInt64(timing.silentDialTimeout * 1_000_000_000))
            guard !Task.isCancelled, let conn, conn.state == .connecting else { return }
            conn.close()
        }
        defer { silence.cancel() }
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
        // triggering redundant joins. Defer workspace-history disk scans until AFTER active terminal panes finish
        // joining so cold-start terminal replay gets 100% of host CPU and tunnel bandwidth.
        hasHydratedInitialStatusState = false
        if let info = conn.lastServerInfo {
            hostServerInfo = info
        }
        beginWarmUp(for: conn)
        subscribeToHostChanges(on: conn)
        try? TerminalSession.requestStatusState(on: conn)
        updateDirect()
        // A mouse button the old connection left down on the computer. One held right now over the direct connection stays down.
        if !remoteDesktop.isOnLiveConnection { remoteDesktop.releaseOwed() }
        // A desktop on screen does not wait for the lists: that is a round trip, up to half a second through the relay.
        (remoteDesktop.owner as? RemoteDesktopModel)?.connectionPhaseChanged()
        await refreshTerminals(on: conn, markConnectedBeforeSync: true, deferWorkspaceHistory: true)
        guard connection === conn else { return }
        guard conn.state == .admitted else {               // lost while the lists were loading
            connectionLost()
            return
        }
        if phase != .connected {
            phase = .connected
            isRetrying = false
            reconnectAttempt = 0
        }
        await bindAll()
        guard connection === conn else { return }
        isWarmingUp = false
        onConnectedForSync?()
        Task { [weak self] in await self?.refreshAllWorkspaceHistory() }
    }

    /// Marks the connection as warming up, and ends that after `warmUpCap` even if the terminal joins are slow, so the
    /// remote desktop never waits long.
    private func beginWarmUp(for conn: HostConnection) {
        isWarmingUp = true
        let cap = Self.warmUpCap
        Task { [weak self, weak conn] in
            try? await Task.sleep(nanoseconds: UInt64(cap * 1_000_000_000))
            guard let self, let conn, self.connection === conn else { return }
            self.isWarmingUp = false
        }
    }

    static let warmUpCap: TimeInterval = 3.5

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

    /// The computer redeemed the code or Cloud Connect bootstrap and handed over the real key (already stored by the
    /// caller): from now on this is an ordinary paired computer, and a reconnect must not send the code/bootstrap again.
    private func pairingCompleted() {
        pendingCloudBootstrap = nil
        guard profile.pendingTempKey != nil else { return }
        profile.pendingTempKey = nil
        updateDirect()
        onProfileChanged?(profile)
        onQRPairingCompleted?(profile)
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
        direct.isWanted = false
        tabDesktopModel.resetCachedState()
        canvasDesktopModel.resetCachedState()
        isWarmingUp = false
        tearDown()
        phase = .idle
        terminals = []
        workspaces = []
        agentHistoryByWorkspace = [:]
        agentStatuses = [:]
        hostServerInfo = nil
        hasHydratedInitialStatusState = false
        lastRemoteClipboardText = nil
        clipboardGate.reset()
        claimedHistoryByTerminal = [:]
        for convo in conversationsByTerminal.values { convo.stopLive() }
        conversationsByTerminal.removeAll()
        cachedRemoteSkills.removeAll()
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
        subs.append(conn.on("sessionAgentChanged") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn, self.phase == .connected else { return }
            if let dict = items.first as? [String: Any],
               let sid = dict["sessionId"] as? String {
                let agent = dict["agent"] as? String
                let used = dict["agentsUsed"] as? [String]
                self.applyLocalAgentUpdate(sessionId: sid, agent: agent, agentsUsed: used)
            }
            Task { await self.refreshTerminals() }
        })
        subs.append(conn.on("workspace:updated") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn, self.phase == .connected else { return }
            if let update = RemoteWorkspaceSync.parseUpdate(items) {
                self.onWorkspaceRemoteUpdated?(update)
            }
        })
        subs.append(conn.on("statusState") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn else { return }
            let parsed = TerminalSession.parseStatusState(items)
            let previousMap = self.agentStatuses
            let shouldNotify = self.hasHydratedInitialStatusState
            self.hasHydratedInitialStatusState = true
            if previousMap != parsed {
                self.agentStatuses = parsed
            }
            if shouldNotify {
                for (sid, next) in parsed {
                    let prevState = previousMap[sid]?.state
                    if prevState != next.state {
                        self.onAgentStatusTransition?(sid, prevState, next)
                    }
                }
            }
        })
        subs.append(conn.on("statusChange") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn else { return }
            if let (sid, status) = TerminalSession.parseStatusChange(items) {
                self.applyAgentStatusChange(sessionId: sid, status: status)
            }
        })
        subs.append(conn.on("serverInfo") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn else { return }
            if let info = TerminalSession.parseServerInfo(items), self.hostServerInfo != info {
                self.hostServerInfo = info
            }
            self.direct.relayReady()
        })
        for clearEvent in ["statusCleared", "notificationCleared"] {
            subs.append(conn.on(clearEvent) { [weak self, weak conn] items in
                guard let self, let conn, self.connection === conn else { return }
                guard let sid = items.first as? String, !sid.isEmpty else { return }
                self.applyAgentStatusCleared(sessionId: sid)
            })
        }
        subs.append(conn.on("clipboard:sync") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn else { return }
            guard let text = RemoteClipboard.parseSync(items), !text.isEmpty else { return }
            if self.lastRemoteClipboardText != text {
                self.lastRemoteClipboardText = text
            }
            if self.isClipboardAutoSyncEnabled(), self.clipboardGate.acceptFromHost(text) {
                self.writeLocalClipboard(text)
            }
        })
        hostSubscriptions = subs
    }

    // MARK: Stage 7 live agent status, clipboard sync & global search

    func agentStatus(for terminalID: String?) -> TerminalSession.AgentStatus? {
        guard let terminalID else { return nil }
        return agentStatuses[terminalID]
    }

    /// Counts terminals currently working, blocked (waiting for user input), or freshly completed on this host.
    var agentActivityCounts: (working: Int, blocked: Int, done: Int) {
        var working = 0, blocked = 0, done = 0
        for terminal in terminals {
            guard let state = agentStatuses[terminal.id]?.state else { continue }
            switch state {
            case .working: working += 1
            case .blocked: blocked += 1
            case .done: done += 1
            case .idle, .sleep: break
            }
        }
        return (working, blocked, done)
    }

    /// Marks a `done` agent session as seen locally and tells the host (`clearStatus`). Working/blocked stay active.
    func clearDoneStatus(for terminalID: String?) {
        guard let tid = terminalID else { return }
        AgentNotificationManager.shared.clearDelivered(computerID: profile.id, terminalID: tid)
        guard var cur = agentStatuses[tid], cur.state == .done else { return }
        cur.state = .idle
        cur.message = nil
        agentStatuses[tid] = cur
        if let conn = connection, phase == .connected {
            try? TerminalSession.clearStatus(on: conn, sessionId: tid)
        }
    }

    private func applyAgentStatusChange(sessionId: String, status: TerminalSession.AgentStatus) {
        let prev = agentStatuses[sessionId]
        var next = status
        if next.state != .idle {
            if next.tool == nil { next.tool = prev?.tool }
            if next.conversationId == nil { next.conversationId = prev?.conversationId }
        }
        if next.state == .idle && next.tool == nil && next.conversationId == nil {
            if prev != nil { agentStatuses.removeValue(forKey: sessionId) }
        } else if prev != next {
            agentStatuses[sessionId] = next
        }
        hasHydratedInitialStatusState = true
        if prev?.state != next.state {
            onAgentStatusTransition?(sessionId, prev?.state, next)
        }
    }

    private func applyAgentStatusCleared(sessionId: String) {
        guard var cur = agentStatuses[sessionId], cur.state == .done else { return }
        cur.state = .idle
        cur.message = nil
        agentStatuses[sessionId] = cur
    }

    /// Pushes UTF-8 text from this iOS device to the remote computer's OS clipboard (`clipboard:set`).
    func pushClipboardToHost(_ text: String, respectGate: Bool = false) throws {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        if respectGate {
            guard clipboardGate.shouldPushToHost(text) else { return }
        } else {
            _ = clipboardGate.shouldPushToHost(text)
        }
        try RemoteClipboard.push(text, on: conn)
        lastRemoteClipboardText = text
    }

    /// Searches AI agent conversation transcripts across ALL directories on this computer (`searchAgentSessions`).
    func searchAgentSessions(query: String) async throws -> TerminalSession.AgentSearchResult {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        return try await TerminalSession.searchAgentSessions(on: conn, query: query)
    }

    /// Toggles the host's Artifact MCP integration (`setArtifactEnabled`, Stage 8).
    @discardableResult
    func setArtifactEnabled(_ enabled: Bool) async throws -> Bool {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        let value = try await TerminalSession.setArtifactEnabled(on: conn, enabled: enabled)
        if var info = hostServerInfo {
            info.artifactEnabled = value
            hostServerInfo = info
        }
        return value
    }

    /// Requests a graceful host agent restart (running PTY daemon terminals survive; Stage 8).
    func requestHostRestart() throws {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        try TerminalSession.requestHostRestart(on: conn)
    }

    // MARK: Canvas GUI conversation helpers (1:1 Desktop Workbench parity)

    /// Returns (creating once) the persistent GUI conversation model for `terminalID` on this host.
    func conversation(for terminalID: String) -> ConversationModel {
        if let existing = conversationsByTerminal[terminalID] {
            return existing
        }
        let created = ConversationModel(session: self, terminalID: terminalID, style: .phone)
        conversationsByTerminal[terminalID] = created
        return created
    }

    /// Scans remote `~/.claude/skills`, `~/.agents/skills`, and `<workspace>/.{claude,agents}/skills` over `RemoteFiles`
    /// with per-workspace caching so `#skill` autocomplete and quick previews work identically to the Mac app.
    func remoteSkills(for workspaceRoot: String?, force: Bool = false) async -> [IOSRemoteSkill] {
        let key = workspaceRoot?.isEmpty == false ? workspaceRoot! : "__global__"
        if !force, let cached = cachedRemoteSkills[key] {
            return cached
        }
        guard phase == .connected else { return cachedRemoteSkills[key] ?? [] }
        let scanned = await IOSRemoteSkill.scanRemote(files: files, workspaceRoot: workspaceRoot)
        cachedRemoteSkills[key] = scanned
        return scanned
    }

    func transcript(for terminalID: String, maxItems: Int = 600, beforeIndex: Int? = nil) async throws -> TerminalSession.SessionTranscript {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        return try await TerminalSession.attach(to: terminalID, on: conn).fetchTranscript(maxItems: maxItems, beforeIndex: beforeIndex)
    }

    func setSessionMode(_ terminalID: String, mode: String) async throws {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        if mode == "terminal" {
            // Host `setSessionMode("terminal")` resumes/launches the agent CLI when the PTY is at bare shell,
            // so drop any queued client-side launch line to avoid typing the command twice.
            pendingLaunchCommands.removeValue(forKey: terminalID)
        }
        try await TerminalSession.setSessionMode(on: conn, sessionId: terminalID, mode: mode)
    }

    func sendInput(_ text: String, to terminalID: String) throws {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        clearDoneStatus(for: terminalID)
        try TerminalSession.attach(to: terminalID, on: conn).input(text)
    }

    func attachFile(filename: String, mimeType: String, data: Data, to terminalID: String) async throws {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        clearDoneStatus(for: terminalID)
        try await TerminalSession.attach(to: terminalID, on: conn).attachFile(filename: filename, mimeType: mimeType, data: data)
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
        agentStatuses = [:]
        hasHydratedInitialStatusState = false
        clipboardGate.reset()
        connection = nil
        phase = .failed(.lost)
        (remoteDesktop.owner as? RemoteDesktopModel)?.connectionPhaseChanged()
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
        reconnectLoop += 1
        let mine = reconnectLoop
        reconnectTask = Task { [weak self] in
            defer {
                if let self, self.reconnectLoop == mine {
                    self.inReconnectLoop = false
                    self.isReconnecting = false      // succeeded, gave up, or was cancelled: either way it is over
                    self.reconnectAttempt = 0
                }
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
            do { _ = try await conn.request("getSessions", nil, timeout: timing.probeTimeout) } catch { await replace(conn); return }
            for pane in panes {
                guard connection === conn else { return }
                guard let terminal = pane.session else { await bindIfPossible(pane); continue }
                do { _ = try await terminal.catchUp(timeout: timing.probeTimeout) } catch { await replace(conn); return }
            }
        case .failed(.lost), .failed(.unreachable), .failed(.timedOut), .failed(.hostOffline):
            await retry()
        default:
            break
        }
    }

    /// `conn` gave no answer. Handled like a drop, so the screens stay as they are while the new connection is made.
    private func replace(_ conn: HostConnection) async {
        if connection === conn {
            connectionLost()
            conn.close()
        }
        // The drop may have been noticed by itself meanwhile, and the new connection be there.
        guard case .failed = phase else { return }
        await retry()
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
        await refreshTerminals(on: conn, markConnectedBeforeSync: false, deferWorkspaceHistory: false)
    }

    private func refreshTerminals(on conn: HostConnection, markConnectedBeforeSync: Bool, deferWorkspaceHistory: Bool) async {
        guard connection === conn else { return }
        async let sessionsReq = try? TerminalSession.list(on: conn)
        async let workspacesReq = try? TerminalSession.listWorkspaces(on: conn)
        guard let list = (await sessionsReq)?.withoutCompanions else {
            if markConnectedBeforeSync && connection === conn && conn.state == .admitted {
                phase = .connected
                isRetrying = false
                reconnectAttempt = 0
            }
            return
        }
        let ws = await workspacesReq
        guard connection === conn, conn.state == .admitted else { return }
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
        if !deferWorkspaceHistory {
            Task { [weak self] in await self?.refreshAllWorkspaceHistory() }
        }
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
        if let openSid = item.openSessionId, !openSid.isEmpty, liveIDs.contains(openSid) { return true }
        if !item.sessionId.isEmpty {
            for (tid, st) in agentStatuses where liveIDs.contains(tid) {
                if st.conversationId == item.sessionId { return true }
            }
        }
        let itemEngine = RemoteAI.normalizedEngine(from: item.agent) ?? item.agent.lowercased()
        let itemKind = AgentKind.from(agent: item.agent, title: item.title)
        let itemTitle = Self.normalizeHistoryCompareTitle(AgentKind.cleanTitle(item.title, kind: itemKind))
        if itemTitle.count >= 4 {
            for t in terminals {
                guard !Self.isGenericDefaultName(t.name) else { continue }
                let termEngine = RemoteAI.normalizedEngine(from: t.agent)
                    ?? RemoteAI.normalizedEngine(from: agentStatuses[t.id]?.tool)
                    ?? t.agent?.lowercased()
                guard termEngine == nil || termEngine == itemEngine else { continue }
                if let itemCwd = item.cwd, !itemCwd.isEmpty {
                    let tCwd = t.cwd ?? t.workspacePath ?? ""
                    if !tCwd.isEmpty && tCwd != itemCwd && !tCwd.hasPrefix(itemCwd + "/") && !itemCwd.hasPrefix(tCwd + "/") {
                        continue
                    }
                }
                let termTitle = Self.normalizeHistoryCompareTitle(Self.displayTitle(hostName: t.name, oscTitle: nil, agent: t.agent))
                if termTitle == itemTitle
                    || (termTitle.count >= 14 && itemTitle.count >= 14 && (termTitle.hasPrefix(itemTitle) || itemTitle.hasPrefix(termTitle))) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizeHistoryCompareTitle(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "…", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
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
            chosen = String(appLocalized: "Terminal")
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

    func applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: [String]?) {
        guard let idx = terminals.firstIndex(where: { $0.id == sessionId }) else { return }
        if let agent, !agent.isEmpty {
            terminals[idx].agent = agent
        }
        if let agentsUsed {
            terminals[idx].agentsUsed = agentsUsed
        }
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
        try? await startTerminal(name: name, workspaceId: workspaceId, cwd: cwd, agent: agent, launchCommand: launchCommand, claim: claim)
    }

    /// The same, with the reason when the computer did not make it.
    func startTerminal(name: String? = nil, workspaceId: String? = nil, cwd: String? = nil, agent: String? = nil,
                       launchCommand: String? = nil,
                       claim: (agent: String, conversationId: String)? = nil) async throws -> String {
        guard phase == .connected, let conn = connection else { throw RemoteGit.GitError.notConnected }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmed?.isEmpty == false ? trimmed! : "Terminal \(terminals.count + 1)")
        let created = try await TerminalSession.create(on: conn, name: label, cwd: cwd, workspaceId: workspaceId, agent: agent, claim: claim)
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

    /// Deletes the folder that was made for the session's task, and the session with it. When the host refuses, the session goes
    /// on. `losses` is what the person was shown.
    func destroyTerminal(_ item: TerminalSession.Summary, deleting folder: RemoteGit.Worktree, losses: RemoteGit.WorktreeLosses) async throws {
        try await git.removeWorktree(folder.path, of: folder.main, branch: item.git?.branch, agreedTo: losses)
        await destroyTerminal(item.id)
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

    /// Reorders sessions locally (immediately updating Hub & Canvas tab bar) and syncs the order to the host
    /// (`reorderSession`) so connected Mac and mobile devices stay in sync.
    func reorderTerminals(_ orderedIds: [String]) async {
        guard !orderedIds.isEmpty else { return }
        let moving = Set(orderedIds)
        let byID = Dictionary(uniqueKeysWithValues: terminals.map { ($0.id, $0) })
        let rest = terminals.filter { !moving.contains($0.id) }
        let moved = orderedIds.compactMap { byID[$0] }
        let next = rest + moved
        if next != terminals {
            terminals = next
            cachedTerminals = next
            onTerminalsUpdated?(next)
        }
        guard phase == .connected, let conn = connection else { return }
        try? await TerminalSession.reorderSessions(on: conn, orderedIds: orderedIds)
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
            // Created inside the Canvas's active workspace folder, never as a stray terminal outside it.
            let scope = autoCreateScope?()
            guard let created = try? await TerminalSession.create(
                on: conn,
                name: "Terminal \(terminals.count + 1)",
                cwd: scope?.cwd,
                workspaceId: scope?.workspaceId
            ) else { return }
            if let list = try? await TerminalSession.list(on: conn) { terminals = list.withoutCompanions }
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
            // Only terminals the open Canvas shows (its workspace folder, not dismissed) may be handed to an empty pane.
            guard let free = terminals.first(where: { t in
                !panes.contains { $0.terminalID == t.id } && (autoAssignFilter?(t) ?? true)
            }) else { break }
            pane.show(free.id)
        }
    }

    func newTerminal(in pane: TerminalPane, workspaceId: String? = nil, cwd: String? = nil) async {
        guard phase == .connected, let conn = connection else { return }
        let name = "Terminal \(terminals.count + 1)"
        guard let created = try? await TerminalSession.create(on: conn, name: name, cwd: cwd, workspaceId: workspaceId) else { return }
        if let list = try? await TerminalSession.list(on: conn) { terminals = list.withoutCompanions }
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
            pane?.syncHistoryMeta()
            sink?.feed(data)
        }
        session.onReplayData = { [weak sink, weak pane] data in
            pane?.recordOutput(data, isReplay: true)
            pane?.syncHistoryMeta()
            sink?.feedReplay(data)
        }
        session.onHistoryReplay = { [weak sink, weak pane] fullData in
            pane?.syncHistoryMeta()
            sink?.feedHistoryPrepended(fullData)
        }
        session.onReset = { [weak sink, weak pane] in
            pane?.resetOutputCacheForReplay()
            pane?.syncHistoryMeta()
            sink?.reset()
        }
        pane.session = session
        pane.boundSink = sink
        let joinCols = pane.size.cols
        let joinRows = pane.size.rows
        do {
            try await session.join(cols: joinCols, rows: joinRows)
            guard pane.session === session else { return }
            pane.syncHistoryMeta()
            // `joinSession` already applied `(joinCols, joinRows)` on the host — only send a follow-up `resize`
            // if the view actually changed size while join was in flight (avoids spurious SIGWINCH redraw storms!).
            if pane.size.cols != joinCols || pane.size.rows != joinRows {
                try? session.resize(cols: pane.size.cols, rows: pane.size.rows)
            }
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
    /// True whenever the host daemon still holds older scrollback preceding what this pane currently displays.
    private(set) var hasMoreHistory: Bool = false
    /// True while fetching an older scrollback chunk via `requestHistory`.
    private(set) var isLoadingOlderHistory: Bool = false
    private(set) var historyTotalBytes: Int = 0
    private(set) var historyHaveBytes: Int = 0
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
    /// True when this pane's host session is already connected and ready to stream live replay immediately.
    var isHostConnected: Bool { host?.phase == .connected }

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
        hasMoreHistory = false
        isLoadingOlderHistory = false
        historyTotalBytes = 0
        historyHaveBytes = 0
        recentOutput.removeAll(keepingCapacity: false)
        self.terminalID = terminalID
        onTerminalChanged?(terminalID)
    }

    fileprivate func syncHistoryMeta() {
        let nextTotal = session?.historyTotalBytes ?? 0
        let nextHave = session?.historyHaveBytes ?? 0
        let nextMore = session?.hasMoreHistory ?? false
        if historyTotalBytes != nextTotal { historyTotalBytes = nextTotal }
        if historyHaveBytes != nextHave { historyHaveBytes = nextHave }
        if hasMoreHistory != nextMore { hasMoreHistory = nextMore }
    }

    /// Requests all remaining older scrollback from the host PTY daemon and prepends it into the terminal.
    @discardableResult
    func loadOlderHistory() async -> Bool {
        guard !isLoadingOlderHistory, let s = session, s.hasMoreHistory else { return false }
        isLoadingOlderHistory = true
        defer {
            isLoadingOlderHistory = false
            syncHistoryMeta()
        }
        do {
            let loaded = try await s.requestOlderHistory(loadAll: true)
            syncHistoryMeta()
            return loaded
        } catch {
            return false
        }
    }

    /// Fetches the structured full AI conversation transcript (or ANSI-stripped PTY log) for this pane.
    func fetchTranscript(maxItems: Int = 400) async throws -> TerminalSession.SessionTranscript {
        if let s = session {
            return try await s.fetchTranscript(maxItems: maxItems)
        }
        guard let host, host.phase == .connected, let tid = terminalID, let conn = host.liveConnection else {
            throw HostError.notAdmitted
        }
        return try await TerminalSession.attach(to: tid, on: conn).fetchTranscript(maxItems: maxItems)
    }

    /// The terminal view is on screen and knows its size: start receiving output into it.
    func bind(sink: TerminalSink, cols: Int, rows: Int) async {
        await host?.bind(self, sink: sink, cols: cols, rows: rows)
    }

    func sendInput(_ data: Data) {
        // The host takes text. A terminal sends UTF-8; an invalid byte (rare legacy mouse reports) becomes U+FFFD.
        host?.clearDoneStatus(for: terminalID)
        try? session?.input(String(decoding: data, as: UTF8.self))
    }

    /// Uploads a photo or file directly into the running terminal / agent CLI via `clipboard-attach`.
    func attachFile(filename: String, mimeType: String, data: Data) async throws {
        host?.clearDoneStatus(for: terminalID)
        if let s = session {
            try await s.attachFile(filename: filename, mimeType: mimeType, data: data)
            return
        }
        guard let host, host.phase == .connected, let tid = terminalID, let conn = host.liveConnection else {
            throw HostError.notAdmitted
        }
        try await TerminalSession.attach(to: tid, on: conn).attachFile(filename: filename, mimeType: mimeType, data: data)
    }

    /// Asks the host to cleanly restart & re-resume the running agent CLI conversation at the current mobile width.
    @discardableResult
    func resumeTUI() -> Bool {
        host?.clearDoneStatus(for: terminalID)
        if let s = session {
            return (try? s.resumeTUI()) != nil
        }
        guard let host, host.phase == .connected, let tid = terminalID, let conn = host.liveConnection else {
            return false
        }
        return (try? TerminalSession.attach(to: tid, on: conn).resumeTUI()) != nil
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
            let agentsUsed: [String]?
            let createdAt: Double?
            let shellLabel: String?
            let git: RemoteGit.Checkout?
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
                      workspacePath: $0.workspacePath, agent: $0.agent,
                      agentsUsed: $0.agentsUsed.isEmpty ? nil : $0.agentsUsed,
                      createdAt: $0.createdAt, shellLabel: $0.shellLabel, git: $0.git)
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
                                        workspacePath: $0.workspacePath, agent: $0.agent,
                                        agentsUsed: $0.agentsUsed ?? [], createdAt: $0.createdAt,
                                        shellLabel: $0.shellLabel, git: $0.git)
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
