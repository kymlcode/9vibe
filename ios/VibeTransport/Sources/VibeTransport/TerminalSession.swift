import Foundation

/// One PTY terminal on the host (shared/protocol.md section 9). The host keeps the PTY alive in its daemon, so a
/// session outlives this object and the connection: after a reconnect, `list` finds it and `join` replays it.
@MainActor
public final class TerminalSession {
    public struct HostWorkspace: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var path: String?
        public var createdAt: Double?

        public init(id: String, name: String, path: String? = nil, createdAt: Double? = nil) {
            self.id = id
            self.name = name
            self.path = path
            self.createdAt = createdAt
        }
    }

    public struct AgentHistoryItem: Equatable, Identifiable, Sendable {
        public var id: String { "\(agent):\(sessionId)" }
        public var agent: String
        public var sessionId: String
        public var title: String
        public var cwd: String?
        public var updatedAt: Double?
        public var resume: String?
        public var isLive: Bool
        public var openSessionId: String?

        public init(agent: String, sessionId: String, title: String, cwd: String? = nil, updatedAt: Double? = nil, resume: String? = nil, isLive: Bool = false, openSessionId: String? = nil) {
            self.agent = agent
            self.sessionId = sessionId
            self.title = title
            self.cwd = cwd
            self.updatedAt = updatedAt
            self.resume = resume
            self.isLive = isLive
            self.openSessionId = openSessionId
        }
    }

    public struct AgentSearchResult: Equatable, Sendable {
        public var sessions: [AgentHistoryItem]
        public var truncated: Bool

        public init(sessions: [AgentHistoryItem], truncated: Bool = false) {
            self.sessions = sessions
            self.truncated = truncated
        }
    }

    /// Live AI agent activity status for a terminal session (`statusState` / `statusChange` / `statusCleared`).
    public struct AgentStatus: Equatable, Sendable {
        public enum State: String, Equatable, Sendable {
            case idle
            case working
            case blocked
            case done
            case sleep
        }

        public var state: State
        public var tool: String?
        public var conversationId: String?
        public var message: String?
        public var since: Double?

        public init(state: State, tool: String? = nil, conversationId: String? = nil, message: String? = nil, since: Double? = nil) {
            self.state = state
            self.tool = tool
            self.conversationId = conversationId
            self.message = message
            self.since = since
        }
    }

    public enum AttachmentError: Error, Equatable, LocalizedError {
        case emptyData
        case tooLarge(maxBytes: Int)
        case hostRefused(String)

        public var errorDescription: String? {
            switch self {
            case .emptyData: "The selected file is empty."
            case .tooLarge(let max): "Attachment exceeds the \(max / (1024 * 1024)) MB limit."
            case .hostRefused(let msg): msg
            }
        }
    }

    /// Runtime capability & version metadata broadcast by the host (`serverInfo`).
    public struct HostServerInfo: Equatable, Sendable {
        public var version: String?
        public var platform: String?
        public var daemonMode: Bool
        public var remoteAvailable: Bool
        public var artifactEnabled: Bool
        public var canSelfUpdate: Bool
        public var updateAvailable: String?
        public var mcpClients: [String]
        /// The host answers offers for a direct connection (`DirectRoute`).
        public var supportsDirect: Bool
        public var supportsPunch: Bool

        public init(
            version: String? = nil,
            platform: String? = nil,
            daemonMode: Bool = false,
            remoteAvailable: Bool = false,
            artifactEnabled: Bool = false,
            canSelfUpdate: Bool = false,
            updateAvailable: String? = nil,
            mcpClients: [String] = [],
            supportsDirect: Bool = false,
            supportsPunch: Bool = false
        ) {
            self.version = version
            self.platform = platform
            self.daemonMode = daemonMode
            self.remoteAvailable = remoteAvailable
            self.artifactEnabled = artifactEnabled
            self.canSelfUpdate = canSelfUpdate
            self.updateAvailable = updateAvailable
            self.mcpClients = mcpClients
            self.supportsDirect = supportsDirect
            self.supportsPunch = supportsPunch
        }

        public var platformLabel: String {
            switch platform?.lowercased() {
            case "darwin": "macOS"
            case "linux": "Linux"
            case "win32": "Windows"
            default: platform ?? "Unknown"
            }
        }
    }

    /// Safety cap for images/files uploaded to the host via `clipboard-attach` (10 MB raw bytes).
    public static let maxAttachmentBytes = 10 * 1024 * 1024

    public struct Summary: Equatable, Sendable {
        public var id: String
        public var name: String
        public var cwd: String?
        public var workspaceId: String?
        public var workspacePath: String?
        public var agent: String?
        public var agentsUsed: [String]
        public var createdAt: Double?
        public var shellLabel: String?
        /// Branch and working folder of `cwd`; nil outside a repository and from a host that does not report it.
        public var git: RemoteGit.Checkout?
        /// The session this one belongs to: a shell shown under that session's conversation, kept out of session lists
        /// and closed together with it (`shared/protocol.md` 9). Nil for an ordinary session.
        public var companionOf: String?

        public init(id: String, name: String, cwd: String? = nil, workspaceId: String? = nil,
                    workspacePath: String? = nil, agent: String? = nil, agentsUsed: [String] = [],
                    createdAt: Double? = nil, shellLabel: String? = nil, git: RemoteGit.Checkout? = nil,
                    companionOf: String? = nil) {
            self.id = id
            self.name = name
            self.cwd = cwd
            self.workspaceId = workspaceId
            self.workspacePath = workspacePath
            self.agent = agent
            self.agentsUsed = agentsUsed
            self.createdAt = createdAt
            self.shellLabel = shellLabel
            self.git = git
            self.companionOf = companionOf
        }

        /// The branch, for a session in a working folder of its own; the others all stand on the project's branch.
        public var ownBranch: String? { git?.worktree == nil ? nil : git?.shortBranch }

        /// The folder that was made for this session's task, and may be deleted with it.
        public var taskFolder: RemoteGit.Worktree? { git?.worktree.flatMap { $0.isTask ? $0 : nil } }
    }

    public struct JoinInfo: Equatable, Sendable {
        public var name: String
        public var cwd: String?
        /// Bytes of scrollback the host holds / the part it replays to us.
        public var total: Int
        public var replaySize: Int
    }

    public struct TranscriptItem: Equatable, Sendable, Identifiable {
        public enum Role: String, Equatable, Sendable {
            case user
            case assistant
            case thinking
            case tool
            case terminal
        }

        public let id: Int
        public let role: Role
        public let title: String?
        public let text: String
        public let detail: String?
        /// Epoch milliseconds timestamp when this item was created/emitted (optional for legacy hosts).
        public let timestamp: Double?
        /// Optional status for tool items ("running", "done", "error").
        public let status: String?
        /// Optional raw JSON input string for structured tools (e.g. TodoWrite, update_plan, ExitPlanMode).
        public let rawInput: String?

        public init(
            id: Int,
            role: Role,
            title: String? = nil,
            text: String,
            detail: String? = nil,
            timestamp: Double? = nil,
            status: String? = nil,
            rawInput: String? = nil
        ) {
            self.id = id
            self.role = role
            self.title = title
            self.text = text
            self.detail = detail
            self.timestamp = timestamp
            self.status = status
            self.rawInput = rawInput
        }
    }

    public struct SessionTranscript: Equatable, Sendable {
        public enum Source: String, Equatable, Sendable {
            case transcript
            case pty
        }

        public let source: Source
        public let agent: String?
        public let agentsUsed: [String]
        public let title: String
        public let totalCount: Int
        public let startIndex: Int
        /// True when the host explicitly sent `startIndex` (supports `beforeIndex` cursor pagination).
        public let hasExplicitStartIndex: Bool
        public let truncated: Bool
        public let items: [TranscriptItem]
        public let model: String?
        public let effort: String?

        public init(
            source: Source,
            agent: String?,
            agentsUsed: [String] = [],
            title: String,
            totalCount: Int,
            startIndex: Int? = nil,
            hasExplicitStartIndex: Bool = false,
            truncated: Bool,
            items: [TranscriptItem],
            model: String? = nil,
            effort: String? = nil
        ) {
            self.source = source
            self.agent = agent
            self.agentsUsed = agentsUsed
            self.title = title
            self.totalCount = totalCount
            self.startIndex = startIndex ?? max(0, totalCount - items.count)
            self.hasExplicitStartIndex = hasExplicitStartIndex
            self.truncated = truncated
            self.items = items
            self.model = model
            self.effort = effort
        }
    }

    public let id: String
    /// Ordered, de-duplicated terminal bytes. Feed them to the terminal view.
    public var onData: ((Data) -> Void)?
    /// Replayed scrollback (old output) after a join. Feed it too, but drop what the terminal answers while it does.
    /// When unset, replayed bytes go to `onData`.
    public var onReplayData: ((Data) -> Void)?
    /// Full mirrored scrollback after an older prefix was fetched via `requestHistory` and prepended.
    /// The terminal view resets, replays this buffer while suppressing query responses, and restores its reading row.
    public var onHistoryReplay: ((Data) -> Void)?
    /// The terminal must be cleared now: scrollback is about to be replayed (every join, and a forced re-join).
    public var onReset: (() -> Void)?

    /// Total scrollback bytes held in the host's PTY daemon for this session.
    public private(set) var historyTotalBytes: Int = 0
    /// Scrollback bytes currently mirrored on this client (tail replay + live output + fetched older prefixes).
    public private(set) var historyHaveBytes: Int = 0
    /// True while a `requestHistory` chunk fetch is in flight.
    public private(set) var isFetchingHistory: Bool = false
    /// True whenever the host daemon still holds older scrollback preceding what this client currently displays.
    public var hasMoreHistory: Bool { historyTotalBytes > historyHaveBytes + 64 }

    private static let maxHistoryMirrorBytes = 16 * 1024 * 1024
    private let connection: HostConnection
    private var sequencer = OutputSequencer()
    private var subscription: HostConnection.Subscription?
    private var joined = false
    private var rejoining = false
    private var joinInFlight = false
    private var joinGeneration = 0
    /// True ONLY while this client's own `join()` is expecting scrollback replay chunks. Once our replay finishes
    /// (or live output resumes), any unsolicited `replay: true` packet broadcast by the host when another device or
    /// tab joins the same session is ignored instead of duplicating 256KB of scrollback into this terminal.
    private var acceptingReplay = false
    private var replayBytesReceived = 0
    private var replayExpectedBytes: Int?
    private var replayWindowTask: Task<Void, Never>?
    /// Coalesced replay buffer accumulated while `joinInFlight` so all 45KB replay slices are fed to the terminal
    /// in a single atomic pass on join ack (zero blank flash while waiting, zero mid-ANSI slice splits, zero 6x redraws).
    private var bufferedReplayData = Data()
    private var bufferedReplayHistoryData = Data()
    private var bufferedReplaySeq: Int?
    /// Live chunks arriving while `joinSession` is in flight are queued and drained AFTER the coalesced replay so
    /// live bytes never land before the replay and duplicate its tail.
    private var queuedLiveDuringJoin: [OutputChunk] = []
    /// Live seq reported during `join()` before a delayed replay chunk arrives; if a late replay stops below this
    /// seq, we immediately pull `(replaySeq + 1)...expectedLiveSeq` so the latest turn is never lost.
    private var expectedLiveSeq: Int?
    /// Raw ANSI byte mirror (bounded to 2 MB) used to splice older daemon prefixes ahead of current output.
    private var historyMirror = Data()
    private var historyHaveAtEmit: Int = 0
    private var historyPrefixParts: (total: Int, chunks: [Int: Data])?
    private var pendingHistoryPrefix: Data?
    private var historyPrefixContinuation: CheckedContinuation<Data?, Never>?
    /// The size of the terminal view as last told to the host; a forced re-join must not shrink it back to 80x24.
    private var lastSize: (cols: Int, rows: Int) = (80, 24)

    init(id: String, connection: HostConnection) {
        self.id = id
        self.connection = connection
    }

    /// True when this session object talks over `connection`.
    public func isBound(to connection: HostConnection) -> Bool {
        self.connection === connection
    }

    // MARK: lifecycle

    public static func list(on connection: HostConnection) async throws -> [Summary] {
        let reply = try await connection.request("getSessions")
        guard let rows = reply as? [[String: Any]] else { throw HostError.badReply("getSessions: \(reply)") }
        return rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let agent: String? = (row["agent"] as? String) ?? (row["agent"] as? [String: Any])?["id"] as? String
            let agentsUsed = (row["agentsUsed"] as? [String]) ?? []
            let wsId = (row["workspaceId"] as? String) ?? (row["groupId"] as? String)
            let created = (row["createdAt"] as? Double) ?? (row["createdAt"] as? Int).map(Double.init)
            return Summary(id: id, name: row["name"] as? String ?? id, cwd: row["cwd"] as? String,
                           workspaceId: wsId, workspacePath: row["workspacePath"] as? String, agent: agent,
                           agentsUsed: agentsUsed, createdAt: created, shellLabel: row["shellLabel"] as? String,
                           git: RemoteGit.checkout(from: row["git"]),
                           companionOf: (row["companionOf"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    public static func listWorkspaces(on connection: HostConnection) async throws -> [HostWorkspace] {
        let reply = try await connection.request("getWorkspaces")
        guard let rows = reply as? [[String: Any]] else { throw HostError.badReply("getWorkspaces: \(reply)") }
        return rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let created = (row["createdAt"] as? Double) ?? (row["createdAt"] as? Int).map(Double.init)
            return HostWorkspace(id: id, name: row["name"] as? String ?? id, path: row["path"] as? String, createdAt: created)
        }
    }

    public static func createWorkspace(on connection: HostConnection, name: String, path: String? = nil) async throws -> HostWorkspace {
        var payload: [String: Any] = ["name": name]
        if let path, !path.isEmpty { payload["path"] = path }
        let reply = try await connection.request("createWorkspace", payload)
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true,
              let ws = (dict["workspace"] as? [String: Any]) ?? (dict["group"] as? [String: Any]),
              let id = ws["id"] as? String else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "createWorkspace failed"
            throw HostError.badReply(err)
        }
        let created = (ws["createdAt"] as? Double) ?? (ws["createdAt"] as? Int).map(Double.init)
        return HostWorkspace(id: id, name: ws["name"] as? String ?? name, path: ws["path"] as? String, createdAt: created)
    }

    public static func renameWorkspace(on connection: HostConnection, id: String, name: String) async throws {
        let reply = try await connection.request("renameWorkspace", ["workspaceId": id, "name": name])
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            throw HostError.badReply("renameWorkspace: \(reply)")
        }
    }

    public static func deleteWorkspace(on connection: HostConnection, id: String) async throws {
        let reply = try await connection.request("deleteWorkspace", ["workspaceId": id])
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            throw HostError.badReply("deleteWorkspace: \(reply)")
        }
    }

    public static func rename(on connection: HostConnection, id: String, name: String,
                              skipConversationSync: Bool = false) async throws {
        var payload: [String: Any] = ["sessionId": id, "name": name]
        if skipConversationSync { payload["skipConversationSync"] = true }
        let reply = try await connection.request("renameSession", payload)
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            throw HostError.badReply("renameSession: \(reply)")
        }
    }

    public static func moveSession(on connection: HostConnection, sessionId: String, workspaceId: String?) async throws {
        let payload: [String: Any] = [
            "sessionId": sessionId,
            "workspaceId": workspaceId ?? NSNull(),
        ]
        let reply = try await connection.request("moveSession", payload)
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            throw HostError.badReply("moveSession: \(reply)")
        }
    }

    /// Persists a new session ordering on the host (`reorderSession`) and broadcasts `sessionsChanged` to all connected clients.
    public static func reorderSessions(on connection: HostConnection, orderedIds: [String]) async throws {
        guard !orderedIds.isEmpty else { return }
        let reply = try await connection.request("reorderSession", ["orderedIds": orderedIds])
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            throw HostError.badReply("reorderSession: \(reply)")
        }
    }

    public static func listAgentSessions(on connection: HostConnection, cwd: String?, limit: Int = 30, fresh: Bool = false) async throws -> [AgentHistoryItem] {
        var payload: [String: Any] = ["limit": limit]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        if fresh { payload["fresh"] = true }
        let reply = try await connection.request("getAgentSessions", payload)
        guard let dict = reply as? [String: Any], let rows = dict["sessions"] as? [[String: Any]] else {
            throw HostError.badReply("getAgentSessions: \(reply)")
        }
        return rows.compactMap(Self.parseAgentHistoryItem)
    }

    /// Global conversation search across every directory's AI CLI transcripts on the host (`searchAgentSessions`).
    public static func searchAgentSessions(on connection: HostConnection, query: String, timeout: TimeInterval = 12) async throws -> AgentSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AgentSearchResult(sessions: [], truncated: false) }
        let reply = try await connection.request("searchAgentSessions", ["query": trimmed], timeout: timeout)
        guard let dict = reply as? [String: Any], let rows = dict["sessions"] as? [[String: Any]] else {
            throw HostError.badReply("searchAgentSessions: \(reply)")
        }
        return AgentSearchResult(
            sessions: rows.compactMap(Self.parseAgentHistoryItem),
            truncated: dict["truncated"] as? Bool == true
        )
    }

    private nonisolated static func parseAgentHistoryItem(_ row: [String: Any]) -> AgentHistoryItem? {
        guard let agent = row["agent"] as? String, let sid = row["sessionId"] as? String else { return nil }
        let updated = (row["updatedAt"] as? Double) ?? (row["updatedAt"] as? Int).map(Double.init)
        let title = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let openSid = (row["openSessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let isLive = (row["live"] as? Bool == true) || (row["isLive"] as? Bool == true) || openSid != nil
        return AgentHistoryItem(
            agent: agent, sessionId: sid,
            title: (title?.isEmpty == false ? title! : sid),
            cwd: row["cwd"] as? String, updatedAt: updated, resume: row["resume"] as? String,
            isLive: isLive,
            openSessionId: openSid
        )
    }

    /// Requests the current full map of agent statuses (`statusState` event reply).
    public static func requestStatusState(on connection: HostConnection) throws {
        try connection.send("getStatusState")
    }

    /// Marks a `done` agent status as seen on the host (`clearStatus` -> resets to `idle`; `working`/`blocked` survive).
    public static func clearStatus(on connection: HostConnection, sessionId: String) throws {
        guard !sessionId.isEmpty else { return }
        try connection.send("clearStatus", sessionId)
    }

    /// Parses a `statusState` map broadcast (`{ [sessionId]: { state?, tool?, conversationId?, message?, since? } }`).
    public nonisolated static func parseStatusState(_ items: [Any]) -> [String: AgentStatus] {
        guard let map = items.first as? [String: Any] else { return [:] }
        var out: [String: AgentStatus] = [:]
        out.reserveCapacity(map.count)
        for (sid, raw) in map {
            guard !sid.isEmpty, let entry = raw as? [String: Any] else { continue }
            out[sid] = parseAgentStatusEntry(entry)
        }
        return out
    }

    /// Parses a single `statusChange` event (`{ sessionId, state, tool?, conversationId?, message?, since? }`).
    public nonisolated static func parseStatusChange(_ items: [Any]) -> (sessionId: String, status: AgentStatus)? {
        guard let dict = items.first as? [String: Any],
              let sid = dict["sessionId"] as? String, !sid.isEmpty else { return nil }
        return (sid, parseAgentStatusEntry(dict))
    }

    /// Parses the host's `serverInfo` event payload.
    public nonisolated static func parseServerInfo(_ items: [Any]) -> HostServerInfo? {
        guard let dict = items.first as? [String: Any] else { return nil }
        let version = (dict["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let platform = (dict["platform"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let update: String? = (dict["updateAvailable"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((dict["updateAvailable"] as? [String: Any])?["latest"] as? String)
        let clients = (dict["mcpClients"] as? [String]) ?? []
        return HostServerInfo(
            version: version,
            platform: platform,
            daemonMode: dict["daemonMode"] as? Bool == true,
            remoteAvailable: dict["remoteAvailable"] as? Bool == true,
            artifactEnabled: dict["artifactEnabled"] as? Bool == true,
            canSelfUpdate: dict["canSelfUpdate"] as? Bool == true,
            updateAvailable: update,
            mcpClients: clients,
            supportsDirect: ((dict["caps"] as? [String: Any])?["direct"] as? Int) == 1,
            supportsPunch: ((dict["caps"] as? [String: Any])?["punch"] as? Int) == 1
        )
    }

    /// Toggles the host's Artifact MCP integration (`setArtifactEnabled`).
    @discardableResult
    public static func setArtifactEnabled(on connection: HostConnection, enabled: Bool) async throws -> Bool {
        let reply = try await connection.request("setArtifactEnabled", ["enabled": enabled])
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            throw HostError.badReply("setArtifactEnabled: \(reply)")
        }
        return dict["enabled"] as? Bool ?? enabled
    }

    /// Requests a graceful host agent restart (running PTY daemon sessions survive).
    public static func requestHostRestart(on connection: HostConnection) throws {
        try connection.send("requestRestart")
    }

    private nonisolated static func parseAgentStatusEntry(_ dict: [String: Any]) -> AgentStatus {
        let rawState = (dict["state"] as? String)?.lowercased() ?? "idle"
        let state = AgentStatus.State(rawValue: rawState) ?? .idle
        let tool = (dict["tool"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let convId = (dict["conversationId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let message = (dict["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let since = (dict["since"] as? Double) ?? (dict["since"] as? Int).map(Double.init)
        return AgentStatus(state: state, tool: tool, conversationId: convId, message: message, since: since)
    }

    public static func claimAgentSession(on connection: HostConnection, sessionId: String, agent: String, conversationId: String) async throws {
        _ = try await connection.request("claimAgentSession", [
            "sessionId": sessionId,
            "agent": agent,
            "conversationId": conversationId,
        ])
    }

    /// Switches a terminal session between structured Chat UI (`"ui"`) and PTY terminal (`"terminal"`) on the host.
    public static func setSessionMode(on connection: HostConnection, sessionId: String, mode: String, timeout: TimeInterval = 12) async throws {
        let reply = try await connection.request("setSessionMode", [
            "sessionId": sessionId,
            "mode": mode,
        ], timeout: timeout)
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "setSessionMode failed"
            throw HostError.badReply(err)
        }
    }

    public static func create(on connection: HostConnection, name: String, cwd: String? = nil,
                              workspaceId: String? = nil, agent: String? = nil,
                              claim: (agent: String, conversationId: String)? = nil,
                              companionOf: String? = nil) async throws -> TerminalSession {
        var payload: [String: Any] = ["name": name]
        if let companionOf { payload["companionOf"] = companionOf }
        if let cwd { payload["cwd"] = cwd }
        if let workspaceId { payload["workspaceId"] = workspaceId }
        if let agent { payload["agent"] = agent }
        if let claim {
            payload["claim"] = ["agent": claim.agent, "conversationId": claim.conversationId]
        }
        let reply = try await connection.request("createSession", payload)
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true, let id = dict["sessionId"] as? String else {
            throw HostError.badReply("createSession: \(reply)")
        }
        return TerminalSession(id: id, connection: connection)
    }

    /// Attach to an existing session (after `list`).
    public static func attach(to id: String, on connection: HostConnection) -> TerminalSession {
        TerminalSession(id: id, connection: connection)
    }

    /// Start receiving output. The host replays the scrollback first (`onReset` fires atomically before the replay),
    /// then live output. Any live output racing the in-flight join is queued and deduplicated against the replay seq.
    @discardableResult
    public func join(cols: Int, rows: Int) async throws -> JoinInfo {
        lastSize = (cols, rows)
        joinGeneration += 1
        let myGen = joinGeneration
        replayWindowTask?.cancel()
        replayWindowTask = nil
        subscription?.cancel()
        sequencer.reset()
        expectedLiveSeq = nil
        joined = false
        joinInFlight = true
        acceptingReplay = true
        replayBytesReceived = 0
        replayExpectedBytes = nil
        bufferedReplayData.removeAll(keepingCapacity: true)
        bufferedReplayHistoryData.removeAll(keepingCapacity: true)
        bufferedReplaySeq = nil
        queuedLiveDuringJoin.removeAll(keepingCapacity: true)
        resetHistoryState()
        // Listen before asking, or the replay that precedes the ack can race past us.
        // Do NOT fire `onReset` yet so any cached cold-start preview remains visible until live replay is ready.
        subscription = connection.on("output") { [weak self] items in self?.handleOutput(items) }
        let reply: Any
        do {
            reply = try await connection.request("joinSession", ["sessionId": id, "cols": cols, "rows": rows])
        } catch {
            if myGen == joinGeneration {
                joinInFlight = false
                acceptingReplay = false
                bufferedReplayData.removeAll(keepingCapacity: false)
                bufferedReplayHistoryData.removeAll(keepingCapacity: false)
                queuedLiveDuringJoin.removeAll(keepingCapacity: false)
            }
            throw error
        }
        guard myGen == joinGeneration else {
            return JoinInfo(name: id, cwd: nil, total: 0, replaySize: 0)
        }
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            joinInFlight = false
            acceptingReplay = false
            bufferedReplayData.removeAll(keepingCapacity: false)
            bufferedReplayHistoryData.removeAll(keepingCapacity: false)
            queuedLiveDuringJoin.removeAll(keepingCapacity: false)
            throw HostError.badReply("joinSession: \(reply)")
        }
        let totalBytes = dict["total"] as? Int ?? 0
        let replaySize = dict["replaySize"] as? Int ?? 0
        replayExpectedBytes = replaySize
        historyTotalBytes = totalBytes
        if replaySize > 0 {
            historyHaveBytes = max(historyHaveBytes, replaySize)
        }
        let liveSeq: Int?
        if let ackSeq = dict["seq"] as? Int {
            liveSeq = ackSeq
        } else {
            liveSeq = try? await livePosition()
        }
        guard myGen == joinGeneration else {
            return JoinInfo(name: id, cwd: nil, total: 0, replaySize: 0)
        }

        // Atomically reset the terminal and deliver the entire coalesced replay in one pass, then drain any live
        // chunks that raced the join (sequencer automatically drops any live seq <= replaySeq to prevent duplicates).
        joinInFlight = false
        onReset?()
        if !bufferedReplayData.isEmpty {
            let combined = bufferedReplayData
            let historyOnly = bufferedReplayHistoryData
            let seqSnap = bufferedReplaySeq
            bufferedReplayData.removeAll(keepingCapacity: false)
            bufferedReplayHistoryData.removeAll(keepingCapacity: false)
            bufferedReplaySeq = nil
            let replayChunk = OutputChunk(seq: seqSnap, data: combined, replay: true)
            let actions = sequencer.accept(replayChunk)
            for action in actions {
                if case .deliverReplay(let bytes) = action {
                    if !historyOnly.isEmpty {
                        appendToHistoryMirror(historyOnly, countTowardHave: false)
                    }
                    if let onReplayData { onReplayData(bytes) } else { onData?(bytes) }
                }
            }
        }
        if !queuedLiveDuringJoin.isEmpty {
            let queued = queuedLiveDuringJoin
            queuedLiveDuringJoin.removeAll(keepingCapacity: false)
            for liveChunk in queued {
                apply(sequencer.accept(liveChunk))
            }
        }

        if replaySize > 0 && replayBytesReceived >= replaySize {
            acceptingReplay = false
        } else {
            // Generous grace window in case replay slices arrive right after the ack (or on legacy hosts / slow
            // relays); the first live chunk after join ack closes this gate once replay has already landed so future
            // replays broadcast for other devices never duplicate scrollback into this terminal.
            replayWindowTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self, self.joinGeneration == myGen else { return }
                self.acceptingReplay = false
            }
        }
        if let seq = liveSeq {
            if let current = sequencer.lastSeq {
                if seq > current {
                    requestGapOrRejoin(from: current + 1, to: seq)
                }
            } else {
                if replaySize > 0 { expectedLiveSeq = seq }
                sequencer.baseline(seq)
            }
        }
        joined = true
        return JoinInfo(name: dict["name"] as? String ?? id, cwd: dict["cwd"] as? String,
                        total: totalBytes, replaySize: replaySize)
    }

    /// Fetches older scrollback from the host daemon, deduplicates any live-output overlap on a clean ANSI
    /// boundary, prepends it to the local mirror, and delivers the complete reassembled stream once via
    /// `onHistoryReplay`. When `loadAll` is `true` (default), pulls every remaining chunk in one action so a
    /// single tap or pull-down loads the entire historical buffer.
    @discardableResult
    public func requestOlderHistory(loadAll: Bool = true, timeout: TimeInterval = 15) async throws -> Bool {
        guard joined, !isFetchingHistory, hasMoreHistory else { return false }
        let myGen = joinGeneration
        isFetchingHistory = true
        defer {
            isFetchingHistory = false
            historyHaveAtEmit = 0
            historyPrefixParts = nil
            pendingHistoryPrefix = nil
            if let cont = historyPrefixContinuation {
                historyPrefixContinuation = nil
                cont.resume(returning: nil)
            }
        }

        let maxChunks = loadAll ? 64 : 1
        var collectedPrefixes: [Data] = []

        for _ in 0..<maxChunks {
            guard myGen == joinGeneration, hasMoreHistory else { break }
            historyHaveAtEmit = historyHaveBytes
            pendingHistoryPrefix = nil
            historyPrefixParts = nil
            if let staleCont = historyPrefixContinuation {
                historyPrefixContinuation = nil
                staleCont.resume(returning: nil)
            }

            let reply: Any
            do {
                reply = try await connection.request(
                    "requestHistory",
                    ["sessionId": id, "have": historyHaveAtEmit],
                    timeout: timeout
                )
            } catch {
                if collectedPrefixes.isEmpty { throw error }
                break
            }
            guard myGen == joinGeneration else { return false }
            guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
                break
            }
            let total = dict["total"] as? Int ?? historyTotalBytes
            let prefixLen = dict["prefixLen"] as? Int ?? 0
            let remaining = dict["remaining"] as? Int ?? 0
            historyTotalBytes = max(historyTotalBytes, total)
            if prefixLen <= 0 {
                historyHaveBytes = historyTotalBytes
                break
            }

            let rawPrefix: Data?
            if let already = pendingHistoryPrefix {
                rawPrefix = already
            } else {
                rawPrefix = await waitForHistoryPrefix(timeout: min(timeout, 5.0))
            }
            guard myGen == joinGeneration else { return false }
            guard let rawPrefix, !rawPrefix.isEmpty else {
                if remaining <= 0 { historyHaveBytes = historyTotalBytes }
                break
            }

            let liveDelta = max(0, historyHaveBytes - historyHaveAtEmit)
            let deduped = Self.dedupeHistoryPrefix(rawPrefix, liveDelta: liveDelta)
            if remaining <= 0 {
                historyHaveBytes = historyTotalBytes
            } else {
                historyHaveBytes = min(historyTotalBytes, historyHaveBytes + max(deduped.count, 1))
            }
            if !deduped.isEmpty {
                collectedPrefixes.append(deduped)
            }
            if remaining <= 0 || !hasMoreHistory || deduped.isEmpty {
                break
            }
        }

        guard myGen == joinGeneration, !collectedPrefixes.isEmpty else { return false }

        let totalPrefixBytes = collectedPrefixes.reduce(0) { $0 + $1.count }
        var combined = Data(capacity: min(Self.maxHistoryMirrorBytes, totalPrefixBytes + historyMirror.count))
        for chunk in collectedPrefixes.reversed() {
            combined.append(chunk)
        }
        combined.append(historyMirror)
        if combined.count > Self.maxHistoryMirrorBytes {
            combined = Data(combined.suffix(Self.maxHistoryMirrorBytes))
        }
        historyMirror = combined
        onHistoryReplay?(historyMirror)
        return true
    }

    /// Reads the complete conversation transcript (AI CLI disk store when available, or full daemon log).
    /// Pass `beforeIndex` to page backwards cleanly all the way to Turn 1 on arbitrarily large conversations.
    public func fetchTranscript(maxItems: Int = 600, beforeIndex: Int? = nil, timeout: TimeInterval = 12) async throws -> SessionTranscript {
        var payload: [String: Any] = ["sessionId": id, "maxItems": maxItems]
        if let beforeIndex, beforeIndex >= 0 {
            payload["beforeIndex"] = beforeIndex
        }
        let reply = try await connection.request(
            "getSessionTranscript",
            payload,
            timeout: timeout
        )
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "getSessionTranscript failed"
            throw HostError.badReply(err)
        }
        let source = SessionTranscript.Source(rawValue: dict["source"] as? String ?? "pty") ?? .pty
        let agent = (dict["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let title = (dict["title"] as? String) ?? id
        let totalCount = dict["totalCount"] as? Int ?? 0
        let truncated = dict["truncated"] as? Bool == true
        let rawItems = dict["items"] as? [[String: Any]] ?? []
        let explicitStart = dict["startIndex"] as? Int
        let startIndex = explicitStart ?? max(0, totalCount - rawItems.count)
        let items: [TranscriptItem] = rawItems.enumerated().compactMap { idx, row in
            let role = TranscriptItem.Role(rawValue: row["role"] as? String ?? "terminal") ?? .terminal
            let text = row["text"] as? String ?? ""
            let itemTitle = (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let detail = (row["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let timestamp = (row["timestamp"] as? NSNumber)?.doubleValue
            let status = (row["status"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let rawInput = (row["rawInput"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if text.isEmpty && itemTitle == nil && detail == nil && rawInput == nil { return nil }
            return TranscriptItem(
                id: startIndex + idx,
                role: role,
                title: itemTitle,
                text: text,
                detail: detail,
                timestamp: timestamp,
                status: status,
                rawInput: rawInput
            )
        }
        let model = (dict["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let effort = (dict["effort"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let agentsUsed = (dict["agentsUsed"] as? [String]) ?? []
        return SessionTranscript(
            source: source,
            agent: agent,
            agentsUsed: agentsUsed,
            title: title,
            totalCount: totalCount,
            startIndex: startIndex,
            hasExplicitStartIndex: explicitStart != nil,
            truncated: truncated,
            items: items,
            model: model,
            effort: effort
        )
    }

    private func resetHistoryState() {
        historyMirror.removeAll(keepingCapacity: true)
        historyTotalBytes = 0
        historyHaveBytes = 0
        isFetchingHistory = false
        historyHaveAtEmit = 0
        historyPrefixParts = nil
        pendingHistoryPrefix = nil
        if let cont = historyPrefixContinuation {
            historyPrefixContinuation = nil
            cont.resume(returning: nil)
        }
    }

    private func waitForHistoryPrefix(timeout: TimeInterval) async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            if let ready = pendingHistoryPrefix {
                cont.resume(returning: ready)
                return
            }
            historyPrefixContinuation = cont
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeout) * 1_000_000_000))
                guard let self, let pending = self.historyPrefixContinuation else { return }
                self.historyPrefixContinuation = nil
                pending.resume(returning: nil)
            }
        }
    }

    /// Trims overlapping tail bytes from an older history prefix on a clean ESC boundary when live output
    /// arrived between `requestHistory` emit and prefix delivery (mirrors `web/.../historyMirror.js`).
    public nonisolated static func dedupeHistoryPrefix(_ prefix: Data, liveDelta: Int) -> Data {
        guard liveDelta > 0 else { return prefix }
        guard liveDelta < prefix.count else { return Data() }
        var keep = prefix.count - liveDelta
        // Avoid cutting mid-ANSI escape sequence near the new end (bounded backward scan of 64 bytes).
        let scanStart = max(0, keep - 64)
        var idx = keep - 1
        while idx >= scanStart {
            let b = prefix[idx]
            if b == 0x1B {
                // If an ESC sits near the cut without a final CSI/OSC terminator before `keep`, trim before ESC.
                let tail = prefix[idx..<keep]
                if tail.count <= 2 || !Self.looksCompleteEscape(tail) {
                    keep = idx
                }
                break
            }
            if b == 0x0A { break }
            idx -= 1
        }
        return keep > 0 ? Data(prefix.prefix(keep)) : Data()
    }

    private nonisolated static func looksCompleteEscape(_ slice: Data) -> Bool {
        guard slice.count >= 2 else { return false }
        let second = slice[slice.startIndex + 1]
        if second == 0x5B { // CSI: ESC [ ... (@..~)
            guard let last = slice.last else { return false }
            return last >= 0x40 && last <= 0x7E
        }
        if second == 0x5D { // OSC: ends with BEL or ST
            if slice.last == 0x07 { return true }
            if slice.count >= 4 {
                let prev = slice[slice.endIndex - 2]
                let last = slice[slice.endIndex - 1]
                return prev == 0x1B && last == 0x5C
            }
            return false
        }
        return true
    }

    public func input(_ text: String) throws { try connection.send("input", ["sessionId": id, "data": text]) }
    public func resize(cols: Int, rows: Int) throws {
        lastSize = (cols, rows)
        try connection.send("resize", ["sessionId": id, "cols": cols, "rows": rows])
    }

    /// Uploads an image or file into the terminal via `clipboard-attach`:
    /// - Images (`image/*`): written on host + placed on host OS clipboard + `Ctrl+V` sent to the CLI (`[Image #N]`).
    /// - Other files: written to host upload dir + path typed into the terminal.
    public func attachFile(filename: String, mimeType: String, data: Data, timeout: TimeInterval = 20) async throws {
        guard !data.isEmpty else { throw AttachmentError.emptyData }
        guard data.count <= Self.maxAttachmentBytes else {
            throw AttachmentError.tooLarge(maxBytes: Self.maxAttachmentBytes)
        }
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmed.isEmpty ? "attachment.bin" : trimmed
        let payload: [String: Any] = [
            "sessionId": id,
            "filename": safeName,
            "type": mimeType.isEmpty ? "application/octet-stream" : mimeType,
            "content": data.base64EncodedString(),
        ]
        let reply = try await connection.request("clipboard-attach", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "Attachment failed"
            throw AttachmentError.hostRefused(err)
        }
    }

    /// Restarts and re-resumes the running agent CLI conversation cleanly at the current terminal width (`session-resume`).
    /// Fixes TUI hard-wrapping after switching between wide desktop and narrow mobile panes.
    public func resumeTUI() throws {
        try connection.send("session-resume", ["sessionId": id])
    }

    /// Cheap check for missed output after the app comes back to the foreground.
    public func livePosition(timeout: TimeInterval = 10) async throws -> Int {
        let reply = try await connection.request("peekSeq", ["sessionId": id], timeout: timeout)
        guard let seq = (reply as? [String: Any])?["seq"] as? Int else { throw HostError.badReply("peekSeq: \(reply)") }
        return seq
    }

    /// Asks the host to verify whether an idle resumed AI CLI session fell behind its external on-disk transcript
    /// (e.g. a new interaction round occurred in an IDE or local terminal) and reload it in place if stale.
    @discardableResult
    public func syncSessionHistory(force: Bool = false, timeout: TimeInterval = 5) async throws -> Bool {
        let reply = try await connection.request("syncSessionHistory", ["sessionId": id, "force": force], timeout: timeout)
        return (reply as? [String: Any])?["reloaded"] as? Bool == true
    }

    /// Call when the app comes back to the foreground or a warm tab becomes visible again. Output produced while
    /// suspended or hidden is patched via `requestGap` (rejoining automatically if the ring overflowed or host restarted).
    @discardableResult
    public func catchUp(timeout: TimeInterval = 10) async throws -> Int {
        let position = try await livePosition(timeout: timeout)
        guard joined else { return 0 }
        if let last = sequencer.lastSeq {
            if position < last {
                // Host sequence counter restarted (e.g. daemon/host reload): perform a clean rejoin to resync full buffer.
                _ = try await join(cols: lastSize.cols, rows: lastSize.rows)
                return max(1, position)
            }
            guard position > last else { return 0 }
            try requestGapOrRejoinThrowing(from: last + 1, to: position)
            return position - last
        } else if position > 0 {
            sequencer.baseline(0)
            try requestGapOrRejoinThrowing(from: 1, to: position)
            return position
        }
        return 0
    }

    /// Stop listening (the PTY keeps running on the host).
    public func detach() {
        joinGeneration += 1
        replayWindowTask?.cancel()
        replayWindowTask = nil
        subscription?.cancel()
        subscription = nil
        joined = false
        joinInFlight = false
        acceptingReplay = false
        expectedLiveSeq = nil
        bufferedReplayData.removeAll(keepingCapacity: false)
        bufferedReplayHistoryData.removeAll(keepingCapacity: false)
        bufferedReplaySeq = nil
        queuedLiveDuringJoin.removeAll(keepingCapacity: false)
        resetHistoryState()
    }

    /// End the session on the host.
    public func destroy() async throws {
        detach()
        _ = try await connection.request("deleteSession", id)
    }

    // MARK: output

    private func handleOutput(_ items: [Any]) {
        guard let dict = items.first as? [String: Any], dict["sessionId"] as? String == id,
              let data = Self.bytes(of: dict) else { return }
        if dict["isHistoryPrefix"] as? Bool == true {
            handleHistoryPrefixPacket(dict, data: data)
            return
        }
        let isReplay = dict["replay"] as? Bool == true
        let isModeRestore = dict["modeRestore"] as? Bool == true
        let chunkSeq = dict["seq"] as? Int
        if joinInFlight {
            if isReplay {
                guard acceptingReplay else { return }
                bufferedReplayData.append(data)
                if !isModeRestore {
                    replayBytesReceived += data.count
                    bufferedReplayHistoryData.append(data)
                }
                if let chunkSeq { bufferedReplaySeq = chunkSeq }
            } else {
                // Hold live output that races joinSession until the coalesced replay is applied on ack.
                queuedLiveDuringJoin.append(OutputChunk(seq: chunkSeq, data: data,
                                                        replay: false, gap: dict["gap"] as? Bool == true,
                                                        fromSeq: dict["fromSeq"] as? Int))
            }
            return
        }
        if isReplay {
            guard acceptingReplay else { return }
            if !isModeRestore {
                replayBytesReceived += data.count
                if let expected = replayExpectedBytes, expected > 0, replayBytesReceived >= expected {
                    acceptingReplay = false
                    replayWindowTask?.cancel()
                    replayWindowTask = nil
                }
            }
        } else if acceptingReplay {
            acceptingReplay = false
            replayWindowTask?.cancel()
            replayWindowTask = nil
        }
        let chunk = OutputChunk(seq: chunkSeq, data: data,
                                replay: isReplay, gap: dict["gap"] as? Bool == true,
                                fromSeq: dict["fromSeq"] as? Int)
        let pendingExpected = chunk.replay ? expectedLiveSeq : nil
        if chunk.replay { expectedLiveSeq = nil }
        apply(sequencer.accept(chunk), recordReplayInMirror: !isModeRestore)
        if chunk.replay, let target = pendingExpected, let replaySeq = chunk.seq, target > replaySeq {
            requestGapOrRejoin(from: replaySeq + 1, to: target)
        }
    }

    private func requestGapOrRejoin(from: Int, to: Int) {
        try? requestGapOrRejoinThrowing(from: from, to: to)
    }

    private func requestGapOrRejoinThrowing(from: Int, to: Int) throws {
        sequencer.noteGapRequested(through: to)
        try connection.requestAsync("requestGap", ["sessionId": id, "fromSeq": from, "toSeq": to], timeout: 5) { [weak self] reply in
            guard let self, let dict = reply as? [String: Any], dict["hit"] as? Bool == false else { return }
            self.triggerRejoin()
        }
    }

    private func triggerRejoin() {
        guard !rejoining else { return }
        rejoining = true
        Task { [weak self] in
            defer { self?.rejoining = false }
            guard let self else { return }
            _ = try? await self.join(cols: self.lastSize.cols, rows: self.lastSize.rows)
        }
    }

    private func handleHistoryPrefixPacket(_ dict: [String: Any], data: Data) {
        // Ignore unsolicited history prefix packets when we did not issue `requestHistory`.
        guard isFetchingHistory else { return }
        let parts = dict["parts"] as? Int ?? 1
        let part = dict["part"] as? Int ?? 0
        if parts > 1 {
            if part == 0 || historyPrefixParts == nil || historyPrefixParts?.total != parts {
                historyPrefixParts = (total: parts, chunks: [:])
            }
            historyPrefixParts?.chunks[part] = data
            guard let acc = historyPrefixParts, acc.chunks.count >= parts else { return }
            historyPrefixParts = nil
            var whole = Data()
            for idx in 0..<parts {
                if let piece = acc.chunks[idx] { whole.append(piece) }
            }
            completeHistoryPrefix(whole)
        } else {
            completeHistoryPrefix(data)
        }
    }

    private func completeHistoryPrefix(_ data: Data) {
        pendingHistoryPrefix = data
        if let cont = historyPrefixContinuation {
            historyPrefixContinuation = nil
            cont.resume(returning: data)
        }
    }

    private func appendToHistoryMirror(_ data: Data, countTowardHave: Bool) {
        guard !data.isEmpty else { return }
        historyMirror.append(data)
        if historyMirror.count > Self.maxHistoryMirrorBytes {
            historyMirror = Data(historyMirror.suffix(Self.maxHistoryMirrorBytes))
        }
        if countTowardHave {
            historyHaveBytes += data.count
            if historyTotalBytes > 0 {
                historyTotalBytes += data.count
            }
        }
    }

    private func apply(_ actions: [OutputSequencer.Action], recordReplayInMirror: Bool = true) {
        for action in actions {
            switch action {
            case .deliver(let data):
                appendToHistoryMirror(data, countTowardHave: true)
                onData?(data)
            case .deliverReplay(let data):
                if recordReplayInMirror {
                    appendToHistoryMirror(data, countTowardHave: false)
                }
                if let onReplayData { onReplayData(data) } else { onData?(data) }
            case .requestGap(let from, let to):
                requestGapOrRejoin(from: from, to: to)
            case .needRejoin:
                triggerRejoin()
            }
        }
    }

    /// `enc:"bin"` arrives as Data, `enc:"b64"` as a base64 String (shared/protocol.md section 2).
    nonisolated static func bytes(of dict: [String: Any]) -> Data? {
        if let d = dict["data"] as? Data { return d }
        if let s = dict["data"] as? String { return Data(base64Encoded: s) ?? Data(s.utf8) }
        return nil
    }
}

public extension Array where Element == TerminalSession.Summary {
    /// The sessions a list shows: everything but companion shells.
    var withoutCompanions: [TerminalSession.Summary] { filter { $0.companionOf == nil } }

    /// Session id to the id of its companion shell (the first, should a host hold several).
    var companionIDs: [String: String] {
        reduce(into: [:]) { map, s in
            if let parent = s.companionOf, map[parent] == nil { map[parent] = s.id }
        }
    }
}
