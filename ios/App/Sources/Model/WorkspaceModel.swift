import Foundation
import Observation
import VibeTransport
import VibeWorkspace

/// A workspace on screen: the saved layout (`Workspace`, rules and geometry in `VibeWorkspace`) tied to one or more
/// live computer sessions (`HostSession`). Each block resolves its own computer's `HostSession` and `TerminalPane`, so
/// terminals, files, remote desktops, port pages and notes live side by side in one workspace and stay synced
/// with the primary computer across connected devices (`workspace:get` / `workspace:set` / `workspace:updated`).
@MainActor @Observable
final class WorkspaceModel {
    enum SyncStatus: Equatable {
        /// Stored locally on this device (offline or host does not support workspace sync).
        case localOnly
        /// Pulling or pushing layout and notes with the host.
        case syncing
        /// Synchronized with the host at `revision`.
        case synced(revision: Int)
        /// Last sync attempt failed (layout remains safely saved locally).
        case error(String)
    }

    /// Which workspace folder's terminal sessions are currently displayed on the primary computer's Canvas.
    enum FolderScope: Equatable {
        /// Show all sessions on the primary computer (default when no workspace folders exist).
        case all
        /// Show ONLY primary sessions belonging to the workspace folder `id` (`nil` = ungrouped "Other terminals").
        case folder(id: String?)
    }

    /// Display presentation mode for a terminal block on the iOS Canvas (defaults to `.gui`, freely toggleable to `.cli`).
    enum TerminalDisplayMode: String, Equatable, Hashable, Sendable {
        case gui
        case cli
    }

    private(set) var workspace: Workspace
    /// Primary computer's session (owns the saved layout file; blocks with `computerID == nil` belong to this computer).
    let session: HostSession
    /// Active workspace folder filter for Canvas tabs and windows on the primary computer.
    private(set) var folderScope: FolderScope = .all
    /// Per-block GUI/CLI display mode (defaults to `.gui` for every terminal window so Canvas opens in rich GUI mode).
    private(set) var terminalDisplayModes: [UUID: TerminalDisplayMode] = [:]
    /// Set when the layout could not be saved; shown once.
    var storageProblem: String?
    /// Live Stage 4 workspace sync state with the primary computer's host.
    private(set) var syncStatus: SyncStatus = .localOnly
    private(set) var lastSyncedAt: Date?

    @ObservationIgnored private let store: WorkspaceStore?
    @ObservationIgnored let computer: UUID
    @ObservationIgnored private let sessionResolver: (UUID) -> HostSession?
    @ObservationIgnored private let existingSessionResolver: (UUID) -> HostSession?
    @ObservationIgnored private var observedComputers: Set<UUID> = []
    /// Terminals the user explicitly removed from the canvas (still running on the computer; tapping them in the Hub re-adds them).
    @ObservationIgnored private var dismissedTerminalIDs: Set<String> = []

    // MARK: Stage 4 host sync state
    @ObservationIgnored private(set) var syncState: WorkspaceSyncState
    @ObservationIgnored private var lastRecordedWorkspace: Workspace
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var isApplyingRemoteSync = false
    /// Debounce delay before pushing local edits to the host (smoothly batches note typing without per-keystroke chatter).
    @ObservationIgnored var syncDebounceNanoseconds: UInt64 = 350_000_000
    /// Clock hook for deterministic unit tests (epoch milliseconds).
    @ObservationIgnored var nowMs: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    /// Notifies `AppModel` when a user-initiated edit persisted locally so Stage 4b cloud sync can push debounced updates.
    @ObservationIgnored var onLocalWorkspaceChanged: (() -> Void)?

    /// What a computer opened for the first time shows: one terminal in full-screen tabs mode.
    static var firstLayout: Workspace {
        var w = Workspace(mode: .tabs)
        w.add(.terminal(sessionID: nil))
        return w
    }

    init(session: HostSession, store: WorkspaceStore?,
         existingSessionForComputer: ((UUID) -> HostSession?)? = nil,
         sessionForComputer: ((UUID) -> HostSession?)? = nil) {
        self.session = session
        self.store = store
        computer = session.profile.id
        let fallbackResolver: (UUID) -> HostSession? = { [weak session] id in
            id == session?.profile.id ? session : nil
        }
        self.sessionResolver = sessionForComputer ?? fallbackResolver
        self.existingSessionResolver = existingSessionForComputer ?? sessionForComputer ?? fallbackResolver
        let loaded = store?.load(for: session.profile.id) ?? Self.firstLayout
        workspace = loaded
        lastRecordedWorkspace = loaded
        syncState = store?.loadSyncState(for: session.profile.id) ?? WorkspaceSyncState()
        if store != nil, let restoredScope = Self.loadSavedFolderScope(for: session.profile.id) {
            folderScope = restoredScope
        }
        observeSession(session, isPrimary: true)
        if session.phase == .connected {
            pruneDeadPrimaryTerminalsBeforeAttach()
        }
        for block in workspace.blocks { attach(block) }
        if session.phase == .connected {
            Task { [weak self] in await self?.syncNow() }
        }
    }

    /// Removes primary terminal blocks whose saved `sessionID` no longer exists on an already-connected host
    /// BEFORE attaching panes, preventing stale layouts from stealing terminals or spawning blank ones.
    private func pruneDeadPrimaryTerminalsBeforeAttach() {
        let liveIDs = Set(session.terminals.map(\.id))
        let dead = workspace.blocks.filter { block in
            guard block.computerID == nil, let sid = block.kind.terminalSessionID else { return false }
            return !liveIDs.contains(sid)
        }
        for block in dead {
            workspace.remove(block.id)
        }
    }

    deinit {
        pushTask?.cancel()
    }

    /// Releases every `TerminalPane` owned by this workspace across all live computer sessions (without killing remote PTYs)
    /// and clears session callbacks. Called before `AppModel` swaps in another workspace so dead panes never stay claimed
    /// in `HostSession.panes` and trigger unwanted new terminal creations.
    func tearDownPanes() {
        pushTask?.cancel()
        pushTask = nil
        for block in workspace.blocks {
            if case .terminal = block.kind {
                let cid = effectiveComputerID(for: block)
                if cid == computer {
                    session.releasePane(block.id)
                } else {
                    existingSessionResolver(cid)?.releasePane(block.id)
                }
            }
        }
        session.onTerminalsUpdated = nil
        session.onConnectedForSync = nil
        session.onWorkspaceRemoteUpdated = nil
        session.autoAssignFilter = nil
        session.autoCreateScope = nil
        for cid in observedComputers where cid != computer {
            existingSessionResolver(cid)?.onTerminalsUpdated = nil
        }
        observedComputers.removeAll()
    }

    // MARK: multi-computer lookup

    /// Resolves a block's computer id (`nil` -> primary computer).
    func effectiveComputerID(for block: Block) -> UUID {
        block.computerID ?? computer
    }

    /// Normalizes a computer id for storage in `Workspace` (`primary -> nil`, secondary -> explicit UUID).
    func storedComputerID(for computerID: UUID?) -> UUID? {
        guard let computerID, computerID != computer else { return nil }
        return computerID
    }

    /// True when the workspace currently has blocks spanning more than one computer.
    var isMultiComputer: Bool {
        workspace.distinctComputers(default: computer).count > 1
    }

    /// True when the workspace uses this computer (either as primary or via at least one secondary block).
    func usesComputer(_ computerID: UUID) -> Bool {
        computerID == computer || workspace.blocks.contains { $0.computerID == computerID }
    }

    /// The `HostSession` backing a given computer id (may trigger creation/connection via `sessionResolver`).
    func session(forComputer computerID: UUID) -> HostSession? {
        if computerID == computer { return session }
        guard let resolved = sessionResolver(computerID) else { return nil }
        observeSession(resolved, isPrimary: false)
        return resolved
    }

    /// The `HostSession` backing a specific block.
    func session(for block: Block) -> HostSession? {
        session(forComputer: effectiveComputerID(for: block))
    }

    /// The pane of a terminal block (made when the block was added or loaded). Looking it up never makes one.
    func pane(for id: UUID) -> TerminalPane? {
        guard let block = workspace.block(id), let s = session(for: block) else { return nil }
        return s.panes.first { $0.id == id }
    }

    /// Active GUI/CLI mode for a terminal block (defaults to `.gui`, matching Desktop Workbench).
    func displayMode(for blockID: UUID) -> TerminalDisplayMode {
        terminalDisplayModes[blockID] ?? .gui
    }

    func setDisplayMode(_ mode: TerminalDisplayMode, for blockID: UUID) {
        let changed = terminalDisplayModes[blockID] != mode
        if changed {
            terminalDisplayModes[blockID] = mode
        }
        if mode == .cli {
            ensureTerminalAgentReady(for: blockID)
        } else if changed,
                  let block = workspace.block(blockID),
                  let hostSession = session(for: block),
                  let tid = pane(for: blockID)?.terminalID {
            let convo = hostSession.conversation(for: tid)
            Task { await convo.syncOnReturnFromTerminal() }
        }
    }

    /// Ensures an AI agent session's PTY is actually running its CLI TUI when viewed in Terminal (CLI) mode.
    /// Safe and idempotent: the host leaves already-running CLI TUIs untouched and resumes bare-shell PTYs in place.
    func ensureTerminalAgentReady(for blockID: UUID) {
        guard let block = workspace.block(blockID),
              let hostSession = session(for: block),
              hostSession.phase == .connected,
              let tid = pane(for: blockID)?.terminalID else { return }
        let summary = hostSession.summary(for: tid)
        let convo = hostSession.conversation(for: tid)
        let hasAgent = summary?.agent.flatMap({ $0.isEmpty ? nil : $0 }) != nil
            || convo.engineId != nil
        guard hasAgent else { return }
        if summary?.agent?.lowercased().hasSuffix("-ui") == true || convo.isStructuredAI {
            convo.detachStructuredAIForTerminalMode()
        }
        Task {
            try? await hostSession.setSessionMode(tid, mode: "terminal")
        }
    }

    func toggleDisplayMode(for blockID: UUID) {
        setDisplayMode(displayMode(for: blockID) == .gui ? .cli : .gui, for: blockID)
    }

    // MARK: folder scoping

    /// Workspace folder ID when scoped to a specific folder (`nil` when `.all` or ungrouped `"Other terminals"`).
    var activeFolderWorkspaceID: String? {
        if case .folder(let id) = folderScope { return id }
        return nil
    }

    /// Display name of the currently active workspace folder (`nil` when showing `.all`).
    var activeFolderName: String? {
        guard case .folder(let id) = folderScope else { return nil }
        guard let id else { return String(appLocalized: "Other terminals") }
        let list = session.workspaces.isEmpty ? session.cachedWorkspaces : session.workspaces
        return list.first(where: { $0.id == id })?.name ?? id
    }

    /// Filesystem path of the currently active workspace folder, if any.
    var activeFolderPath: String? {
        guard case .folder(let id) = folderScope, let id else { return nil }
        let list = session.workspaces.isEmpty ? session.cachedWorkspaces : session.workspaces
        return list.first(where: { $0.id == id })?.path
    }

    /// Whether a host terminal summary belongs to the active `folderScope`.
    func matchesScope(_ summary: TerminalSession.Summary) -> Bool {
        switch folderScope {
        case .all:
            return true
        case .folder(let targetID):
            let knownList = session.workspaces.isEmpty ? session.cachedWorkspaces : session.workspaces
            let knownWorkspaces = Set(knownList.map(\.id))
            if let targetID {
                if summary.workspaceId == targetID { return true }
                if let folder = knownList.first(where: { $0.id == targetID }),
                   let folderPath = folder.path, !folderPath.isEmpty,
                   let path = summary.workspacePath ?? summary.cwd,
                   (path == folderPath || path.hasPrefix(folderPath + "/")),
                   (summary.workspaceId == nil || summary.workspaceId?.isEmpty == true) {
                    return true
                }
                // Self-heal if the saved targetID folder was deleted on the computer and no terminal references it.
                let allTerminals = session.terminals.isEmpty ? session.cachedTerminals : session.terminals
                if !knownWorkspaces.isEmpty && !knownWorkspaces.contains(targetID)
                    && !allTerminals.contains(where: { $0.workspaceId == targetID }) {
                    return true
                }
                return false
            }
            guard let wsId = summary.workspaceId, !wsId.isEmpty else { return true }
            return !knownWorkspaces.contains(wsId)
        }
    }

    /// Stamps `blockTimestamps` for every primary block currently present in `target` without adding deletion tombstones
    /// for out-of-scope folders' blocks (preventing folder switches from tombstoning another folder's sessions).
    private func stampPresentBlocksInSyncState(on target: Workspace, state: inout WorkspaceSyncState, now: Int64) {
        for block in target.blocks where block.computerID == nil {
            if state.blockTimestamps[block.id] == nil {
                state.blockTimestamps[block.id] = max(state.layoutUpdatedAt, now)
            }
            state.tombstones.removeValue(forKey: block.id)
        }
    }

    /// Switches the Canvas tab bar and windows to display ONLY primary terminal sessions belonging to `scope`.
    /// Releases out-of-scope terminal panes without terminating their remote PTYs, and keeps non-terminal blocks
    /// (Files, Desktop, Ports, Notes) and secondary-computer blocks intact.
    func setFolderScope(_ scope: FolderScope, preservingFocusOn preferredTerminalID: String? = nil) {
        let priorFocus = workspace.activeTabID ?? workspace.focused
        folderScope = scope
        if store != nil { Self.saveFolderScope(scope, for: computer) }
        let sourceTerminals = (session.phase == .connected || session.cachedTerminals.isEmpty)
            ? session.terminals
            : session.cachedTerminals
        let scopedTerminals = sourceTerminals.filter { matchesScope($0) }
        var allowedIDs = Set(scopedTerminals.map(\.id))
        if let preferredTerminalID { allowedIDs.insert(preferredTerminalID) }

        // 1. Release panes & remove primary terminal blocks outside this folder (and stale blank placeholders).
        let toRemove = workspace.blocks.filter { block in
            guard block.computerID == nil, case .terminal(let sid) = block.kind else { return false }
            guard let sid else { return !allowedIDs.isEmpty }
            return !allowedIDs.contains(sid)
        }
        for block in toRemove {
            session.releasePane(block.id)
            workspace.remove(block.id)
        }

        // 2. Add in-scope live terminals up to maxBlocks (reserving 1 slot if preferredTerminalID isn't added yet).
        let needReserve = preferredTerminalID.map { pid in
            workspace.holder(of: pid, on: nil) == nil && !scopedTerminals.contains(where: { $0.id == pid })
        } ?? false
        let limit = needReserve ? max(0, Workspace.maxBlocks - 1) : Workspace.maxBlocks
        for item in scopedTerminals where !dismissedTerminalIDs.contains(item.id) && workspace.holder(of: item.id, on: nil) == nil {
            guard workspace.blocks.count < limit else { break }
            if let newID = workspace.add(.terminal(sessionID: item.id), on: nil), let newBlock = workspace.block(newID) {
                attach(newBlock)
            }
        }

        // 3. Focus preferred terminal if already present, otherwise preserve prior non-terminal/in-scope focus.
        if let pid = preferredTerminalID, let holder = workspace.holder(of: pid, on: nil) {
            workspace.focus(holder)
        } else if let priorFocus, workspace.block(priorFocus) != nil {
            workspace.focus(priorFocus)
        } else if let focused = workspace.focused, workspace.block(focused) != nil {
            workspace.focus(focused)
        } else if let first = workspace.blocks.first {
            workspace.focus(first.id)
        }

        stampPresentBlocksInSyncState(on: workspace, state: &syncState, now: nowMs())
        saveSyncStateQuietly()
        saveWorkspaceFile()
        lastRecordedWorkspace = workspace
    }

    // MARK: host sync

    private func observeSession(_ hostSession: HostSession, isPrimary: Bool) {
        let cid = hostSession.profile.id
        guard observedComputers.insert(cid).inserted else { return }
        hostSession.onTerminalsUpdated = { [weak self] list in
            guard let self else { return }
            if isPrimary { self.syncWithHost(list) }
            else { self.syncSecondaryHost(cid, terminals: list) }
        }
        if isPrimary {
            hostSession.autoAssignFilter = { [weak self] summary in
                guard let self else { return true }
                return self.matchesScope(summary) && !self.dismissedTerminalIDs.contains(summary.id)
            }
            hostSession.autoCreateScope = { [weak self] in
                guard let self else { return (nil, nil) }
                return (self.activeFolderWorkspaceID, self.activeFolderPath)
            }
            hostSession.onConnectedForSync = { [weak self] in
                guard let self else { return }
                Task { await self.syncNow() }
            }
            hostSession.onWorkspaceRemoteUpdated = { [weak self] update in
                self?.applyRemoteUpdate(update)
            }
        }
    }

    /// Pulls the latest layout & notes from the primary host, merges per-block LWW, and pushes back if local changes won.
    /// A call while one is running waits for it instead of starting a second: connecting starts one by itself, and two at
    /// once both found no document and both pushed, ending one revision later than either meant.
    func syncNow() async {
        if let running = syncTask {
            await running.value
            return
        }
        // Both run on the main actor, so the task cannot end before it is stored.
        let task = Task { [weak self] in
            await self?.syncOnce()
            self?.syncTask = nil
        }
        syncTask = task
        await task.value
    }

    private func syncOnce() async {
        guard session.phase == .connected else {
            syncStatus = .localOnly
            return
        }
        pushTask?.cancel()
        pushTask = nil
        syncStatus = .syncing
        do {
            let fetched = try await session.workspaceSync.fetch(timeout: 5)
            guard session.phase == .connected else {
                syncStatus = .localOnly
                return
            }
            if fetched.exists, let data = fetched.docData,
               let remoteDoc = try? JSONDecoder().decode(WorkspaceSyncDocument.self, from: data) {
                applyRemoteDocument(remoteDoc, allowPushBack: true)
            } else {
                await pushNow()
            }
        } catch {
            // Older hosts without workspace:get or transient drops gracefully keep local storage working.
            syncStatus = .localOnly
        }
    }

    /// Pushes this computer's primary blocks & notes to the host (`workspace:set`) and reconciles the canonical merged reply.
    func pushNow() async {
        guard session.phase == .connected else {
            syncStatus = .localOnly
            return
        }
        syncStatus = .syncing
        let now = nowMs()
        let doc = WorkspaceSync.extractPrimaryDocument(
            workspace: workspace,
            state: syncState,
            deviceId: session.clientDeviceId,
            now: now
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let docData = try encoder.encode(doc)
            let result = try await session.workspaceSync.push(docData: docData, baseRevision: syncState.revision, timeout: 6)
            if let canonical = try? JSONDecoder().decode(WorkspaceSyncDocument.self, from: result.docData) {
                applyRemoteDocument(canonical, allowPushBack: false)
            } else {
                syncState.revision = max(syncState.revision, result.revision)
                saveSyncStateQuietly()
            }
            syncStatus = .synced(revision: syncState.revision)
            lastSyncedAt = Date()
        } catch let err as RemoteWorkspaceSync.SyncError {
            switch err {
            case .notConnected:
                syncStatus = .localOnly
            case .invalidPayload:
                syncStatus = .error(err.localizedDescription)
            case .hostRefused(let msg):
                syncStatus = .error(msg)
            }
        } catch {
            syncStatus = .localOnly
        }
    }

    /// Handles a live `workspace:updated` broadcast pushed by another admitted device connected to the same computer.
    func applyRemoteUpdate(_ update: RemoteWorkspaceSync.LiveUpdate) {
        if update.originDeviceId == session.clientDeviceId && update.revision <= syncState.revision {
            return
        }
        guard let remoteDoc = try? JSONDecoder().decode(WorkspaceSyncDocument.self, from: update.docData) else { return }
        applyRemoteUpdateDocument(remoteDoc)
    }

    private func applyRemoteUpdateDocument(_ remoteDoc: WorkspaceSyncDocument) {
        applyRemoteDocument(remoteDoc, allowPushBack: true)
    }

    private func applyRemoteDocument(_ remoteDoc: WorkspaceSyncDocument, allowPushBack: Bool) {
        let oldWorkspace = workspace
        let now = nowMs()
        let merged = WorkspaceSync.merge(
            localWorkspace: workspace,
            localState: syncState,
            remoteDoc: remoteDoc,
            now: now
        )

        let sanitized = sanitizePrimaryTerminalsForLiveState(merged.workspace)
        var nextSyncState = merged.state
        stampPresentBlocksInSyncState(on: sanitized, state: &nextSyncState, now: now)
        syncState = nextSyncState
        saveSyncStateQuietly()

        if sanitized != oldWorkspace {
            reconcilePanes(from: oldWorkspace, to: sanitized)
            isApplyingRemoteSync = true
            defer { isApplyingRemoteSync = false }
            workspace = sanitized
            lastRecordedWorkspace = sanitized
            saveWorkspaceFile()
        }

        syncStatus = .synced(revision: syncState.revision)
        lastSyncedAt = Date()

        // When scoped to a single workspace folder, do not echo-push back solely because another folder's terminal
        // blocks were filtered out locally — that would clobber the other folder's tabs on the host!
        if allowPushBack && merged.needsPush && folderScope == .all {
            schedulePush(immediate: true)
        }
    }

    private func reconcilePanes(from old: Workspace, to next: Workspace) {
        let nextIDs = Set(next.blocks.map(\.id))
        let oldByID = Dictionary(uniqueKeysWithValues: old.blocks.map { ($0.id, $0) })

        // 1. Release panes for terminal blocks removed by remote sync.
        for block in old.blocks where !nextIDs.contains(block.id) {
            if case .terminal = block.kind {
                session(for: block)?.releasePane(block.id)
            }
        }

        // 2. Attach panes for newly added terminal blocks, or switch sessionID if an existing terminal block changed.
        for block in next.blocks {
            if let prev = oldByID[block.id] {
                if case .terminal(let nextSID) = block.kind,
                   case .terminal(let prevSID) = prev.kind,
                   nextSID != prevSID,
                   let nextSID,
                   let pane = pane(for: block.id),
                   let hostSession = session(for: block) {
                    _ = hostSession.select(nextSID, in: pane)
                }
            } else {
                attach(block)
            }
        }
    }

    private func schedulePush(immediate: Bool = false) {
        guard session.phase == .connected else { return }
        pushTask?.cancel()
        let delay = immediate ? 0 : syncDebounceNanoseconds
        pushTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.pushNow()
        }
    }

    /// Reconciles a merged remote/cloud workspace with the live terminals in the active `folderScope`:
    /// 1. Strips dead or out-of-scope primary terminal blocks (and remote-only empty placeholders).
    /// 2. Re-attaches every non-dismissed live terminal in `folderScope` (preserving existing local `Block.id`s so
    ///    active `TerminalPane`s and `IOSConversationView` scroll positions never remount or jump!).
    /// 3. Preserves the user's currently active Canvas tab / focus when that block still exists.
    private func sanitizePrimaryTerminalsForLiveState(_ candidate: Workspace) -> Workspace {
        guard session.phase == .connected else { return candidate }
        let scopedList = session.terminals.filter { matchesScope($0) }
        let allowedIDs = Set(scopedList.map(\.id))
        let localIDs = Set(workspace.blocks.map(\.id))
        let priorActiveID = workspace.activeTabID ?? workspace.focused
        let priorActiveTerminalID = priorActiveID.flatMap { workspace.block($0)?.kind.terminalSessionID }
        let priorMaximisedID = workspace.maximised

        var result = candidate
        for block in candidate.blocks where block.computerID == nil {
            guard case .terminal(let sid) = block.kind else { continue }
            if let sid {
                if !allowedIDs.contains(sid) { result.remove(block.id) }
            } else if !localIDs.contains(block.id) {
                result.remove(block.id)
            }
        }

        // Re-populate every live primary terminal in the active folder scope that isn't dismissed,
        // so host/cloud sync with another folder's layout can NEVER leave Canvas with only Files & Notes!
        for item in scopedList where !dismissedTerminalIDs.contains(item.id) && result.holder(of: item.id, on: nil) == nil {
            if let existingLocal = workspace.blocks.first(where: { $0.computerID == nil && $0.kind.terminalSessionID == item.id }),
               result.block(existingLocal.id) == nil,
               result.blocks.count < Workspace.maxBlocks {
                _ = result.add(.terminal(sessionID: item.id), on: nil, id: existingLocal.id)
            } else if let placeholder = result.blocks.first(where: { $0.computerID == nil && $0.kind == .terminal(sessionID: nil) }) {
                result.setTerminal(placeholder.id, sessionID: item.id)
            } else if result.blocks.count < Workspace.maxBlocks {
                _ = result.add(.terminal(sessionID: item.id), on: nil)
            }
        }

        if !scopedList.isEmpty {
            let leftoverPlaceholders = result.blocks.filter { $0.computerID == nil && $0.kind == .terminal(sessionID: nil) }
            for placeholder in leftoverPlaceholders where result.blocks.count > 1 {
                result.remove(placeholder.id)
            }
        }

        _ = result.alignPrimaryTerminalOrder(with: scopedList.map(\.id))

        if let priorActiveID, result.block(priorActiveID) != nil {
            result.focus(priorActiveID)
        } else if let priorActiveTerminalID, let holder = result.holder(of: priorActiveTerminalID, on: nil) {
            result.focus(holder)
        } else if let focused = result.focused, result.block(focused) != nil {
            result.focus(focused)
        } else if let first = result.blocks.first {
            result.focus(first.id)
        }
        if let priorMaximisedID, result.block(priorMaximisedID) != nil, result.maximised != priorMaximisedID {
            result.toggleMaximised(priorMaximisedID)
        }
        return result
    }

    /// Keeps Canvas terminal blocks for the primary computer in sync with its live terminals in the active
    /// `folderScope`: removes blocks whose terminal ended or belongs to another folder, and adds newly created
    /// in-scope terminals (unless explicitly dismissed).
    func syncWithHost(_ list: [TerminalSession.Summary]) {
        let allLiveIDs = Set(list.map(\.id))
        dismissedTerminalIDs = dismissedTerminalIDs.intersection(allLiveIDs)
        let scopedList = list.filter { matchesScope($0) }
        let scopedLiveIDs = Set(scopedList.map(\.id))
        var changed = false

        // 1. Remove primary terminal blocks whose terminal no longer exists or is outside the active folder scope.
        let stale = workspace.blocks.filter { block in
            guard block.computerID == nil, let sid = block.kind.terminalSessionID else { return false }
            return !scopedLiveIDs.contains(sid)
        }
        for block in stale {
            session.releasePane(block.id)
            workspace.remove(block.id)
            changed = true
        }

        // 2. Add any live primary terminal in the active folder scope that isn't already represented on the canvas.
        let savedFocus = workspace.focused
        let savedMaximised = workspace.maximised
        for item in scopedList where !dismissedTerminalIDs.contains(item.id) && workspace.holder(of: item.id, on: nil) == nil {
            if let placeholder = workspace.blocks.first(where: { $0.computerID == nil && $0.kind == .terminal(sessionID: nil) }) {
                if let pane = pane(for: placeholder.id), session.select(item.id, in: pane) {
                    workspace.setTerminal(placeholder.id, sessionID: item.id)
                    changed = true
                }
            } else if let newID = workspace.add(.terminal(sessionID: item.id), on: nil), let newBlock = workspace.block(newID) {
                attach(newBlock)
                changed = true
            }
        }

        // 3. Drop leftover empty placeholder blocks once real in-scope terminals are mounted.
        if !scopedList.isEmpty {
            let leftoverPlaceholders = workspace.blocks.filter { $0.computerID == nil && $0.kind == .terminal(sessionID: nil) }
            for placeholder in leftoverPlaceholders where workspace.blocks.count > 1 {
                session.releasePane(placeholder.id)
                workspace.remove(placeholder.id)
                changed = true
            }
        }

        // 4. Keep Canvas top tab bar terminal order aligned with the host's synced `sessionOrder`.
        if workspace.alignPrimaryTerminalOrder(with: scopedList.map(\.id)) {
            changed = true
        }

        if let savedFocus, workspace.block(savedFocus) != nil {
            workspace.focus(savedFocus)
        }
        if let savedMaximised, workspace.block(savedMaximised) != nil, workspace.maximised != savedMaximised {
            workspace.toggleMaximised(savedMaximised)
        }
        if changed {
            stampPresentBlocksInSyncState(on: workspace, state: &syncState, now: nowMs())
            saveSyncStateQuietly()
            if folderScope == .all {
                persist(userInitiated: false)
            } else {
                saveWorkspaceFile()
                lastRecordedWorkspace = workspace
            }
        }
    }

    /// For secondary computers mixed into the workspace, remove stale terminal blocks whose PTY ended on that computer
    /// without auto-spawning every unrelated terminal from that computer.
    private func syncSecondaryHost(_ computerID: UUID, terminals list: [TerminalSession.Summary]) {
        let liveIDs = Set(list.map(\.id))
        guard let hostSession = session(forComputer: computerID) else { return }
        let stale = workspace.blocks.filter { block in
            guard block.computerID == computerID, let sid = block.kind.terminalSessionID else { return false }
            return !liveIDs.contains(sid)
        }
        guard !stale.isEmpty else { return }
        for block in stale {
            hostSession.releasePane(block.id)
            workspace.remove(block.id)
        }
        persist()
    }

    // MARK: changes

    /// Adds a block for `computerID` (`nil` = primary computer) next to the focused one.
    @discardableResult
    func add(_ kind: BlockKind, on computerID: UUID? = nil) -> Bool {
        let stored = storedComputerID(for: computerID)
        guard let id = workspace.add(kind, on: stored), let block = workspace.block(id) else { return false }
        attach(block)
        persist()
        return true
    }

    func remove(_ id: UUID) {
        if let block = workspace.block(id), case .terminal(let sid) = block.kind {
            if block.computerID == nil, let sid { dismissedTerminalIDs.insert(sid) }
            session(for: block)?.releasePane(id)
        }
        workspace.remove(id)
        persist()
    }

    /// Reorders a Canvas tab via drag-and-drop and syncs the resulting primary terminal order back to the host
    /// (`reorderSession`), keeping iOS Hub, iOS Canvas tabs, and Mac Workbench sidebar in sync.
    func reorderBlock(_ sourceID: UUID, before targetID: UUID) {
        guard workspace.moveBlock(sourceID, before: targetID) else { return }
        persist()
        let orderedPrimaryTerminals = workspace.blocks.compactMap { block -> String? in
            guard block.computerID == nil else { return nil }
            return block.kind.terminalSessionID
        }
        if orderedPrimaryTerminals.count > 1 {
            Task { await session.reorderTerminals(orderedPrimaryTerminals) }
        }
    }

    /// Removes all blocks belonging to a secondary computer that was deleted from the phone.
    func removeBlocks(on computerID: UUID) {
        guard computerID != computer else { return }
        let removed = workspace.blocks.filter { $0.computerID == computerID }
        guard !removed.isEmpty else { return }
        for block in removed {
            if case .terminal = block.kind { session(for: block)?.releasePane(block.id) }
        }
        workspace.removeBlocks(on: computerID)
        persist()
    }

    /// Switches which computer a block connects to (e.g., from the per-block computer picker).
    @discardableResult
    func switchComputer(of blockID: UUID, to targetComputerID: UUID) -> Bool {
        guard let existing = workspace.block(blockID) else { return false }
        let storedTarget = storedComputerID(for: targetComputerID)
        if existing.computerID == storedTarget { return true }
        let oldSession = session(for: existing)
        guard workspace.setComputer(blockID, to: storedTarget) else { return false }
        if case .terminal = existing.kind { oldSession?.releasePane(blockID) }
        if let updated = workspace.block(blockID) { attach(updated) }
        persist()
        return true
    }

    /// Creates a new terminal inside the currently active workspace folder (when scoped to a folder on the primary
    /// computer) and opens it on Canvas, preventing Canvas `+ Terminal` from leaking into "Other terminals".
    func createTerminalInActiveScope(on computerID: UUID? = nil) async {
        let targetID = computerID ?? computer
        if targetID == computer, session.phase == .connected, case .folder(let folderID) = folderScope {
            if let created = await session.createTerminal(workspaceId: folderID, cwd: activeFolderPath) {
                openTerminal(created, on: computer)
            }
            return
        }
        _ = add(.terminal(sessionID: nil), on: computerID)
    }

    /// Brings an existing terminal on `computerID` into view on the canvas: focuses the block already showing it,
    /// or adds a new block for it (evicting the oldest unfocused terminal block if at `Workspace.maxBlocks`,
    /// guaranteeing an explicitly opened or resumed terminal ALWAYS opens and receives focus).
    func openTerminal(_ terminalID: String, on computerID: UUID? = nil) {
        let stored = storedComputerID(for: computerID)
        let targetSession = session(forComputer: computerID ?? computer)
        if stored == nil { dismissedTerminalIDs.remove(terminalID) }
        if let existing = workspace.holder(of: terminalID, on: stored) {
            update {
                if $0.window(existing)?.minimised == true { $0.restore(existing) } else { $0.focus(existing) }
                if let max = $0.maximised, max != existing { $0.toggleMaximised(existing) }
            }
            return
        }
        if let placeholder = workspace.blocks.first(where: { $0.computerID == stored && $0.kind == .terminal(sessionID: nil) }),
           let pane = pane(for: placeholder.id), targetSession?.select(terminalID, in: pane) == true {
            update {
                $0.setTerminal(placeholder.id, sessionID: terminalID)
                if $0.window(placeholder.id)?.minimised == true { $0.restore(placeholder.id) } else { $0.focus(placeholder.id) }
                if let max = $0.maximised, max != placeholder.id { $0.toggleMaximised(placeholder.id) }
            }
            return
        }
        if workspace.blocks.count >= Workspace.maxBlocks {
            // Make room by releasing the oldest unfocused terminal block (keeps its PTY running on the computer).
            if let victim = workspace.blocks.first(where: { $0.id != workspace.focused && $0.kind.terminalSessionID != nil })
                ?? workspace.blocks.first(where: { $0.kind.terminalSessionID != nil }) {
                session(for: victim)?.releasePane(victim.id)
                workspace.remove(victim.id)
            }
        }
        if add(.terminal(sessionID: terminalID), on: computerID) {
            if let holder = workspace.holder(of: terminalID, on: stored) {
                update {
                    if $0.window(holder)?.minimised == true { $0.restore(holder) } else { $0.focus(holder) }
                    if let max = $0.maximised, max != holder { $0.toggleMaximised(holder) }
                }
            }
            return
        }
        if let firstTerm = workspace.blocks.first(where: { $0.computerID == stored && $0.kind.terminalSessionID != nil }),
           let pane = pane(for: firstTerm.id), targetSession?.select(terminalID, in: pane) == true {
            update {
                $0.focus(firstTerm.id)
                if let max = $0.maximised, max != firstTerm.id { $0.toggleMaximised(firstTerm.id) }
            }
        }
    }

    /// Adds a terminal as a new block (or focuses it if already open on the canvas).
    func addTerminal(_ terminalID: String, on computerID: UUID? = nil) {
        openTerminal(terminalID, on: computerID)
    }

    /// Opens a Files block on `computerID` at the given path (reusing an existing Files block on that computer if present).
    func openFiles(path: String?, on computerID: UUID? = nil) {
        let stored = storedComputerID(for: computerID)
        if let existing = workspace.blocks.first(where: { block in
            guard block.computerID == stored, case .files = block.kind else { return false }
            return true
        }) {
            update {
                if let path { $0.setFilesPath(existing.id, path: path) }
                if $0.window(existing.id)?.minimised == true { $0.restore(existing.id) } else { $0.focus(existing.id) }
            }
            return
        }
        _ = add(.files(path: path), on: computerID)
    }

    /// Adds a loopback Port Preview block for `computerID`.
    func openPort(_ number: Int? = nil, path: String? = nil, on computerID: UUID? = nil) {
        _ = add(.port(number: number, path: path), on: computerID)
    }

    /// Adds a workspace Note block stored locally and synced with the primary computer's host.
    func addNote(title: String = "", text: String = "") {
        _ = add(.note(title: title, text: text), on: nil)
    }

    /// Switches active focus to the next (`offset = +1`) or previous (`offset = -1`) block in `workspace.blocks`.
    /// Returns `true` when focus moved to another block.
    @discardableResult
    func selectAdjacentBlock(offset: Int) -> Bool {
        guard workspace.blocks.count > 1, offset != 0 else { return false }
        let currentID = workspace.activeTabID ?? workspace.blocks.first?.id
        guard let currentID, let idx = workspace.blocks.firstIndex(where: { $0.id == currentID }) else { return false }
        let nextIdx = idx + offset
        guard workspace.blocks.indices.contains(nextIdx) else { return false }
        let targetID = workspace.blocks[nextIdx].id
        update {
            if $0.window(targetID)?.minimised == true { $0.restore(targetID) } else { $0.focus(targetID) }
            if let max = $0.maximised, max != targetID { $0.toggleMaximised(targetID) }
        }
        return true
    }

    /// Any other change to the layout. `save: false` while a finger is still dragging; the drag's end saves.
    func update(save: Bool = true, _ change: (inout Workspace) -> Void) {
        change(&workspace)
        if save { persist() }
    }

    /// Applies a merged Stage 4b cloud workspace update into this live workspace without triggering a cloud echo loop.
    func applyCloudWorkspace(_ nextWorkspace: Workspace, state nextCloudState: WorkspaceSyncState) {
        let preservedHostRev = syncState.revision
        var mergedState = nextCloudState
        mergedState.revision = preservedHostRev
        let sanitized = sanitizePrimaryTerminalsForLiveState(nextWorkspace)
        stampPresentBlocksInSyncState(on: sanitized, state: &mergedState, now: nowMs())
        syncState = mergedState
        saveSyncStateQuietly()

        guard sanitized != workspace else { return }
        let old = workspace
        reconcilePanes(from: old, to: sanitized)
        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = false }
        workspace = sanitized
        lastRecordedWorkspace = sanitized
        saveWorkspaceFile()
        if session.phase == .connected && folderScope == .all {
            schedulePush()
        }
    }

    func persist(userInitiated: Bool = true) {
        saveWorkspaceFile()
        guard !isApplyingRemoteSync else { return }
        if workspace != lastRecordedWorkspace {
            if userInitiated {
                syncState.hasLocalEdits = true
            }
            if userInitiated || syncState.revision > 0 || syncState.hasLocalEdits {
                WorkspaceSync.recordChanges(from: lastRecordedWorkspace, to: workspace, state: &syncState, now: nowMs())
                saveSyncStateQuietly()
                schedulePush()
            }
            lastRecordedWorkspace = workspace
            if userInitiated {
                onLocalWorkspaceChanged?()
            }
        }
    }

    private func saveWorkspaceFile() {
        guard let store else { return }
        do { try store.save(workspace, for: computer) } catch { storageProblem = String(describing: error) }
    }

    private func saveSyncStateQuietly() {
        guard let store else { return }
        try? store.saveSyncState(syncState, for: computer)
    }

    /// Persists recent output snapshots for every open terminal pane in this workspace so cold starts render at 0ms.
    func flushTerminalSnapshots() {
        for block in workspace.blocks {
            if case .terminal = block.kind {
                pane(for: block.id)?.flushSnapshotNow()
            }
        }
    }

    private static func folderScopeDefaultsKey(for computerID: UUID) -> String {
        "workspaceFolderScope.\(computerID.uuidString.lowercased())"
    }

    private static func saveFolderScope(_ scope: FolderScope, for computerID: UUID) {
        let encoded: String = switch scope {
        case .all: "__all__"
        case .folder(let id): id.map { "folder:\($0)" } ?? "__other__"
        }
        UserDefaults.standard.set(encoded, forKey: folderScopeDefaultsKey(for: computerID))
    }

    private static func loadSavedFolderScope(for computerID: UUID) -> FolderScope? {
        guard let raw = UserDefaults.standard.string(forKey: folderScopeDefaultsKey(for: computerID)) else { return nil }
        if raw == "__all__" { return .all }
        if raw == "__other__" { return .folder(id: nil) }
        if raw.hasPrefix("folder:") { return .folder(id: String(raw.dropFirst("folder:".count))) }
        return nil
    }

    private func attach(_ block: Block) {
        guard let targetSession = session(for: block) else { return }
        guard case .terminal(let preferred) = block.kind else { return }
        let pane = targetSession.pane(block.id, preferring: preferred, autoCreate: preferred == nil)
        let id = block.id
        pane.onTerminalChanged = { [weak self] terminalID in
            guard let self else { return }
            self.workspace.setTerminal(id, sessionID: terminalID)
            self.persist(userInitiated: false)
        }
        // Connected already: the pane may have been given another terminal than the one remembered.
        if pane.terminalID != preferred { workspace.setTerminal(id, sessionID: pane.terminalID) }
    }
}
