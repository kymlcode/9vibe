import Foundation
import Observation
import VibeTransport
import VibeWorkspace

/// A workspace on screen: the saved layout (`Workspace`, rules and geometry in `VibeWorkspace`) tied to one or more
/// live computer sessions (`HostSession`). Each block resolves its own computer's `HostSession` and `TerminalPane`, so
/// terminals, files, remote desktops and browsers from several computers live side by side in one workspace.
@MainActor @Observable
final class WorkspaceModel {
    private(set) var workspace: Workspace
    /// Primary computer's session (owns the saved layout file; blocks with `computerID == nil` belong to this computer).
    let session: HostSession
    /// Set when the layout could not be saved; shown once.
    var storageProblem: String?

    @ObservationIgnored private let store: WorkspaceStore?
    @ObservationIgnored let computer: UUID
    @ObservationIgnored private let sessionResolver: (UUID) -> HostSession?
    @ObservationIgnored private var observedComputers: Set<UUID> = []
    /// Terminals the user explicitly removed from the canvas (still running on the computer; tapping them in the Hub re-adds them).
    @ObservationIgnored private var dismissedTerminalIDs: Set<String> = []

    /// What a computer opened for the first time shows: one terminal in full-screen tabs mode.
    static var firstLayout: Workspace {
        var w = Workspace(mode: .tabs)
        w.add(.terminal(sessionID: nil))
        return w
    }

    init(session: HostSession, store: WorkspaceStore?, sessionForComputer: ((UUID) -> HostSession?)? = nil) {
        self.session = session
        self.store = store
        computer = session.profile.id
        self.sessionResolver = sessionForComputer ?? { [weak session] id in
            id == session?.profile.id ? session : nil
        }
        workspace = store?.load(for: session.profile.id) ?? Self.firstLayout
        observeSession(session, isPrimary: true)
        for block in workspace.blocks { attach(block) }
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
        if changed { persist() }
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

    /// Opens a Remote Browser block on `computerID` (reusing an existing one on that computer if present).
    func openBrowser(url: String? = nil, on computerID: UUID? = nil) {
        let stored = storedComputerID(for: computerID)
        if let existing = workspace.blocks.first(where: { block in
            guard block.computerID == stored, case .browser = block.kind else { return false }
            return true
        }) {
            update {
                if let url { $0.setBrowserURL(existing.id, url: url) }
                if $0.window(existing.id)?.minimised == true { $0.restore(existing.id) } else { $0.focus(existing.id) }
            }
            return
        }
        _ = add(.browser(url: url), on: computerID)
    }

    /// Adds a loopback Port Preview block for `computerID`.
    func openPort(_ number: Int? = nil, path: String? = nil, on computerID: UUID? = nil) {
        _ = add(.port(number: number, path: path), on: computerID)
    }

    /// Adds a local workspace Note block stored right with the layout.
    func addNote(title: String = "", text: String = "") {
        _ = add(.note(title: title, text: text), on: nil)
    }

    /// Any other change to the layout. `save: false` while a finger is still dragging; the drag's end saves.
    func update(save: Bool = true, _ change: (inout Workspace) -> Void) {
        change(&workspace)
        if save { persist() }
    }

    func persist() {
        guard let store else { return }
        do { try store.save(workspace, for: computer) } catch { storageProblem = String(describing: error) }
    }

    private func attach(_ block: Block) {
        guard let targetSession = session(for: block) else { return }
        guard case .terminal(let preferred) = block.kind else { return }
        let pane = targetSession.pane(block.id, preferring: preferred)
        let id = block.id
        pane.onTerminalChanged = { [weak self] terminalID in
            guard let self else { return }
            self.workspace.setTerminal(id, sessionID: terminalID)
            self.persist()
        }
        // Connected already: the pane may have been given another terminal than the one remembered.
        if pane.terminalID != preferred { workspace.setTerminal(id, sessionID: pane.terminalID) }
    }
}
