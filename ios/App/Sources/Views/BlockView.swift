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
    /// Resting height of `TerminalCommandBar` so `TerminalContainerView` computes exact keyboard inset without resizing the PTY.
    var commandBarHeight: CGFloat = 0
    /// True in structured tiled layouts (`Stacked`, `Grid`, `Main & Stack`) so 1-finger drags on any block header
    /// scroll the enclosing canvas smoothly instead of accidentally starting a dock gesture.
    var disableHeaderDrag = false
    /// True inside scrollable tiled canvases so terminal vertical drags at scroll boundaries hand off smoothly
    /// to the outer canvas `ScrollView` while still allowing full inner terminal scrollback.
    var allowTerminalScrollHandoff = false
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
        let cornerRadius: CGFloat = edgeToEdge ? 0 : 10
        VStack(spacing: 0) {
            if !edgeToEdge { header }
            blockBody
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .background(contentBg)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if !edgeToEdge {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(focused ? appTheme.swiftUIAccent : appTheme.swiftUIBorder.opacity(0.95), lineWidth: focused ? 1.5 : 1)
            }
        }
        .shadow(color: edgeToEdge ? .clear : Color.black.opacity(appTheme.isLight ? 0.08 : 0.28), radius: edgeToEdge ? 0 : 4, x: 0, y: edgeToEdge ? 0 : 2)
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
            NoteBlockView(title: noteTitle, text: noteText, syncFooterText: noteSyncFooterText, compact: mode != .tabs) { [model, id = block.id] nextTitle, nextText in
                model.update { $0.setNote(id, title: nextTitle, text: nextText) }
            }
            .id("note:\(block.id.uuidString)")
        } else if let session = blockSession {
            switch session.phase {
            case .connected:
                content(for: session)
            case .failed where hadConnected && (session.isReconnecting || session.isRetrying):
                content(for: session)
                    .overlay(alignment: .top) {
                        CalmProgressTrack(height: 2.5, accent: terminalSettings.appTheme.swiftUIAccent)
                            .allowsHitTesting(false)
                            .accessibilityIdentifier("reconnecting")
                    }
            case .idle, .connecting:
                if case .terminal = block.kind,
                   let pane = model.pane(for: block.id),
                   (pane.hasCachedPreview || session.hasCachedCanvasPreview) {
                    content(for: session)
                        .overlay(alignment: .top) {
                            CalmProgressTrack(height: 2.5, accent: terminalSettings.appTheme.swiftUIAccent)
                                .allowsHitTesting(false)
                                .accessibilityIdentifier("block-connecting")
                        }
                } else {
                    PatientLoadingView(kind: .computer(name: session.profile.name))
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(terminalSettings.appTheme.swiftUIBackground)
                        .accessibilityIdentifier("block-connecting")
                }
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
                let waiting = session.isReconnecting || session.isRetrying
                VStack(spacing: 11) {
                    Image(systemName: waiting ? "wave.3.right" : "desktopcomputer")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(waiting ? terminalSettings.appTheme.swiftUIAccent : terminalSettings.appTheme.swiftUIMuted)
                    Text(verbatim: session.profile.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(terminalSettings.appTheme.swiftUIForeground)
                    if waiting {
                        CalmProgressTrack(height: 3, accent: terminalSettings.appTheme.swiftUIAccent)
                            .frame(maxWidth: 196)
                        Text("Reconnecting smoothly…")
                            .font(.caption)
                            .foregroundStyle(terminalSettings.appTheme.swiftUIMuted)
                    } else {
                        Text(SessionView.message(for: failure))
                            .font(.caption)
                            .foregroundStyle(terminalSettings.appTheme.swiftUIMuted)
                            .multilineTextAlignment(.center)
                    }
                    Button(waiting ? "Reconnecting…" : "Retry") { Task { await session.retry() } }
                        .buttonStyle(.borderedProminent)
                        .tint(terminalSettings.appTheme.swiftUIAccent)
                        .controlSize(.small)
                        .disabled(session.isRetrying)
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
        let dotColor = CalmStatusColor.color(for: blockSession, theme: terminalSettings.appTheme)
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
            return HostSession.displayTitle(hostName: summary?.name, oscTitle: pane?.title, agent: summary?.agent)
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
        let appTheme = terminalSettings.appTheme
        return Image(systemName: "arrow.down.right")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(appTheme.swiftUIForeground.opacity(0.78))
            .frame(width: 28, height: 28)
            .background(appTheme.swiftUISurfaceElevated.opacity(0.92), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(appTheme.swiftUIBorder, lineWidth: 0.8))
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
                             commandBarHeight: hasCommandBar ? commandBarHeight : 0,
                             allowOuterScrollHandoff: allowTerminalScrollHandoff,
                             theme: terminalSettings.activeTheme,
                             preserveNativeCLIColors: terminalSettings.preserveNativeCLIColors,
                             appTheme: terminalSettings.appTheme,
                             fontSize: terminalSettings.fontSize)
                    .id("\(computerKey):\(pane.terminalID ?? "none")")
                    .simultaneousGesture(TapGesture().onEnded { focus() })
            }
        case .files(let path):
            FilesView(session: session, embedded: true, startPath: path) { [model, id = block.id] loaded in
                model.update { $0.setFilesPath(id, path: loaded) }
            }
            .id("files:\(computerKey):\(block.id.uuidString)")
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
        let isPrimary = session === model.session
        let visibleTerminals = isPrimary ? session.terminals.filter { model.matchesScope($0) } : session.terminals
        Menu {
            Section("Terminals") {
                ForEach(visibleTerminals, id: \.id) { terminal in
                    let elsewhere = session.panes.contains { $0 !== pane && $0.terminalID == terminal.id }
                    let name = HostSession.displayTitle(hostName: terminal.name, oscTitle: nil, agent: terminal.agent)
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
            Button {
                Task {
                    await session.newTerminal(
                        in: pane,
                        workspaceId: isPrimary ? model.activeFolderWorkspaceID : nil,
                        cwd: isPrimary ? model.activeFolderPath : nil
                    )
                }
            } label: { Label("New terminal", systemImage: "plus") }
            Button(role: .destructive) { Task { await session.closeTerminal(in: pane) } } label: { Label("Close this terminal", systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: BlockView.headerHeight)
                .accessibilityLabel("Terminals").accessibilityIdentifier("terminal-menu")
        }
    }
}
