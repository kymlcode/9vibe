import Foundation
import Observation
import VibeTransport
import VibeWorkspace

/// One computer's workspace on screen: the saved layout (`Workspace`, rules and geometry in `VibeWorkspace`) tied to the
/// live connection. A terminal block gets a `TerminalPane` from the session; what the pane ends up showing is written back
/// into the layout, so the next visit opens the same terminals in the same places.
@MainActor @Observable
final class WorkspaceModel {
    private(set) var workspace: Workspace
    let session: HostSession
    /// Set when the layout could not be saved; shown once.
    var storageProblem: String?

    @ObservationIgnored private let store: WorkspaceStore?
    @ObservationIgnored private let computer: UUID
    /// Terminals the user explicitly removed from the canvas (still running on the computer; tapping them in the Hub re-adds them).
    @ObservationIgnored private var dismissedTerminalIDs: Set<String> = []

    /// What a computer opened for the first time shows: one terminal in full-screen tabs mode.
    static var firstLayout: Workspace {
        var w = Workspace(mode: .tabs)
        w.add(.terminal(sessionID: nil))
        return w
    }

    init(session: HostSession, store: WorkspaceStore?) {
        self.session = session
        self.store = store
        computer = session.profile.id
        workspace = store?.load(for: session.profile.id) ?? Self.firstLayout
        for block in workspace.blocks { attach(block) }
        session.onTerminalsUpdated = { [weak self] list in self?.syncWithHost(list) }
    }

    /// Keeps Canvas terminal blocks in sync with the computer's live terminals: removes blocks whose terminal ended on
    /// the computer, and adds newly created terminals (unless the user explicitly dismissed them from the canvas).
    func syncWithHost(_ list: [TerminalSession.Summary]) {
        let liveIDs = Set(list.map(\.id))
        dismissedTerminalIDs = dismissedTerminalIDs.intersection(liveIDs)
        var changed = false

        // 1. Remove blocks whose terminal no longer exists on the computer (keep at least one placeholder if none exist yet).
        let stale = workspace.blocks.filter { block in
            guard let sid = block.kind.terminalSessionID else { return false }
            return !liveIDs.contains(sid)
        }
        for block in stale {
            if workspace.blocks.count > 1 || !list.isEmpty {
                session.releasePane(block.id)
                workspace.remove(block.id)
                changed = true
            }
        }

        // 2. Add any live host terminal that isn't already represented on the canvas (and wasn't dismissed).
        let savedFocus = workspace.focused
        let savedMaximised = workspace.maximised
        for item in list where !dismissedTerminalIDs.contains(item.id) && workspace.holder(of: item.id) == nil {
            if let placeholder = workspace.blocks.first(where: { $0.kind == .terminal(sessionID: nil) }) {
                if let pane = pane(for: placeholder.id), session.select(item.id, in: pane) {
                    workspace.setTerminal(placeholder.id, sessionID: item.id)
                    changed = true
                }
            } else if let newID = workspace.add(.terminal(sessionID: item.id)), let newBlock = workspace.block(newID) {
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

    /// The pane of a terminal block (made when the block was added or loaded). Looking it up never makes one.
    func pane(for id: UUID) -> TerminalPane? { session.panes.first { $0.id == id } }

    // MARK: changes

    /// Adds a block next to the focused one. False when refused (the limit, or a second remote desktop).
    @discardableResult
    func add(_ kind: BlockKind) -> Bool {
        guard let id = workspace.add(kind), let block = workspace.block(id) else { return false }
        attach(block)
        persist()
        return true
    }

    func remove(_ id: UUID) {
        if case .terminal(let sid)? = workspace.block(id)?.kind {
            if let sid { dismissedTerminalIDs.insert(sid) }
            session.releasePane(id)
        }
        workspace.remove(id)
        persist()
    }

    /// Brings an existing terminal into view on the canvas: focuses the block already showing it, or adds a new block
    /// for it so all open terminals stay synced between the Hub and Canvas.
    func openTerminal(_ terminalID: String) {
        dismissedTerminalIDs.remove(terminalID)
        if let existing = workspace.holder(of: terminalID) {
            update {
                if $0.window(existing)?.minimised == true { $0.restore(existing) } else { $0.focus(existing) }
                if let max = $0.maximised, max != existing { $0.toggleMaximised(existing) }
            }
            return
        }
        if let placeholder = workspace.blocks.first(where: { $0.kind == .terminal(sessionID: nil) }),
           let pane = pane(for: placeholder.id), session.select(terminalID, in: pane) {
            update {
                $0.setTerminal(placeholder.id, sessionID: terminalID)
                $0.focus(placeholder.id)
            }
            return
        }
        if add(.terminal(sessionID: terminalID)) { return }
        if let firstTerm = workspace.blocks.first(where: { if case .terminal = $0.kind { return true } else { return false } }),
           let pane = pane(for: firstTerm.id), session.select(terminalID, in: pane) {
            update { $0.focus(firstTerm.id) }
        }
    }

    /// Adds a terminal as a new block (or focuses it if already open on the canvas).
    func addTerminal(_ terminalID: String) {
        openTerminal(terminalID)
    }

    /// Opens a Files block at the given path (reusing an existing Files block if present, else adding one).
    func openFiles(path: String?) {
        if let existing = workspace.blocks.first(where: { if case .files = $0.kind { return true } else { return false } }) {
            update {
                if let path { $0.setFilesPath(existing.id, path: path) }
                if $0.window(existing.id)?.minimised == true { $0.restore(existing.id) } else { $0.focus(existing.id) }
            }
            return
        }
        _ = add(.files(path: path))
    }

    /// Opens a Remote Browser block (reusing an existing one if present, else adding one).
    func openBrowser(url: String? = nil) {
        if let existing = workspace.blocks.first(where: { if case .browser = $0.kind { return true } else { return false } }) {
            update {
                if let url { $0.setBrowserURL(existing.id, url: url) }
                if $0.window(existing.id)?.minimised == true { $0.restore(existing.id) } else { $0.focus(existing.id) }
            }
            return
        }
        _ = add(.browser(url: url))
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
        guard case .terminal(let preferred) = block.kind else { return }
        let pane = session.pane(block.id, preferring: preferred)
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
