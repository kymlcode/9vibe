import SwiftUI
import VibeTransport
import VibeWorkspace

/// One block of the workspace: a title bar (drag it to move or dock the block; computer switcher when multiple
/// computers exist; buttons to maximise, minimise, remove) over a live terminal, file browser, remote desktop or
/// remote browser. Each block resolves its OWN computer's `HostSession` and shows per-block connection state so
/// one computer reconnecting never blocks the rest of the workspace.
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
    /// True in scrollable vertical-stack mode so dragging any block header scrolls the stack instead of docking.
    var disableHeaderDrag = false
    /// True on stacked cards that are currently scroll-locked so 1-finger vertical swipes scroll the outer stack
    /// cleanly instead of accidentally scrolling inside a terminal; tapping the card unlocks interaction.
    var scrollLockContent = false
    /// True on the one card the user explicitly tapped to interact with inside a scrollable vertical stack.
    var isInteractiveInStack = false
    var onTapUnlockStack: (() -> Void)? = nil
    var onLockStack: (() -> Void)? = nil
    /// The title bar is being dragged (workspace coordinates) and let go.
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: (DragGesture.Value) -> Void = { _ in }
    /// The window's corner handle is being dragged (window mode only).
    var onResize: (DragGesture.Value) -> Void = { _ in }
    var onResizeEnd: (DragGesture.Value) -> Void = { _ in }

    static let headerHeight: CGFloat = 32

    @Environment(AppModel.self) private var app
    @State private var hadConnected = false

    private var blockSession: HostSession? { model.session(for: block) }
    private var terminalSettings: TerminalSettings { TerminalSettings.shared }

    var body: some View {
        let edgeToEdge = mode == .tabs
        let appTheme = terminalSettings.appTheme
        let contentBg = isTerminal ? terminalSettings.activeTheme.swiftUIBackground : appTheme.swiftUIBackground
        VStack(spacing: 0) {
            if !edgeToEdge { header }
            ZStack {
                blockBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(!scrollLockContent)
                if scrollLockContent {
                    // Transparent tap receiver that lets 1-finger vertical drags pass straight through to the outer ScrollView.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            focus()
                            onTapUnlockStack?()
                        }
                        .accessibilityIdentifier("stack-card-tap-area")
                }
            }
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
        .onAppear {
            if blockSession?.phase == .connected { hadConnected = true }
        }
        .onChange(of: blockSession?.phase) { _, phase in
            if phase == .connected { hadConnected = true }
        }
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
        case .port: "port"
        case .note: "note"
        }
    }

    private var noteSyncFooterText: String {
        switch model.syncStatus {
        case .synced(let rev):
            String(localized: "Synced with \(model.session.profile.name) · v\(rev)")
        case .syncing:
            String(localized: "Syncing with \(model.session.profile.name)…")
        case .localOnly, .error:
            String(localized: "Saved locally with workspace")
        }
    }

    // MARK: per-block connection state

    @ViewBuilder
    private var blockBody: some View {
        if case .note(let noteTitle, let noteText) = block.kind {
            NoteBlockView(title: noteTitle, text: noteText, syncFooterText: noteSyncFooterText) { [model, id = block.id] nextTitle, nextText in
                model.update { $0.setNote(id, title: nextTitle, text: nextText) }
            }
            .id("note:\(block.id.uuidString)")
        } else if let session = blockSession {
            switch session.phase {
            case .connected:
                content(for: session)
            case .failed where hadConnected && session.isReconnecting:
                content(for: session)
                    .overlay(alignment: .top) {
                        Label("Reconnecting…", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(.thinMaterial, in: Capsule())
                            .padding(.top, 8)
                            .accessibilityIdentifier("reconnecting")
                    }
            case .idle, .connecting:
                PatientLoadingView(kind: .computer(name: session.profile.name))
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(terminalSettings.appTheme.swiftUIBackground)
                    .accessibilityIdentifier("block-connecting")
            case .awaitingApproval:
                VStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 32))
                        .foregroundStyle(terminalSettings.appTheme.swiftUIAccent)
                    Text("Waiting for approval")
                        .font(.subheadline.weight(.semibold))
                    Text("On your computer, allow this device to connect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text(verbatim: session.deviceCode)
                        .font(.callout.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(terminalSettings.appTheme.swiftUIBackground)
                .accessibilityIdentifier("block-awaiting-approval")
            case .failed(let failure):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text(verbatim: session.profile.name)
                        .font(.subheadline.weight(.semibold))
                    Text(SessionView.message(for: failure))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Retry") { Task { await session.retry() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("block-retry")
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(terminalSettings.appTheme.swiftUIBackground)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                Text("Computer removed")
                    .font(.subheadline.weight(.semibold))
                Button("Remove block", role: .destructive) { model.remove(block.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(terminalSettings.appTheme.swiftUIBackground)
        }
    }

    // MARK: title bar

    private var header: some View {
        HStack(spacing: 4) {
            HStack(spacing: 5) {
                headerIcon
                Text(verbatim: title)
                    .font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title))

            if app.profiles.count > 1 && !block.kind.isNote {
                blockComputerPicker
            }

            Spacer(minLength: 2)
            if isInteractiveInStack, let onLockStack {
                Button(action: onLockStack) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.and.down")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Scroll canvas")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(terminalSettings.appTheme.swiftUIAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(terminalSettings.appTheme.swiftUIAccent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("stack-lock-scroll")
            }
            if case .terminal = block.kind, let session = blockSession, let pane = model.pane(for: block.id) {
                TerminalMenu(model: model, session: session, pane: pane)
            }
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
        .onTapGesture {
            focus()
            if isInteractiveInStack { onLockStack?() }
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(WorkspaceView.space))
                .onChanged { onDrag($0) }
                .onEnded { onDragEnd($0) },
            including: disableHeaderDrag ? .none : .all
        )
    }

    private var blockComputerPicker: some View {
        let currentID = model.effectiveComputerID(for: block)
        let dotColor: Color = switch blockSession?.phase {
        case .connected: .green
        case .connecting, .awaitingApproval: .orange
        case .failed: .red
        default: .gray
        }
        return Menu {
            Section("Switch computer") {
                ForEach(app.profiles) { profile in
                    let stored = model.storedComputerID(for: profile.id)
                    let blockedByDesktop = block.kind.isDesktop && profile.id != currentID && model.workspace.hasDesktop(on: stored)
                    Button {
                        _ = model.switchComputer(of: block.id, to: profile.id)
                    } label: {
                        if profile.id == currentID {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Label(profile.name, systemImage: "desktopcomputer")
                        }
                    }
                    .disabled(blockedByDesktop)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Circle().fill(dotColor).frame(width: 6, height: 6)
                Text(verbatim: blockSession?.profile.name ?? "")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(terminalSettings.appTheme.swiftUIMuted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(terminalSettings.appTheme.swiftUISurfaceElevated, in: Capsule())
        }
        .accessibilityIdentifier("block-computer-picker")
    }

    @ViewBuilder
    private var headerIcon: some View {
        switch block.kind {
        case .terminal:
            AgentIconView(kind: terminalAgentKind, size: 14)
        case .files, .desktop, .port, .note:
            Image(systemName: Self.symbol(for: block.kind))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var terminalAgentKind: AgentKind {
        let pane = model.pane(for: block.id)
        let summary = blockSession?.summary(for: pane?.terminalID)
        let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name
        return AgentKind.from(agent: summary?.agent, title: raw)
    }

    private var title: String {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let summary = blockSession?.summary(for: pane?.terminalID)
            let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name ?? String(localized: "Terminal")
            return AgentKind.cleanTitle(raw, kind: terminalAgentKind)
        case .files: return String(localized: "Files")
        case .desktop: return String(localized: "Remote desktop")
        case .port(let number, _):
            if let number { return ":\(number)" }
            return String(localized: "Port page")
        case .note(let noteTitle, _):
            let trimmed = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? String(localized: "Note") : trimmed
        }
    }

    static func symbol(for kind: BlockKind) -> String {
        switch kind {
        case .terminal: "terminal"
        case .files: "folder"
        case .desktop: "display"
        case .port: "network"
        case .note: "note.text"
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
    private func content(for session: HostSession) -> some View {
        let computerKey = session.profile.id.uuidString
        switch block.kind {
        case .terminal:
            if let pane = model.pane(for: block.id) {
                TerminalHost(pane: pane, isHidden: hidden, showAccessoryBar: !hasCommandBar,
                             theme: terminalSettings.activeTheme, appTheme: terminalSettings.appTheme,
                             fontSize: terminalSettings.fontSize)
                    .id("\(computerKey):\(pane.terminalID ?? "none")")
                    .simultaneousGesture(TapGesture().onEnded { focus() })
            }
        case .files(let path):
            FilesView(session: session, embedded: true, startPath: path) { [model, id = block.id] loaded in
                model.update { $0.setFilesPath(id, path: loaded) }
            }
            .id("files:\(computerKey)")
        case .desktop:
            RemoteDesktopView(session: session, embedded: true, focused: focused, hidden: hidden) { focus() }
                .id("desktop:\(computerKey)")
        case .port(let number, let path):
            PortPageView(session: session, port: number, path: path) { [model, id = block.id] nextPort, nextPath in
                model.update { $0.setPort(id, number: nextPort, path: nextPath) }
            }
            .id("port:\(computerKey):\(block.id.uuidString)")
        case .note:
            EmptyView()
        }
    }
}

/// Pick which of that block's computer's terminals a pane shows, start a new one, or end this one.
/// Picking a terminal already open in another block on the same computer switches focus to that block instead of disabling it.
struct TerminalMenu: View {
    let model: WorkspaceModel
    let session: HostSession
    let pane: TerminalPane

    var body: some View {
        Menu {
            Section("Terminals") {
                ForEach(session.terminals, id: \.id) { terminal in
                    let elsewhere = session.panes.contains { $0 !== pane && $0.terminalID == terminal.id }
                    let kind = AgentKind.from(agent: terminal.agent, title: terminal.name)
                    let name = AgentKind.cleanTitle(terminal.name, kind: kind)
                    Button {
                        if elsewhere { model.openTerminal(terminal.id, on: session.profile.id) }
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
