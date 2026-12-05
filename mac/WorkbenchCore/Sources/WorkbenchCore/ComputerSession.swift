import Foundation
import Observation
import VibeProtocol
import VibeTransport

/// One computer as the workbench sees it: connect (and pair the first time), stay connected, and expose its terminals,
/// workspaces and live agent statuses. `HostConnection` / `TerminalSession` speak the protocol; this decides what to do.
///
/// Admission is unchanged: the device proves its key TAIL and waits for the person at the computer, exactly like a phone.
/// For this Mac the app approves its own pending device through the host's loopback API (the person using the workbench
/// IS the person at the computer); that happens in the app, keyed by this install's device id, never here.
@MainActor @Observable
public final class ComputerSession {
    public enum Failure: Error, Equatable, Sendable {
        case noKey
        /// A first pairing the computer refused: the code was wrong or already used.
        case codeRefused
        case rejected(String)
        /// The backend named keys other than the pinned ones. Never retried.
        case hostKeyChanged
        case hostOffline
        case computerGone
        case unreachable
        /// Proven, but nobody allowed this device in time.
        case timedOut
        case lost
        case other(String)
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case connecting
        case awaitingApproval
        case connected
        case failed(Failure)
    }

    public private(set) var profile: ComputerProfile
    public private(set) var phase: Phase = .idle
    public private(set) var terminals: [TerminalSession.Summary] = []
    /// Session id to the id of its companion shell (the terminal under its conversation). Kept out of `terminals`.
    public private(set) var companions: [String: String] = [:]
    @ObservationIgnored private var companionRequests: [String: Task<String, Error>] = [:]
    /// Companions this window just made, kept until a session list has them: a list asked for before the companion
    /// existed must not make the drawer think it is gone (and make another).
    @ObservationIgnored private var recentCompanions: [String: String] = [:]
    public private(set) var workspaces: [TerminalSession.HostWorkspace] = []
    public private(set) var statuses: [String: TerminalSession.AgentStatus] = [:]
    public private(set) var historyByWorkspace: [String: [TerminalSession.AgentHistoryItem]] = [:]
    public private(set) var serverInfo: TerminalSession.HostServerInfo?
    public private(set) var isReconnecting = false

    /// A first pairing finished (the computer handed over its key): save the updated profile.
    @ObservationIgnored public var onProfileChanged: ((ComputerProfile) -> Void)?
    /// The key was proven and the computer is asking its person to allow this device.
    @ObservationIgnored public var onAwaitingApproval: ((ComputerSession) -> Void)?
    /// Let in, with its lists loaded (after every reconnect too).
    @ObservationIgnored public var onConnected: ((ComputerSession) -> Void)?
    /// A live status change after the first snapshot (not fired for the initial hydration).
    @ObservationIgnored public var onStatusTransition: ((_ terminalID: String, _ previous: TerminalSession.AgentStatus.State?, _ next: TerminalSession.AgentStatus) -> Void)?

    /// This Mac only: the key its host uses right now. Asked for when the host refuses the stored one (the key was regenerated).
    @ObservationIgnored public var currentLocalKey: (@MainActor () async -> LocalHostKey?)?

    public let deviceId: String
    /// Waiting for the person at the computer (includes the connect itself).
    public var openTimeout: TimeInterval = 180
    /// How long a dial may go without a word from the computer. Over loopback an answer takes milliseconds; a dial that hits the
    /// port before the host listens hears nothing at all.
    public var silentDialTimeout: TimeInterval
    /// Pauses between automatic reconnects; the last one repeats while the failure is one that can fix itself.
    public var reconnectDelays: [TimeInterval] = [0.3, 1, 2.5, 5, 10, 20]
    /// How long a new shell gets before an agent command is typed into it (zsh discards input before its first prompt).
    public var launchDelay: TimeInterval = 2.0

    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let makeWire: (HostEndpoint) -> WireSocket?
    @ObservationIgnored private let makeBackend: (URL) -> BackendClient
    @ObservationIgnored private let lists: SessionListCache?
    @ObservationIgnored private var savedLists: SessionListCache.Lists?
    @ObservationIgnored private var connection: HostConnection?
    @ObservationIgnored private var subscriptions: [HostConnection.Subscription] = []
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var hydrated = false
    @ObservationIgnored private var lastResolvedURL: URL?

    /// The connection in use right now (replaced on every reconnect: ask again, never keep it).
    public var liveConnection: HostConnection? { connection }
    @ObservationIgnored public private(set) lazy var files = RemoteFiles(connection: { [weak self] in self?.connection })
    @ObservationIgnored public private(set) lazy var git = RemoteGit(connection: { [weak self] in self?.connection })
    @ObservationIgnored public private(set) lazy var quota = RemoteQuota(connection: { [weak self] in self?.connection })
    @ObservationIgnored public private(set) lazy var usage = RemoteUsage(connection: { [weak self] in self?.connection })
    @ObservationIgnored public private(set) lazy var ai = RemoteAI(connection: { [weak self] in self?.connection })
    @ObservationIgnored public private(set) lazy var desktop = RemoteDesktopSession(connection: { [weak self] in self?.connection })

    public init(profile: ComputerProfile, deviceId: String, secrets: SecretStore,
                makeWire: @escaping (HostEndpoint) -> WireSocket? = { _ in nil },
                makeBackend: @escaping (URL) -> BackendClient = { BackendClient(baseURL: $0) },
                lists: SessionListCache? = nil) {
        self.profile = profile
        self.deviceId = deviceId
        self.secrets = secrets
        self.makeWire = makeWire
        self.makeBackend = makeBackend
        self.lists = lists
        silentDialTimeout = profile.kind == .thisMac ? 2 : 8
        if let remembered = lists?.load(for: profile.id) {
            savedLists = remembered
            terminals = remembered.terminals
            workspaces = remembered.workspaces
        }
    }

    public var isConnected: Bool { phase == .connected }

    /// The lists from last time can be shown (not used) while the connection is on its way.
    public var showsRememberedLists: Bool {
        guard !terminals.isEmpty || !workspaces.isEmpty else { return false }
        switch phase {
        case .idle, .connecting, .awaitingApproval: return true
        case .failed: return isReconnecting
        case .connected: return false
        }
    }

    /// What the computer shows when asking to allow this device (same 12 characters the host prints).
    public var deviceCode: String { String(deviceId.prefix(12)) }

    public func rename(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != profile.name else { return }
        profile.name = trimmed
        onProfileChanged?(profile)
    }

    // MARK: connecting

    public func connect() async {
        let mine = attempt + 1
        await connectOnce()
        guard mine == attempt, case .failed = phase else { return }       // not this try's business any more
        scheduleReconnect()
    }

    /// One try. Whoever calls it decides about the next one.
    private func connectOnce() async {
        switch phase {
        case .idle, .failed: break
        case .connecting, .awaitingApproval, .connected: return
        }
        phase = .connecting
        attempt += 1
        let mine = attempt
        let tail: String
        do {
            if let stored = try secrets.get(profile.secretAccount), !stored.isEmpty {
                tail = stored
            } else if let fresh = await renewedLocalTail(insteadOf: nil, attempt: mine) {
                tail = fresh
            } else {
                if mine == attempt { phase = .failed(.noKey) }
                return
            }
        } catch {
            phase = .failed(.other(String(describing: error)))
            return
        }
        var address = profile.serverURL
        if let backend = profile.backendURL {
            switch await resolveAddress(via: backend) {
            case .success(let url):
                address = url
                lastResolvedURL = url
            case .failure(let failure):
                guard mine == attempt else { return }
                if failure == .unreachable, let cached = lastResolvedURL {
                    address = cached                       // backend down: the last verified address may still work
                } else {
                    phase = .failed(failure)
                    return
                }
            }
            guard mine == attempt, phase == .connecting else { return }
        }
        do {
            let conn: HostConnection
            do {
                conn = try await dial(address, tail: tail)
            } catch let refusal as HostError where Self.mayBeAStaleKey(refusal) {
                guard let fresh = await renewedLocalTail(insteadOf: tail, attempt: mine) else { throw refusal }
                conn = try await dial(address, tail: fresh)
            }
            guard connection === conn, mine == attempt else { return }
            await finishConnected(on: conn)
        } catch {
            guard mine == attempt else { return }
            let waiting = phase == .awaitingApproval
            phase = .failed(Self.failure(for: error, waitingForPerson: waiting, pendingCode: profile.pendingTempKey != nil))
        }
    }

    /// A refused key, or silence: after several wrong keys the host holds its refusal back for longer than a dial may stay silent.
    private static func mayBeAStaleKey(_ error: HostError) -> Bool {
        switch error {
        case .rejected(.mismatch), .connectionLost: true
        default: false
        }
    }

    /// This Mac's host is known to answer now: connect at once instead of sitting out a dial or a pause begun before it did.
    public func hostIsUp() async {
        switch phase {
        case .connected, .awaitingApproval: return
        case .idle, .connecting, .failed: await retry()
        }
    }

    /// The host on this Mac refused the stored key: its key was regenerated. Takes over the current one, which only a program on
    /// this Mac can ask for. Nil when there is nothing newer, or when the host is not the one that was pinned (the pins stay).
    private func renewedLocalTail(insteadOf refused: String?, attempt mine: Int) async -> String? {
        guard profile.kind == .thisMac, let currentLocalKey, let key = await currentLocalKey(), mine == attempt else { return nil }
        if let pinned = profile.hostX25519, pinned != key.hostKeys.x25519 { return nil }
        if let pinned = profile.hostEd25519, pinned != key.hostKeys.ed25519 { return nil }
        guard key.tail != refused || profile.pendingTempKey != nil else { return nil }
        do { try secrets.set(key.tail, for: profile.secretAccount) } catch { return nil }
        profile = key.profile(name: profile.name, replacing: profile, loopbackURL: profile.serverURL)
        onProfileChanged?(profile)
        return key.tail
    }

    /// The user leaves this computer (or removes it).
    public func disconnect() {
        attempt += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnecting = false
        tearDown()
        phase = .idle
        terminals = []
        companions = [:]
        recentCompanions = [:]
        workspaces = []
        statuses = [:]
        hydrated = false
    }

    public func retry() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnecting = false
        tearDown()
        phase = .idle
        await connect()
    }

    private func dial(_ address: URL, tail: String) async throws -> HostConnection {
        let endpoint = HostEndpoint.resolved(address: address, backend: profile.backendURL, apiKeyHead: profile.apiKeyHead)
        let credentials = Credentials(apiKeyHead: profile.apiKeyHead, tail: tail, pinnedHostX25519: profile.hostX25519,
                                      tempKey: profile.pendingTempKey)
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity.fresh(deviceId: deviceId, prefix: "mac"),
                                  credentials: credentials, wire: makeWire(endpoint))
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
        let silence = Task { [weak conn, silentDialTimeout] in
            try? await Task.sleep(nanoseconds: UInt64(silentDialTimeout * 1_000_000_000))
            guard !Task.isCancelled, let conn, conn.state == .connecting else { return }
            conn.close()
        }
        defer { silence.cancel() }
        do {
            try await conn.open(timeout: openTimeout)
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
        if let info = conn.lastServerInfo { serverInfo = info }
        hydrated = false
        subscribe(on: conn)
        try? TerminalSession.requestStatusState(on: conn)
        await refreshTerminals()
        guard connection === conn else { return }
        guard conn.state == .admitted else { connectionLost(); return }      // dropped while the lists loaded
        phase = .connected
        isReconnecting = false
        onConnected?(self)
    }

    private func resolveAddress(via backend: URL) async -> Result<URL, Failure> {
        guard let ed = profile.hostEd25519, let x = profile.hostX25519 else { return .failure(.hostKeyChanged) }
        do {
            let resolved = try await makeBackend(backend).resolve(apiKeyHead: profile.apiKeyHead)
            try PairingFlow.confirmPinned(resolved, pinned: HostKeys(ed25519: ed, x25519: x))
            return .success(resolved.tunnelURL)
        } catch let e as BackendError {
            return .failure(Self.failure(for: e))
        } catch {
            return .failure(.hostKeyChanged)
        }
    }

    private func pairingCompleted() {
        guard profile.pendingTempKey != nil else { return }
        profile.pendingTempKey = nil
        onProfileChanged?(profile)
    }

    private func connectionStateChanged(_ state: HostConnection.State, from conn: HostConnection) {
        guard conn === connection else { return }
        switch state {
        case .awaitingHostApproval:
            if phase == .connecting {
                phase = .awaitingApproval
                onAwaitingApproval?(self)
            }
        case .closed:
            if phase == .connected { connectionLost() }
        default:
            break
        }
    }

    private func connectionLost() {
        tearDown()
        statuses = [:]
        hydrated = false
        phase = .failed(.lost)
        scheduleReconnect()
    }

    private func tearDown() {
        for sub in subscriptions { sub.cancel() }
        subscriptions.removeAll()
        let old = connection
        connection = nil
        old?.close()
    }

    private var shouldKeepRetrying: Bool {
        switch phase {
        case .failed(.lost), .failed(.unreachable), .failed(.hostOffline): return true
        default: return false
        }
    }

    /// Tries again after growing pauses while the failure can fix itself. One loop at a time: a new one replaces the old, which
    /// then leaves the state alone.
    private func scheduleReconnect() {
        guard shouldKeepRetrying, !reconnectDelays.isEmpty else { isReconnecting = false; return }
        reconnectTask?.cancel()
        isReconnecting = true
        let delays = reconnectDelays
        reconnectTask = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                let delay = delays[min(index, delays.count - 1)]
                index += 1
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.shouldKeepRetrying else { return }
                self.phase = .idle
                await self.connectOnce()
                guard !Task.isCancelled else { return }
                if self.phase == .connected || !self.shouldKeepRetrying {
                    self.isReconnecting = false
                    return
                }
            }
        }
    }

    public static func failure(for error: Error, waitingForPerson: Bool, pendingCode: Bool) -> Failure {
        guard let host = error as? HostError else { return .other(String(describing: error)) }
        switch host {
        case .rejected(.mismatch) where pendingCode: return .codeRefused
        case .rejected(let reason): return .rejected(String(describing: reason))
        case .timeout: return waitingForPerson ? .timedOut : .unreachable
        case .connectionLost: return .unreachable
        case .notAdmitted, .badReply: return .other(String(describing: host))
        }
    }

    public static func failure(for error: BackendError) -> Failure {
        switch error {
        case .unreachable, .tooManyAttempts: .unreachable
        case .hostOffline, .notReady: .hostOffline
        case .noSession, .invalidCode, .expiredCode: .computerGone
        case .badReply(let text): .other(text)
        }
    }

    // MARK: live state

    private func subscribe(on conn: HostConnection) {
        for sub in subscriptions { sub.cancel() }
        var subs = ["sessionsChanged", "workspacesChanged", "sessionClosed", "session-renamed"].map { event in
            conn.on(event) { [weak self, weak conn] _ in
                guard let self, let conn, self.connection === conn else { return }
                Task { await self.refreshTerminals() }
            }
        }
        subs.append(conn.on("statusState") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn else { return }
            let parsed = TerminalSession.parseStatusState(items)
            let previous = self.statuses
            let notify = self.hydrated
            self.hydrated = true
            if previous != parsed { self.statuses = parsed }
            guard notify else { return }
            for (sid, next) in parsed where previous[sid]?.state != next.state {
                self.onStatusTransition?(sid, previous[sid]?.state, next)
            }
        })
        subs.append(conn.on("statusChange") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn,
                  let (sid, status) = TerminalSession.parseStatusChange(items) else { return }
            self.applyStatusChange(sid, status)
        })
        for event in ["statusCleared", "notificationCleared"] {
            subs.append(conn.on(event) { [weak self, weak conn] items in
                guard let self, let conn, self.connection === conn,
                      let sid = items.first as? String, var cur = self.statuses[sid], cur.state == .done else { return }
                cur.state = .idle
                cur.message = nil
                self.statuses[sid] = cur
            })
        }
        subs.append(conn.on("serverInfo") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn,
                  let info = TerminalSession.parseServerInfo(items), self.serverInfo != info else { return }
            self.serverInfo = info
        })
        subs.append(conn.on("sessionAgentChanged") { [weak self, weak conn] items in
            guard let self, let conn, self.connection === conn else { return }
            if let dict = items.first as? [String: Any],
               let sid = dict["sessionId"] as? String {
                let agent = dict["agent"] as? String
                let used = dict["agentsUsed"] as? [String]
                self.applyLocalAgentUpdate(sessionId: sid, agent: agent, agentsUsed: used)
            }
            Task { await self.refreshTerminals() }
        })
        subscriptions = subs
    }

    public func applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: [String]?) {
        guard let idx = terminals.firstIndex(where: { $0.id == sessionId }) else { return }
        if let agent, !agent.isEmpty {
            terminals[idx].agent = agent
        }
        if let agentsUsed {
            terminals[idx].agentsUsed = agentsUsed
        }
    }

    func applyStatusChange(_ sid: String, _ status: TerminalSession.AgentStatus) {
        let prev = statuses[sid]
        var next = status
        if next.state != .idle {
            if next.tool == nil { next.tool = prev?.tool }
            if next.conversationId == nil { next.conversationId = prev?.conversationId }
        }
        if next.state == .idle && next.tool == nil && next.conversationId == nil {
            if prev != nil { statuses.removeValue(forKey: sid) }
        } else if prev != next {
            statuses[sid] = next
        }
        hydrated = true
        if prev?.state != next.state { onStatusTransition?(sid, prev?.state, next) }
    }

    public func refreshTerminals() async {
        guard let conn = connection else { return }
        async let sessions = try? TerminalSession.list(on: conn)
        async let folders = try? TerminalSession.listWorkspaces(on: conn)
        let (list, ws) = await (sessions, folders)
        guard connection === conn else { return }
        if let list {
            let shown = list.withoutCompanions
            if shown != terminals { terminals = shown }
            let (pairs, pending) = Self.mergeCompanions(list: list, recent: recentCompanions)
            recentCompanions = pending
            if pairs != companions { companions = pairs }
        }
        if let ws, ws != workspaces { workspaces = ws }
        let current = SessionListCache.Lists(terminals: terminals, workspaces: workspaces)
        guard current != savedLists else { return }
        savedLists = current
        lists?.save(current, for: profile.id)
    }

    public func status(for terminalID: String?) -> TerminalSession.AgentStatus? {
        terminalID.flatMap { statuses[$0] }
    }

    public func summary(for terminalID: String?) -> TerminalSession.Summary? {
        terminals.first { $0.id == terminalID }
    }

    public var rows: [SessionRow] {
        terminals.map { SessionRow(computerID: profile.id, summary: $0, status: statuses[$0.id]) }
    }

    // MARK: actions

    private func requireConnection() throws -> HostConnection {
        guard phase == .connected, let conn = connection else { throw HostError.notAdmitted }
        return conn
    }

    /// Starts a terminal (and an agent in it). When `preferStructuredUI` is true for a supported AI engine,
    /// creates a structured Chat UI session (`<engine>-ui`) instead of typing a TUI launch command into a raw PTY.
    @discardableResult
    public func createTerminal(
        name: String,
        cwd: String? = nil,
        workspaceId: String? = nil,
        agent: AgentKind? = nil,
        preferStructuredUI: Bool = false
    ) async throws -> String {
        let conn = try requireConnection()
        let useStructured = preferStructuredUI && agent.map { RemoteAI.supportedEngines.contains($0.id) } == true
        let agentId: String? = agent.flatMap { kind in
            if kind == .shell { return nil }
            return useStructured ? "\(kind.id)-ui" : kind.id
        }
        let created = try await TerminalSession.create(on: conn, name: name, cwd: cwd, workspaceId: workspaceId, agent: agentId)
        await refreshTerminals()
        if !useStructured, let command = agent?.command {
            let id = created.id
            let delay = launchDelay
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                try? self?.sendInput(command + "\r", to: id)
            }
        }
        return created.id
    }

    /// Switches a session between structured Chat UI (`"ui"`) and PTY terminal (`"terminal"`).
    public func setSessionMode(_ terminalID: String, mode: String) async throws {
        let conn = try requireConnection()
        try await TerminalSession.setSessionMode(on: conn, sessionId: terminalID, mode: mode)
        await refreshTerminals()
    }

    public func closeTerminal(_ terminalID: String) async throws {
        let conn = try requireConnection()
        try await TerminalSession.attach(to: terminalID, on: conn).destroy()
        await refreshTerminals()
    }

    public func renameTerminal(_ terminalID: String, to name: String) async throws {
        let conn = try requireConnection()
        try await TerminalSession.rename(on: conn, id: terminalID, name: name)
        await refreshTerminals()
    }

    /// Text typed into the terminal (an agent prompt plus "\r", or a single keystroke). No join needed.
    public func sendInput(_ text: String, to terminalID: String) throws {
        let conn = try requireConnection()
        try TerminalSession.attach(to: terminalID, on: conn).input(text)
        if var cur = statuses[terminalID], cur.state == .done {
            cur.state = .idle
            statuses[terminalID] = cur
            try? TerminalSession.clearStatus(on: conn, sessionId: terminalID)
        }
    }

    /// Marks a finished turn as seen (done -> idle) here and on the host.
    public func markSeen(_ terminalID: String) {
        guard var cur = statuses[terminalID], cur.state == .done else { return }
        cur.state = .idle
        cur.message = nil
        statuses[terminalID] = cur
        if let conn = connection, phase == .connected { try? TerminalSession.clearStatus(on: conn, sessionId: terminalID) }
    }

    public func transcript(for terminalID: String, maxItems: Int = 600, beforeIndex: Int? = nil) async throws -> TerminalSession.SessionTranscript {
        let conn = try requireConnection()
        return try await TerminalSession.attach(to: terminalID, on: conn).fetchTranscript(maxItems: maxItems, beforeIndex: beforeIndex)
    }

    /// A session object for a terminal view to join (it owns the join; detach it when the view goes away).
    /// The shell under a session's conversation: made in the session's folder the first time it is asked for, then the
    /// same one every time (the host keeps it, hides it from lists, and closes it with the session).
    public func companionTerminal(for terminalID: String) async throws -> String {
        if let id = companions[terminalID] { return id }
        if let pending = companionRequests[terminalID] { return try await pending.value }
        let conn = try requireConnection()
        let parent = summary(for: terminalID)
        let request = Task { @MainActor () throws -> String in
            let created = try await TerminalSession.create(on: conn, name: "Terminal", cwd: parent?.cwd,
                                                           workspaceId: parent?.workspaceId, companionOf: terminalID)
            return created.id
        }
        companionRequests[terminalID] = request
        defer { companionRequests[terminalID] = nil }
        let id = try await request.value
        recentCompanions[terminalID] = id
        companions[terminalID] = id
        await refreshTerminals()
        // A host older than companions makes an ordinary terminal and lists it as one: take it away again and say so,
        // instead of making a new one each time the list comes back without it.
        if terminals.contains(where: { $0.id == id }) {
            companions[terminalID] = nil
            recentCompanions[terminalID] = nil
            try? await closeTerminal(id)
            throw CompanionTerminalError.hostTooOld
        }
        return id
    }

    public enum CompanionTerminalError: Error, Equatable {
        /// That computer's host does not know companion terminals yet.
        case hostTooOld
    }

    /// The companions a fresh list shows, plus the ones just made that the list does not have yet (it may have been
    /// asked for before they existed). A recent one leaves `recent` once a list has its id, as companion or not.
    nonisolated static func mergeCompanions(list: [TerminalSession.Summary], recent: [String: String])
        -> (companions: [String: String], recent: [String: String]) {
        var pairs = list.companionIDs
        var pending = recent
        let ids = Set(list.map(\.id))
        for (parent, id) in recent {
            if ids.contains(id) { pending[parent] = nil } else if pairs[parent] == nil { pairs[parent] = id }
        }
        return (pairs, pending)
    }

    public func makeTerminalSession(_ terminalID: String) -> TerminalSession? {
        guard phase == .connected, let conn = connection else { return nil }
        return TerminalSession.attach(to: terminalID, on: conn)
    }

    public func createWorkspace(name: String, path: String?) async throws {
        let conn = try requireConnection()
        _ = try await TerminalSession.createWorkspace(on: conn, name: name, path: path)
        await refreshTerminals()
    }

    public func renameWorkspace(_ id: String, to name: String) async throws {
        let conn = try requireConnection()
        try await TerminalSession.renameWorkspace(on: conn, id: id, name: name)
        await refreshTerminals()
    }

    public func deleteWorkspace(_ id: String) async throws {
        let conn = try requireConnection()
        try await TerminalSession.deleteWorkspace(on: conn, id: id)
        await refreshTerminals()
    }

    public func moveTerminal(_ terminalID: String, toWorkspace workspaceId: String?) async throws {
        let conn = try requireConnection()
        try await TerminalSession.moveSession(on: conn, sessionId: terminalID, workspaceId: workspaceId)
        await refreshTerminals()
    }

    /// Reorders sessions locally for instant UI feedback and persists the order to the host (`reorderSession`) so all connected devices sync.
    public func reorderTerminals(_ orderedIds: [String]) async throws {
        guard !orderedIds.isEmpty else { return }
        let moving = Set(orderedIds)
        let byID = Dictionary(uniqueKeysWithValues: terminals.map { ($0.id, $0) })
        let rest = terminals.filter { !moving.contains($0.id) }
        let moved = orderedIds.compactMap { byID[$0] }
        terminals = rest + moved
        let conn = try requireConnection()
        try await TerminalSession.reorderSessions(on: conn, orderedIds: orderedIds)
        await refreshTerminals()
    }

    /// Uploads an image or file into a running terminal session via host `clipboard-attach`.
    public func attachFile(filename: String, mimeType: String, data: Data, to terminalID: String) async throws {
        let conn = try requireConnection()
        try await TerminalSession.attach(to: terminalID, on: conn).attachFile(filename: filename, mimeType: mimeType, data: data)
    }

    public func closeTerminals(_ terminalIDs: [String]) async {
        for id in terminalIDs {
            try? await closeTerminal(id)
        }
    }

    public func refreshHistory(forWorkspaceKey key: String, cwd: String?) async {
        guard let items = try? await agentHistory(cwd: cwd, fresh: true) else { return }
        historyByWorkspace[key] = items
    }

    /// Returns true when a history entry is already open as a live session window in a workspace on this computer.
    public func isHistoryItemOpen(_ item: TerminalSession.AgentHistoryItem) -> Bool {
        let liveIDs = Set(terminals.map(\.id))
        if let openSid = item.openSessionId, !openSid.isEmpty {
            if liveIDs.contains(openSid) { return true }
        }
        if !item.sessionId.isEmpty {
            for (tid, st) in statuses where liveIDs.contains(tid) {
                if st.conversationId == item.sessionId { return true }
            }
        }
        let itemEngine = RemoteAI.normalizedEngine(from: item.agent) ?? item.agent.lowercased()
        let itemTitle = Self.normalizedHistoryTitle(AgentKind.cleanTitle(item.title, agent: AgentKind.resolve(item.agent)))
        if itemTitle.count >= 4 {
            for t in terminals {
                let termEngine = RemoteAI.normalizedEngine(from: t.agent)
                    ?? RemoteAI.normalizedEngine(from: statuses[t.id]?.tool)
                    ?? t.agent?.lowercased()
                guard termEngine == nil || termEngine == itemEngine else { continue }
                if let itemCwd = item.cwd, !itemCwd.isEmpty {
                    let tCwd = t.cwd ?? t.workspacePath ?? ""
                    if !tCwd.isEmpty && tCwd != itemCwd && !tCwd.hasPrefix(itemCwd + "/") && !itemCwd.hasPrefix(tCwd + "/") {
                        continue
                    }
                }
                let termTitle = Self.normalizedHistoryTitle(AgentKind.cleanTitle(t.name, agent: AgentKind.resolve(t.agent)))
                guard !Self.isGenericTerminalTitle(termTitle) else { continue }
                if termTitle == itemTitle
                    || (termTitle.count >= 14 && itemTitle.count >= 14 && (termTitle.hasPrefix(itemTitle) || itemTitle.hasPrefix(termTitle))) {
                    return true
                }
            }
        }
        return false
    }

    /// History items for `key` excluding any conversation already open in a workspace window.
    public func visibleHistory(forWorkspaceKey key: String) -> [TerminalSession.AgentHistoryItem] {
        let items = historyByWorkspace[key] ?? []
        guard !items.isEmpty else { return [] }
        return items.filter { !isHistoryItemOpen($0) }
    }

    private static func normalizedHistoryTitle(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "…", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func isGenericTerminalTitle(_ norm: String) -> Bool {
        if norm.isEmpty { return true }
        let generic: Set<String> = [
            "claude", "claude code", "codex", "antigravity", "opencode", "cursor",
            "grok", "gemini", "gemini cli", "kimi", "kimi code", "omp", "pi",
            "devin", "hermes", "terminal", "shell", "zsh", "bash", "fish"
        ]
        if generic.contains(norm) { return true }
        if norm.range(of: #"^(term|terminal|session)\s*\d*$"#, options: .regularExpression) != nil { return true }
        return false
    }

    public var activityCounts: (working: Int, blocked: Int, done: Int) {
        var working = 0, blocked = 0, done = 0
        for row in rows {
            switch row.section {
            case .working: working += 1
            case .needsInput: blocked += 1
            case .done: done += 1
            case .idle: break
            }
        }
        return (working, blocked, done)
    }

    public func agentHistory(cwd: String?, fresh: Bool = false) async throws -> [TerminalSession.AgentHistoryItem] {
        let conn = try requireConnection()
        return try await TerminalSession.listAgentSessions(on: conn, cwd: cwd, limit: 40, fresh: fresh)
    }

    /// Resumes a past agent conversation in a new session. When `preferStructuredUI` is true for a supported AI engine,
    /// creates a `<engine>-ui` session directly so `ConversationView` attaches in <150ms without a 2.0s PTY launch delay.
    @discardableResult
    public func resume(
        _ item: TerminalSession.AgentHistoryItem,
        workspaceId: String? = nil,
        cwd: String? = nil,
        preferStructuredUI: Bool = false
    ) async throws -> String {
        if let open = item.openSessionId, terminals.contains(where: { $0.id == open }) { return open }
        let conn = try requireConnection()
        let engine = RemoteAI.normalizedEngine(from: item.agent)
        let useStructured = preferStructuredUI && engine.map { RemoteAI.supportedEngines.contains($0) } == true
        let agentId = useStructured ? "\(engine!)-ui" : item.agent
        let created = try await TerminalSession.create(
            on: conn,
            name: item.title,
            cwd: item.cwd ?? cwd,
            workspaceId: workspaceId,
            agent: agentId,
            claim: (agentId, item.sessionId)
        )
        await refreshTerminals()
        if !useStructured, let line = item.resume, !line.isEmpty {
            let id = created.id
            let delay = launchDelay
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                try? self?.sendInput(line + "\r", to: id)
            }
        }
        return created.id
    }
}
