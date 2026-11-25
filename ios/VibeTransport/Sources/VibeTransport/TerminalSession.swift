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

    public struct Summary: Equatable, Sendable {
        public var id: String
        public var name: String
        public var cwd: String?
        public var workspaceId: String?
        public var workspacePath: String?
        public var agent: String?
        public var createdAt: Double?
        public var shellLabel: String?

        public init(id: String, name: String, cwd: String? = nil, workspaceId: String? = nil,
                    workspacePath: String? = nil, agent: String? = nil, createdAt: Double? = nil,
                    shellLabel: String? = nil) {
            self.id = id
            self.name = name
            self.cwd = cwd
            self.workspaceId = workspaceId
            self.workspacePath = workspacePath
            self.agent = agent
            self.createdAt = createdAt
            self.shellLabel = shellLabel
        }
    }

    public struct JoinInfo: Equatable, Sendable {
        public var name: String
        public var cwd: String?
        /// Bytes of scrollback the host holds / the part it replays to us.
        public var total: Int
        public var replaySize: Int
    }

    public let id: String
    /// Ordered, de-duplicated terminal bytes. Feed them to the terminal view.
    public var onData: ((Data) -> Void)?
    /// Replayed scrollback (old output) after a join. Feed it too, but drop what the terminal answers while it does.
    /// When unset, replayed bytes go to `onData`.
    public var onReplayData: ((Data) -> Void)?
    /// The terminal must be cleared now: scrollback is about to be replayed (every join, and a forced re-join).
    public var onReset: (() -> Void)?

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
    /// Live seq reported during `join()` before a delayed replay chunk arrives; if a late replay stops below this
    /// seq, we immediately pull `(replaySeq + 1)...expectedLiveSeq` so the latest turn is never lost.
    private var expectedLiveSeq: Int?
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
            let wsId = (row["workspaceId"] as? String) ?? (row["groupId"] as? String)
            let created = (row["createdAt"] as? Double) ?? (row["createdAt"] as? Int).map(Double.init)
            return Summary(id: id, name: row["name"] as? String ?? id, cwd: row["cwd"] as? String,
                           workspaceId: wsId, workspacePath: row["workspacePath"] as? String, agent: agent,
                           createdAt: created, shellLabel: row["shellLabel"] as? String)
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

    public static func listAgentSessions(on connection: HostConnection, cwd: String?, limit: Int = 30, fresh: Bool = false) async throws -> [AgentHistoryItem] {
        var payload: [String: Any] = ["limit": limit]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        if fresh { payload["fresh"] = true }
        let reply = try await connection.request("getAgentSessions", payload)
        guard let dict = reply as? [String: Any], let rows = dict["sessions"] as? [[String: Any]] else {
            throw HostError.badReply("getAgentSessions: \(reply)")
        }
        return rows.compactMap { row in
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
    }

    public static func claimAgentSession(on connection: HostConnection, sessionId: String, agent: String, conversationId: String) async throws {
        _ = try await connection.request("claimAgentSession", [
            "sessionId": sessionId,
            "agent": agent,
            "conversationId": conversationId,
        ])
    }

    public static func create(on connection: HostConnection, name: String, cwd: String? = nil,
                              workspaceId: String? = nil, agent: String? = nil,
                              claim: (agent: String, conversationId: String)? = nil) async throws -> TerminalSession {
        var payload: [String: Any] = ["name": name]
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

    /// Start receiving output. The host replays the scrollback first (`onReset` fires before it), then live output.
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
        // Listen before asking, or the replay that follows the ack can race past us.
        subscription = connection.on("output") { [weak self] items in self?.handleOutput(items) }
        onReset?()
        let reply: Any
        do {
            reply = try await connection.request("joinSession", ["sessionId": id, "cols": cols, "rows": rows])
        } catch {
            if myGen == joinGeneration {
                joinInFlight = false
                acceptingReplay = false
            }
            throw error
        }
        guard myGen == joinGeneration else {
            return JoinInfo(name: id, cwd: nil, total: 0, replaySize: 0)
        }
        guard let dict = reply as? [String: Any], dict["success"] as? Bool == true else {
            joinInFlight = false
            acceptingReplay = false
            throw HostError.badReply("joinSession: \(reply)")
        }
        // Daemon replays carry the host's live seq snapshot. If live output already advanced past our replay seq
        // during join, pull the missing tail via requestGap (falling back to rejoin on ring miss) instead of skipping
        // forward and dropping the latest turn!
        let replaySize = dict["replaySize"] as? Int ?? 0
        replayExpectedBytes = replaySize
        let liveSeq: Int?
        if let ackSeq = dict["seq"] as? Int {
            liveSeq = ackSeq
        } else {
            liveSeq = try? await livePosition()
        }
        guard myGen == joinGeneration else {
            return JoinInfo(name: id, cwd: nil, total: 0, replaySize: 0)
        }
        joinInFlight = false
        if replaySize > 0 && replayBytesReceived >= replaySize {
            acceptingReplay = false
        } else {
            // Brief grace window in case replay slices arrive right after the ack (or on hosts that omit replaySize);
            // the first live chunk after join ack also closes this gate immediately so future replays broadcast for
            // other devices never duplicate scrollback into this terminal.
            replayWindowTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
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
                        total: dict["total"] as? Int ?? 0, replaySize: replaySize)
    }

    public func input(_ text: String) throws { try connection.send("input", ["sessionId": id, "data": text]) }
    public func resize(cols: Int, rows: Int) throws {
        lastSize = (cols, rows)
        try connection.send("resize", ["sessionId": id, "cols": cols, "rows": rows])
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
    }

    /// End the session on the host.
    public func destroy() async throws {
        detach()
        _ = try await connection.request("deleteSession", id)
    }

    // MARK: output

    private func handleOutput(_ items: [Any]) {
        guard let dict = items.first as? [String: Any], dict["sessionId"] as? String == id,
              dict["isHistoryPrefix"] as? Bool != true,   // scroll-up history is a separate feature
              let data = Self.bytes(of: dict) else { return }
        let isReplay = dict["replay"] as? Bool == true
        if isReplay {
            guard acceptingReplay else { return }
            replayBytesReceived += data.count
            if !joinInFlight, let expected = replayExpectedBytes, expected > 0, replayBytesReceived >= expected {
                acceptingReplay = false
                replayWindowTask?.cancel()
                replayWindowTask = nil
            }
        } else if !joinInFlight && acceptingReplay {
            acceptingReplay = false
            replayWindowTask?.cancel()
            replayWindowTask = nil
        }
        let chunk = OutputChunk(seq: dict["seq"] as? Int, data: data,
                                replay: isReplay, gap: dict["gap"] as? Bool == true,
                                fromSeq: dict["fromSeq"] as? Int)
        let pendingExpected = chunk.replay ? expectedLiveSeq : nil
        if chunk.replay { expectedLiveSeq = nil }
        apply(sequencer.accept(chunk))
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

    private func apply(_ actions: [OutputSequencer.Action]) {
        for action in actions {
            switch action {
            case .deliver(let data): onData?(data)
            case .deliverReplay(let data): if let onReplayData { onReplayData(data) } else { onData?(data) }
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
