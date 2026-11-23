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
    /// True when the workspace is already showing `TerminalCommandBar` directly below the terminal, so `TerminalHost`
    /// hides its redundant `TerminalAccessoryBar` (avoiding two stacked hide-keyboard buttons).
    var hasCommandBar = false
    /// The title bar is being dragged (workspace coordinates) and let go.
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: (DragGesture.Value) -> Void = { _ in }
    /// The window's corner handle is being dragged (window mode only).
    var onResize: (DragGesture.Value) -> Void = { _ in }
    var onResizeEnd: (DragGesture.Value) -> Void = { _ in }

    static let headerHeight: CGFloat = 32

    private var session: HostSession { model.session }
    private var terminalSettings: TerminalSettings { TerminalSettings.shared }

    var body: some View {
        let edgeToEdge = mode == .tabs
        let appTheme = terminalSettings.appTheme
        let contentBg = isTerminal ? terminalSettings.activeTheme.swiftUIBackground : appTheme.swiftUIBackground
        VStack(spacing: 0) {
            if !edgeToEdge { header }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .background(contentBg)
        .clipShape(RoundedRectangle(cornerRadius: edgeToEdge ? 0 : 8))
        .overlay {
            if !edgeToEdge {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? appTheme.swiftUIAccent : appTheme.swiftUIBorder, lineWidth: focused ? 1.5 : 1)
            }
        }
        .overlay(alignment: .bottomTrailing) { if mode == .windows && !maximised { resizeHandle } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("block-\(kindName)")
    }

    private var isTerminal: Bool {
        if case .terminal = block.kind { return true }
        return false
    }

    private var kindName: String {
        switch block.kind {
        case .terminal: "terminal"
        case .files: "files"
        case .desktop: "desktop"
        case .browser: "browser"
        }
    }

    // MARK: title bar

    private var header: some View {
        HStack(spacing: 2) {
            HStack(spacing: 5) {
                headerIcon
                Text(verbatim: title)
                    .font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title))
            Spacer(minLength: 2)
            if case .terminal = block.kind, let pane = model.pane(for: block.id) { TerminalMenu(model: model, pane: pane) }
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
        .background(focused ? terminalSettings.appTheme.swiftUIAccent.opacity(0.24) : terminalSettings.appTheme.swiftUISurface)
        .foregroundStyle(terminalSettings.appTheme.swiftUIForeground)
        .contentShape(Rectangle())
        .onTapGesture { focus() }
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .named(WorkspaceView.space))
            .onChanged { onDrag($0) }
            .onEnded { onDragEnd($0) })
    }

    @ViewBuilder
    private var headerIcon: some View {
        switch block.kind {
        case .terminal:
            AgentIconView(kind: terminalAgentKind, size: 14)
        case .files, .desktop, .browser:
            Image(systemName: Self.symbol(for: block.kind))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var terminalAgentKind: AgentKind {
        let pane = model.pane(for: block.id)
        let summary = session.summary(for: pane?.terminalID)
        let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name
        return AgentKind.from(agent: summary?.agent, title: raw)
    }

    private var title: String {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let summary = session.summary(for: pane?.terminalID)
            let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name ?? String(localized: "Terminal")
            return AgentKind.cleanTitle(raw, kind: terminalAgentKind)
        case .files: return String(localized: "Files")
        case .desktop: return String(localized: "Remote desktop")
        case .browser(let url):
            if let url, let host = URL(string: url)?.host, !host.isEmpty { return host }
            return String(localized: "Remote browser")
        }
    }

    static func symbol(for kind: BlockKind) -> String {
        switch kind {
        case .terminal: "terminal"
        case .files: "folder"
        case .desktop: "display"
        case .browser: "globe"
        }
    }

    private func headerButton(_ symbol: String, label: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 26, height: Self.headerHeight)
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
                TerminalHost(pane: pane, isHidden: hidden, showAccessoryBar: !hasCommandBar, theme: terminalSettings.activeTheme, appTheme: terminalSettings.appTheme, fontSize: terminalSettings.fontSize)
                    .id(pane.terminalID ?? "none")        // a different terminal is a fresh view, bound from scratch
                    .simultaneousGesture(TapGesture().onEnded { focus() })
            }
        case .files(let path):
            FilesView(session: session, embedded: true, startPath: path) { [model, id = block.id] loaded in
                model.update { $0.setFilesPath(id, path: loaded) }
            }
            // No focusing tap gesture here: on top of a List it swallows the taps of its plain rows (Parent folder).
        case .desktop:
            RemoteDesktopView(session: session, embedded: true, focused: focused, hidden: hidden) { focus() }
        case .browser(let url):
            RemoteBrowserView(session: session, initialURL: url, hidden: hidden) { [model, id = block.id] navigated in
                model.update { $0.setBrowserURL(id, url: navigated) }
            }
        }
    }
}

/// Pick which of the computer's terminals a pane shows, start a new one, or end this one. Picking a terminal already
/// open in another block switches focus to that block instead of disabling it.
struct TerminalMenu: View {
    let model: WorkspaceModel
    let pane: TerminalPane
    private var session: HostSession { model.session }
    private var terminalSettings: TerminalSettings { TerminalSettings.shared }

    var body: some View {
        Menu {
            Section("Terminals") {
                ForEach(session.terminals, id: \.id) { terminal in
                    let elsewhere = session.panes.contains { $0 !== pane && $0.terminalID == terminal.id }
                    let kind = AgentKind.from(agent: terminal.agent, title: terminal.name)
                    let name = AgentKind.cleanTitle(terminal.name, kind: kind)
                    Button {
                        if elsewhere { model.openTerminal(terminal.id) }
                        else { session.select(terminal.id, in: pane) }
                    } label: {
                        if terminal.id == pane.terminalID { Label(name, systemImage: "checkmark") }
                        else if elsewhere { Label(name, systemImage: "rectangle.split.2x1") }
                        else { Text(name) }
                    }
                }
            }
            Button { Task { await session.newTerminal(in: pane) } } label: { Label("New terminal", systemImage: "plus") }
            Button(role: .destructive) { Task { await session.closeTerminal(in: pane) } } label: { Label("Close this terminal", systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: BlockView.headerHeight)
                .accessibilityLabel("Terminals").accessibilityIdentifier("terminal-menu")
        }
    }
}
