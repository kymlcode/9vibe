import SwiftUI
import VibeTransport
import VibeWorkspace

/// One block of the workspace: a title bar (drag it to move or dock the block; buttons to maximise, minimise, remove) over
/// a live terminal, file browser or remote desktop.
struct BlockView: View {
    let block: Block
    let model: WorkspaceModel
    let focused: Bool
    let maximised: Bool
    let mode: Workspace.Mode
    /// True when the block is minimised or behind another maximised block (kept alive off-screen).
    var hidden = false
    /// The title bar is being dragged (workspace coordinates) and let go.
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: (DragGesture.Value) -> Void = { _ in }
    /// The window's corner handle is being dragged (window mode only).
    var onResize: (DragGesture.Value) -> Void = { _ in }
    var onResizeEnd: (DragGesture.Value) -> Void = { _ in }

    static let headerHeight: CGFloat = 32

    private var session: HostSession { model.session }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Color.accentColor : Color.white.opacity(0.18), lineWidth: focused ? 2 : 1))
        .overlay(alignment: .bottomTrailing) { if mode == .windows && !maximised { resizeHandle } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("block-\(kindName)")
    }

    private var kindName: String {
        switch block.kind {
        case .terminal: "terminal"
        case .files: "files"
        case .desktop: "desktop"
        }
    }

    // MARK: title bar

    private var header: some View {
        HStack(spacing: 2) {
            // One element, labelled by the title alone: an exposed symbol would be named after itself ("terminal").
            (Text(Image(systemName: Self.symbol(for: block.kind))).foregroundStyle(.secondary) + Text(verbatim: "  " + title))
                .font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                .accessibilityLabel(Text(verbatim: title))
            Spacer(minLength: 4)
            if case .terminal = block.kind, let pane = model.pane(for: block.id) { TerminalMenu(session: session, pane: pane) }
            if mode == .windows && !maximised {
                headerButton("minus", label: "Minimise", id: "block-minimise") { model.update { $0.minimise(block.id) } }
            }
            headerButton(maximised ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         label: maximised ? "Restore" : "Maximise", id: "block-maximise") {
                model.update { $0.toggleMaximised(block.id) }
            }
            headerButton("xmark", label: "Remove from workspace", id: "block-close") { model.remove(block.id) }
        }
        .padding(.leading, 6).padding(.trailing, 2)
        .frame(height: Self.headerHeight)
        .background(focused ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.1))
        .contentShape(Rectangle())
        .onTapGesture { focus() }
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .named(WorkspaceView.space))
            .onChanged { onDrag($0) }
            .onEnded { onDragEnd($0) })
        .environment(\.colorScheme, .dark)
    }

    private var title: String {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            if let title = pane?.title, !title.isEmpty { return title }
            return session.terminals.first { $0.id == pane?.terminalID }?.name ?? String(localized: "Terminal")
        case .files: return String(localized: "Files")
        case .desktop: return String(localized: "Remote desktop")
        }
    }

    static func symbol(for kind: BlockKind) -> String {
        switch kind {
        case .terminal: "terminal"
        case .files: "folder"
        case .desktop: "display"
        }
    }

    private func headerButton(_ symbol: String, label: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 32, height: Self.headerHeight)
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.down.right")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white.opacity(0.8))
            .frame(width: 28, height: 28)
            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            .padding(3)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(WorkspaceView.space))
                .onChanged { onResize($0) }
                .onEnded { onResizeEnd($0) })
            .accessibilityLabel("Resize")
            .accessibilityIdentifier("block-resize")
    }

    private func focus() {
        guard !focused else { return }
        model.update { $0.focus(block.id) }
    }

    // MARK: content

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .terminal:
            if let pane = model.pane(for: block.id) {
                TerminalHost(pane: pane)
                    .id(pane.terminalID ?? "none")        // a different terminal is a fresh view, bound from scratch
                    .simultaneousGesture(TapGesture().onEnded { focus() })
            }
        case .files(let path):
            FilesView(session: session, embedded: true, startPath: path) { [model, id = block.id] loaded in
                model.update { $0.setFilesPath(id, path: loaded) }
            }
            // No focusing tap gesture here: on top of a List it swallows the taps of its plain rows (Parent folder).
            .environment(\.colorScheme, .dark)
        case .desktop:
            RemoteDesktopView(session: session, embedded: true, focused: focused, hidden: hidden) { focus() }
        }
    }
}

/// Pick which of the computer's terminals a pane shows, start a new one, or end this one. A terminal another block
/// shows is listed but cannot be picked: two blocks on one terminal would fight over its size.
struct TerminalMenu: View {
    let session: HostSession
    let pane: TerminalPane

    var body: some View {
        Menu {
            Section("Terminals") {
                ForEach(session.terminals, id: \.id) { terminal in
                    let elsewhere = session.panes.contains { $0 !== pane && $0.terminalID == terminal.id }
                    Button { session.select(terminal.id, in: pane) } label: {
                        if terminal.id == pane.terminalID { Label(terminal.name, systemImage: "checkmark") }
                        else if elsewhere { Label(terminal.name, systemImage: "rectangle.split.2x1") }
                        else { Text(terminal.name) }
                    }
                    .disabled(elsewhere)
                }
            }
            Button { Task { await session.newTerminal(in: pane) } } label: { Label("New terminal", systemImage: "plus") }
            Button(role: .destructive) { Task { await session.closeTerminal(in: pane) } } label: { Label("Close this terminal", systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 14, weight: .semibold)).frame(width: 32, height: BlockView.headerHeight)
                .accessibilityLabel("Terminals").accessibilityIdentifier("terminal-menu")
        }
    }
}
