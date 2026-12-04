import Foundation
import Observation
import VibeTransport

/// One session shown as a conversation in the center pane.
///
/// Supports TWO unified modes seamlessly:
/// 1. **Structured AI mode (`ai:*` protocol)** — real-time streaming deltas/thinking/tool calls via `ai:create` + `ai:event`,
///    silent immediate model/effort/permission switching via `ai:options` (NEVER sending `/model` as a chat prompt!),
///    structured prompts + base64 attachments + slash commands via `ai:prompt`, and instant interrupt via `ai:stop`.
/// 2. **PTY fallback mode** — reads structured transcript or PTY output via `getSessionTranscript`, automatically promotes
///    supported AI agents into structured UI mode (`setSessionMode("ui")`) on model switch or prompt send, and executes
///    commands + instant Ctrl-C interrupt cleanly for plain shell sessions.
@MainActor @Observable
public final class ConversationModel {
    public enum Load: Equatable { case idle, loading, loaded, failed(String) }

    public let computerID: UUID
    public let terminalID: String
    public private(set) var items: [TerminalSession.TranscriptItem] = []
    public private(set) var timelineEntries: [TimelineEntry] = []
    /// Latest extracted task/todo checklist for the T3 Code Task Progress Panel.
    public private(set) var taskSteps: [TaskProgressStep] = []
    /// Epoch timestamp when the currently active turn started (drives live `Working for Xm Ys` timer).
    public private(set) var turnStartedAt: Date?
    public private(set) var lastTurnDurationSeconds: TimeInterval?
    /// Rewind capability cached from host `ai:rewind` (`list`).
    public private(set) var rewindSupport: RemoteAI.RewindSupport?
    public private(set) var isReverting = false
    public private(set) var source: TerminalSession.SessionTranscript.Source?
    public private(set) var transcriptAgent: String?
    public private(set) var totalCount = 0
    public private(set) var truncated = false
    /// True whenever older conversation turns exist on the host that can be loaded via `loadEarlierHistory()`.
    public private(set) var hasMoreHistory = false
    public private(set) var isLoadingEarlier = false
    public private(set) var historyLoadError: String?
    public private(set) var load: Load = .idle
    /// Prompts sent from here that the transcript has not shown yet (rendered greyed at the end).
    public private(set) var pendingPrompts: [String] = []
    public private(set) var lastUpdated: Date?

    // Live structured AI protocol state (`host/features/ai/aiSocket.js`)
    public private(set) var isStructuredAI = false
    public private(set) var isTurnRunning = false
    public private(set) var activeModel: String = ""
    public private(set) var activeEffort: String = ""
    public private(set) var permissionMode: String?
    public private(set) var modelOptions: [RemoteAI.ModelOption] = []
    /// All locally installed & configured providers returned by host `ai:allModels` (for seamless cross-provider switching).
    public private(set) var availableProviders: [RemoteAI.ProviderCatalog] = []
    /// Host-synced favorite models (cached locally in UserDefaults for 0ms startup and broadcast across Mac & iOS).
    public private(set) var favoriteModels: [RemoteAI.FavoriteModel] = ConversationModel.loadCachedFavorites()
    /// Ordered unique list of provider engines that actually sent turns in this session (drives stacked model logos).
    public private(set) var agentsUsed: [String] = []
    public private(set) var activeEngineOverride: String?
    public private(set) var activePermission: RemoteAI.PermissionRequest?
    public private(set) var lastError: String?
    /// Incremented after a provider switch / full timeline swap so views can clamp scroll bounds cleanly.
    public private(set) var layoutResetNonce: Int = 0

    @ObservationIgnored private weak var session: ComputerSession?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var aiSub: HostConnection.Subscription?
    @ObservationIgnored private var providersSub: HostConnection.Subscription?
    @ObservationIgnored private var favoritesSub: HostConnection.Subscription?
    @ObservationIgnored private var ptyOutputSub: HostConnection.Subscription?
    @ObservationIgnored private var ptyDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var attachingAI = false
    @ObservationIgnored private var switchingProvider = false
    @ObservationIgnored private var refreshingCatalog = false
    @ObservationIgnored private var switchGeneration: UInt64 = 0
    @ObservationIgnored private var hasExplicitModelSelection = false
    @ObservationIgnored private var userLockedUIMode = false
    @ObservationIgnored private var nextItemID = 2_000_000
    @ObservationIgnored private var nextLocalSystemID = 9_000_000
    @ObservationIgnored private var toolItemIndexByCallID: [String: Int] = [:]
    @ObservationIgnored private var localSystemItems: [TerminalSession.TranscriptItem] = []
    @ObservationIgnored private var structuredEvents: [RemoteAI.WireEvent] = []
    @ObservationIgnored private var structuredHasMore = false
    @ObservationIgnored private var oldestLoadedSeq: Int = 0
    @ObservationIgnored private var transcriptMaxItems: Int = 600
    @ObservationIgnored private var transcriptStartIndex: Int = 0
    @ObservationIgnored private var transcriptSupportsCursor = false
    @ObservationIgnored private var hasPaginatedTranscript = false
    @ObservationIgnored private var fastPollUntil: Date = .distantPast

    private var isTurnEffectivelyActive: Bool {
        isTurnRunning || (!isStructuredAI && status?.state == .working)
    }

    private func rebuildTimelineEntries() {
        let combined = localSystemItems.isEmpty ? items : (items + localSystemItems)
        let turnActive = isTurnEffectivelyActive
        timelineEntries = TimelineEntry.buildActivityFeed(combined, isTurnRunning: turnActive)
        taskSteps = ActivityFeedParser.extractCurrentTurnTaskProgress(from: items, isTurnActive: turnActive)
    }

    public init(session: ComputerSession, terminalID: String) {
        self.session = session
        self.computerID = session.profile.id
        self.terminalID = terminalID
    }

    public var status: TerminalSession.AgentStatus? { session?.status(for: terminalID) }
    public var summary: TerminalSession.Summary? { session?.summary(for: terminalID) }
    public var agent: AgentKind? {
        AgentKind.resolve(activeEngineOverride)
            ?? AgentKind.resolve(summary?.agent)
            ?? AgentKind.resolve(status?.tool)
            ?? AgentKind.resolve(transcriptAgent)
    }

    public var engineId: String? {
        RemoteAI.normalizedEngine(from: activeEngineOverride)
            ?? RemoteAI.normalizedEngine(from: summary?.agent)
            ?? RemoteAI.normalizedEngine(from: status?.tool)
            ?? RemoteAI.normalizedEngine(from: transcriptAgent)
            ?? (agent.flatMap { RemoteAI.supportedEngines.contains($0.id) ? $0.id : nil })
    }

    /// True when there is conversation or terminal output to show.
    public var hasConversation: Bool {
        !items.isEmpty || !localSystemItems.isEmpty
    }

    /// Combined timeline items (structured/transcript/pty items plus local slash command outputs like `/status` or `/doctor`).
    public var allItems: [TerminalSession.TranscriptItem] {
        localSystemItems.isEmpty ? items : (items + localSystemItems)
    }

    // MARK: - Lifecycle

    public func startLive() {
        // Heal `isStructuredAI` if the session was switched to Terminal (`claude` vs `claude-ui`) while cached.
        let hostInUIMode = summary?.agent?.lowercased().hasSuffix("-ui") == true
        if isStructuredAI && summary?.agent != nil && !hostInUIMode && !userLockedUIMode && activeEngineOverride == nil {
            isStructuredAI = false
        }
        guard pollTask == nil else { return }
        subscribeToPTYUpdatesIfNeeded()
        if let session {
            subscribeToProviderUpdates(on: session)
        }
        if hostInUIMode {
            Task { [weak self] in
                await self?.attachStructuredAI(forceModeSwitch: false)
                await self?.refreshModelCatalog()
            }
        } else {
            Task { [weak self] in
                await self?.refreshModelCatalog()
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.isStructuredAI {
                    await self.refresh()
                }
                let interval: TimeInterval
                if self.isStructuredAI {
                    interval = 8.0
                } else if Date() < self.fastPollUntil {
                    interval = 0.35
                } else {
                    switch self.status?.state {
                    case .working: interval = 0.75
                    case .blocked: interval = 1.2
                    default: interval = self.pendingPrompts.isEmpty ? 3.5 : 0.8
                    }
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    public func stopLive() {
        pollTask?.cancel()
        pollTask = nil
        ptyDebounceTask?.cancel()
        ptyDebounceTask = nil
        ptyOutputSub?.cancel()
        ptyOutputSub = nil
        aiSub?.cancel()
        aiSub = nil
        providersSub?.cancel()
        providersSub = nil
        favoritesSub?.cancel()
        favoritesSub = nil
    }

    /// Resets structured AI state when handing the session off to the CLI `TerminalPaneView`, preventing
    /// stale `isStructuredAI == true` from blocking transcript sync when switching back to Conversation mode.
    public func detachStructuredAIForTerminalMode() {
        stopLive()
        userLockedUIMode = false
        isStructuredAI = false
        attachingAI = false
        isTurnRunning = false
        turnStartedAt = nil
    }

    /// Immediately syncs any CLI-side turns/output when returning from Terminal mode to Conversation mode.
    public func syncOnReturnFromTerminal() async {
        let hostInUIMode = summary?.agent?.lowercased().hasSuffix("-ui") == true
        if !hostInUIMode {
            isStructuredAI = false
        }
        await refresh()
    }

    private func subscribeToPTYUpdatesIfNeeded() {
        guard ptyOutputSub == nil, let conn = session?.liveConnection else { return }
        ptyOutputSub = conn.on("output") { [weak self] items in
            guard let self, !self.isStructuredAI else { return }
            guard let dict = items.first as? [String: Any],
                  (dict["sessionId"] as? String) == self.terminalID else { return }
            self.ptyDebounceTask?.cancel()
            self.ptyDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled, let self, !self.isStructuredAI else { return }
                await self.refresh()
            }
        }
    }

    /// The Retry button of the error screen: shows the loading screen again, which a poll does not.
    public func retry() async {
        guard case .failed(let message) = load else { return await refresh() }
        load = .loading
        await refresh()
        // Nothing could be read (no connection), and no read is running that will tell.
        if case .loading = load, !fetching { load = .failed(message) }
    }

    public func refresh() async {
        guard !fetching, !switchingProvider, let session else { return }
        let hostInUIMode = summary?.agent?.lowercased().hasSuffix("-ui") == true
        if isStructuredAI && summary?.agent != nil && !hostInUIMode && !userLockedUIMode && activeEngineOverride == nil {
            isStructuredAI = false
        }
        if isStructuredAI {
            await attachStructuredAI(forceModeSwitch: false)
            return
        }
        fetching = true
        defer { fetching = false }
        // Only the first read shows the loading screen: this also runs as a poll, and a conversation without messages stays empty.
        if case .idle = load { load = .loading }
        do {
            let t = try await session.transcript(for: terminalID, maxItems: transcriptMaxItems)
            // If a provider switch or structured AI attach happened while this transcript read was in flight,
            // discard the stale PTY/transcript snapshot so it never blanks or reverts the live timeline.
            guard !isStructuredAI, !switchingProvider else { return }
            let existingHasChatTurns = items.contains { $0.role == .user || $0.role == .assistant }
            if t.source == .pty && (hostInUIMode || userLockedUIMode || activeEngineOverride != nil || existingHasChatTurns) {
                load = .loaded
                lastUpdated = Date()
                return
            }
            let mergedItems: [TerminalSession.TranscriptItem]
            let effectiveStartIndex: Int
            if hasPaginatedTranscript,
               t.source == .transcript,
               t.startIndex > 0,
               !items.isEmpty,
               let firstLoadedId = items.first?.id,
               firstLoadedId < t.startIndex {
                // Keep older cursor-paginated pages intact while refreshing only the latest tail.
                let keptOlder = items.filter { $0.id < t.startIndex }
                mergedItems = keptOlder + t.items
                effectiveStartIndex = min(transcriptStartIndex, keptOlder.first?.id ?? t.startIndex)
            } else {
                mergedItems = t.items
                effectiveStartIndex = t.startIndex
                if t.startIndex == 0 { hasPaginatedTranscript = false }
            }
            let wasActive = timelineEntries.last.map {
                if case .workLog(let g) = $0 { return g.isRunning }
                return false
            } ?? false
            if mergedItems != items || wasActive != isTurnEffectivelyActive {
                items = mergedItems
                rebuildTimelineEntries()
            }
            if !hasExplicitModelSelection {
                if let m = t.model, !m.isEmpty { activeModel = m }
                if let e = t.effort, !e.isEmpty { activeEffort = e }
            }
            source = t.source
            if activeEngineOverride == nil, let a = t.agent, !a.isEmpty { transcriptAgent = a }
            if !t.agentsUsed.isEmpty { agentsUsed = t.agentsUsed }
            totalCount = t.totalCount
            transcriptStartIndex = effectiveStartIndex
            transcriptSupportsCursor = t.hasExplicitStartIndex
            truncated = effectiveStartIndex > 0 || (t.truncated && !hasPaginatedTranscript)
            hasMoreHistory = truncated
            historyLoadError = nil
            pendingPrompts = Self.unconfirmed(pendingPrompts, against: mergedItems)
            load = .loaded
            lastUpdated = Date()
        } catch {
            if case .loading = load { load = .failed(String(describing: error)) }
        }
    }

    /// Loads earlier conversation turns on demand (1:1 T3 Code `TimelineHistoryControl`: "Load earlier turns"),
    /// supporting both Structured AI (`aiHistory` chunk prepending) and Transcript/PTY cursor pagination (`beforeIndex`).
    public func loadEarlierHistory() async {
        guard !isLoadingEarlier, hasMoreHistory, let session else { return }
        isLoadingEarlier = true
        historyLoadError = nil
        defer { isLoadingEarlier = false }

        if isStructuredAI {
            do {
                var prependedAny = false
                for _ in 0..<4 {
                    guard structuredHasMore, oldestLoadedSeq > 1 else { break }
                    let chunk = try await session.ai.history(
                        sessionId: terminalID,
                        before: oldestLoadedSeq,
                        maxBytes: 192 * 1024
                    )
                    let older = chunk.events.filter { ($0.seq ?? Int.max) < oldestLoadedSeq }
                    guard !older.isEmpty else {
                        structuredHasMore = false
                        break
                    }
                    structuredEvents.insert(contentsOf: older, at: 0)
                    oldestLoadedSeq = older.first?.seq ?? max(1, oldestLoadedSeq - older.count)
                    structuredHasMore = chunk.hasMore && oldestLoadedSeq > 1
                    prependedAny = true
                }
                hasMoreHistory = structuredHasMore
                if prependedAny {
                    rebuildFromStructuredEvents(structuredEvents)
                    lastUpdated = Date()
                }
            } catch {
                historyLoadError = error.localizedDescription
            }
            return
        }

        // Transcript / PTY mode: prefer cursor pagination via `beforeIndex` so arbitrarily large
        // conversations prepend older pages cleanly all the way back to Turn 1 without hitting a
        // single-payload byte ceiling; gracefully fall back to stepping `maxItems` on legacy hosts.
        if source == .transcript, transcriptSupportsCursor, transcriptStartIndex > 0 {
            let previousStart = transcriptStartIndex
            do {
                let page = try await session.transcript(for: terminalID, maxItems: 600, beforeIndex: previousStart)
                if page.startIndex < previousStart && !page.items.isEmpty {
                    let currentFirstId = items.first?.id ?? previousStart
                    let older = page.items.filter { $0.id < currentFirstId }
                    if !older.isEmpty {
                        items.insert(contentsOf: older, at: 0)
                        hasPaginatedTranscript = true
                        transcriptStartIndex = page.startIndex
                        totalCount = max(totalCount, page.totalCount)
                        truncated = transcriptStartIndex > 0
                        hasMoreHistory = truncated
                        rebuildTimelineEntries()
                        lastUpdated = Date()
                        return
                    }
                }
            } catch {
                historyLoadError = error.localizedDescription
                return
            }
        }

        // Legacy host or PTY fallback: step maxItems up progressively up to full 20,000 items.
        let nextLimit: Int
        if transcriptMaxItems < 2500 {
            nextLimit = 2500
        } else if transcriptMaxItems < 8000 {
            nextLimit = 8000
        } else {
            nextLimit = 20000
        }
        transcriptMaxItems = nextLimit
        do {
            let t = try await session.transcript(for: terminalID, maxItems: transcriptMaxItems)
            items = t.items
            source = t.source
            if activeEngineOverride == nil, let a = t.agent, !a.isEmpty { transcriptAgent = a }
            if !t.agentsUsed.isEmpty { agentsUsed = t.agentsUsed }
            totalCount = t.totalCount
            transcriptStartIndex = t.startIndex
            truncated = t.truncated && transcriptMaxItems < 20000
            hasMoreHistory = truncated
            rebuildTimelineEntries()
            lastUpdated = Date()
        } catch {
            historyLoadError = error.localizedDescription
        }
    }

    /// Fetches the live multi-provider CLI model catalog (`ai:allModels`) plus single-engine fallback (`ai:models`)
    /// so any session can seamlessly switch across all locally configured AI vendors without spawning a turn.
    public func refreshModelCatalog(force: Bool = false) async {
        guard let session else { return }
        if refreshingCatalog && !force { return }
        refreshingCatalog = true
        defer { refreshingCatalog = false }
        subscribeToProviderUpdates(on: session)
        let cwd = summary?.cwd ?? summary?.workspacePath
        do {
            let allCat = try await session.ai.allModels(sessionId: terminalID, cwd: cwd, force: force)
            if !allCat.providers.isEmpty {
                availableProviders = allCat.providers
            }
            if !allCat.favoriteModels.isEmpty || !favoriteModels.isEmpty {
                favoriteModels = allCat.favoriteModels
                Self.saveCachedFavorites(allCat.favoriteModels)
            }
            agentsUsed = allCat.agentsUsed
            if !hasExplicitModelSelection, activeEngineOverride == nil, !allCat.activeEngine.isEmpty {
                activeEngineOverride = allCat.activeEngine
                transcriptAgent = allCat.activeEngine
            }
            let targetEng = engineId ?? (allCat.activeEngine.isEmpty ? nil : allCat.activeEngine)
            if let targetEng,
               let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
               !activeProv.modelOptions.isEmpty {
                modelOptions = activeProv.modelOptions
            }
            if !hasExplicitModelSelection {
                let normPair = RemoteAI.normalizeLegacyModelSelection(
                    engine: targetEng ?? "",
                    model: allCat.activeModel,
                    effort: allCat.activeEffort
                )
                if !normPair.model.isEmpty {
                    activeModel = normPair.model
                } else if activeModel.isEmpty,
                          let targetEng,
                          let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
                          !activeProv.defaultModel.isEmpty {
                    activeModel = activeProv.defaultModel
                }
                if !normPair.effort.isEmpty {
                    activeEffort = normPair.effort
                } else if activeEffort.isEmpty,
                          let targetEng,
                          let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
                          !activeProv.defaultEffort.isEmpty {
                    activeEffort = activeProv.defaultEffort
                }
            }
            return
        } catch {
            // Host may be an older version without `ai:allModels`; fall through to `ai:models`.
        }

        guard let eng = engineId else { return }
        do {
            let cat = try await session.ai.models(engine: eng, sessionId: terminalID, cwd: cwd, force: force)
            if !cat.modelOptions.isEmpty {
                modelOptions = cat.modelOptions
            }
            if !hasExplicitModelSelection {
                if !cat.sessionModel.isEmpty {
                    activeModel = cat.sessionModel
                } else if activeModel.isEmpty, !cat.defaultModel.isEmpty {
                    activeModel = cat.defaultModel
                }
                if !cat.sessionEffort.isEmpty {
                    activeEffort = cat.sessionEffort
                } else if activeEffort.isEmpty, !cat.defaultEffort.isEmpty {
                    activeEffort = cat.defaultEffort
                }
            }
        } catch {
            // Host may be an older version without `ai:models`; local discovery fallback stays active.
        }
    }

    /// Attaches this conversation to the host's structured `ai:*` session, optionally promoting a PTY session via `setSessionMode("ui")`.
    @discardableResult
    public func attachStructuredAI(forceModeSwitch: Bool = true, allowEmpty: Bool = false) async -> Bool {
        guard let session, let eng = engineId, !switchingProvider else { return false }
        if attachingAI { return isStructuredAI }
        attachingAI = true
        defer { attachingAI = false }

        let previousItems = items
        let previousTotalCount = totalCount
        let previousTruncated = truncated

        do {
            if forceModeSwitch {
                userLockedUIMode = true
                if summary?.agent?.lowercased().hasSuffix("-ui") != true {
                    try await session.setSessionMode(terminalID, mode: "ui")
                }
            }
            subscribeToAIEvents(on: session)
            let cwd = summary?.cwd ?? summary?.workspacePath
            var createOpts: [String: Any] = [:]
            if !activeModel.isEmpty { createOpts["model"] = activeModel }
            if !activeEffort.isEmpty { createOpts["effort"] = activeEffort }
            if let pm = permissionMode, !pm.isEmpty { createOpts["mode"] = pm }
            let result = try await session.ai.create(sessionId: terminalID, engine: eng, cwd: cwd, options: createOpts)
            isStructuredAI = true
            source = .transcript
            if activeEngineOverride == nil, !result.engine.isEmpty { transcriptAgent = result.engine }
            isTurnRunning = result.isTurnRunning
            if result.isTurnRunning {
                turnStartedAt = result.elapsedMs > 0
                    ? Date().addingTimeInterval(-result.elapsedMs / 1000.0)
                    : Date()
            } else {
                turnStartedAt = nil
            }
            if let lastMs = result.lastTurnMs, lastMs > 0 {
                lastTurnDurationSeconds = lastMs / 1000.0
            }
            if !result.modelOptions.isEmpty { modelOptions = result.modelOptions }
            if !result.agentsUsed.isEmpty { agentsUsed = result.agentsUsed }
            if !hasExplicitModelSelection || activeModel.isEmpty {
                if !result.model.isEmpty { activeModel = result.model }
            }
            if !hasExplicitModelSelection || activeEffort.isEmpty {
                if !result.effort.isEmpty { activeEffort = result.effort }
            }
            permissionMode = result.permissionMode
            activePermission = result.activePermission

            // Preserve any older chunks we already paginated in this session if seqs connect cleanly; else adopt new window.
            let incomingFirstSeq = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
            if !allowEmpty,
               !structuredEvents.isEmpty,
               incomingFirstSeq > 1,
               let ourOldest = structuredEvents.first?.seq,
               ourOldest < incomingFirstSeq {
                let keptOlder = structuredEvents.filter { ($0.seq ?? Int.max) < incomingFirstSeq }
                structuredEvents = keptOlder + result.events
                oldestLoadedSeq = structuredEvents.first?.seq ?? incomingFirstSeq
            } else {
                structuredEvents = result.events
                oldestLoadedSeq = incomingFirstSeq
                structuredHasMore = result.hasMore && oldestLoadedSeq > 1
            }

            // If a heavy tool-output turn caused the initial 32KB tail to hold too few user turns while older turns exist,
            // auto-pull larger history chunks immediately so the session opens with rich conversation context.
            await autoPullStructuredHistoryIfNeeded(on: session, minUserTurns: 12, maxChunks: 4, maxBytes: 256 * 1024)

            rebuildFromStructuredEvents(structuredEvents)
            hasMoreHistory = structuredHasMore

            // Blank-screen protection: if attaching to Structured AI returned zero drawable items while the GUI
            // previously displayed non-empty transcript history (and this wasn't an intentional 0-turn rewind / clear),
            // preserve the transcript so the conversation window never blanks out.
            if items.isEmpty && !previousItems.isEmpty && !allowEmpty {
                if let fallback = try? await session.transcript(for: terminalID, maxItems: transcriptMaxItems),
                   !fallback.items.isEmpty {
                    items = fallback.items
                    totalCount = fallback.totalCount
                    truncated = fallback.truncated
                    hasMoreHistory = fallback.truncated
                } else {
                    items = previousItems
                    totalCount = previousTotalCount
                    truncated = previousTruncated
                    hasMoreHistory = previousTruncated
                }
                rebuildTimelineEntries()
            }

            pendingPrompts = Self.unconfirmed(pendingPrompts, against: items)
            load = .loaded
            lastUpdated = Date()
            lastError = nil
            Task { [weak self] in
                await self?.refreshRewindSupport()
            }
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// 1:1 T3 Code silent immediate model & effort switching:
    /// Updates session model selection immediately and persists it to the host via `ai:options`
    /// WITHOUT tearing down a running PTY TUI (no `already has an active writer` or disconnect!)
    /// and WITHOUT ever sending `/model` as a chat prompt.
    public func switchModel(_ modelID: String? = nil, effort: String? = nil, mode: String? = nil) async throws {
        let cleanModel = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Immediately commit selection locally so UI reflects the chosen model right away (T3 Code ModelSelection).
        if let cleanModel, !cleanModel.isEmpty {
            let norm = RemoteAI.normalizeLegacyModelSelection(engine: engineId ?? "", model: cleanModel, effort: cleanEffort ?? "")
            activeModel = norm.model
            if cleanEffort == nil && !norm.effort.isEmpty {
                activeEffort = norm.effort
            }
            hasExplicitModelSelection = true
        }
        if let cleanEffort {
            activeEffort = cleanEffort
            hasExplicitModelSelection = true
        }
        if let cleanMode, !cleanMode.isEmpty {
            permissionMode = cleanMode
        }

        guard let session, session.isConnected, engineId != nil else {
            // Keep the local selection cleanly without surfacing a scary reconnect error; it will ride along on next turn.
            lastError = nil
            return
        }

        do {
            try await session.ai.setOptions(
                sessionId: terminalID,
                engine: engineId,
                model: cleanModel,
                effort: cleanEffort,
                mode: cleanMode
            )
            lastError = nil
        } catch RemoteAI.AIError.notConnected {
            // Transient reconnect window: local selection is already applied and will pass in ai:create / next prompt.
            lastError = nil
        }
    }

    /// Zero-latency cross-provider model switch (modeled on T3 Code's `useApplyThreadModelPick`).
    /// Validates real-time local provider availability, updates selection metadata in < 2ms without
    /// rebuilding the live timeline on lazy host replies, and defers process swap/handoff to `sendPrompt`.
    public func switchProvider(
        _ targetEngine: String,
        model: String? = nil,
        effort: String? = nil
    ) async throws {
        guard let normalized = RemoteAI.normalizedEngine(from: targetEngine) else {
            throw RemoteAI.AIError.hostRefused("Unsupported provider: \(targetEngine)")
        }
        if let targetProv = availableProviders.first(where: { $0.engine.caseInsensitiveCompare(normalized) == .orderedSame }),
           !targetProv.available {
            let reason = targetProv.unavailableReason ?? "\(targetProv.label) is currently unavailable."
            lastError = reason
            throw RemoteAI.AIError.hostRefused(reason)
        }
        if normalized == engineId {
            try await switchModel(model, effort: effort)
            return
        }
        if isTurnRunning {
            throw RemoteAI.AIError.hostRefused("Stop the current turn before switching providers.")
        }
        guard let session, session.isConnected else {
            throw RemoteAI.AIError.notConnected
        }

        switchGeneration &+= 1
        let gen = switchGeneration

        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousEngine = activeEngineOverride
        let previousTranscriptAgent = transcriptAgent
        let previousModel = activeModel
        let previousEffort = activeEffort
        let previousModelOptions = modelOptions
        let previousAgentsUsed = agentsUsed
        let previousHasExplicitModelSelection = hasExplicitModelSelection
        let previousItems = items
        let previousTotalCount = totalCount
        let previousTruncated = truncated

        // Optimistically update the composer badge & provider catalog on frame 0 (0ms perceived switch).
        userLockedUIMode = true
        activeEngineOverride = normalized
        transcriptAgent = normalized
        hasExplicitModelSelection = true
        if let cleanModel, !cleanModel.isEmpty {
            activeModel = cleanModel
        } else if let prov = availableProviders.first(where: { $0.engine == normalized }) {
            activeModel = prov.defaultModel
        } else {
            activeModel = ""
        }
        if let cleanEffort, !cleanEffort.isEmpty {
            activeEffort = cleanEffort
        } else if let prov = availableProviders.first(where: { $0.engine == normalized }) {
            activeEffort = prov.defaultEffort
        } else {
            activeEffort = ""
        }
        if let prov = availableProviders.first(where: { $0.engine == normalized }), !prov.modelOptions.isEmpty {
            modelOptions = prov.modelOptions
        }
        // Do NOT optimistically append `normalized` to `agentsUsed` here — stacked logos must
        // only include providers that ACTUALLY sent conversation turns, not mere switches.

        switchingProvider = true
        defer {
            if gen == switchGeneration {
                switchingProvider = false
            }
        }

        do {
            subscribeToAIEvents(on: session)
            let cwd = summary?.cwd ?? summary?.workspacePath
            let result = try await session.ai.switchProvider(
                sessionId: terminalID,
                engine: normalized,
                model: cleanModel,
                effort: cleanEffort,
                cwd: cwd
            )
            // Latest pick wins: ignore superseded switch responses.
            guard gen == switchGeneration else { return }

            activeEngineOverride = result.engine
            transcriptAgent = result.engine
            if !result.modelOptions.isEmpty { modelOptions = result.modelOptions }
            if !result.model.isEmpty { activeModel = result.model }
            if !result.effort.isEmpty { activeEffort = result.effort }
            agentsUsed = result.agentsUsed

            session.applyLocalAgentUpdate(
                sessionId: terminalID,
                agent: "\(result.engine)-ui",
                agentsUsed: agentsUsed
            )

            // Zero-latency lazy switch: keep existing chat turns 100% untouched (no reload, no scroll jump),
            // or hydrate the archived conversation returned by the host if the timeline had no chat turns yet.
            if result.lazy {
                let currentHasChat = items.contains { $0.role == .user || $0.role == .assistant }
                if !currentHasChat && !result.events.isEmpty {
                    source = .transcript
                    structuredEvents = result.events
                    oldestLoadedSeq = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
                    structuredHasMore = result.hasMore && oldestLoadedSeq > 1
                    rebuildFromStructuredEvents(structuredEvents)
                    hasMoreHistory = structuredHasMore
                    load = .loaded
                    lastUpdated = Date()
                }
                lastError = nil
                return
            }

            isStructuredAI = true
            source = .transcript
            permissionMode = result.permissionMode
            activePermission = result.activePermission
            isTurnRunning = result.isTurnRunning
            turnStartedAt = nil

            structuredEvents = result.events
            oldestLoadedSeq = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
            structuredHasMore = result.hasMore && oldestLoadedSeq > 1

            let targetTurns = max(20, previousItems.reduce(0) { $0 + ($1.role == .user ? 1 : 0) })
            await autoPullStructuredHistoryIfNeeded(
                on: session,
                minUserTurns: targetTurns,
                maxChunks: 8,
                maxBytes: 256 * 1024
            )
            guard gen == switchGeneration else { return }

            rebuildFromStructuredEvents(structuredEvents)
            hasMoreHistory = structuredHasMore

            let hasDrawable = items.contains { $0.role == .user || $0.role == .assistant || $0.role == .tool || $0.role == .thinking }
            let previousHadDrawable = previousItems.contains { $0.role == .user || $0.role == .assistant || $0.role == .tool || $0.role == .thinking }
            if (items.isEmpty || (!hasDrawable && previousHadDrawable)) && !previousItems.isEmpty {
                items = previousItems
                totalCount = previousTotalCount
                truncated = previousTruncated
                hasMoreHistory = previousTruncated
                rebuildTimelineEntries()
            }

            layoutResetNonce += 1
            lastUpdated = Date()
            lastError = nil
            Task { [weak self] in
                await self?.refreshRewindSupport()
            }
        } catch {
            // Roll back ALL optimistic state only if no newer switch superseded this one.
            if gen == switchGeneration {
                activeEngineOverride = previousEngine
                transcriptAgent = previousTranscriptAgent
                activeModel = previousModel
                activeEffort = previousEffort
                modelOptions = previousModelOptions
                agentsUsed = previousAgentsUsed
                hasExplicitModelSelection = previousHasExplicitModelSelection
                lastError = error.localizedDescription
            }
            throw error
        }
    }

    private func autoPullStructuredHistoryIfNeeded(
        on session: ComputerSession,
        minUserTurns: Int,
        maxChunks: Int,
        maxBytes: Int
    ) async {
        var pulls = 0
        while structuredHasMore && oldestLoadedSeq > 1 && pulls < maxChunks {
            let loadedUserTurns = structuredEvents.reduce(0) { $0 + ($1.event == "user_message" ? 1 : 0) }
            guard loadedUserTurns < minUserTurns else { break }
            pulls += 1
            guard let extra = try? await session.ai.history(
                sessionId: terminalID,
                before: oldestLoadedSeq,
                maxBytes: maxBytes
            ) else { break }
            let older = extra.events.filter { ($0.seq ?? Int.max) < oldestLoadedSeq }
            guard !older.isEmpty else {
                structuredHasMore = false
                break
            }
            structuredEvents.insert(contentsOf: older, at: 0)
            oldestLoadedSeq = older.first?.seq ?? oldestLoadedSeq
            structuredHasMore = extra.hasMore && oldestLoadedSeq > 1
        }
    }

    // MARK: - Sending prompts, slash commands, skills, files & attachments

    /// Structured send entrypoint used by `ConversationView`:
    /// - Handles local/meta slash commands (`/status`, `/doctor`, `/plan`) cleanly.
    /// - Routes AI sessions through `ai:prompt` with real streaming output and base64 attachments.
    /// - Routes plain shells cleanly to PTY with fast live output refresh.
    public func sendPrompt(
        _ outgoingText: String,
        displayText: String? = nil,
        attachments: [RemoteAI.Attachment] = []
    ) async throws {
        guard let session else { throw RemoteAI.AIError.notConnected }
        let trimmed = outgoingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        // Local meta-commands that produce immediate structured output without waiting on an LLM turn
        if attachments.isEmpty {
            let lower = trimmed.lowercased()
            if lower == "/status" {
                let infoLines = [
                    "Engine: \(engineId ?? agent?.displayName ?? "shell")",
                    "Model: \(activeModel.isEmpty ? "default" : activeModel)",
                    "Effort: \(activeEffort.isEmpty ? "default" : activeEffort)",
                    "Mode: \(isStructuredAI ? "Structured AI" : "Terminal PTY")",
                    "Working directory: \(summary?.cwd ?? summary?.workspacePath ?? "-")",
                    "Session ID: \(terminalID)",
                ].joined(separator: "\n")
                appendLocalTerminalOutput(title: "/status", text: infoLines)
                return
            }
            if lower == "/doctor", let eng = engineId {
                appendLocalTerminalOutput(title: "/doctor", text: "Running \(eng) diagnostics…")
                let out = try await session.ai.doctor(engine: eng, cwd: summary?.cwd ?? summary?.workspacePath)
                if !localSystemItems.isEmpty { localSystemItems.removeLast() }
                appendLocalTerminalOutput(title: "/doctor", text: out.isEmpty ? "Environment OK." : out)
                return
            }
            if lower == "/plan", engineId != nil {
                try await switchModel(mode: "plan")
                appendLocalTerminalOutput(title: "/plan", text: "Switched session to Plan mode.")
                return
            }
            if lower.hasPrefix("/model ") {
                let slug = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !slug.isEmpty {
                    try await switchModel(slug)
                    return
                }
            }
        }

        // Structured AI path for all supported AI engines (Claude, Codex, Antigravity, OpenCode, etc.)
        if let eng = engineId {
            if trimmed != "/clear",
               let targetProv = availableProviders.first(where: { $0.engine.caseInsensitiveCompare(eng) == .orderedSame }),
               !targetProv.available {
                let reason = targetProv.unavailableReason ?? "\(targetProv.label) is currently unavailable."
                lastError = reason
                throw RemoteAI.AIError.hostRefused(reason)
            }
            let visibleText = (displayText ?? trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "/clear" {
                let hadLocal = !localSystemItems.isEmpty
                localSystemItems.removeAll()
                pendingPrompts.removeAll()
                taskSteps.removeAll()
                turnStartedAt = nil
                if hadLocal { rebuildTimelineEntries() }
            } else {
                // Optimistically append the user prompt & arm the live turn clock on frame 0 (0ms perceived latency!)
                if !visibleText.isEmpty {
                    pendingPrompts.append(visibleText)
                }
                isTurnRunning = true
                if turnStartedAt == nil { turnStartedAt = Date() }
                rebuildTimelineEntries()
            }
            do {
                subscribeToAIEvents(on: session)
                if !isStructuredAI {
                    if userLockedUIMode || activeEngineOverride != nil {
                        // Cross-provider lazy switch path: dispatch directly to `ai:prompt` so host
                        // materializes the target provider + injects context handoff atomically in 1 hop
                        // without wiping or flickering the visible timeline!
                        isStructuredAI = true
                        source = .transcript
                    } else {
                        let attached = await attachStructuredAI(forceModeSwitch: true)
                        if !attached {
                            pendingPrompts.removeAll { $0 == visibleText }
                            isTurnRunning = false
                            turnStartedAt = nil
                            rebuildTimelineEntries()
                            // Fall back to PTY input if host refused UI mode switch
                            try send(trimmed)
                            return
                        }
                    }
                }
                let cwd = summary?.cwd ?? summary?.workspacePath
                _ = try await session.ai.sendPrompt(
                    sessionId: terminalID,
                    message: trimmed,
                    cwd: cwd,
                    attachments: attachments,
                    engine: eng,
                    model: activeModel.isEmpty ? nil : activeModel,
                    effort: activeEffort.isEmpty ? nil : activeEffort
                )
                if trimmed != "/clear", !agentsUsed.contains(eng) {
                    agentsUsed.append(eng)
                    session.applyLocalAgentUpdate(
                        sessionId: terminalID,
                        agent: "\(eng)-ui",
                        agentsUsed: agentsUsed
                    )
                }
                lastError = nil
                return
            } catch {
                pendingPrompts.removeAll { $0 == visibleText }
                isTurnRunning = false
                turnStartedAt = nil
                rebuildTimelineEntries()
                throw error
            }
        }

        // Plain shell / non-UI agent PTY path: upload any attachments first, then type text + immediate CR.
        if !attachments.isEmpty {
            for att in attachments {
                try await session.attachFile(filename: att.filename, mimeType: att.mimeType, data: att.data, to: terminalID)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        if !trimmed.isEmpty {
            try send(trimmed)
        } else {
            try sendKey("\r")
        }
        fastPollUntil = Date().addingTimeInterval(5.0)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            await self?.refresh()
        }
    }

    /// Legacy synchronous PTY send kept for review actions & unit tests.
    public func send(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let session else { return }
        let payload = trimmed.contains("\n") ? "\u{1b}[200~\(trimmed)\u{1b}[201~" : trimmed
        try session.sendInput(payload, to: terminalID)
        fastPollUntil = Date().addingTimeInterval(4.0)
        // A separate Enter: some agents treat a CR inside the same write as part of the pasted text.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, let session = self.session else { return }
            try? session.sendInput("\r", to: self.terminalID)
        }
        pendingPrompts.append(trimmed)
    }

    public func answer(_ decision: ApprovalDecision) throws {
        guard let session else { return }
        if isStructuredAI, let perm = activePermission {
            let behavior = decision == .deny ? "deny" : "allow"
            activePermission = nil
            Task { [weak self] in
                guard let self else { return }
                try? await session.ai.resolvePermission(sessionId: self.terminalID, requestId: perm.requestId, behavior: behavior)
            }
            return
        }
        guard let keys = ApprovalKeys.keys(for: decision, agent: agent) else { return }
        try session.sendInput(keys, to: terminalID)
    }

    /// Fast, immediate interrupt for both structured AI (`ai:stop`) and PTY sessions.
    public func stopTurn() async throws {
        guard let session else { throw RemoteAI.AIError.notConnected }
        pendingPrompts.removeAll()
        if isStructuredAI {
            isTurnRunning = false
            turnStartedAt = nil
            activePermission = nil
            settleRunningToolItems()
            rebuildTimelineEntries()
            try await session.ai.stop(sessionId: terminalID)
            return
        }
        try interrupt()
    }

    public func interrupt() throws {
        guard let session else { return }
        pendingPrompts.removeAll()
        if isStructuredAI {
            isTurnRunning = false
            turnStartedAt = nil
            activePermission = nil
            settleRunningToolItems()
            rebuildTimelineEntries()
            Task { [weak self] in
                guard let self else { return }
                try? await session.ai.stop(sessionId: self.terminalID)
            }
            return
        }
        let primary = ApprovalKeys.interrupt(agent: agent)
        try session.sendInput(primary, to: terminalID)
        // For TUI agents where single Esc only clears input or lags, follow with Ctrl+C if still working after 160ms.
        if primary == "\u{1b}" {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard let self, let session = self.session, self.status?.state == .working else { return }
                try? session.sendInput("\u{03}", to: self.terminalID)
            }
        }
    }

    public func sendKey(_ bytes: String) throws {
        try session?.sendInput(bytes, to: terminalID)
    }

    // MARK: - 1:1 T3 Code User Message Rewind / Edit-From-Here

    /// All 8 AI chat engines support conversation rewind (native CLI cut for claude/codex/opencode/omp,
    /// plus host transcript/history rollback & Git file restore across antigravity/pi/devin/hermes).
    private static let rewindableEngines: Set<String> = [
        "claude", "codex", "opencode", "antigravity", "omp", "pi", "devin", "hermes"
    ]

    public var supportsConversationRewind: Bool {
        if let cached = rewindSupport, cached.conversation { return true }
        if let eng = engineId { return Self.rewindableEngines.contains(eng) }
        return source == .transcript
    }

    /// Computes the 0-based reverse turn index expected by host `ai:rewind` (`0` = newest user turn).
    public func reverseUserIndex(forEntryID entryID: String) -> Int? {
        ConversationRewind.reverseUserIndex(forEntryID: entryID, in: items)
    }

    /// True while the computer this conversation lives on is connected (T3 gates rewinds on the environment).
    public var isConnected: Bool { session?.isConnected ?? false }

    /// Display name of the computer, for "Reconnect … before reverting checkpoints."
    public var computerName: String { session?.profile.name ?? "" }

    public func refreshRewindSupport() async {
        guard let session, session.isConnected, isStructuredAI else { return }
        if let res = try? await session.ai.rewindList(sessionId: terminalID) {
            rewindSupport = res.support
        }
    }

    public struct RewindCapability: Equatable, Sendable {
        public let canRevertConversation: Bool
        public let canRevertFiles: Bool
        public let targetMessageId: String?
        public let resolvedReverseIndex: Int
        public let reason: String?

        public init(
            canRevertConversation: Bool,
            canRevertFiles: Bool,
            targetMessageId: String? = nil,
            resolvedReverseIndex: Int,
            reason: String? = nil
        ) {
            self.canRevertConversation = canRevertConversation
            self.canRevertFiles = canRevertFiles
            self.targetMessageId = targetMessageId
            self.resolvedReverseIndex = resolvedReverseIndex
            self.reason = reason
        }
    }

    /// Queries the host non-destructively for exact rewind + file-checkpoint availability for a specific user turn.
    /// IMPORTANT: Never calls `setSessionMode("ui")` or `ai:create` before confirmation, so opening and cancelling
    /// `"Edit from here?"` leaves a running PTY session completely untouched.
    public func inspectRewindCapability(
        reverseIndex: Int,
        timelineText: String = ""
    ) async -> RewindCapability {
        guard let session, session.isConnected else {
            return RewindCapability(
                canRevertConversation: false,
                canRevertFiles: false,
                resolvedReverseIndex: reverseIndex,
                reason: "Not connected to the computer."
            )
        }
        guard let eng = engineId, Self.rewindableEngines.contains(eng) else {
            return RewindCapability(
                canRevertConversation: false,
                canRevertFiles: false,
                resolvedReverseIndex: reverseIndex,
                reason: "This agent does not support rewinding conversation turns yet."
            )
        }
        do {
            let (support, points) = try await session.ai.rewindList(sessionId: terminalID)
            rewindSupport = support
            guard support.conversation else {
                return RewindCapability(
                    canRevertConversation: false,
                    canRevertFiles: false,
                    resolvedReverseIndex: reverseIndex,
                    reason: support.how.isEmpty ? "Conversation rewind is not supported." : support.how
                )
            }
            if let matched = ConversationRewind.matchRewindPoint(
                reverseIndex: reverseIndex,
                timelineText: timelineText,
                in: points
            ) {
                let realMsgID = matched.point.messageId.hasPrefix("disk-") ? nil : matched.point.messageId
                return RewindCapability(
                    canRevertConversation: true,
                    canRevertFiles: matched.point.hasFileCheckpoint,
                    targetMessageId: realMsgID,
                    resolvedReverseIndex: matched.reverseIndex,
                    reason: nil
                )
            }
            return RewindCapability(
                canRevertConversation: true,
                canRevertFiles: support.files,
                targetMessageId: nil,
                resolvedReverseIndex: reverseIndex,
                reason: nil
            )
        } catch {
            return RewindCapability(
                canRevertConversation: supportsConversationRewind,
                canRevertFiles: rewindSupport?.files ?? false,
                targetMessageId: nil,
                resolvedReverseIndex: reverseIndex,
                reason: nil
            )
        }
    }

    /// Rewinds the conversation (and optionally reverts files via CLI checkpoint or isolated Git checkpoint)
    /// to before the targeted user message, returning the restored prompt text for the composer.
    public func revertToUserMessage(
        entryID: String = "",
        reverseIndex: Int,
        targetMessageId: String? = nil,
        fallbackText: String,
        restoreFiles: Bool
    ) async throws -> String {
        guard let session, session.isConnected else { throw RemoteAI.AIError.notConnected }
        isReverting = true
        defer { isReverting = false }

        if !isStructuredAI && engineId != nil {
            let attached = await attachStructuredAI(forceModeSwitch: true)
            if !attached {
                throw RemoteAI.AIError.hostRefused("Could not attach structured AI session to rewind.")
            }
        }
        if isTurnRunning {
            try? await stopTurn()
            try? await Task.sleep(nanoseconds: 180_000_000)
        }

        // Resolve exact CLI messageId against the live attached session when available so index drift can never hit the wrong turn.
        var effectiveReverseIndex = reverseIndex
        var resolvedMessageId = targetMessageId
        if resolvedMessageId == nil,
           let (_, points) = try? await session.ai.rewindList(sessionId: terminalID),
           let matched = ConversationRewind.matchRewindPoint(
               reverseIndex: reverseIndex,
               timelineText: fallbackText,
               in: points
           ) {
            effectiveReverseIndex = matched.reverseIndex
            if !matched.point.messageId.hasPrefix("disk-") {
                resolvedMessageId = matched.point.messageId
            }
        }

        // Cut the pre-rewind local window right before the targeted turn for immediate T3 Code visual feedback.
        let preCutItems: [TerminalSession.TranscriptItem]
        if !entryID.isEmpty, items.contains(where: { ConversationRewind.entryID(for: $0) == entryID }) {
            preCutItems = ConversationRewind.itemsBefore(entryID: entryID, in: items)
        } else {
            let windowKept = ConversationRewind.keptUserTurns(rewindingToReverseIndex: effectiveReverseIndex, in: items)
            preCutItems = ConversationRewind.itemsBefore(keptUserTurns: windowKept, in: items)
        }

        let result = try await session.ai.rewindApply(
            sessionId: terminalID,
            index: effectiveReverseIndex,
            messageId: resolvedMessageId,
            expectedText: fallbackText,
            files: restoreFiles
        )
        rewindSupport = result.support
        pendingPrompts.removeAll()
        turnStartedAt = nil
        isTurnRunning = false
        lastError = nil

        // T3 Code: the reverted message and everything after it leave the timeline at once.
        let expectZeroTurns = (result.remainingTurns == 0) || (preCutItems.isEmpty && !structuredHasMore)
        applyLocalItemsCut(preCutItems)
        // Reset cached structured events so the fresh post-rewind window from the host is authoritative.
        structuredEvents.removeAll()
        oldestLoadedSeq = 0
        await attachStructuredAI(forceModeSwitch: false, allowEmpty: expectZeroTurns)

        // Window-safe stale-reload guard: only trims against absolute `remainingTurns` when `!structuredHasMore`
        // (or when `remainingTurns == 0`), NEVER slicing valid earlier turns out of a paginated tail window!
        let trimmed = ConversationRewind.trimToRemainingTurns(
            items,
            remainingTurns: result.remainingTurns,
            hasMoreOlderTurns: structuredHasMore
        )
        if trimmed.count != items.count {
            applyLocalItemsCut(trimmed)
        }
        return ConversationRewind.recalledPrompt(timelineText: fallbackText, hostPrefill: result.prefillText)
    }

    private func applyLocalItemsCut(_ remainingItems: [TerminalSession.TranscriptItem]) {
        items = remainingItems
        localSystemItems.removeAll()
        let count = items.count
        toolItemIndexByCallID = toolItemIndexByCallID.filter { $0.value < count }
        activePermission = nil
        totalCount = items.count
        if remainingItems.isEmpty && !structuredHasMore {
            truncated = false
            hasMoreHistory = false
        }
        rebuildTimelineEntries()
        lastUpdated = Date()
    }

    private func settleRunningToolItems() {
        for idx in items.indices where items[idx].role == .tool && items[idx].status == "running" {
            let prev = items[idx]
            items[idx] = TerminalSession.TranscriptItem(
                id: prev.id,
                role: .tool,
                title: prev.title,
                text: prev.text,
                detail: prev.detail,
                timestamp: prev.timestamp,
                status: "done",
                rawInput: prev.rawInput
            )
        }
    }

    private func appendLocalTerminalOutput(title: String, text: String) {
        nextLocalSystemID += 1
        localSystemItems.append(TerminalSession.TranscriptItem(
            id: nextLocalSystemID,
            role: .terminal,
            title: title,
            text: text,
            timestamp: Date().timeIntervalSince1970 * 1000.0
        ))
        rebuildTimelineEntries()
        lastUpdated = Date()
    }

    // MARK: - Live AI Event Stream (`ai:event`)

    private func subscribeToAIEvents(on session: ComputerSession) {
        if aiSub != nil { return }
        aiSub = session.ai.subscribe { [weak self] wire in
            guard let self, wire.sessionId == self.terminalID else { return }
            self.applyStructuredEvent(wire)
        }
    }

    public func isFavoriteModel(engine: String, model: String) -> Bool {
        let key = RemoteAI.FavoriteModel(engine: engine, model: model).compositeKey
        return favoriteModels.contains { $0.compositeKey == key }
    }

    public func toggleFavoriteModel(engine: String, model: String) {
        let target = RemoteAI.FavoriteModel(engine: engine, model: model)
        guard !target.engine.isEmpty, !target.model.isEmpty else { return }
        let currentlyFav = favoriteModels.contains { $0.compositeKey == target.compositeKey }
        let nextFav = !currentlyFav
        if nextFav {
            favoriteModels.append(target)
        } else {
            favoriteModels.removeAll { $0.compositeKey == target.compositeKey }
        }
        Self.saveCachedFavorites(favoriteModels)
        guard let session, session.isConnected else { return }
        Task { [weak self] in
            if let synced = try? await session.ai.setFavoriteModel(engine: target.engine, model: target.model, favorite: nextFav) {
                self?.favoriteModels = synced
                Self.saveCachedFavorites(synced)
            }
        }
    }

    private static let favoritesDefaultsKey = "tao.favoriteModels.v1"

    private static func loadCachedFavorites() -> [RemoteAI.FavoriteModel] {
        guard let data = UserDefaults.standard.data(forKey: favoritesDefaultsKey),
              let decoded = try? JSONDecoder().decode([RemoteAI.FavoriteModel].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveCachedFavorites(_ favorites: [RemoteAI.FavoriteModel]) {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: favoritesDefaultsKey)
        }
    }

    private func subscribeToProviderUpdates(on session: ComputerSession) {
        if favoritesSub == nil {
            favoritesSub = session.ai.subscribeFavoritesUpdated { [weak self] favorites in
                guard let self else { return }
                self.favoriteModels = favorites
                Self.saveCachedFavorites(favorites)
            }
        }
        if providersSub != nil { return }
        providersSub = session.ai.subscribeProvidersUpdated { [weak self] providers in
            guard let self, !providers.isEmpty else { return }
            self.availableProviders = providers
            if let eng = self.engineId,
               let activeProv = providers.first(where: { $0.engine.caseInsensitiveCompare(eng) == .orderedSame }),
               !activeProv.modelOptions.isEmpty {
                self.modelOptions = activeProv.modelOptions
            }
        }
    }

    private func rebuildFromStructuredEvents(_ events: [RemoteAI.WireEvent]) {
        items.removeAll(keepingCapacity: true)
        toolItemIndexByCallID.removeAll(keepingCapacity: true)
        nextItemID = 2_000_000
        for ev in events {
            applyStructuredEvent(ev, isReplay: true)
        }
        rebuildTimelineEntries()
        totalCount = items.count
        truncated = structuredHasMore
    }

    /// Stable ID namespace for structured AI events (`1_000_000 + seq`), so prepending older `aiHistory` chunks
    /// never shifts IDs of already-rendered timeline rows and never collides with transcript IDs (`0 ..< totalCount`).
    private func allocateStructuredItemID(for wire: RemoteAI.WireEvent) -> Int {
        if let seq = wire.seq, seq > 0, seq < 900_000 {
            return 1_000_000 + seq
        }
        nextItemID += 1
        return nextItemID
    }

    func applyStructuredEvent(_ wire: RemoteAI.WireEvent, isReplay: Bool = false) {
        let data = wire.data
        let eventTs: Double? = wire.timestamp
            ?? (data["timestamp"] as? NSNumber)?.doubleValue
            ?? (isReplay ? nil : Date().timeIntervalSince1970 * 1000.0)
        if !isReplay && wire.event != "conversation_reset" {
            if let seq = wire.seq {
                let lastSeq = structuredEvents.last?.seq ?? 0
                if seq > lastSeq {
                    structuredEvents.append(wire)
                    if oldestLoadedSeq == 0 { oldestLoadedSeq = seq }
                }
            } else {
                structuredEvents.append(wire)
            }
        }
        var itemsChanged = false
        switch wire.event {
        case "conversation_reset":
            items.removeAll()
            localSystemItems.removeAll()
            structuredEvents.removeAll()
            toolItemIndexByCallID.removeAll()
            pendingPrompts.removeAll()
            taskSteps.removeAll()
            structuredHasMore = data["hasMore"] as? Bool == true
            oldestLoadedSeq = (data["fromSeq"] as? NSNumber)?.intValue ?? 0
            truncated = structuredHasMore
            hasMoreHistory = structuredHasMore
            isTurnRunning = data["isTurnRunning"] as? Bool == true
            turnStartedAt = isTurnRunning ? Date() : nil
            activePermission = nil
            lastError = nil
            itemsChanged = true

        case "init":
            let initEngine = RemoteAI.normalizedEngine(from: data["engine"] as? String)
            if !isReplay,
               let override = RemoteAI.normalizedEngine(from: activeEngineOverride),
               let initEng = initEngine,
               initEng != override {
                return
            }
            if let opts = data["modelOptions"] {
                let parsed = RemoteAI.parseModelOptions(opts)
                if !parsed.isEmpty { modelOptions = parsed }
            }
            if (!hasExplicitModelSelection || activeModel.isEmpty),
               let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }
            if (!hasExplicitModelSelection || activeEffort.isEmpty),
               let e = data["effort"] as? String, !e.isEmpty {
                activeEffort = e
            }
            if let pm = data["permissionMode"] as? String, !pm.isEmpty {
                permissionMode = pm
            }
            if (activeEngineOverride == nil || !hasExplicitModelSelection),
               let eng = data["engine"] as? String, !eng.isEmpty {
                transcriptAgent = eng
                activeEngineOverride = eng
            }
            if let used = data["agentsUsed"] as? [String], !used.isEmpty {
                agentsUsed = used
            }

        case "provider_switched":
            if let toEng = data["toEngine"] as? String, !toEng.isEmpty {
                transcriptAgent = toEng
                activeEngineOverride = toEng
            }
            if let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }

        case "options_changed":
            if let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }
            if let e = data["effort"] as? String, !e.isEmpty {
                activeEffort = e
            }
            if let pm = data["mode"] as? String, !pm.isEmpty {
                permissionMode = pm
            }

        case "user_message":
            let text = (data["text"] as? String) ?? ""
            if !text.isEmpty {
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .user,
                    text: text,
                    timestamp: eventTs
                ))
                pendingPrompts = Self.unconfirmed(pendingPrompts, against: items)
                itemsChanged = true
            }
            if !isReplay {
                isTurnRunning = true
                turnStartedAt = Date()
            }

        case "thinking":
            let chunk = (data["text"] as? String) ?? ""
            guard !chunk.isEmpty else { return }
            if let last = items.last, last.role == .thinking {
                items[items.count - 1] = TerminalSession.TranscriptItem(
                    id: last.id,
                    role: .thinking,
                    title: last.title,
                    text: last.text + chunk,
                    timestamp: last.timestamp ?? eventTs
                )
            } else {
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .thinking,
                    text: chunk,
                    timestamp: eventTs
                ))
            }
            itemsChanged = true
            if !isReplay {
                isTurnRunning = true
                if turnStartedAt == nil { turnStartedAt = Date() }
            }

        case "delta":
            let chunk = (data["text"] as? String) ?? ""
            guard !chunk.isEmpty else { return }
            if let last = items.last, last.role == .assistant {
                items[items.count - 1] = TerminalSession.TranscriptItem(
                    id: last.id,
                    role: .assistant,
                    title: last.title,
                    text: last.text + chunk,
                    timestamp: last.timestamp ?? eventTs
                )
            } else {
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .assistant,
                    text: chunk,
                    timestamp: eventTs
                ))
            }
            itemsChanged = true
            if !isReplay {
                isTurnRunning = true
                if turnStartedAt == nil { turnStartedAt = Date() }
            }

        case "tool_start", "tool_use", "tool_child":
            let callId = (data["id"] as? String) ?? UUID().uuidString
            let name = (data["name"] as? String) ?? "tool"
            let summary = Self.summarizeToolInput(data["input"])
            let rawInputJSON = Self.encodeStructuredToolInput(name: name, raw: data["input"])
            let initialStatus = isReplay ? "done" : "running"
            if let existingIdx = toolItemIndexByCallID[callId], existingIdx < items.count {
                let prev = items[existingIdx]
                items[existingIdx] = TerminalSession.TranscriptItem(
                    id: prev.id,
                    role: .tool,
                    title: name,
                    text: summary.isEmpty ? prev.text : summary,
                    detail: prev.detail,
                    timestamp: prev.timestamp ?? eventTs,
                    status: prev.status ?? initialStatus,
                    rawInput: rawInputJSON ?? prev.rawInput
                )
            } else {
                let itemID = allocateStructuredItemID(for: wire)
                toolItemIndexByCallID[callId] = items.count
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .tool,
                    title: name,
                    text: summary,
                    timestamp: eventTs,
                    status: initialStatus,
                    rawInput: rawInputJSON
                ))
            }
            itemsChanged = true
            if !isReplay {
                isTurnRunning = true
                if turnStartedAt == nil { turnStartedAt = Date() }
            }

        case "tool_result", "tool_result_child":
            let callId = (data["id"] as? String) ?? ""
            let errText = (data["error"] as? String) ?? ""
            let output = !errText.isEmpty ? errText : ((data["output"] as? String) ?? "")
            let statusStr: String = {
                if !errText.isEmpty || (data["status"] as? String) == "error" { return "error" }
                if let s = data["status"] as? String, !s.isEmpty { return s }
                return "done"
            }()
            if !callId.isEmpty, let idx = toolItemIndexByCallID[callId], idx < items.count {
                let prev = items[idx]
                let mergedDetail: String? = output.isEmpty ? prev.detail : output
                items[idx] = TerminalSession.TranscriptItem(
                    id: prev.id,
                    role: .tool,
                    title: prev.title,
                    text: prev.text,
                    detail: mergedDetail,
                    timestamp: prev.timestamp ?? eventTs,
                    status: statusStr,
                    rawInput: prev.rawInput
                )
                itemsChanged = true
            } else if !output.isEmpty {
                let itemID = allocateStructuredItemID(for: wire)
                let name = (data["name"] as? String) ?? "tool"
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .tool,
                    title: name,
                    text: name,
                    detail: output,
                    timestamp: eventTs,
                    status: statusStr
                ))
                itemsChanged = true
            }

        case "diff":
            let patch = (data["patch"] as? String) ?? ""
            let content = (data["content"] as? String) ?? ""
            let diffBody = (!patch.isEmpty ? patch : content).trimmingCharacters(in: .whitespacesAndNewlines)
            if !diffBody.isEmpty {
                let file = (data["file"] as? String) ?? ""
                if let last = items.last, last.role == .tool {
                    let combined = (last.detail?.isEmpty == false) ? "\(last.detail!)\n\n\(diffBody)" : diffBody
                    items[items.count - 1] = TerminalSession.TranscriptItem(
                        id: last.id,
                        role: .tool,
                        title: last.title,
                        text: last.text,
                        detail: String(combined.prefix(4000)),
                        timestamp: last.timestamp ?? eventTs,
                        status: last.status ?? "done",
                        rawInput: last.rawInput
                    )
                } else {
                    let itemID = allocateStructuredItemID(for: wire)
                    items.append(TerminalSession.TranscriptItem(
                        id: itemID,
                        role: .tool,
                        title: "Diff",
                        text: file.isEmpty ? "File change" : file,
                        detail: String(diffBody.prefix(4000)),
                        timestamp: eventTs,
                        status: "done"
                    ))
                }
                itemsChanged = true
            }

        case "permission_request":
            activePermission = RemoteAI.parsePermission(data)

        case "permission_resolved":
            activePermission = nil

        case "ansi":
            let chunk = (data["chunk"] as? String) ?? ""
            let cleaned = Self.stripAnsi(chunk).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                if let last = items.last, last.role == .terminal, last.title == "Output" {
                    items[items.count - 1] = TerminalSession.TranscriptItem(
                        id: last.id,
                        role: .terminal,
                        title: "Output",
                        text: last.text + "\n" + cleaned,
                        timestamp: last.timestamp ?? eventTs
                    )
                } else {
                    let itemID = allocateStructuredItemID(for: wire)
                    items.append(TerminalSession.TranscriptItem(
                        id: itemID,
                        role: .terminal,
                        title: "Output",
                        text: cleaned,
                        timestamp: eventTs
                    ))
                }
                itemsChanged = true
            }

        case "cli_event":
            if let text = Self.extractCliEventText(data), !text.isEmpty {
                let itemID = allocateStructuredItemID(for: wire)
                let title = (data["subtype"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "CLI"
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .terminal,
                    title: title,
                    text: text,
                    timestamp: eventTs
                ))
                itemsChanged = true
            }

        case "error", "prompt_refused":
            let msg = (data["message"] as? String) ?? (data["reason"] as? String) ?? "An error occurred."
            if !msg.isEmpty {
                lastError = msg
                let itemID = allocateStructuredItemID(for: wire)
                items.append(TerminalSession.TranscriptItem(
                    id: itemID,
                    role: .terminal,
                    title: "Error",
                    text: msg,
                    timestamp: eventTs
                ))
                itemsChanged = true
            }
            isTurnRunning = false
            turnStartedAt = nil
            settleRunningToolItems()
            itemsChanged = true

        case "stopped", "turn_complete":
            let wasRunning = isTurnRunning
            isTurnRunning = false
            activePermission = nil
            pendingPrompts.removeAll()
            if let turnMs = (data["turnMs"] as? NSNumber)?.doubleValue, turnMs > 0 {
                lastTurnDurationSeconds = turnMs / 1000.0
            } else if let started = turnStartedAt {
                lastTurnDurationSeconds = Date().timeIntervalSince(started)
            }
            turnStartedAt = nil
            if data["isError"] as? Bool == true, let result = data["result"] as? String, !result.isEmpty {
                lastError = result
            }
            settleRunningToolItems()
            if wasRunning || !taskSteps.isEmpty { itemsChanged = true }

        default:
            break
        }
        if !isReplay && itemsChanged {
            rebuildTimelineEntries()
        }
        if itemsChanged {
            totalCount = items.count
            lastUpdated = Date()
        }
    }

    private nonisolated static let structuredProgressTools: Set<String> = [
        "todowrite", "todo_write", "todo_list", "todo",
        "taskcreate", "task_create", "taskupdate", "task_update",
        "update_plan", "update_steps", "exitplanmode", "write_plan"
    ]

    private nonisolated static func encodeStructuredToolInput(name: String, raw: Any?) -> String? {
        guard structuredProgressTools.contains(name.lowercased()),
              let dict = raw as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: dict),
              json.count <= 16_384,
              let str = String(data: json, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private nonisolated static func summarizeToolInput(_ raw: Any?) -> String {
        guard let dict = raw as? [String: Any] else { return "" }
        for key in ["command", "CommandLine", "file_path", "AbsolutePath", "TargetFile", "path", "Path", "query", "Query", "pattern"] {
            if let s = dict[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            }
        }
        if let json = try? JSONSerialization.data(withJSONObject: dict),
           let s = String(data: json, encoding: .utf8) {
            return String(s.prefix(180))
        }
        return ""
    }

    private nonisolated static func extractCliEventText(_ data: [String: Any]) -> String? {
        if let rec = data["record"] as? [String: Any] {
            if let msg = rec["message"] as? String, !msg.isEmpty { return msg }
            if let out = rec["stdout"] as? String, !out.isEmpty { return stripAnsi(out) }
            if let content = rec["content"] as? String, !content.isEmpty {
                // Claude Code wraps local command outputs like /cost or /context in <local-command-stdout>
                if content.contains("<local-command-stdout>") {
                    let stripped = content
                        .replacingOccurrences(of: "<local-command-stdout>", with: "")
                        .replacingOccurrences(of: "</local-command-stdout>", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return stripped.isEmpty ? nil : stripAnsi(stripped)
                }
            }
        }
        return nil
    }

    private nonisolated static func stripAnsi(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
    }

    /// Keeps only prompts the transcript does not contain yet (compared on the last user messages).
    nonisolated static func unconfirmed(_ pending: [String], against items: [TerminalSession.TranscriptItem]) -> [String] {
        guard !pending.isEmpty else { return [] }
        let recentUser = items.suffix(40).filter { $0.role == .user }.map { normalize($0.text) }
        return pending.filter { prompt in
            let p = normalize(prompt)
            return !recentUser.contains { $0 == p || $0.hasPrefix(p) || p.hasPrefix($0) && !$0.isEmpty }
        }
    }

    private nonisolated static func normalize(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Consecutive activity items folded into T3 Code work logs & proposed plans so long agent turns stay crisp and scannable.
public enum TimelineEntry: Identifiable, Equatable {
    case message(TerminalSession.TranscriptItem)
    case tools([TerminalSession.TranscriptItem])
    case workLog(WorkLogGroup)
    case plan(ProposedPlan)

    public var id: String {
        switch self {
        case .message(let item): "m\(item.id)"
        case .tools(let items): "t\(items.first?.id ?? 0)-\(items.count)"
        case .workLog(let group): group.id
        case .plan(let plan): plan.id
        }
    }

    /// Legacy grouping helper kept for existing callers & unit tests.
    public static func build(_ items: [TerminalSession.TranscriptItem]) -> [TimelineEntry] {
        var out: [TimelineEntry] = []
        var run: [TerminalSession.TranscriptItem] = []
        func flush() { if !run.isEmpty { out.append(.tools(run)); run = [] } }
        for item in items {
            if item.role == .tool {
                run.append(item)
            } else {
                flush()
                out.append(.message(item))
            }
        }
        flush()
        return out
    }

    /// 1:1 T3 Code Activity Feed builder:
    /// Groups consecutive reasoning (`thinking`) and tool activity (`tool`) into collapsible `WorkLogGroup`s
    /// with start/end elapsed timestamps, marks the active trailing work log as live while `isTurnRunning`,
    /// and promotes `ExitPlanMode` / `<proposed_plan>` blocks into dedicated `ProposedPlan` cards.
    public static func buildActivityFeed(
        _ items: [TerminalSession.TranscriptItem],
        isTurnRunning: Bool = false
    ) -> [TimelineEntry] {
        var out: [TimelineEntry] = []
        var workRun: [TerminalSession.TranscriptItem] = []
        var pendingPlans: [ProposedPlan] = []
        var lastUserTs: Double? = nil

        func flushWork(endedBy nextTs: Double?, isTailRunning: Bool) {
            guard !workRun.isEmpty else { return }
            let startTs = workRun.compactMap(\.timestamp).min() ?? lastUserTs
            let endTs = nextTs ?? workRun.compactMap(\.timestamp).max()
            let groupId = "w\(workRun.first?.id ?? 0)"
            out.append(.workLog(WorkLogGroup(
                id: groupId,
                items: workRun,
                startedAt: startTs,
                endedAt: isTailRunning ? nil : endTs,
                isRunning: isTailRunning
            )))
            workRun.removeAll(keepingCapacity: true)
            for plan in pendingPlans {
                out.append(.plan(plan))
            }
            pendingPlans.removeAll(keepingCapacity: true)
        }

        for item in items {
            switch item.role {
            case .thinking, .tool:
                workRun.append(item)
                if let plan = ActivityFeedParser.extractProposedPlan(from: item) {
                    pendingPlans.append(plan)
                }
            case .user:
                flushWork(endedBy: item.timestamp, isTailRunning: false)
                lastUserTs = item.timestamp
                out.append(.message(item))
            case .assistant:
                flushWork(endedBy: item.timestamp, isTailRunning: false)
                if let plan = ActivityFeedParser.extractProposedPlan(from: item) {
                    // Strip the raw <proposed_plan> XML wrapper if prose also surrounds it.
                    let stripped = item.text.replacingOccurrences(
                        of: #"<proposed_plan>[\s\S]*?</proposed_plan>"#,
                        with: "",
                        options: .regularExpression
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !stripped.isEmpty {
                        out.append(.message(TerminalSession.TranscriptItem(
                            id: item.id,
                            role: .assistant,
                            title: item.title,
                            text: stripped,
                            detail: item.detail,
                            timestamp: item.timestamp
                        )))
                    }
                    out.append(.plan(plan))
                } else {
                    out.append(.message(item))
                }
            case .terminal:
                flushWork(endedBy: item.timestamp, isTailRunning: false)
                out.append(.message(item))
            }
        }
        flushWork(endedBy: nil, isTailRunning: isTurnRunning)
        return out
    }
}
