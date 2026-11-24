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

    private(set) var workspace: Workspace
    /// Primary computer's session (owns the saved layout file; blocks with `computerID == nil` belong to this computer).
    let session: HostSession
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
        observeSession(session, isPrimary: true)
        for block in workspace.blocks { attach(block) }
        if session.phase == .connected {
            Task { [weak self] in await self?.syncNow() }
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
    func syncNow() async {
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
        applyRemoteDocument(remoteDoc, allowPushBack: true)
    }

    private func applyRemoteDocument(_ remoteDoc: WorkspaceSyncDocument, allowPushBack: Bool) {
        let oldWorkspace = workspace
        let merged = WorkspaceSync.merge(
            localWorkspace: workspace,
            localState: syncState,
            remoteDoc: remoteDoc,
            now: nowMs()
        )

        syncState = merged.state
        saveSyncStateQuietly()

        if merged.changedLocally {
            reconcilePanes(from: oldWorkspace, to: merged.workspace)
            isApplyingRemoteSync = true
            defer { isApplyingRemoteSync = false }
            workspace = merged.workspace
            lastRecordedWorkspace = merged.workspace
            saveWorkspaceFile()
        }

        syncStatus = .synced(revision: syncState.revision)
        lastSyncedAt = Date()

        if allowPushBack && merged.needsPush {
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

    /// Keeps Canvas terminal blocks for the primary computer in sync with its live terminals: removes blocks whose
    /// terminal ended on the computer, and adds newly created terminals (unless explicitly dismissed).
    func syncWithHost(_ list: [TerminalSession.Summary]) {
        let liveIDs = Set(list.map(\.id))
        dismissedTerminalIDs = dismissedTerminalIDs.intersection(liveIDs)
        var changed = false

        // 1. Remove primary blocks whose terminal no longer exists on the computer.
        let stale = workspace.blocks.filter { block in
            guard block.computerID == nil, let sid = block.kind.terminalSessionID else { return false }
            return !liveIDs.contains(sid)
        }
        for block in stale {
            if workspace.blocks.count > 1 || !list.isEmpty {
                session.releasePane(block.id)
                workspace.remove(block.id)
                changed = true
            }
        }

        // 2. Add any live primary terminal that isn't already represented on the canvas (and wasn't dismissed).
        let savedFocus = workspace.focused
        let savedMaximised = workspace.maximised
        for item in list where !dismissedTerminalIDs.contains(item.id) && workspace.holder(of: item.id, on: nil) == nil {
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
        if let savedFocus, workspace.block(savedFocus) != nil {
            workspace.focus(savedFocus)
        }
        if let savedMaximised, workspace.block(savedMaximised) != nil, workspace.maximised != savedMaximised {
            workspace.toggleMaximised(savedMaximised)
        }
        if changed { persist(userInitiated: false) }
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

    /// Brings an existing terminal on `computerID` into view on the canvas: focuses the block already showing it,
    /// or adds a new block for it (enabling mixing terminals from multiple computers in one workspace).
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
                $0.focus(placeholder.id)
            }
            return
        }
        if add(.terminal(sessionID: terminalID), on: computerID) { return }
        if let firstTerm = workspace.blocks.first(where: { $0.computerID == stored && $0.kind.terminalSessionID != nil }),
           let pane = pane(for: firstTerm.id), targetSession?.select(terminalID, in: pane) == true {
            update { $0.focus(firstTerm.id) }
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
        syncState = mergedState
        saveSyncStateQuietly()

        guard nextWorkspace != workspace else { return }
        let old = workspace
        reconcilePanes(from: old, to: nextWorkspace)
        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = false }
        workspace = nextWorkspace
        lastRecordedWorkspace = nextWorkspace
        saveWorkspaceFile()
        if session.phase == .connected {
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

    private func attach(_ block: Block) {
        guard let targetSession = session(for: block) else { return }
        guard case .terminal(let preferred) = block.kind else { return }
        let pane = targetSession.pane(block.id, preferring: preferred)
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
