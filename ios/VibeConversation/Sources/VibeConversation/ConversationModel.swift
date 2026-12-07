import Foundation
import Observation
import VibeTransport

/// One session of a computer, shown as a conversation. The same model on iPhone, iPad and Mac.
///
/// It has two sources and changes between them by itself:
/// 1. **Structured** (`ai:*`): the host runs the agent itself and sends every message, thought and tool call as a live event.
///    Model, effort and permission mode are changed with `ai:options`, never by sending `/model` as a message.
/// 2. **Transcript**: the agent runs in a terminal and its transcript (or the terminal's output) is read again and again.
///    Sending a message to a supported agent changes to 1; a plain shell stays here.
@MainActor @Observable
public final class ConversationModel {
    public enum Load: Equatable { case idle, loading, loaded, failed(String) }

    /// A message sent from here that the conversation does not show yet.
    struct PendingPrompt: Equatable {
        let id = UUID()
        let shown: String
        /// What the agent gets: the text with citations and notes about skills.
        let sent: String
        /// The host has taken it.
        var isAccepted = false
    }

    public let computerID: UUID
    public let terminalID: String
    public let style: ConversationStyle

    // MARK: What is shown

    /// Code here that changes `items` anywhere but at the end (adding, or changing the last item) bumps `itemsRevision`.
    public internal(set) var items: [TerminalSession.TranscriptItem] = []
    public internal(set) var timelineEntries: [TimelineEntry] = []
    /// The agent's current task list (only with the activity feed).
    public internal(set) var taskSteps: [TaskProgressStep] = []
    public internal(set) var turnStartedAt: Date?
    public internal(set) var lastTurnDurationSeconds: TimeInterval?
    public internal(set) var source: TerminalSession.SessionTranscript.Source?
    public internal(set) var transcriptAgent: String?
    public internal(set) var totalCount = 0
    public internal(set) var truncated = false
    public internal(set) var load: Load = .idle
    public internal(set) var lastUpdated: Date?
    public internal(set) var lastError: String?
    /// A person asked to read everything again, and it is being done.
    public internal(set) var isRefreshing = false
    public internal(set) var isLoadingEarlier = false
    public internal(set) var historyLoadError: String?
    var pending: [PendingPrompt] = []
    /// Incremented when the whole timeline was exchanged, so that views can put their scroll position right.
    public internal(set) var layoutResetNonce = 0

    // MARK: The structured session

    public internal(set) var isStructuredAI = false
    public internal(set) var isTurnRunning = false
    public internal(set) var activeModel = ""
    public internal(set) var activeEffort = ""
    public internal(set) var permissionMode: String?
    public internal(set) var modelOptions: [RemoteAI.ModelOption] = []
    /// Every provider that is installed on the computer, whether it can be used now or not.
    public internal(set) var availableProviders: [RemoteAI.ProviderCatalog] = []
    /// Kept on the host for all devices, and here for the moment before it answers.
    public internal(set) var favoriteModels: [RemoteAI.FavoriteModel] = ConversationModel.loadCachedFavorites()
    /// The providers that really took a turn here, in order.
    public internal(set) var agentsUsed: [String] = []
    public internal(set) var activeEngineOverride: String?
    public internal(set) var activePermission: RemoteAI.PermissionRequest?
    public internal(set) var rewindSupport: RemoteAI.RewindSupport?
    public internal(set) var isReverting = false

    // MARK: The composer

    /// Kept here by an app that has no other place for what is typed but not sent.
    public var draft = ""
    public var citations: [ChatCitation] = []

    // MARK: Where the loaded window is

    /// How many transcript items the host is asked for. Grows only with a host that cannot page (`nextItemLimit`).
    public internal(set) var itemLimit = ConversationModel.baseItemLimit
    var olderExhausted = false
    var structuredHasMore = false
    var oldestLoadedSeq = 0
    var transcriptStartIndex = 0
    var transcriptSupportsCursor = false
    var hasPaginatedTranscript = false

    @ObservationIgnored weak var session: (any ConversationHost)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var outputDebounce: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [HostConnection.Subscription] = []
    /// The connection `subscriptions` belong to, and the one the structured session was last read over.
    @ObservationIgnored private weak var subscribedConnection: HostConnection?
    @ObservationIgnored private weak var attachedConnection: HostConnection?
    @ObservationIgnored private weak var catalogConnection: HostConnection?
    @ObservationIgnored private var fetching = false
    /// The structured session being read. Only one at a time; everybody else waits for its result.
    @ObservationIgnored private var attaching: Task<Bool, Never>?
    /// Changed when the terminal is the agent's own screen again: an answer asked for before that is not wanted any more.
    @ObservationIgnored private var attachGeneration = 0
    @ObservationIgnored private var attachFailures = 0
    @ObservationIgnored private var attachNotBefore = Date.distantPast
    @ObservationIgnored private var isStopped = false
    /// Live events that came while the session was being read. The answer may contain them already.
    @ObservationIgnored private var heldEvents: [RemoteAI.WireEvent] = []
    /// The generation of the host's log that `structuredEvents` are from.
    @ObservationIgnored var logEpoch: Int?
    /// The turn on screen is the one a message on its way is going to start; the host has not said so yet.
    @ObservationIgnored var isTurnAssumed = false
    /// Messages the host has not answered for yet.
    @ObservationIgnored var messagesOnTheirWay = 0
    @ObservationIgnored var switchingProvider = false
    @ObservationIgnored var refreshingCatalog = false
    @ObservationIgnored var switchGeneration: UInt64 = 0
    @ObservationIgnored var hasExplicitModelSelection = false
    @ObservationIgnored var userLockedUIMode = false
    @ObservationIgnored var fastPollUntil = Date.distantPast
    @ObservationIgnored var nextItemID = ConversationModel.firstUnnumberedID
    @ObservationIgnored private var nextLocalItemID = 9_000_000
    @ObservationIgnored var toolItemIndexByCallID: [String: Int] = [:]
    /// Answers to commands handled here, such as `/status`.
    @ObservationIgnored var localItems: [TerminalSession.TranscriptItem] = []
    @ObservationIgnored var structuredEvents: [RemoteAI.WireEvent] = []
    /// What `settledEntries` built last, from which items (up to the question), and at which `itemsRevision`.
    @ObservationIgnored private var settled: (items: [TerminalSession.TranscriptItem], entries: [TimelineEntry], revision: Int)?
    /// Bumped by every change of `items` that is not at their end; until it changes, the settled entries are not compared.
    @ObservationIgnored var itemsRevision = 0
    /// `timelineEntries` begin with `settled.entries` (no code but `rebuildTimelineEntries` sets them).
    @ObservationIgnored private var timelineEntriesHaveSettledHead = false

    public nonisolated static let baseItemLimit = 600
    public nonisolated static let maxItemLimit = 20_000
    private static let pageSize = 600
    static let firstUnnumberedID = 2_000_000

    public init(session: any ConversationHost, terminalID: String, style: ConversationStyle) {
        self.session = session
        self.computerID = session.computerID
        self.terminalID = terminalID
        self.style = style
    }

    public var status: TerminalSession.AgentStatus? { session?.agentStatus(for: terminalID) }
    public var summary: TerminalSession.Summary? { session?.summary(for: terminalID) }
    public var isConnected: Bool { session?.isConnected ?? false }
    public var computerName: String { session?.computerName ?? "" }

    public var agent: AgentKind? {
        AgentKind.resolve(activeEngineOverride)
            ?? AgentKind.resolve(summary?.agent)
            ?? AgentKind.resolve(status?.tool)
            ?? AgentKind.resolve(transcriptAgent)
            ?? AgentKind.resolve(session?.inferredAgent(for: terminalID))
    }

    /// The agent, when the host can run it in a structured session.
    public var engineId: String? {
        RemoteAI.normalizedEngine(from: activeEngineOverride)
            ?? RemoteAI.normalizedEngine(from: summary?.agent)
            ?? RemoteAI.normalizedEngine(from: status?.tool)
            ?? RemoteAI.normalizedEngine(from: transcriptAgent)
            ?? RemoteAI.normalizedEngine(from: agent?.id)
    }

    public var pendingPrompts: [String] { pending.map(\.shown) }
    public var allItems: [TerminalSession.TranscriptItem] { localItems.isEmpty ? items : items + localItems }
    public var hasConversation: Bool { !items.isEmpty || !localItems.isEmpty }

    /// The terminal was opened as a structured session (`claude-ui`), not as the agent's own screen (`claude`).
    var isHostInUIMode: Bool { summary?.agent?.lowercased().hasSuffix("-ui") == true }
    private var hasChat: Bool { items.contains { $0.role == .user || $0.role == .assistant } }
    var workingDirectory: String? { summary?.cwd ?? summary?.workspacePath }

    var isTurnEffectivelyActive: Bool { isTurnRunning || (!isStructuredAI && status?.state == .working) }

    func rebuildTimelineEntries() {
        let all = allItems
        let (head, reused) = settledEntries(of: all)
        let tail = build(all[(all.lastIndex { $0.role == .user } ?? 0)...], isTurnRunning: isTurnEffectivelyActive)
        // The same settled part as last time: only the turn's entries are exchanged, without copying all the others.
        if reused, timelineEntriesHaveSettledHead, timelineEntries.count >= head.count {
            timelineEntries.replaceSubrange(head.count..., with: tail)
        } else {
            timelineEntries = head + tail
        }
        timelineEntriesHaveSettledHead = true
        if case .activityFeed = style.timeline {
            taskSteps = ActivityFeedParser.extractCurrentTurnTaskProgress(from: items, isTurnActive: isTurnEffectivelyActive)
        }
    }

    private func build(_ items: ArraySlice<TerminalSession.TranscriptItem>, isTurnRunning: Bool) -> [TimelineEntry] {
        switch style.timeline {
        case .activityFeed: TimelineEntry.buildActivityFeed(Array(items), isTurnRunning: isTurnRunning)
        case .toolGroups: TimelineEntry.build(Array(items))
        }
    }

    /// The entries of everything before the last question. A question ends what came before it, so these do not change while
    /// the agent answers: they are built once and kept, and only the turn being answered is built again on every event
    /// (building all of it made each streamed piece cost more the longer the conversation was). They are built again when
    /// anything before the question is different (earlier messages loaded, a rewind, a tool result for an older call).
    /// @returns also whether they are the ones of the last time
    private func settledEntries(of all: [TerminalSession.TranscriptItem]) -> (entries: [TimelineEntry], reused: Bool) {
        guard let split = all.lastIndex(where: { $0.role == .user }), split > 0 else {
            let reused = settled == nil
            settled = nil
            return ([], reused)
        }
        // With the question: it ends the work log before it, at its time.
        if let settled, settled.items.count == split + 1,
           settled.revision == itemsRevision || settled.items.elementsEqual(all[...split]) {
            self.settled?.revision = itemsRevision
            return (settled.entries, true)
        }
        // Built with the question itself, which closes the last work log with its time; the question is in the turn instead.
        var entries = build(all[...split], isTurnRunning: false)
        entries.removeLast()
        settled = (Array(all[...split]), entries, itemsRevision)
        return (entries, false)
    }

    // MARK: - While it is on screen

    public func startLive() {
        leaveStructuredIfTheTerminalDid()
        guard pollTask == nil else { return }
        isStopped = false
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                try? await Task.sleep(nanoseconds: UInt64(self.pollPause * 1_000_000_000))
            }
        }
    }

    public func stopLive() {
        isStopped = true
        pollTask?.cancel()
        pollTask = nil
        outputDebounce?.cancel()
        outputDebounce = nil
        unsubscribe()
        // What happens from here on is not heard: read it again next time.
        attachedConnection = nil
    }

    private func poll() async {
        guard let session, session.isConnected else { return }
        followConnection()
        attachIfNeeded()
        if session.liveConnection !== catalogConnection {
            catalogConnection = session.liveConnection
            Task { [weak self] in
                _ = await self?.attaching?.value
                await self?.refreshModelCatalog()
            }
        }
        if !isStructuredAI { await refresh() }
    }

    /// Live events arrive by themselves, but none that were sent before this connection, and none count before the log was read.
    private func attachIfNeeded() {
        guard attaching == nil, isStructuredAI || isHostInUIMode, Date() >= attachNotBefore,
              let session, session.isConnected, session.liveConnection !== attachedConnection else { return }
        Task { [weak self] in await self?.attachStructuredAI(forceModeSwitch: false) }
    }

    private var pollPause: TimeInterval {
        if isStructuredAI { return 2 }                       // only looks whether the connection is another one
        if Date() < fastPollUntil { return style.afterSending }
        switch status?.state {
        case .working: return style.whileWorking
        case .blocked: return style.whileBlocked
        default: return pending.isEmpty ? style.atRest : style.whileConfirming
        }
    }

    private func unsubscribe() {
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        subscribedConnection = nil
    }

    /// Listens on the connection there is now. After a reconnect that is another one, and the old one says nothing any more.
    func followConnection() {
        guard !isStopped, let session, let live = session.liveConnection, live !== subscribedConnection else { return }
        unsubscribe()
        subscribedConnection = live
        attachFailures = 0
        attachNotBefore = .distantPast
        subscriptions = [
            session.ai.subscribe { [weak self] wire in
                guard let self, wire.sessionId == self.terminalID else { return }
                self.receive(wire)
            },
            session.ai.subscribeFavoritesUpdated { [weak self] in self?.adoptFavorites($0) },
            session.ai.subscribeProvidersUpdated { [weak self] in self?.adoptProviders($0) },
        ].compactMap { $0 }
        guard style.followsTerminalOutput else { return }
        subscriptions.append(live.on("output") { [weak self] payload in
            guard let self, !self.isStructuredAI, self.pollTask != nil,
                  ((payload.first as? [String: Any])?["sessionId"] as? String) == self.terminalID else { return }
            self.outputDebounce?.cancel()
            self.outputDebounce = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled, let self, !self.isStructuredAI else { return }
                await self.refresh()
            }
        })
    }

    /// The session goes to the agent's own screen in the terminal. Without this a stale `isStructuredAI` would keep the
    /// transcript from being read on the way back.
    public func detachStructuredAIForTerminalMode() {
        stopLive()
        userLockedUIMode = false
        leaveStructured()
    }

    private func leaveStructured() {
        attachGeneration += 1
        isStructuredAI = false
        isTurnAssumed = false
        isTurnRunning = false
        turnStartedAt = nil
        activePermission = nil
    }

    /// Back from the terminal: what was said there belongs here too.
    public func syncOnReturnFromTerminal() async {
        if !isHostInUIMode { leaveStructured() }
        await refresh()
    }

    private func leaveStructuredIfTheTerminalDid() {
        guard isStructuredAI, summary?.agent != nil, !isHostInUIMode, !userLockedUIMode, activeEngineOverride == nil else { return }
        leaveStructured()
    }

    // MARK: - Reading

    /// The Retry button of the error screen: shows the loading screen again, which a poll does not.
    public func retry() async {
        guard case .failed(let message) = load else { return await refresh() }
        load = .loading
        await refresh()
        // Nothing could be read (no connection), and no read is running that will tell.
        if case .loading = load, !fetching { load = .failed(message) }
    }

    public func refresh() async {
        guard !fetching, !switchingProvider, let session, session.isConnected else { return }
        leaveStructuredIfTheTerminalDid()
        if isStructuredAI {
            await attachStructuredAI(forceModeSwitch: false)
            return
        }
        fetching = true
        defer { fetching = false }
        // Only the first read shows the loading screen: this also runs as a poll, and a conversation without messages stays empty.
        if case .idle = load { load = .loading }
        do {
            try await readTranscript(from: session)
        } catch {
            if case .loading = load { load = .failed(String(describing: error)) }
        }
    }

    /// The refresh button: connects if need be, and reads everything again even while a poll is running.
    public func forceRefresh() async {
        guard !isRefreshing, let session else { return }
        isRefreshing = true
        let startedAt = Date()
        defer {
            // Long enough to be seen.
            let rest = max(0, 0.32 - Date().timeIntervalSince(startedAt))
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000))
                self?.isRefreshing = false
            }
        }
        if !session.isConnected {
            await session.retry()
            guard session.isConnected else { return }
        }
        olderExhausted = false
        if isStructuredAI {
            await attachStructuredAI(forceModeSwitch: false)
        } else {
            fetching = true
            defer { fetching = false }
            do {
                try await readTranscript(from: session, replacing: true)
            } catch {
                if items.isEmpty { load = .failed(String(describing: error)) }
            }
        }
        await refreshModelCatalog(force: true)
    }

    /// `replacing` drops the older pages that were loaded before.
    private func readTranscript(from session: any ConversationHost, replacing: Bool = false) async throws {
        let t = try await session.transcript(for: terminalID, maxItems: itemLimit, beforeIndex: nil)
        // A structured session or another provider may have taken over meanwhile; this answer is older than that.
        guard !isStructuredAI, !switchingProvider else { return }
        load = .loaded
        lastUpdated = Date()
        guard !keepsVisibleHistory(insteadOf: t) else { return }

        var next = t.items
        var start = t.startIndex
        if replacing || t.startIndex == 0 { hasPaginatedTranscript = false }
        if hasPaginatedTranscript, t.source == .transcript, let first = items.first?.id, first < t.startIndex {
            let older = items.filter { $0.id < t.startIndex }
            next = older + next
            start = min(transcriptStartIndex, older.first?.id ?? start)
        }
        // With the same items the last work log can still have ended.
        let showsWork = if case .workLog(let group) = timelineEntries.last { group.isRunning } else { false }
        if next != items || showsWork != isTurnEffectivelyActive {
            items = next
            itemsRevision &+= 1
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
        transcriptStartIndex = start
        transcriptSupportsCursor = t.hasExplicitStartIndex
        truncated = start > 0 || (t.truncated && !hasPaginatedTranscript)
        historyLoadError = nil
        confirmPending()
    }

    /// While a session changes hands the host can answer with the bare terminal, or with nothing. That is not the conversation
    /// being emptied: `conversation_reset` says so when it is.
    private func keepsVisibleHistory(insteadOf transcript: TerminalSession.SessionTranscript) -> Bool {
        if transcript.source == .pty { return isHostInUIMode || userLockedUIMode || activeEngineOverride != nil || hasChat }
        return transcript.items.isEmpty && hasChat
    }

    // MARK: - Earlier messages

    public var hasMoreHistory: Bool {
        if isStructuredAI { return structuredHasMore && oldestLoadedSeq > 1 }
        guard !olderExhausted else { return false }
        if hasPaginatedTranscript || transcriptStartIndex > 0 { return transcriptStartIndex > 0 }
        return truncated && itemLimit < Self.maxItemLimit
    }

    public func loadEarlierHistory() async {
        guard hasMoreHistory, !isLoadingEarlier, let session, session.isConnected else { return }
        isLoadingEarlier = true
        historyLoadError = nil
        defer { isLoadingEarlier = false }
        do {
            if isStructuredAI {
                if try await pullStructuredHistory(from: session, chunks: 4, maxBytes: 192 * 1024) {
                    rebuildFromStructuredEvents()
                    lastUpdated = Date()
                }
            } else if try await !loadTranscriptPage(from: session) {
                try await loadLargerTranscript(from: session)
            }
        } catch {
            historyLoadError = error.localizedDescription
        }
    }

    /// @returns false when the host cannot page or had nothing new
    private func loadTranscriptPage(from session: any ConversationHost) async throws -> Bool {
        guard source == .transcript, transcriptSupportsCursor, transcriptStartIndex > 0 else { return false }
        let start = transcriptStartIndex
        let page = try await session.transcript(for: terminalID, maxItems: Self.pageSize, beforeIndex: start)
        let first = items.first?.id ?? start
        let older = page.items.filter { $0.id < first }
        guard !isStructuredAI, page.startIndex < start, !older.isEmpty else { return false }
        items.insert(contentsOf: older, at: 0)
        itemsRevision &+= 1
        hasPaginatedTranscript = true
        transcriptStartIndex = page.startIndex
        totalCount = max(totalCount, page.totalCount)
        truncated = page.startIndex > 0
        rebuildTimelineEntries()
        lastUpdated = Date()
        return true
    }

    /// An older host, or the output of a terminal: everything again, with a larger window.
    private func loadLargerTranscript(from session: any ConversationHost) async throws {
        for _ in 0..<200 where fetching { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard !fetching, !isStructuredAI else { return }
        fetching = true
        defer { fetching = false }
        let before = items.count, limit = itemLimit
        itemLimit = Self.nextItemLimit(after: limit)
        do {
            try await readTranscript(from: session)
        } catch {
            itemLimit = limit
            throw error
        }
        // The host's own ceiling was reached first.
        if items.count <= before { olderExhausted = true }
    }

    public nonisolated static func nextItemLimit(after current: Int) -> Int {
        [1000, 3500, 10_000].first { $0 > current } ?? maxItemLimit
    }

    /// @returns whether anything was added to `structuredEvents`
    private func pullStructuredHistory(from session: any ConversationHost, chunks: Int, maxBytes: Int, untilUserTurns turns: Int = .max) async throws -> Bool {
        var added = false
        for _ in 0..<chunks {
            guard structuredHasMore, oldestLoadedSeq > 1,
                  structuredEvents.lazy.filter({ $0.event == "user_message" }).count < turns else { break }
            let before = oldestLoadedSeq
            let chunk = try await session.ai.history(sessionId: terminalID, before: before, maxBytes: maxBytes)
            // Reset or read again meanwhile: this belongs in front of something that is gone.
            guard oldestLoadedSeq == before else { return added }
            let older = chunk.events.filter { ($0.seq ?? .max) < before }
            guard !older.isEmpty else {
                structuredHasMore = false
                break
            }
            structuredEvents.insert(contentsOf: EventCompaction.compact(older), at: 0)
            oldestLoadedSeq = older.first?.seq ?? max(1, before - older.count)
            structuredHasMore = chunk.hasMore && oldestLoadedSeq > 1
            added = true
        }
        return added
    }

    /// One turn with much tool output can fill the host's first window; then there is hardly any conversation to see.
    func fillStructuredHistory(from session: any ConversationHost, userTurns: Int, chunks: Int) async {
        _ = try? await pullStructuredHistory(from: session, chunks: chunks, maxBytes: 256 * 1024, untilUserTurns: userTurns)
    }

    // MARK: - The structured session

    /// Reads the host's structured session of this terminal and goes on with its live events.
    /// - Parameters:
    ///   - forceModeSwitch: make a structured session of a terminal that runs the agent's own screen.
    ///   - allowEmpty: an answer without messages is right, not a session that is still being made.
    @discardableResult
    public func attachStructuredAI(forceModeSwitch: Bool = true, allowEmpty: Bool = false) async -> Bool {
        while let running = attaching {
            let attached = await running.value
            // Good enough, unless this one wants more than that one did.
            if attached ? !allowEmpty : !forceModeSwitch { return attached }
        }
        let task = Task { await readStructuredSession(forceModeSwitch: forceModeSwitch, allowEmpty: allowEmpty) }
        attaching = task
        let attached = await task.value
        return attached
    }

    private func readStructuredSession(forceModeSwitch: Bool, allowEmpty: Bool) async -> Bool {
        defer {
            attaching = nil
            releaseHeldEvents()
        }
        guard let session, session.isConnected, let engine = engineId, !switchingProvider else { return false }
        let generations = (attachGeneration, switchGeneration)
        let wasLocked = userLockedUIMode
        do {
            if forceModeSwitch {
                userLockedUIMode = true
                do {
                    if !isHostInUIMode { try await session.setSessionMode(terminalID, mode: "ui") }
                } catch {
                    userLockedUIMode = wasLocked
                    throw error
                }
            }
            followConnection()
            let connection = session.liveConnection
            var options: [String: Any] = [:]
            if !activeModel.isEmpty { options["model"] = activeModel }
            if !activeEffort.isEmpty { options["effort"] = activeEffort }
            if let permissionMode, !permissionMode.isEmpty { options["mode"] = permissionMode }
            let result = try await session.ai.create(sessionId: terminalID, engine: engine, cwd: workingDirectory, options: options)
            // Another provider was chosen, or the terminal is the agent's own screen again: this answer is older than that.
            guard generations == (attachGeneration, switchGeneration) else { return false }
            if !isStopped { attachedConnection = connection }
            attachFailures = 0
            isStructuredAI = true
            source = .transcript
            if activeEngineOverride == nil, !result.engine.isEmpty { transcriptAgent = result.engine }
            // A message that is on its way starts a turn the host did not know of yet.
            isTurnAssumed = !result.isTurnRunning && messagesOnTheirWay > 0
            if !isTurnAssumed {
                isTurnRunning = result.isTurnRunning
                turnStartedAt = result.isTurnRunning ? Date().addingTimeInterval(-max(0, result.elapsedMs) / 1000) : nil
            }
            // Nothing waits behind a turn when there is none.
            if !result.isTurnRunning { pending.removeAll(where: \.isAccepted) }
            if let ms = result.lastTurnMs, ms > 0 { lastTurnDurationSeconds = ms / 1000 }
            if !result.modelOptions.isEmpty { modelOptions = result.modelOptions }
            if !result.agentsUsed.isEmpty { agentsUsed = result.agentsUsed }
            if !result.model.isEmpty, !hasExplicitModelSelection || activeModel.isEmpty { activeModel = result.model }
            if !result.effort.isEmpty, !hasExplicitModelSelection || activeEffort.isEmpty { activeEffort = result.effort }
            permissionMode = result.permissionMode
            activePermission = result.activePermission

            adoptStructuredWindow(result, keepingOlder: !allowEmpty)
            await fillStructuredHistory(from: session, userTurns: 12, chunks: 4)
            guard generations == (attachGeneration, switchGeneration) else { return false }
            rebuildFromStructuredEvents(keepingVisibleIfEmpty: !allowEmpty)

            confirmPending()
            load = .loaded
            lastUpdated = Date()
            lastError = nil
            Task { [weak self] in await self?.refreshRewindSupport() }
            return true
        } catch {
            lastError = error.localizedDescription
            // Each try can start the agent on the computer.
            attachFailures += 1
            attachNotBefore = Date().addingTimeInterval(min(60, 2 * pow(2, Double(attachFailures))))
            return false
        }
    }

    /// The host sends the newest part of its log. Older parts that were loaded before stay when the two meet without a gap.
    func adoptStructuredWindow(_ result: RemoteAI.CreateResult, keepingOlder: Bool) {
        let first = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
        let older = structuredEvents.filter { ($0.seq ?? .max) < first }
        let isSameLog = result.epoch == nil || logEpoch == nil || result.epoch == logEpoch
        // An event put together from pieces on both sides of `first` would show those pieces twice: then not kept.
        if keepingOlder, first > 1, isSameLog, older.last?.throughSeq == first - 1 {
            structuredEvents = older + EventCompaction.compactFinished(result.events)
            oldestLoadedSeq = older.first?.seq ?? first
            // Also when only live events had been heard so far: the log began before them.
            structuredHasMore = result.hasMore && oldestLoadedSeq > 1
        } else {
            structuredEvents = EventCompaction.compactFinished(result.events)
            oldestLoadedSeq = first
            structuredHasMore = result.hasMore && first > 1
        }
        logEpoch = result.epoch ?? logEpoch
    }

    /// The host makes the structured session with the next message: nothing to read first, but live events to follow.
    func assumeStructuredAI() {
        followConnection()
        // A session that exists already has a log to read.
        if !isStopped, isStructuredAI || !isHostInUIMode { attachedConnection = session?.liveConnection }
        isStructuredAI = true
        source = .transcript
    }

    // MARK: Live events

    private func receive(_ wire: RemoteAI.WireEvent) {
        if attaching != nil || switchingProvider {
            heldEvents.append(wire)
        } else if isStructuredAI {
            applyStructuredEvent(wire)
        } else {
            // Another device talks to it, or it was opened before there was a connection: its log comes first.
            attachIfNeeded()
        }
    }

    /// Applies what came after the answer. What the answer contains, and what belongs to a log before it, is dropped.
    func releaseHeldEvents() {
        guard attaching == nil, !switchingProvider else { return }
        let held = heldEvents
        heldEvents = []
        guard isStructuredAI else { return }
        for wire in held {
            if let epoch = wire.epoch, let logEpoch {
                if wire.event == "conversation_reset" ? epoch <= logEpoch : epoch < logEpoch { continue }
            } else if wire.event == "conversation_reset" {
                continue
            }
            if let seq = wire.seq, seq <= structuredEvents.last?.throughSeq ?? 0 { continue }
            applyStructuredEvent(wire)
        }
    }

    // MARK: - Items of this device

    @discardableResult
    func appendLocalItem(title: String, text: String) -> Int {
        nextLocalItemID += 1
        localItems.append(TerminalSession.TranscriptItem(
            id: nextLocalItemID, role: .terminal, title: title, text: text, timestamp: Date().timeIntervalSince1970 * 1000
        ))
        rebuildTimelineEntries()
        lastUpdated = Date()
        return nextLocalItemID
    }

    func removeLocalItem(_ id: Int) {
        localItems.removeAll { $0.id == id }
        rebuildTimelineEntries()
    }

    func confirmPending() {
        guard !pending.isEmpty else { return }
        pending.removeAll { Self.unconfirmed([$0.sent], against: items).isEmpty }
    }

    /// Keeps only prompts the conversation does not contain yet (compared with its last user messages).
    nonisolated static func unconfirmed(_ pending: [String], against items: [TerminalSession.TranscriptItem]) -> [String] {
        guard !pending.isEmpty else { return [] }
        let recentUser = items.suffix(40).filter { $0.role == .user }.map { normalize($0.text) }
        return pending.filter { prompt in
            let p = normalize(prompt)
            return !recentUser.contains { $0 == p || $0.hasPrefix(p) || p.hasPrefix($0) && !$0.isEmpty }
        }
    }

    nonisolated static func normalize(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
