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
    /// Opens the shared New Terminal / Agent CLI sheet from a block's `TerminalMenu`.
    var onNewTerminal: ((HostSession, TerminalPane) -> Void)? = nil
    /// Opens the full searchable conversation / output transcript viewer for a terminal pane (Stage 6).
    var onShowTranscript: ((HostSession, TerminalPane) -> Void)? = nil
    /// Opens the AI Quota & Host Runtime sheet for this block's computer (Stage 8).
    var onShowQuota: ((HostSession) -> Void)? = nil

    static let headerHeight: CGFloat = 32

    @Environment(AppModel.self) private var app
    @State private var hadConnected = false
    @State private var activeMenuSheet: VibeMenuSpec? = nil

    private var blockSession: HostSession? { model.session(for: block) }
    private var terminalSettings: TerminalSettings { TerminalSettings.shared }

    var body: some View {
        let edgeToEdge = mode == .tabs
        let appTheme = terminalSettings.appTheme
        let isCLITerminal = isTerminal && model.displayMode(for: block.id) == .cli
        let contentBg = isCLITerminal ? terminalSettings.activeTheme.swiftUIBackground : appTheme.swiftUIBackground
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
                    .strokeBorder(focused ? appTheme.swiftUIForeground.opacity(0.38) : appTheme.swiftUIBorder, lineWidth: 1)
            }
        }
        .shadow(color: edgeToEdge ? .clear : Color.black.opacity(appTheme.isLight ? 0.08 : 0.28), radius: edgeToEdge ? 0 : 4, x: 0, y: edgeToEdge ? 0 : 2)
        .overlay(alignment: .bottomTrailing) { if mode == .windows && !maximised { resizeHandle } }
        .onAppear {
            if blockSession?.phase == .connected { hadConnected = true }
            if blockSession?.phase == .idle {
                Task { await blockSession?.connect() }
            }
        }
        .onChange(of: blockSession?.phase) { _, phase in
            if phase == .connected { hadConnected = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("block-\(kindName)")
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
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
            String(appLocalized: "Synced with \(model.session.profile.name) · v\(rev)")
        case .syncing:
            String(appLocalized: "Syncing with \(model.session.profile.name)…")
        case .localOnly, .error:
            String(appLocalized: "Saved locally with workspace")
        }
    }

    // MARK: per-block connection state

    private func showingLiveOrCachedContent(for session: HostSession) -> Bool {
        switch session.phase {
        case .connected:
            return true
        case .failed where hadConnected && (session.isReconnecting || session.isRetrying):
            return true
        case .idle, .connecting:
            if case .terminal = block.kind,
               let pane = model.pane(for: block.id),
               (pane.hasCachedPreview || session.hasCachedCanvasPreview) {
                return true
            }
            if case .desktop = block.kind, session.canvasDesktopModel.hasCachedFrame {
                return true
            }
            return false
        default:
            return false
        }
    }

    private func topProgressIdentifier(for session: HostSession) -> String? {
        switch session.phase {
        case .idle, .connecting:
            return "block-connecting"
        case .failed where hadConnected && (session.isReconnecting || session.isRetrying):
            return "reconnecting"
        default:
            return nil
        }
    }

    @ViewBuilder
    private var blockBody: some View {
        if case .note(let noteTitle, let noteText) = block.kind {
            NoteBlockView(title: noteTitle, text: noteText, syncFooterText: noteSyncFooterText, compact: mode != .tabs) { [model, id = block.id] nextTitle, nextText in
                model.update { $0.setNote(id, title: nextTitle, text: nextText) }
            }
            .id("note:\(block.id.uuidString)")
        } else if let session = blockSession {
            // Keep ONE structural identity for `content(for: session)` across cached-preview -> connected ->
            // reconnecting so `TerminalHost` is never destroyed and rebuilt (preventing blank flash and duplicate joins).
            if showingLiveOrCachedContent(for: session) {
                content(for: session)
                    .overlay(alignment: .top) {
                        if let progressID = topProgressIdentifier(for: session) {
                            CalmProgressTrack(height: 2.5, accent: terminalSettings.appTheme.swiftUIAccent)
                                .allowsHitTesting(false)
                                .accessibilityIdentifier(progressID)
                        }
                    }
            } else {
                switch session.phase {
                case .connected:
                    content(for: session)
                case .idle, .connecting:
                    GeometryReader { loadingGeo in
                        let global = loadingGeo.frame(in: .global)
                        let isPortraitTabs = mode == .tabs && loadingGeo.size.height > loadingGeo.size.width && global.height > 200
                        let rawYShift = isPortraitTabs ? (UIScreen.main.bounds.midY - global.midY) : 0
                        let maxShift = max(0, (loadingGeo.size.height - 140) * 0.5 - 10)
                        let clampedYShift = min(max(rawYShift, -maxShift), maxShift)
                        PatientLoadingView(kind: .computer(name: session.profile.name))
                            .padding(.horizontal, 20)
                            .frame(width: loadingGeo.size.width, height: loadingGeo.size.height, alignment: .center)
                            .offset(y: clampedYShift)
                    }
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
            if case .terminal = block.kind {
                blockModeToggle
            }
            if case .terminal = block.kind, let session = blockSession, let terminalID = model.pane(for: block.id)?.terminalID {
                headerButton("display", label: "Show on computer", id: "block-show-on-computer") {
                    app.showOnComputer(session, terminalID: terminalID)
                }
            }
            if case .terminal = block.kind, let session = blockSession, let pane = model.pane(for: block.id) {
                TerminalMenu(
                    model: model,
                    session: session,
                    pane: pane,
                    onNewTerminal: onNewTerminal.map { cb in { cb(session, pane) } },
                    onShowTranscript: onShowTranscript.map { cb in { cb(session, pane) } },
                    onShowQuota: onShowQuota.map { cb in { cb(session) } }
                )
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

    private var blockModeToggle: some View {
        let displayMode = model.displayMode(for: block.id)
        let appTheme = terminalSettings.appTheme
        return HStack(spacing: 1) {
            modePillSegment(symbol: "bubble.left.and.bubble.right", title: "Chat", active: displayMode == .gui, theme: appTheme) {
                model.setDisplayMode(.gui, for: block.id)
            }
            modePillSegment(symbol: "terminal", title: "Terminal", active: displayMode == .cli, theme: appTheme) {
                model.setDisplayMode(.cli, for: block.id)
            }
        }
        .padding(1.5)
        .background(appTheme.swiftUISurfaceElevated, in: Capsule())
        .overlay(Capsule().strokeBorder(appTheme.swiftUIBorder, lineWidth: 0.7))
        .accessibilityIdentifier("block-mode-toggle")
    }

    private func modePillSegment(symbol: String, title: LocalizedStringKey, active: Bool, theme: AppTheme, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2.5) {
                Image(systemName: symbol)
                    .font(.system(size: 8.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? theme.swiftUIForeground : theme.swiftUIMuted)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(active ? theme.swiftUIForeground.opacity(0.14) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var blockComputerPicker: some View {
        let currentID = model.effectiveComputerID(for: block)
        let dotColor = CalmStatusColor.color(for: blockSession, theme: terminalSettings.appTheme)
        return Button {
            activeMenuSheet = VibeMenuSpec(
                title: String(appLocalized: "Switch computer"),
                subtitle: blockSession?.profile.name,
                symbol: "desktopcomputer",
                accessibilityID: "block-computer-picker-sheet",
                sections: [
                    VibeMenuSection(
                        items: app.profiles.map { profile in
                            let stored = model.storedComputerID(for: profile.id)
                            let blockedByDesktop = block.kind.isDesktop && profile.id != currentID && model.workspace.hasDesktop(on: stored)
                            return VibeMenuItem(
                                id: profile.id.uuidString,
                                title: profile.name,
                                symbol: "desktopcomputer",
                                isSelected: profile.id == currentID,
                                isDisabled: blockedByDesktop,
                                action: { _ = model.switchComputer(of: block.id, to: profile.id) }
                            )
                        }
                    )
                ]
            )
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
        .buttonStyle(.plain)
        .accessibilityIdentifier("block-computer-picker")
    }

    @ViewBuilder
    private var headerIcon: some View {
        switch block.kind {
        case .terminal:
            StackedAgentIconsView(kinds: terminalAgentKinds, size: 14, maxVisible: 3)
        case .files, .desktop, .port, .note:
            Image(systemName: Self.symbol(for: block.kind))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var terminalAgentKinds: [AgentKind] {
        let pane = model.pane(for: block.id)
        let summary = blockSession?.summary(for: pane?.terminalID)
        let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name
        let resolved = AgentKind.resolveAll(agentsUsed: summary?.agentsUsed, agent: summary?.agent, title: raw)
        return resolved.isEmpty ? [AgentKind.from(agent: summary?.agent, title: raw)] : resolved
    }

    private var title: String {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let summary = blockSession?.summary(for: pane?.terminalID)
            return HostSession.displayTitle(hostName: summary?.name, oscTitle: pane?.title, agent: summary?.agent)
        case .files: return String(appLocalized: "Files")
        case .desktop: return String(appLocalized: "Remote desktop")
        case .port(let number, _):
            if let number { return ":\(number)" }
            return String(appLocalized: "Port page")
        case .note(let noteTitle, _):
            let trimmed = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? String(appLocalized: "Note") : trimmed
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
                let displayMode = model.displayMode(for: block.id)
                if displayMode == .gui, let tid = pane.terminalID {
                    IOSConversationView(
                        session: session,
                        conversation: session.conversation(for: tid),
                        pane: pane,
                        compact: mode != .tabs,
                        hidden: hidden,
                        onSwitchToCLI: { model.setDisplayMode(.cli, for: block.id) }
                    )
                    .id("gui:\(computerKey):\(tid)")
                    .simultaneousGesture(TapGesture().onEnded { focus() })
                } else {
                    TerminalHost(pane: pane, isHidden: hidden, showAccessoryBar: !hasCommandBar,
                                 commandBarHeight: hasCommandBar ? commandBarHeight : 0,
                                 allowOuterScrollHandoff: allowTerminalScrollHandoff,
                                 hasMoreHistory: pane.hasMoreHistory,
                                 isLoadingOlderHistory: pane.isLoadingOlderHistory,
                                 theme: terminalSettings.activeTheme,
                                 preserveNativeCLIColors: terminalSettings.preserveNativeCLIColors,
                                 appTheme: terminalSettings.appTheme,
                                 fontSize: terminalSettings.fontSize).keepsLeftToRight()
                        .id("\(computerKey):\(pane.terminalID ?? "none")")
                        .onAppear {
                            if !hidden {
                                model.ensureTerminalAgentReady(for: block.id)
                            }
                        }
                        .onChange(of: pane.terminalID) { _, _ in
                            if !hidden {
                                model.ensureTerminalAgentReady(for: block.id)
                            }
                        }
                        .onChange(of: hidden) { _, nowHidden in
                            if !nowHidden {
                                model.ensureTerminalAgentReady(for: block.id)
                            }
                        }
                        .simultaneousGesture(TapGesture().onEnded { focus() })
                }
            }
        case .files(let path):
            FilesView(session: session, embedded: true, startPath: path) { [model, id = block.id] loaded in
                model.update { $0.setFilesPath(id, path: loaded) }
            }
            .id("files:\(computerKey):\(block.id.uuidString)")
        case .desktop:
            RemoteDesktopView(
                session: session,
                model: session.canvasDesktopModel,
                embedded: true,
                focused: focused,
                hidden: hidden,
                centerVerticallyInScreen: mode == .tabs,
                duoFlexLaptopMode: mode == .tabs && DuoPostureManager.shared.isFlexLaptopMode
            ) { focus() }
                .keepsLeftToRight()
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
    var onNewTerminal: (() -> Void)? = nil
    var onShowTranscript: (() -> Void)? = nil
    var onShowQuota: (() -> Void)? = nil

    @State private var menuSpec: VibeMenuSpec? = nil

    var body: some View {
        let isPrimary = session === model.session
        let visibleTerminals = isPrimary ? session.terminals.filter { model.matchesScope($0) } : session.terminals
        return Button {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            var sections: [VibeMenuSection] = []

            if !visibleTerminals.isEmpty {
                sections.append(VibeMenuSection(
                    id: "terminals",
                    title: String(appLocalized: "Terminals"),
                    items: visibleTerminals.map { terminal in
                        let elsewhere = session.panes.contains { $0 !== pane && $0.terminalID == terminal.id }
                        let name = HostSession.displayTitle(hostName: terminal.name, oscTitle: nil, agent: terminal.agent)
                        return VibeMenuItem(
                            id: "term-\(terminal.id)",
                            title: name,
                            subtitle: elsewhere ? String(appLocalized: "Open in another block") : nil,
                            symbol: elsewhere ? "rectangle.split.2x1" : "terminal",
                            isSelected: terminal.id == pane.terminalID,
                            action: {
                                if elsewhere { model.openTerminal(terminal.id, on: session.profile.id) }
                                else { session.select(terminal.id, in: pane) }
                            }
                        )
                    }
                ))
            }

            var toolItems: [VibeMenuItem] = []
            if let onShowTranscript, pane.terminalID != nil {
                toolItems.append(VibeMenuItem(
                    id: "transcript",
                    title: String(appLocalized: "Full transcript"),
                    symbol: "doc.text.magnifyingglass",
                    deferAction: true,
                    accessibilityID: "terminal-menu-transcript",
                    action: onShowTranscript
                ))
            }
            if pane.hasMoreHistory {
                toolItems.append(VibeMenuItem(
                    id: "load-history",
                    title: String(appLocalized: "Load earlier output"),
                    symbol: "clock.arrow.circlepath",
                    accessibilityID: "terminal-menu-load-history",
                    action: { Task { await pane.loadOlderHistory() } }
                ))
            }
            if pane.terminalID != nil {
                toolItems.append(VibeMenuItem(
                    id: "refit-tui",
                    title: String(appLocalized: "Re-fit agent TUI"),
                    symbol: "arrow.up.left.and.down.right.magnifyingglass",
                    accessibilityID: "terminal-menu-refit-tui",
                    action: { _ = pane.resumeTUI() }
                ))
            }
            if let onShowQuota {
                toolItems.append(VibeMenuItem(
                    id: "quota",
                    title: String(appLocalized: "Usage & Host"),
                    symbol: "chart.xyaxis.line",
                    deferAction: true,
                    accessibilityID: "terminal-menu-quota",
                    action: onShowQuota
                ))
            }
            if !toolItems.isEmpty {
                sections.append(VibeMenuSection(id: "tools", title: String(appLocalized: "Session tools"), items: toolItems))
            }

            var clipItems: [VibeMenuItem] = [
                VibeMenuItem(
                    id: "push-clip",
                    title: String(appLocalized: "Push iPhone clipboard to Mac"),
                    symbol: "arrow.up.doc.on.clipboard",
                    accessibilityID: "terminal-menu-push-clipboard",
                    action: {
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            try? session.pushClipboardToHost(text)
                        }
                    }
                )
            ]
            if let remoteText = session.lastRemoteClipboardText, !remoteText.isEmpty {
                clipItems.append(VibeMenuItem(
                    id: "pull-clip",
                    title: String(appLocalized: "Copy Mac clipboard"),
                    symbol: "arrow.down.doc.on.clipboard",
                    accessibilityID: "terminal-menu-pull-clipboard",
                    action: { UIPasteboard.general.string = remoteText }
                ))
            }
            sections.append(VibeMenuSection(id: "clipboard", title: String(appLocalized: "Clipboard sync"), items: clipItems))

            sections.append(VibeMenuSection(
                id: "manage",
                items: [
                    VibeMenuItem(
                        id: "new-terminal",
                        title: String(appLocalized: "New terminal"),
                        symbol: "plus",
                        deferAction: onNewTerminal != nil,
                        action: {
                            if let onNewTerminal {
                                onNewTerminal()
                            } else {
                                Task {
                                    await session.newTerminal(
                                        in: pane,
                                        workspaceId: isPrimary ? model.activeFolderWorkspaceID : nil,
                                        cwd: isPrimary ? model.activeFolderPath : nil
                                    )
                                }
                            }
                        }
                    ),
                    VibeMenuItem(
                        id: "close-terminal",
                        title: String(appLocalized: "Close this terminal"),
                        symbol: "xmark",
                        isDestructive: true,
                        action: { Task { await session.closeTerminal(in: pane) } }
                    ),
                ]
            ))

            menuSpec = VibeMenuSpec(
                title: String(appLocalized: "Terminals"),
                subtitle: session.profile.name,
                symbol: "terminal",
                accessibilityID: "terminal-menu-sheet",
                sections: sections
            )
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TerminalSettings.shared.appTheme.swiftUIForeground.opacity(0.85))
                .frame(width: 26, height: BlockView.headerHeight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Terminals")
        .accessibilityIdentifier("terminal-menu")
        .sheet(item: $menuSpec) { spec in
            VibeMenuSheet(spec: spec)
        }
    }
}
