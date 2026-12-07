import Foundation

/// Structured AI chat session client speaking the host's `ai:*` protocol (`host/features/ai/aiSocket.js`):
/// - `ai:models`: fetch real live CLI model catalog & active default for any engine without spawning a turn.
/// - `ai:create`: attach to / start a structured AI session (Claude stream-json, Codex app-server, Antigravity stream-json, etc.).
/// - `ai:options`: switch model, reasoning effort, or permission mode immediately without sending a chat prompt.
/// - `ai:prompt`: send prompts, slash commands, skills, and staged base64 attachments cleanly.
/// - `ai:stop`: interrupt the running turn immediately.
/// - `ai:event`: real-time streaming deltas, thinking, tool calls, tool results, permissions, and turn completion.
@MainActor
public final class RemoteAI {
    public struct ModelOption: Equatable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let short: String
        public let desc: String
        public let provider: String?
        public let efforts: [String]
        public let defaultEffort: String
        public let contextWindow: Int

        public init(
            id: String,
            label: String,
            short: String = "",
            desc: String = "",
            provider: String? = nil,
            efforts: [String] = [],
            defaultEffort: String = "",
            contextWindow: Int = 0
        ) {
            self.id = id
            self.label = label
            self.short = short.isEmpty ? label : short
            self.desc = desc
            self.provider = provider
            self.efforts = efforts
            self.defaultEffort = defaultEffort
            self.contextWindow = contextWindow
        }
    }

    public struct ModelsCatalog: Equatable, Sendable {
        public let engine: String
        public let modelOptions: [ModelOption]
        public let defaultModel: String
        public let defaultEffort: String
        public let sessionModel: String
        public let sessionEffort: String

        public init(
            engine: String,
            modelOptions: [ModelOption],
            defaultModel: String,
            defaultEffort: String,
            sessionModel: String = "",
            sessionEffort: String = ""
        ) {
            self.engine = engine
            self.modelOptions = modelOptions
            self.defaultModel = defaultModel
            self.defaultEffort = defaultEffort
            self.sessionModel = sessionModel
            self.sessionEffort = sessionEffort
        }
    }

    public struct ProviderCatalog: Equatable, Identifiable, Sendable {
        public var id: String { engine }
        public let engine: String
        public let label: String
        public let short: String
        public let installed: Bool
        public let available: Bool
        public let status: String
        public let authStatus: String
        public let authLabel: String
        public let unavailableReason: String?
        public let version: String?
        public let checkedAt: Double?
        public let defaultModel: String
        public let defaultEffort: String
        public let modelOptions: [ModelOption]

        public init(
            engine: String,
            label: String,
            short: String = "",
            installed: Bool = true,
            available: Bool = true,
            status: String = "ready",
            authStatus: String = "unknown",
            authLabel: String = "",
            unavailableReason: String? = nil,
            version: String? = nil,
            checkedAt: Double? = nil,
            defaultModel: String = "",
            defaultEffort: String = "",
            modelOptions: [ModelOption] = []
        ) {
            self.engine = engine
            self.label = label
            self.short = short.isEmpty ? label : short
            self.installed = installed
            self.available = available
            self.status = status
            self.authStatus = authStatus
            self.authLabel = authLabel
            self.unavailableReason = unavailableReason
            self.version = version
            self.checkedAt = checkedAt
            self.defaultModel = defaultModel
            self.defaultEffort = defaultEffort
            self.modelOptions = modelOptions
        }
    }

    public struct FavoriteModel: Equatable, Hashable, Codable, Sendable {
        public let engine: String
        public let model: String

        public var compositeKey: String {
            "\(engine.lowercased())::\(model.lowercased())"
        }

        public init(engine: String, model: String) {
            let normEng = RemoteAI.normalizedEngine(from: engine)
                ?? engine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanModel = model.components(separatedBy: "\t").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? model
            if normEng == "antigravity" {
                self.engine = normEng
                self.model = RemoteAI.normalizeLegacyModelSelection(engine: normEng, model: cleanModel, effort: "").model
            } else {
                self.engine = normEng
                self.model = cleanModel
            }
        }
    }

    public struct AllModelsCatalog: Equatable, Sendable {
        public let activeEngine: String
        public let activeModel: String
        public let activeEffort: String
        public let agentsUsed: [String]
        public let favoriteModels: [FavoriteModel]
        public let providers: [ProviderCatalog]

        public init(
            activeEngine: String = "",
            activeModel: String = "",
            activeEffort: String = "",
            agentsUsed: [String] = [],
            favoriteModels: [FavoriteModel] = [],
            providers: [ProviderCatalog] = []
        ) {
            self.activeEngine = activeEngine
            self.activeModel = activeModel
            self.activeEffort = activeEffort
            self.agentsUsed = agentsUsed
            self.favoriteModels = favoriteModels
            self.providers = providers
        }
    }

    public struct Attachment: Sendable {
        public let filename: String
        public let mimeType: String
        public let data: Data

        public init(filename: String, mimeType: String, data: Data) {
            self.filename = filename
            self.mimeType = mimeType
            self.data = data
        }

        func toWire() -> [String: Any] {
            [
                "filename": filename,
                "type": mimeType,
                "content": data.base64EncodedString(),
            ]
        }
    }

    public struct PermissionRequest: Equatable, Sendable {
        public let requestId: String
        public let tool: String
        public let summary: String
    }

    public struct WireEvent: @unchecked Sendable {
        public let sessionId: String
        public let event: String
        public let data: [String: Any]
        public let seq: Int?
        public let epoch: Int?
        public let timestamp: Double?

        public init(
            sessionId: String,
            event: String,
            data: [String: Any],
            seq: Int? = nil,
            epoch: Int? = nil,
            timestamp: Double? = nil
        ) {
            self.sessionId = sessionId
            self.event = event
            self.data = data
            self.seq = seq
            self.epoch = epoch
            self.timestamp = timestamp
        }
    }

    public struct CreateResult: @unchecked Sendable {
        public let sessionId: String
        public let engine: String
        public let cwd: String?
        public let model: String
        public let effort: String
        public let permissionMode: String?
        public let isTurnRunning: Bool
        public let elapsedMs: Double
        public let lastTurnMs: Double?
        public let modelOptions: [ModelOption]
        public let events: [WireEvent]
        public let hasMore: Bool
        public let fromSeq: Int
        /// Which generation of the host's log the events' numbers belong to. A later one is larger.
        public let epoch: Int?
        public let activePermission: PermissionRequest?
        public let agentsUsed: [String]
        public let switched: Bool
        public let lazy: Bool
        public let hasPendingHandoff: Bool
    }

    public struct HistoryChunk: @unchecked Sendable {
        public let events: [WireEvent]
        public let hasMore: Bool

        public init(events: [WireEvent], hasMore: Bool) {
            self.events = events
            self.hasMore = hasMore
        }
    }

    public struct RewindSupport: Equatable, Sendable {
        public let conversation: Bool
        public let files: Bool
        public let how: String

        public init(conversation: Bool, files: Bool, how: String = "") {
            self.conversation = conversation
            self.files = files
            self.how = how
        }
    }

    public struct RewindPoint: Equatable, Sendable {
        public let messageId: String
        public let preview: String
        public let hasFileCheckpoint: Bool

        public init(messageId: String, preview: String = "", hasFileCheckpoint: Bool = false) {
            self.messageId = messageId
            self.preview = preview
            self.hasFileCheckpoint = hasFileCheckpoint
        }
    }

    public struct RewindApplyResult: Equatable, Sendable {
        public let prefillText: String
        public let filesRestored: Bool
        public let support: RewindSupport
        public let remainingTurns: Int?

        public init(
            prefillText: String,
            filesRestored: Bool,
            support: RewindSupport,
            remainingTurns: Int? = nil
        ) {
            self.prefillText = prefillText
            self.filesRestored = filesRestored
            self.support = support
            self.remainingTurns = remainingTurns
        }
    }

    public enum AIError: Error, LocalizedError, Equatable {
        case notConnected
        case hostRefused(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: AppText.string("Not connected to the computer.")
            case .hostRefused(let msg): msg
            }
        }
    }

    /// Engines supported by the host's structured AI chat protocol (`host/features/terminal/sessionMode.js`).
    public nonisolated static let supportedEngines: Set<String> = [
        "claude", "codex", "antigravity", "opencode", "omp", "pi", "devin", "hermes"
    ]

    public nonisolated static func normalizedEngine(from agent: String?) -> String? {
        guard let raw = agent?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let stripped = raw.hasSuffix("-ui") ? String(raw.dropLast(3)) : raw
        if stripped == "agy" { return "antigravity" }
        if stripped == "claude-code" || stripped == "claudecode" { return "claude" }
        return supportedEngines.contains(stripped) ? stripped : nil
    }

    private let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    public func models(
        engine: String,
        sessionId: String? = nil,
        cwd: String? = nil,
        force: Bool = false,
        timeout: TimeInterval = 15
    ) async throws -> ModelsCatalog {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = ["engine": engine, "force": force]
        if let sessionId, !sessionId.isEmpty { payload["sessionId"] = sessionId }
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        let reply = try await conn.request("ai:models", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:models failed"
            throw AIError.hostRefused(err)
        }
        let options = Self.parseModelOptions(dict["modelOptions"])
        return ModelsCatalog(
            engine: (dict["engine"] as? String) ?? engine,
            modelOptions: options,
            defaultModel: (dict["defaultModel"] as? String) ?? "",
            defaultEffort: (dict["defaultEffort"] as? String) ?? "",
            sessionModel: (dict["sessionModel"] as? String) ?? "",
            sessionEffort: (dict["sessionEffort"] as? String) ?? ""
        )
    }

    /// Fetch all locally installed & configured AI providers and their model catalogs (`ai:allModels`).
    public func allModels(
        sessionId: String? = nil,
        cwd: String? = nil,
        force: Bool = false,
        timeout: TimeInterval = 20
    ) async throws -> AllModelsCatalog {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = ["force": force]
        if let sessionId, !sessionId.isEmpty { payload["sessionId"] = sessionId }
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        let reply = try await conn.request("ai:allModels", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:allModels failed"
            throw AIError.hostRefused(err)
        }
        let providers = Self.parseProviderCatalogs(dict["providers"])
        let favorites = Self.parseFavoriteModels(dict["favoriteModels"])
        return AllModelsCatalog(
            activeEngine: (dict["activeEngine"] as? String) ?? "",
            activeModel: (dict["activeModel"] as? String) ?? "",
            activeEffort: (dict["activeEffort"] as? String) ?? "",
            agentsUsed: (dict["agentsUsed"] as? [String]) ?? [],
            favoriteModels: favorites,
            providers: providers
        )
    }

    /// Persist & broadcast a model favorite toggle (`ai:favorites`) across Mac and iOS devices.
    @discardableResult
    public func setFavoriteModel(
        engine: String,
        model: String,
        favorite: Bool,
        timeout: TimeInterval = 10
    ) async throws -> [FavoriteModel] {
        guard let conn = connection() else { throw AIError.notConnected }
        let norm = FavoriteModel(engine: engine, model: model)
        let payload: [String: Any] = [
            "engine": norm.engine,
            "model": norm.model,
            "favorite": favorite,
        ]
        let reply = try await conn.request("ai:favorites", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:favorites failed"
            throw AIError.hostRefused(err)
        }
        return Self.parseFavoriteModels(dict["favoriteModels"])
    }

    /// Seamlessly switch a session window to a different locally configured AI provider & model (`ai:switchProvider`).
    public func switchProvider(
        sessionId: String,
        engine: String,
        model: String? = nil,
        effort: String? = nil,
        cwd: String? = nil,
        timeout: TimeInterval = 25
    ) async throws -> CreateResult {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = [
            "sessionId": sessionId,
            "engine": engine,
        ]
        if let model, !model.isEmpty { payload["model"] = model }
        if let effort, !effort.isEmpty { payload["effort"] = effort }
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        let reply = try await conn.request("ai:switchProvider", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:switchProvider failed"
            throw AIError.hostRefused(err)
        }
        return Self.parseCreateResult(dict, fallbackSessionId: sessionId, fallbackEngine: engine)
    }

    private nonisolated static func parseCreateResult(
        _ dict: [String: Any],
        fallbackSessionId: String,
        fallbackEngine: String
    ) -> CreateResult {
        let sessionObj = (dict["session"] as? [String: Any]) ?? [:]
        let modelOptions = Self.parseModelOptions(dict["modelOptions"])
        let rawEvents = (sessionObj["events"] as? [[String: Any]]) ?? []
        let epoch = RemoteFiles.int(sessionObj["epoch"])
        let events = Self.parseWireEvents(rawEvents, sessionId: fallbackSessionId, epoch: epoch)
        let hasMore = sessionObj["hasMore"] as? Bool == true
        let fromSeq = RemoteFiles.int(sessionObj["fromSeq"]) ?? events.first?.seq ?? 0
        let activePerm = Self.parsePermission(sessionObj["activePermission"])
        let agentsUsed = (dict["agentsUsed"] as? [String])
            ?? (sessionObj["agentsUsed"] as? [String])
            ?? []
        let resolvedModel = (sessionObj["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (dict["model"] as? String)
            ?? ""
        let resolvedEffort = (sessionObj["effort"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (dict["effort"] as? String)
            ?? ""
        return CreateResult(
            sessionId: (dict["sessionId"] as? String) ?? fallbackSessionId,
            engine: (dict["engine"] as? String) ?? fallbackEngine,
            cwd: dict["cwd"] as? String,
            model: resolvedModel,
            effort: resolvedEffort,
            permissionMode: sessionObj["permissionMode"] as? String,
            isTurnRunning: sessionObj["isTurnRunning"] as? Bool == true,
            elapsedMs: (sessionObj["elapsedMs"] as? NSNumber)?.doubleValue ?? 0,
            lastTurnMs: (sessionObj["lastTurnMs"] as? NSNumber)?.doubleValue,
            modelOptions: modelOptions,
            events: events,
            hasMore: hasMore,
            fromSeq: fromSeq,
            epoch: epoch,
            activePermission: activePerm,
            agentsUsed: agentsUsed,
            switched: dict["switched"] as? Bool == true,
            lazy: dict["lazy"] as? Bool == true,
            hasPendingHandoff: dict["hasPendingHandoff"] as? Bool == true
        )
    }

    public func create(
        sessionId: String,
        engine: String,
        cwd: String? = nil,
        options: [String: Any] = [:],
        timeout: TimeInterval = 25
    ) async throws -> CreateResult {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = [
            "sessionId": sessionId,
            "engine": engine,
            "options": options,
        ]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        let reply = try await conn.request("ai:create", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:create failed"
            throw AIError.hostRefused(err)
        }
        return Self.parseCreateResult(dict, fallbackSessionId: sessionId, fallbackEngine: engine)
    }

    /// Fetches older structured AI events preceding `before` seq (`aiHistory` / `ai:history`).
    public func history(
        sessionId: String,
        before: Int,
        maxBytes: Int = 96 * 1024,
        timeout: TimeInterval = 15
    ) async throws -> HistoryChunk {
        guard let conn = connection() else { throw AIError.notConnected }
        guard before > 1 else { return HistoryChunk(events: [], hasMore: false) }
        let payload: [String: Any] = [
            "sessionId": sessionId,
            "before": before,
            "maxBytes": maxBytes,
        ]
        let reply = try await conn.request("aiHistory", payload, timeout: timeout)
        guard let dict = reply as? [String: Any],
              (dict["success"] as? Bool == true || dict["ok"] as? Bool == true) else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "aiHistory failed"
            throw AIError.hostRefused(err)
        }
        let rawEvents = (dict["events"] as? [[String: Any]]) ?? []
        let epoch = RemoteFiles.int(dict["epoch"])
        let events = Self.parseWireEvents(rawEvents, sessionId: sessionId, epoch: epoch)
        let hasMore = dict["hasMore"] as? Bool == true
        return HistoryChunk(events: events, hasMore: hasMore)
    }

    private nonisolated static func parseWireEvents(
        _ rawEvents: [[String: Any]],
        sessionId: String,
        epoch: Int?
    ) -> [WireEvent] {
        rawEvents.compactMap { row in
            guard let ev = row["event"] as? String else { return nil }
            let evData = (row["data"] as? [String: Any]) ?? [:]
            let ts = (row["timestamp"] as? NSNumber)?.doubleValue
                ?? (evData["timestamp"] as? NSNumber)?.doubleValue
            return WireEvent(
                sessionId: sessionId,
                event: ev,
                data: evData,
                seq: RemoteFiles.int(row["seq"]),
                epoch: epoch,
                timestamp: ts
            )
        }
    }

    @discardableResult
    public func sendPrompt(
        sessionId: String,
        message: String,
        cwd: String? = nil,
        attachments: [Attachment] = [],
        engine: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        timeout: TimeInterval = 35
    ) async throws -> Bool {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = [
            "sessionId": sessionId,
            "message": message,
        ]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        if let engine, !engine.isEmpty { payload["engine"] = engine }
        if let model, !model.isEmpty { payload["model"] = model }
        if let effort, !effort.isEmpty { payload["effort"] = effort }
        if !attachments.isEmpty {
            payload["attachments"] = attachments.map { $0.toWire() }
        }
        let reply = try await conn.request("ai:prompt", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:prompt failed"
            throw AIError.hostRefused(err)
        }
        return dict["queued"] as? Bool == true
    }

    public func setOptions(
        sessionId: String,
        engine: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        mode: String? = nil,
        timeout: TimeInterval = 12
    ) async throws {
        guard let conn = connection() else { throw AIError.notConnected }
        var opts: [String: Any] = [:]
        if let model, !model.isEmpty { opts["model"] = model }
        if let effort { opts["effort"] = effort }
        if let mode, !mode.isEmpty { opts["mode"] = mode }
        guard !opts.isEmpty else { return }
        var payload: [String: Any] = ["sessionId": sessionId, "options": opts]
        if let engine, !engine.isEmpty { payload["engine"] = engine }
        let reply = try await conn.request("ai:options", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:options failed"
            throw AIError.hostRefused(err)
        }
    }

    public func stop(sessionId: String, timeout: TimeInterval = 8) async throws {
        guard let conn = connection() else { throw AIError.notConnected }
        let reply = try await conn.request("ai:stop", ["sessionId": sessionId], timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:stop failed"
            throw AIError.hostRefused(err)
        }
    }

    public func resolvePermission(
        sessionId: String,
        requestId: String,
        behavior: String,
        message: String? = nil,
        timeout: TimeInterval = 10
    ) async throws {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = [
            "sessionId": sessionId,
            "requestId": requestId,
            "behavior": behavior,
        ]
        if let message { payload["message"] = message }
        let reply = try await conn.request("ai:permission", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:permission failed"
            throw AIError.hostRefused(err)
        }
    }

    public func rewindList(
        sessionId: String,
        timeout: TimeInterval = 12
    ) async throws -> (support: RewindSupport, points: [RewindPoint]) {
        guard let conn = connection() else { throw AIError.notConnected }
        let reply = try await conn.request("ai:rewind", [
            "sessionId": sessionId,
            "action": "list",
        ], timeout: timeout)
        guard let dict = reply as? [String: Any] else {
            throw AIError.hostRefused("ai:rewind list failed")
        }
        let support = Self.parseRewindSupport(dict["support"])
        let rawPoints = (dict["points"] as? [[String: Any]]) ?? []
        let points: [RewindPoint] = rawPoints.compactMap { row in
            let mid = (row["messageId"] as? String) ?? (row["id"] as? String) ?? ""
            guard !mid.isEmpty else { return nil }
            let preview = (row["preview"] as? String) ?? (row["text"] as? String) ?? ""
            let hasFiles = row["hasFileCheckpoint"] as? Bool ?? support.files
            return RewindPoint(messageId: mid, preview: preview, hasFileCheckpoint: hasFiles)
        }
        return (support, points)
    }

    public func rewindApply(
        sessionId: String,
        index: Int,
        messageId: String? = nil,
        expectedText: String? = nil,
        files: Bool,
        timeout: TimeInterval = 25
    ) async throws -> RewindApplyResult {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = [
            "sessionId": sessionId,
            "action": "apply",
            "index": index,
            "files": files,
        ]
        if let messageId, !messageId.isEmpty {
            payload["messageId"] = messageId
        }
        if let expectedText, !expectedText.isEmpty {
            payload["expectedText"] = expectedText
        }
        let reply = try await conn.request("ai:rewind", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "Could not rewind this turn."
            throw AIError.hostRefused(err)
        }
        let support = Self.parseRewindSupport(dict["support"])
        let prefill = (dict["prefillText"] as? String) ?? ""
        let filesRestored = (dict["filesRestored"] as? Bool) ?? (files && support.files)
        let remainingTurns = RemoteFiles.int(dict["remainingTurns"])
        return RewindApplyResult(
            prefillText: prefill,
            filesRestored: filesRestored,
            support: support,
            remainingTurns: remainingTurns
        )
    }

    public func doctor(engine: String, cwd: String?, timeout: TimeInterval = 30) async throws -> String {
        guard let conn = connection() else { throw AIError.notConnected }
        var payload: [String: Any] = ["engine": engine]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        let reply = try await conn.request("ai:doctor", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            let err = (reply as? [String: Any])?["error"] as? String ?? "ai:doctor failed"
            throw AIError.hostRefused(err)
        }
        return (dict["output"] as? String) ?? ""
    }

    public func subscribe(onEvent: @escaping @MainActor (WireEvent) -> Void) -> HostConnection.Subscription? {
        guard let conn = connection() else { return nil }
        return conn.on("ai:event") { items in
            guard let dict = items.first as? [String: Any],
                  let sid = dict["sessionId"] as? String,
                  let ev = dict["event"] as? String else { return }
            let data = (dict["data"] as? [String: Any]) ?? [:]
            let ts = (dict["timestamp"] as? NSNumber)?.doubleValue
                ?? (data["timestamp"] as? NSNumber)?.doubleValue
            onEvent(WireEvent(
                sessionId: sid,
                event: ev,
                data: data,
                seq: RemoteFiles.int(dict["seq"]),
                epoch: RemoteFiles.int(dict["epoch"]),
                timestamp: ts
            ))
        }
    }

    public func subscribeProvidersUpdated(onUpdate: @escaping @MainActor ([ProviderCatalog]) -> Void) -> HostConnection.Subscription? {
        guard let conn = connection() else { return nil }
        return conn.on("ai:providersUpdated") { items in
            guard let dict = items.first as? [String: Any] else { return }
            let providers = Self.parseProviderCatalogs(dict["providers"])
            guard !providers.isEmpty else { return }
            onUpdate(providers)
        }
    }

    public func subscribeFavoritesUpdated(onUpdate: @escaping @MainActor ([FavoriteModel]) -> Void) -> HostConnection.Subscription? {
        guard let conn = connection() else { return nil }
        return conn.on("ai:favoritesUpdated") { items in
            guard let dict = items.first as? [String: Any] else { return }
            onUpdate(Self.parseFavoriteModels(dict["favoriteModels"]))
        }
    }

    public nonisolated static func parseFavoriteModels(_ raw: Any?) -> [FavoriteModel] {
        guard let rows = raw as? [[String: Any]] else { return [] }
        var out: [FavoriteModel] = []
        var seen = Set<String>()
        for row in rows {
            guard let eng = (row["engine"] as? String) ?? (row["provider"] as? String),
                  let mod = (row["model"] as? String) ?? (row["id"] as? String),
                  !eng.isEmpty, !mod.isEmpty else { continue }
            let item = FavoriteModel(engine: eng, model: mod)
            guard !item.engine.isEmpty, !item.model.isEmpty else { continue }
            if seen.insert(item.compositeKey).inserted {
                out.append(item)
            }
        }
        return out
    }

    public nonisolated static func parseProviderCatalogs(_ raw: Any?) -> [ProviderCatalog] {
        guard let rawProviders = raw as? [[String: Any]] else { return [] }
        return rawProviders.compactMap { row in
            guard let engine = row["engine"] as? String, !engine.isEmpty else { return nil }
            let label = (row["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? engine.capitalized
            let short = (row["short"] as? String) ?? label
            let installed = (row["installed"] as? Bool) ?? true
            let status = (row["status"] as? String) ?? (installed ? "ready" : "error")
            let authStatus = (row["authStatus"] as? String) ?? "unknown"
            let authLabel = (row["authLabel"] as? String) ?? ""
            let available = (row["available"] as? Bool) ?? (installed && status != "error" && authStatus != "unauthenticated")
            let message = (row["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let unavailableReason: String? = available ? nil : (message?.isEmpty == false ? message : AppText.string("\(label) is currently unavailable."))
            let version = (row["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let checkedAt = (row["checkedAt"] as? NSNumber)?.doubleValue
            let defaultModel = (row["defaultModel"] as? String) ?? ""
            let defaultEffort = (row["defaultEffort"] as? String) ?? ""
            let options = Self.parseModelOptions(row["modelOptions"])
            return ProviderCatalog(
                engine: engine,
                label: label,
                short: short,
                installed: installed,
                available: available,
                status: status,
                authStatus: authStatus,
                authLabel: authLabel,
                unavailableReason: unavailableReason,
                version: version,
                checkedAt: checkedAt,
                defaultModel: defaultModel,
                defaultEffort: defaultEffort,
                modelOptions: options
            )
        }
    }

    public nonisolated static func parseRewindSupport(_ raw: Any?) -> RewindSupport {
        guard let dict = raw as? [String: Any] else {
            return RewindSupport(conversation: false, files: false, how: "")
        }
        return RewindSupport(
            conversation: dict["conversation"] as? Bool == true,
            files: dict["files"] as? Bool == true,
            how: (dict["how"] as? String) ?? ""
        )
    }

    public nonisolated static func parseModelOptions(_ raw: Any?) -> [ModelOption] {
        guard let rows = raw as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let label = (row["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            let short = (row["short"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? label
            let desc = (row["desc"] as? String) ?? ""
            let provider = (row["provider"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let efforts = (row["efforts"] as? [String]) ?? []
            let defaultEffort = (row["defaultEffort"] as? String) ?? ""
            let ctx = RemoteFiles.int(row["contextWindow"]) ?? 0
            return ModelOption(
                id: id,
                label: label,
                short: short,
                desc: desc,
                provider: provider,
                efforts: efforts,
                defaultEffort: defaultEffort,
                contextWindow: ctx
            )
        }
    }

    public nonisolated static func parsePermission(_ raw: Any?) -> PermissionRequest? {
        guard let dict = raw as? [String: Any] else { return nil }
        let reqId: String
        if let s = dict["requestId"] as? String, !s.isEmpty {
            reqId = s
        } else if let n = dict["requestId"] as? NSNumber {
            reqId = n.stringValue
        } else {
            return nil
        }
        let tool = (dict["tool"] as? String) ?? (dict["toolName"] as? String) ?? "Tool"
        let input = dict["input"] as? [String: Any] ?? [:]
        let detail = (input["command"] as? String)
            ?? (input["file_path"] as? String)
            ?? (input["path"] as? String)
            ?? ""
        let summary = detail.isEmpty ? "Allow \(tool)?" : "\(tool): \(detail)"
        return PermissionRequest(requestId: reqId, tool: tool, summary: summary)
    }

    /// Orders provider entries so the currently selected provider ALWAYS appears first,
    /// followed by other available providers (preserving relative order), and unavailable
    /// providers at the end so unauthenticated CLIs never push usable models off-screen.
    public nonisolated static func prioritizeProviders<T>(
        _ items: [T],
        activeEngine: String,
        engineOf: (T) -> String,
        isAvailable: (T) -> Bool
    ) -> [T] {
        let normActive = normalizedEngine(from: activeEngine) ?? activeEngine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.enumerated().sorted { lhs, rhs in
            let lEng = normalizedEngine(from: engineOf(lhs.element)) ?? engineOf(lhs.element).lowercased()
            let rEng = normalizedEngine(from: engineOf(rhs.element)) ?? engineOf(rhs.element).lowercased()
            let lActive = !normActive.isEmpty && lEng == normActive
            let rActive = !normActive.isEmpty && rEng == normActive
            if lActive != rActive { return lActive }
            let lAvail = isAvailable(lhs.element)
            let rAvail = isAvailable(rhs.element)
            if lAvail != rAvail { return lAvail }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Floats the currently selected model to index 0 within the active provider's model list
    /// while preserving the relative order of all other models.
    public nonisolated static func prioritizeSelectedModel<T>(
        _ models: [T],
        selectedModelID: String?,
        idOf: (T) -> String
    ) -> [T] {
        guard let rawSelected = selectedModelID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawSelected.isEmpty else {
            return models
        }
        return models.enumerated().sorted { lhs, rhs in
            let lSel = idOf(lhs.element).caseInsensitiveCompare(rawSelected) == .orderedSame
            let rSel = idOf(rhs.element).caseInsensitiveCompare(rawSelected) == .orderedSame
            if lSel != rSel { return lSel }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// T3 Code `ModelPickerContent` provider-tab ordering: favorited models ALWAYS float to
    /// the top (preserving relative order), followed by the remaining models in catalog order.
    public nonisolated static func prioritizeModelsWithFavorites<T>(
        _ models: [T],
        isFavorite: (T) -> Bool
    ) -> [T] {
        models.enumerated().sorted { lhs, rhs in
            let lFav = isFavorite(lhs.element)
            let rFav = isFavorite(rhs.element)
            if lFav != rFav { return lFav }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Splits legacy tier-suffixed Antigravity IDs (`gemini-4-neon-low`) into `(baseModel, effort)`
    /// so base model and thinking level stay cleanly separated across host & clients.
    public nonisolated static func normalizeLegacyModelSelection(
        engine: String,
        model: String,
        effort: String
    ) -> (model: String, effort: String) {
        let cleanModel = model.components(separatedBy: "\t").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? model
        let cleanEffort = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normEng = normalizedEngine(from: engine) ?? engine.lowercased()
        guard normEng == "antigravity" else { return (cleanModel, cleanEffort) }
        for suffix in ["-xhigh", "-medium", "-high", "-low", "-max"] {
            if cleanModel.lowercased().hasSuffix(suffix) {
                let base = String(cleanModel.dropLast(suffix.count))
                let tier = String(suffix.dropFirst())
                return (base, cleanEffort.isEmpty ? tier : cleanEffort)
            }
        }
        return (cleanModel, cleanEffort)
    }

    /// T3 Code `modelShortName.ts`: strips redundant leading family prefixes (`Gemini `, `Claude `, `GPT-`, `GPT `)
    /// for compact display in the composer trigger and the right-hand Thinking Level column header (`4 Neon`, `Opus 5.5`).
    public nonisolated static func shortModelName(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        for prefix in ["Gemini ", "Claude ", "GPT-", "GPT "] {
            if trimmed.count > prefix.count && trimmed.lowercased().hasPrefix(prefix.lowercased()) {
                let stripped = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty { return stripped }
            }
        }
        return trimmed
    }

    /// T3 Code right-column header label for the active provider's reasoning/thinking selector.
    public nonisolated static func effortColumnTitle(for engine: String) -> String {
        switch (normalizedEngine(from: engine) ?? engine.lowercased()) {
        case "antigravity": return "Thinking Level"
        case "codex", "claude": return "Reasoning"
        case "pi", "omp": return "Thinking"
        default: return "Effort"
        }
    }

    /// T3 Code human-readable label for a reasoning/thinking level (`Extra` for Antigravity `xhigh`, `Extra High` for Codex/Claude).
    public nonisolated static func effortDisplayLabel(_ effort: String, for engine: String = "") -> String {
        let low = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normEng = normalizedEngine(from: engine) ?? engine.lowercased()
        switch low {
        case "none": return "None"
        case "minimal": return "Minimal"
        case "low": return "Low"
        case "medium": return "Medium"
        case "high": return "High"
        case "xhigh", "extra", "extra_high":
            return normEng == "antigravity" ? "Extra" : "Extra High"
        case "max": return "Max"
        case "ultra": return "Ultra"
        default: return low.isEmpty ? "" : low.capitalized
        }
    }
}
