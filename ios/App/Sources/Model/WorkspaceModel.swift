import Foundation
import Observation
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

    /// What a computer opened for the first time shows: one terminal.
    static let firstLayout = Workspace.starting(with: .terminal(sessionID: nil))

    init(session: HostSession, store: WorkspaceStore?) {
        self.session = session
        self.store = store
        computer = session.profile.id
        workspace = store?.load(for: session.profile.id) ?? Self.firstLayout
        for block in workspace.blocks { attach(block) }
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
        if case .terminal? = workspace.block(id)?.kind { session.releasePane(id) }
        workspace.remove(id)
        persist()
    }

    /// Brings an existing terminal into view on the canvas: focuses the block already showing it, or switches the
    /// focused/first terminal block to it, or adds a new block if none exists.
    func openTerminal(_ terminalID: String) {
        if let existing = workspace.holder(of: terminalID) {
            update {
                if $0.window(existing)?.minimised == true { $0.restore(existing) } else { $0.focus(existing) }
                if let max = $0.maximised, max != existing { $0.toggleMaximised(existing) }
            }
            return
        }
        let targetID = workspace.focused.flatMap { id in
            if case .terminal? = workspace.block(id)?.kind { return id }
            return nil
        } ?? workspace.blocks.first(where: { if case .terminal = $0.kind { return true } else { return false } })?.id
        if let targetID, let pane = pane(for: targetID) {
            if session.select(terminalID, in: pane) {
                update {
                    if $0.window(targetID)?.minimised == true { $0.restore(targetID) } else { $0.focus(targetID) }
                }
                return
            }
        }
        _ = add(.terminal(sessionID: terminalID))
    }

    /// Adds a terminal as a new split block (or focuses it if already open on the canvas).
    func addTerminal(_ terminalID: String) {
        if let existing = workspace.holder(of: terminalID) {
            update {
                if $0.window(existing)?.minimised == true { $0.restore(existing) } else { $0.focus(existing) }
            }
            return
        }
        _ = add(.terminal(sessionID: terminalID))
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
