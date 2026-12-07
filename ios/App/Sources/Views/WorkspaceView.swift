import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VibeTransport
import VibeWorkspace

/// The open computer's workspace canvas:
/// - **Tabs** (default): full-screen single active block with an integrated top tab bar (back button, horizontal tabs
///   with crisp bottom indicator, `+` add menu), a slim status/action sub-bar, and (for terminals) a bottom command
///   composer + quick special-keys row.
/// - **Stacked / Main & Stack / Grid**: evenly distributed multi-pane split views with smooth vertical scrolling
///   (max 3 rows per screen in Stacked; max 4 rows per screen in Grid and Main & Stack's right stack) and draggable
///   borders (synced across all borders by default, or toggled to resize a single border; double-tap to reset).
/// - **Windows**: free floating draggable/resizable windows with a minimised dock.
struct WorkspaceView: View {
    let model: WorkspaceModel
    /// False while kept warm behind `HomeHubView` so off-screen blocks resign keyboard and pause heavy rendering.
    var isCanvasVisible: Bool = true
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var docking: Docking?
    /// The window's frame (unit coordinates) when a move or resize began.
    @State private var dragStart: CGRect?
    @State private var renamingSession: (session: HostSession, id: String)?
    @State private var renameSessionText = ""
    @State private var lastSwipeActionAt = Date.distantPast
    @State private var edgeBackProgress: CGFloat = 0
    /// Default ON: dragging any border synchronously adjusts all same-axis borders across Stacked, Grid, and Main & Stack.
    /// Toggle OFF to resize only the single border currently being dragged.
    @State private var syncDividers: Bool = true
    /// Snapshot of `workspace.tiledSizing` taken when a divider drag begins (prevents cumulative drift).
    @State private var dividerStartSizing: TiledSizing?
    /// ID of the divider currently being dragged (highlights the handle & shows live resize HUD).
    @State private var activeDividerID: String?
    @State private var activeDividerMetric: String?
    /// Programmatic scroll target when tapping a tab in the top strip while in a scrollable tiled mode.
    @State private var scrollTargetID: UUID?
    /// Active tab being dragged in the top Canvas tab strip to reorder across devices.
    @State private var draggingTabID: UUID?
    /// Presents the custom themed layout switcher sheet matching the rest of 9Vibe's sheets.
    @State private var showingLayoutPicker = false
    /// Presents unified custom menu sheets (`VibeMenuSheet`) replacing native iOS system popups.
    @State private var activeMenuSheet: VibeMenuSpec? = nil
    /// Presents the shared New Terminal / Agent CLI launcher sheet (identical to Workspaces Hub).
    @State private var newTerminalTarget: NewTerminalTarget?
    /// Presents the full searchable AI conversation / output transcript viewer (Stage 6).
    @State private var transcriptTarget: TranscriptTarget?
    /// Presents the native Git Source Control sheet for the active folder / terminal CWD (Stage 6).
    @State private var gitTarget: GitSheetTarget?
    /// Presents the AI Quota & Host Runtime sheet for the active computer (Stage 8).
    @State private var quotaTarget: QuotaSheetTarget?
    /// Measured resting height of `TerminalCommandBar` so the canvas keeps a constant frame across keyboard show/hide
    /// (preventing PTY row-resize & SIGWINCH redraw storms while keyboard overlap is applied via `contentInset.bottom`).
    @State private var commandBarHeight: CGFloat = 104

    private struct NewTerminalTarget: Identifiable {
        let id = UUID()
        let session: HostSession
        let workspaceId: String?
        let workspaceName: String?
        let cwd: String?
        let replacePane: TerminalPane?
    }

    private struct TranscriptTarget: Identifiable {
        let id = UUID()
        let session: HostSession
        let pane: TerminalPane
        let title: String
    }

    private struct GitSheetTarget: Identifiable {
        let id = UUID()
        let session: HostSession
        let initialPath: String?
    }

    private struct QuotaSheetTarget: Identifiable {
        let id = UUID()
        let session: HostSession
    }

    struct Docking {
        let id: UUID
        /// Where the block would go if let go now: the block under the finger and its nearest edge.
        var target: (id: UUID, edge: DockEdge)?
    }

    static let space = "workspace"
    static let gap: CGFloat = 6
    static let tiledGap: CGFloat = 10
    static let tiledMargin: CGFloat = 8
    /// A window is never made smaller than this, in points.
    static let minWindow = CGSize(width: 150, height: 120)

    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private var workspace: Workspace { model.workspace }
    private var session: HostSession { model.session }

    /// The block currently in focus (used by the sub-bar and bottom terminal command bar).
    private var activeBlock: Block? {
        if let id = workspace.activeTabID { return workspace.block(id) }
        return workspace.blocks.first
    }

    /// The `HostSession` backing the currently focused block (falls back to primary computer).
    private var activeSession: HostSession {
        if let block = activeBlock, let s = model.session(for: block) { return s }
        return session
    }

    /// Active terminal bar descriptor when the focused block is a terminal in **CLI** mode (hidden in GUI mode because
    /// `IOSConversationView` renders its own T3-style floating composer).
    private var activeCommandBarTarget: (pane: TerminalPane, session: HostSession, cwd: String?, isConnected: Bool)? {
        guard let block = activeBlock, case .terminal = block.kind,
              model.displayMode(for: block.id) == .cli,
              let blockSession = model.session(for: block),
              (blockSession.phase == .connected || blockSession.hasCachedCanvasPreview),
              let pane = model.pane(for: block.id) else { return nil }
        let cwd = blockSession.summary(for: pane.terminalID)?.cwd ?? blockSession.summary(for: pane.terminalID)?.workspacePath
        return (pane, blockSession, cwd, blockSession.phase == .connected)
    }

    /// Terminal blocks move their own input above the keyboard (`TerminalHost` via `contentInset`, the GUI composer via
    /// `IOSConversationView.keyboardLift`), so the canvas must not also shrink for it: that would resize the PTY or lift
    /// the GUI composer twice.
    private var activeBlockHandlesKeyboard: Bool {
        guard let block = activeBlock, case .terminal = block.kind else { return false }
        return true
    }

    var body: some View {
        let commandBar = activeCommandBarTarget
        ZStack(alignment: .bottom) {
            // Back layer ignores the soft keyboard safe area so opening/closing the keyboard or switching IME height
            // NEVER shrinks `HostTerminalView.bounds`, never runs `Buffer.resize()`, and never triggers host SIGWINCH
            // redraws. Keyboard overlap is handled smoothly via `UIScrollView.contentInset.bottom` in `TerminalHost`.
            VStack(spacing: 0) {
                integratedTopBar
                    .zIndex(20)
                subStatusBar
                    .zIndex(15)
                GeometryReader { geo in
                    let canvasRect = CGRect(origin: .zero, size: geo.size)
                    let structured = workspace.structuredTiledLayout(
                        in: canvasRect,
                        gap: Self.tiledGap,
                        margin: Self.tiledMargin
                    )

                    Group {
                        if let structured {
                            structuredCanvas(structured, canvasSize: geo.size)
                        } else {
                            classicCanvas(in: geo.size)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .clipped()
                    .coordinateSpace(name: Self.space)
                    .simultaneousGesture(canvasSwipeGesture)
                    .overlay(alignment: .leading) { leftEdgeExitStrip }
                    .overlay(alignment: .top) { dividerResizeHUD }
                }
                .clipped()
                .zIndex(1)

                if commandBar != nil {
                    Color.clear
                        .frame(height: commandBarHeight)
                }
            }
            .ignoresSafeArea(.keyboard, edges: (commandBar != nil || activeBlockHandlesKeyboard) ? .bottom : [])

            if let commandBar {
                TerminalCommandBar(pane: commandBar.pane, cwd: commandBar.cwd, isConnected: commandBar.isConnected, session: commandBar.session)
                    .background(
                        GeometryReader { barGeo in
                            Color.clear
                                .onAppear {
                                    let h = barGeo.size.height
                                    if h > 20 && abs(commandBarHeight - h) > 0.5 { commandBarHeight = h }
                                }
                                .onChange(of: barGeo.size.height) { _, h in
                                    if h > 20 && abs(commandBarHeight - h) > 0.5 { commandBarHeight = h }
                                }
                        }
                    )
                    .zIndex(10)
            }
        }
        .background(theme.swiftUIBackground)
        .overlay(alignment: .bottom) { if workspace.mode == .windows && workspace.maximised == nil { minimisedDock } }
        .overlay { if workspace.blocks.isEmpty { emptyState } }
        .overlay(alignment: .leading) {
            if edgeBackProgress > 0.05 {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(width: 34, height: 52)
                .background(theme.swiftUIAccent.opacity(0.92), in: Capsule())
                .shadow(color: .black.opacity(0.28), radius: 8, x: 2)
                .offset(x: min(edgeBackProgress * 28, 28) - 10)
                .opacity(min(Double(edgeBackProgress) * 1.4, 1))
                .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vibeWorkspaceSwipeTab)) { note in
            guard workspace.mode == .tabs, activeBlock?.kind.isDesktop != true,
                  let delta = (note.object as? NSNumber)?.intValue else { return }
            triggerTabSwipe(delta: delta)
        }
        .onReceive(NotificationCenter.default.publisher(for: .vibeWorkspaceEdgeBack)) { _ in
            triggerEdgeExit()
        }
        .onChange(of: workspace.mode) { _, _ in dismissKeyboard() }
        .onChange(of: workspace.activeTabID) { _, _ in
            // Only Tabs mode hides the previous block; in tiled and window layouts tapping another block's composer
            // focuses that block at the same moment, and dismissing here would close the keyboard it just opened.
            if workspace.mode == .tabs { dismissKeyboard() }
            clearActiveTerminalDoneStatus()
        }
        .onChange(of: isCanvasVisible) { _, visible in
            if !visible { dismissKeyboard() }
            else { clearActiveTerminalDoneStatus() }
        }
        .onAppear {
            if workspace.mode == .windows && workspace.windowsAreClustered {
                model.update { $0.spreadWindows() }
            }
            if isCanvasVisible { clearActiveTerminalDoneStatus() }
        }
        .alert("Could not save the layout", isPresented: Binding(get: { model.storageProblem != nil }, set: { if !$0 { model.storageProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.storageProblem ?? "")
        }
        .alert("Rename session", isPresented: Binding(
            get: { renamingSession != nil },
            set: { if !$0 { renamingSession = nil } }
        )) {
            TextField("Session name", text: $renameSessionText)
            Button("Save") {
                if let target = renamingSession {
                    let next = renameSessionText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty { Task { await target.session.renameTerminal(target.id, to: next) } }
                }
                renamingSession = nil
            }
            Button("Cancel", role: .cancel) { renamingSession = nil }
        }
        .sheet(isPresented: $showingLayoutPicker) {
            LayoutPickerSheet(
                workspace: workspace,
                syncDividers: $syncDividers,
                onSelectTabs: {
                    model.update { $0.mode = .tabs }
                    showingLayoutPicker = false
                },
                onSelectArrangement: { arrangement in
                    model.update { $0.arrange(arrangement) }
                    showingLayoutPicker = false
                },
                onSelectWindows: {
                    model.update { $0.enterWindowsMode() }
                    showingLayoutPicker = false
                },
                onSpreadWindows: {
                    withAnimation(.easeOut(duration: 0.22)) {
                        model.update { $0.spreadWindows() }
                    }
                    showingLayoutPicker = false
                },
                onResetSizing: {
                    withAnimation(.easeOut(duration: 0.2)) {
                        model.update { $0.resetTiledSizing() }
                    }
                    showingLayoutPicker = false
                }
            )
        }
        .sheet(item: $newTerminalTarget) { target in
            NewTerminalSheet(
                session: target.session,
                workspaceName: target.workspaceName,
                cwd: target.cwd,
                nextNumber: target.session.terminals.count + 1,
                onCreate: { name, agent, launchCommand, cwd in
                    let createdID = try await target.session.startTerminal(
                        name: name,
                        workspaceId: target.workspaceId,
                        cwd: cwd,
                        agent: agent,
                        launchCommand: launchCommand
                    )
                    if let replacePane = target.replacePane {
                        _ = target.session.select(createdID, in: replacePane)
                    } else {
                        model.openTerminal(createdID, on: target.session.profile.id)
                    }
                },
                onResumeHistory: { item in
                    if let id = await target.session.resumeHistoryItem(item, workspaceId: target.workspaceId, cwd: target.cwd) {
                        if let replacePane = target.replacePane {
                            _ = target.session.select(id, in: replacePane)
                        } else {
                            model.openTerminal(id, on: target.session.profile.id)
                        }
                    }
                }
            )
        }
        .sheet(item: $transcriptTarget) { target in
            TranscriptViewerSheet(pane: target.pane, title: target.title)
        }
        .sheet(item: $gitTarget) { target in
            GitView(session: target.session, initialPath: target.initialPath)
        }
        .sheet(item: $quotaTarget) { target in
            QuotaDashboardSheet(initialSession: target.session)
        }
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
    }

    private func presentNewTerminalSheet(on computerID: UUID, replacePane: TerminalPane? = nil) {
        guard let targetSession = model.session(forComputer: computerID) else { return }
        let isPrimary = targetSession === session
        let wsId: String? = isPrimary ? model.activeFolderWorkspaceID : nil
        let wsName: String? = isPrimary ? model.activeFolderName : targetSession.profile.name
        let cwd: String? = isPrimary ? model.activeFolderPath : nil
        dismissKeyboard()
        newTerminalTarget = NewTerminalTarget(
            session: targetSession,
            workspaceId: wsId,
            workspaceName: wsName,
            cwd: cwd,
            replacePane: replacePane
        )
    }

    private func presentTranscript(session targetSession: HostSession, pane: TerminalPane) {
        let summary = targetSession.summary(for: pane.terminalID)
        let title = HostSession.displayTitle(hostName: summary?.name, oscTitle: pane.title, agent: summary?.agent)
        dismissKeyboard()
        transcriptTarget = TranscriptTarget(session: targetSession, pane: pane, title: title)
    }

    private func clearActiveTerminalDoneStatus() {
        guard let block = activeBlock, case .terminal = block.kind,
              let blockSession = model.session(for: block),
              let tid = model.pane(for: block.id)?.terminalID else { return }
        blockSession.clearDoneStatus(for: tid)
    }

    private func presentGitSheet(for computerID: UUID) {
        guard let targetSession = model.session(forComputer: computerID) else { return }
        var path: String? = nil
        if let block = activeBlock {
            switch block.kind {
            case .terminal:
                if let pane = model.pane(for: block.id), let summary = targetSession.summary(for: pane.terminalID) {
                    path = summary.cwd ?? summary.workspacePath
                }
            case .files(let folderPath):
                path = folderPath
            default:
                break
            }
        }
        if path == nil, targetSession === session {
            path = model.activeFolderPath
        }
        dismissKeyboard()
        gitTarget = GitSheetTarget(session: targetSession, initialPath: path)
    }

    // MARK: structured tiled canvas (Stacked / Grid / Main & Stack)

    @ViewBuilder
    private func structuredCanvas(_ layout: StructuredTiledLayout, canvasSize: CGSize) -> some View {
        let scrollFramesByID = Dictionary(uniqueKeysWithValues: layout.scrollFrames.map { ($0.id, $0.frame) })
        let pinnedFramesByID = Dictionary(uniqueKeysWithValues: layout.pinnedFrames.map { ($0.id, $0.frame) })
        let scrollIdentifier: String = switch layout.arrangement {
        case .rows: "workspace-stacked-scroll"
        case .grid: "workspace-grid-scroll"
        case .mainAndStack: "workspace-right-stack-scroll"
        case .columns: "workspace-tiled-scroll"
        }

        ZStack(alignment: .topLeading) {
            theme.swiftUIBackground
                .zIndex(0)

            // Pinned panes (left Main block in Main & Stack): full viewport height, never scrolled away.
            ForEach(workspace.blocks) { block in
                if let frame = pinnedFramesByID[block.id] {
                    blockView(
                        block,
                        size: canvasSize,
                        tiled: TiledLayout(),
                        hidden: !isCanvasVisible,
                        disableHeaderDrag: true,
                        allowTerminalScrollHandoff: false
                    )
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                    .offset(x: frame.minX, y: frame.minY)
                    .zIndex(2)
                }
            }

            // Scrollable region (full canvas in Stacked & Grid; right column stack in Main & Stack).
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    ZStack(alignment: .topLeading) {
                        theme.swiftUIBackground
                            .zIndex(0)

                        ForEach(workspace.blocks) { block in
                            if let frame = scrollFramesByID[block.id] {
                                blockView(
                                    block,
                                    size: layout.scrollViewport.size,
                                    tiled: TiledLayout(),
                                    hidden: !isCanvasVisible,
                                    disableHeaderDrag: true,
                                    allowTerminalScrollHandoff: layout.isScrollable
                                )
                                .frame(width: frame.width, height: frame.height)
                                .clipped()
                                .offset(x: frame.minX, y: frame.minY)
                                .zIndex(2)
                                .id(block.id)
                            }
                        }

                        // Resizable dividers inside the scrollable area (native UIPanGestureRecognizer takes priority over ScrollView).
                        ForEach(layout.scrollDividers) { divider in
                            if activeDividerID == divider.id {
                                let isV = divider.axis == .horizontal
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(theme.swiftUIAccent.opacity(0.55))
                                    .frame(width: isV ? 2.5 : max(0, divider.frame.width - 8),
                                           height: isV ? max(0, divider.frame.height - 8) : 2.5)
                                    .position(x: divider.frame.midX, y: divider.frame.midY)
                                    .allowsHitTesting(false)
                                    .zIndex(9)
                            }
                            structuredDividerHandle(divider)
                                .zIndex(10)
                        }
                    }
                    .frame(
                        width: layout.scrollContentSize.width,
                        height: layout.scrollContentSize.height,
                        alignment: .topLeading
                    )
                }
                .frame(width: layout.scrollViewport.width, height: layout.scrollViewport.height)
                .clipped()
                .offset(x: layout.scrollViewport.minX, y: layout.scrollViewport.minY)
                .accessibilityIdentifier(scrollIdentifier)
                .onChange(of: scrollTargetID) { _, target in
                    guard let target, scrollFramesByID[target] != nil else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        scrollProxy.scrollTo(target, anchor: .center)
                    }
                    scrollTargetID = nil
                }
            }
            .zIndex(3)

            // Pinned center divider (Main & Stack left/right split).
            ForEach(layout.pinnedDividers) { divider in
                if activeDividerID == divider.id {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(theme.swiftUIAccent.opacity(0.55))
                        .frame(width: 2.5, height: max(0, divider.frame.height - 8))
                        .position(x: divider.frame.midX, y: divider.frame.midY)
                        .allowsHitTesting(false)
                        .zIndex(11)
                }
                structuredDividerHandle(divider)
                    .zIndex(12)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .clipped()
    }

    // MARK: classic canvas (Tabs, Windows, Maximised, Single Block, or Custom Docked Tree)

    private func classicCanvas(in size: CGSize) -> some View {
        let padding: CGFloat = workspace.mode == .tabs ? 0 : Self.gap / 2
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: padding, dy: padding)
        let tiled = workspace.tiledLayout(in: rect, gap: Self.gap, stacked: false)
        let shown: [TiledLayout.Placement] = switch workspace.mode {
        case .tabs: workspace.tabLayout(in: rect)
        case .tiled: tiled.frames
        case .windows: workspace.windowLayout(in: rect)
        }
        let hidden = workspace.hiddenPlacements(in: rect, gap: Self.gap, stacked: false)
        let shownOrder = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($1.id, $0) })
        let frames = Dictionary(uniqueKeysWithValues: (shown + hidden).map { ($0.id, $0.frame) })

        return ZStack(alignment: .topLeading) {
            theme.swiftUIBackground.zIndex(0)
            // One ForEach over all blocks keeps each block's view identity across tab switches and maximise/minimise,
            // so terminals stay attached at full size and files views keep their folder instead of being torn down.
            ForEach(workspace.blocks) { block in
                if let frame = frames[block.id] {
                    let order = shownOrder[block.id]
                    let isHidden = order == nil
                    blockView(block, size: rect.size, tiled: tiled, hidden: isHidden || !isCanvasVisible)
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                        .offset(x: frame.minX, y: frame.minY)
                        .opacity(isHidden ? 0 : 1)
                        .allowsHitTesting(!isHidden)
                        .accessibilityHidden(isHidden)
                        .zIndex(order.map { Double($0 + 1) } ?? -1)
                }
            }
            if workspace.mode == .tiled && workspace.maximised == nil {
                ForEach(tiled.dividers, id: \.path) { divider in classicDividerHandle(divider) }
                    .zIndex(Double(shown.count) + 2)
            }
            if let docking, let target = docking.target, target.id != docking.id, let frame = tiled.frame(of: target.id) {
                dockHint(frame, target.edge).zIndex(Double(shown.count) + 3)
            }
        }
    }

    // MARK: divider handles & resize HUD

    private func structuredDividerHandle(_ divider: StructuredDivider) -> some View {
        let isVerticalLine = divider.axis == .horizontal
        let isActive = activeDividerID == divider.id
        let hitWidth: CGFloat = isVerticalLine ? 28 : min(max(divider.frame.width * 0.48, 84), 144)
        let hitHeight: CGFloat = isVerticalLine ? min(max(divider.frame.height * 0.55, 64), 120) : 28
        let pillWidth: CGFloat = isVerticalLine ? (isActive ? 5.5 : 4) : (isActive ? 56 : 44)
        let pillHeight: CGFloat = isVerticalLine ? (isActive ? 56 : 44) : (isActive ? 5.5 : 4)
        let pillColor: Color = isActive
            ? theme.swiftUIAccent
            : (syncDividers ? theme.swiftUIAccent.opacity(0.68) : theme.swiftUIForeground.opacity(0.48))

        return ZStack {
            Capsule()
                .fill(pillColor)
                .frame(width: pillWidth, height: pillHeight)
                .animation(.easeOut(duration: 0.12), value: isActive)
            DividerPanCatcher(
                axis: divider.axis,
                onBegin: {
                    dividerStartSizing = workspace.tiledSizing
                    activeDividerID = divider.id
                    activeDividerMetric = metricLabel(for: divider)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                },
                onChange: { translation in
                    guard let start = dividerStartSizing else { return }
                    let synced = syncDividers
                    model.update(save: false) {
                        $0.applyDividerDrag(divider, translation: translation, from: start, synced: synced)
                    }
                    activeDividerMetric = metricLabel(for: divider)
                },
                onEnd: {
                    dividerStartSizing = nil
                    activeDividerID = nil
                    activeDividerMetric = nil
                    model.persist()
                },
                onDoubleTap: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.easeOut(duration: 0.2)) {
                        model.update { $0.resetTiledSizing() }
                    }
                }
            )
        }
        .frame(width: hitWidth, height: hitHeight)
        .position(x: divider.frame.midX, y: divider.frame.midY)
        .accessibilityElement()
        .accessibilityLabel("Divider")
        .accessibilityIdentifier("workspace-divider")
    }

    private func metricLabel(for divider: StructuredDivider) -> String {
        switch divider.role {
        case .rowBoundary(let index, let count):
            let units = workspace.tiledSizing.normalizedRowUnits(count: count)
            let h = Int(round(divider.baseSlotHeight * CGFloat(units[min(index, max(0, count - 1))])))
            return "\(h)pt"
        case .gridColumn(let rowIndex, let count):
            let ratios = workspace.tiledSizing.normalizedColumnRatios(count: count)
            let pct = Int(round(ratios[min(rowIndex, max(0, count - 1))] * 100))
            return "\(pct)% / \(100 - pct)%"
        case .mainColumn:
            let pct = Int(round(workspace.tiledSizing.mainColumnRatio * 100))
            return "\(pct)% / \(100 - pct)%"
        }
    }

    @ViewBuilder
    private var dividerResizeHUD: some View {
        if activeDividerID != nil {
            HStack(spacing: 6) {
                Image(systemName: syncDividers ? "link" : "arrow.up.and.down")
                    .font(.system(size: 11, weight: .semibold))
                Text(syncDividers ? "Sync all borders" : "Resize single border")
                    .font(.system(size: 11.5, weight: .semibold))
                if let metric = activeDividerMetric {
                    Text(verbatim: "· \(metric)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .opacity(0.85)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(theme.swiftUIAccent.opacity(0.94), in: Capsule())
            .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
            .padding(.top, 8)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
    }

    private func classicDividerHandle(_ divider: TiledLayout.Divider) -> some View {
        let horizontal = divider.axis == .horizontal
        let hitWidth: CGFloat = horizontal ? 22 : min(divider.frame.width, 76)
        let hitHeight: CGFloat = horizontal ? min(divider.frame.height, 76) : 22
        return ZStack {
            Color.white.opacity(0.001)
            Capsule().fill(theme.swiftUIAccent.opacity(0.65))
                .frame(width: horizontal ? 4 : 40, height: horizontal ? 40 : 4)
        }
        .frame(width: hitWidth, height: hitHeight)
        .contentShape(Rectangle())
        .position(x: divider.frame.midX, y: divider.frame.midY)
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in model.update(save: false) { $0.setRatio(divider.ratio(at: value.location), at: divider.path) } }
            .onEnded { _ in model.persist() })
        .accessibilityElement()
        .accessibilityLabel("Divider")
        .accessibilityIdentifier("workspace-divider")
    }

    private func dismissKeyboard() {
        NotificationCenter.default.post(name: .vibeDismissTerminalKeyboard, object: nil)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { window.endEditing(true) }
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: swipe navigation (center left/right switches tabs; left-edge swipe right exits canvas)

    private func triggerTabSwipe(delta: Int) {
        let now = Date()
        guard now.timeIntervalSince(lastSwipeActionAt) > 0.25 else { return }
        if withAnimation(.easeOut(duration: 0.18), { model.selectAdjacentBlock(offset: delta) }) {
            lastSwipeActionAt = now
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func triggerEdgeExit() {
        let now = Date()
        guard now.timeIntervalSince(lastSwipeActionAt) > 0.3 else { return }
        lastSwipeActionAt = now
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismissKeyboard()
        app.closeCanvas()
    }

    /// Center horizontal swipe in Tabs mode switches adjacent blocks (disabled on Remote Desktop so touchpad drags stay intact).
    /// Requires a clearly horizontal gesture (`abs(dx) >= 76`, `abs(dy) <= 36`, `abs(dx) > abs(dy) * 2.6`) so vertical
    /// thumb-arc scrolling inside `IOSConversationView` or `TerminalHost` never misfires a tab switch.
    private var canvasSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 32, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if value.startLocation.x <= 24 && dx > 56 && abs(dx) > abs(dy) * 1.4 {
                    triggerEdgeExit()
                    return
                }
                guard abs(dy) <= 36, abs(dx) > abs(dy) * 2.6 else { return }
                guard workspace.mode == .tabs, activeBlock?.kind.isDesktop != true else { return }
                if dx <= -76 {
                    triggerTabSwipe(delta: 1)
                } else if dx >= 76 {
                    triggerTabSwipe(delta: -1)
                }
            }
    }

    /// Thin leading bezel strip so swiping right from the left edge reliably exits Canvas from ANY block (including Remote Desktop).
    private var leftEdgeExitStrip: some View {
        Color.white.opacity(0.001)
            .frame(width: 22)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if dx > 0 && abs(dx) > abs(dy) {
                            edgeBackProgress = min(max(dx / 80, 0), 1)
                        } else {
                            edgeBackProgress = 0
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        let predicted = value.predictedEndTranslation.width
                        withAnimation(.easeOut(duration: 0.18)) { edgeBackProgress = 0 }
                        if (dx > 52 || predicted > 110) && abs(dx) > abs(dy) * 1.15 {
                            triggerEdgeExit()
                        }
                    }
            )
            .zIndex(999)
    }

    // MARK: integrated top chrome

    /// Row 1: `<` back button + horizontal scrollable tabs (with crisp accent bottom indicator) + `+` add menu.
    private var integratedTopBar: some View {
        let activeID = workspace.activeTabID
        return HStack(spacing: 0) {
            Button {
                dismissKeyboard()
                app.closeCanvas()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            .accessibilityIdentifier("canvas-back")

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(workspace.blocks) { block in
                            let selected = block.id == activeID
                            let blockSession = model.session(for: block)
                            Button {
                                model.update {
                                    if $0.window(block.id)?.minimised == true { $0.restore(block.id) }
                                    else { $0.focus(block.id) }
                                    if let max = $0.maximised, max != block.id { $0.toggleMaximised(block.id) }
                                }
                                if workspace.activeTiledArrangement != nil {
                                    scrollTargetID = block.id
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    dockIcon(block)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: dockTitle(block))
                                            .font(.system(size: model.isMultiComputer ? 12 : 13, weight: selected ? .semibold : .regular))
                                            .foregroundStyle(selected ? theme.swiftUIForeground : theme.swiftUIMuted)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        if model.isMultiComputer && !block.kind.isNote, let name = blockSession?.profile.name {
                                            HStack(spacing: 3) {
                                                Circle()
                                                    .fill(sessionDotColor(blockSession))
                                                    .frame(width: 5, height: 5)
                                                Text(verbatim: name)
                                                    .font(.system(size: 9.5))
                                                    .foregroundStyle(theme.swiftUIMuted)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .frame(width: 112, height: 40)
                                .background(selected ? theme.swiftUISurfaceElevated : Color.clear, in: Rectangle())
                                .overlay(alignment: .bottom) {
                                    if selected {
                                        theme.swiftUIAccent.frame(height: 2)
                                    }
                                }
                                .clipped()
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .opacity(draggingTabID == block.id ? 0.45 : 1)
                            .onDrag {
                                draggingTabID = block.id
                                return NSItemProvider(object: block.id.uuidString as NSString)
                            }
                            .onDrop(of: [.plainText], delegate: CanvasTabReorderDropDelegate(
                                targetID: block.id,
                                draggingID: $draggingTabID,
                                onReorder: { dragged, target in
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        model.reorderBlock(dragged, before: target)
                                    }
                                }
                            ))
                            .contextMenu {
                                if case .terminal = block.kind, let bs = blockSession, let tid = model.pane(for: block.id)?.terminalID {
                                    Button {
                                        renameSessionText = dockTitle(block)
                                        renamingSession = (bs, tid)
                                    } label: {
                                        Label("Rename session", systemImage: "pencil")
                                    }
                                }
                                if app.profiles.count > 1 && !block.kind.isNote {
                                    Menu {
                                        let currentID = model.effectiveComputerID(for: block)
                                        ForEach(app.profiles) { profile in
                                            let stored = model.storedComputerID(for: profile.id)
                                            let blocked = block.kind.isDesktop && profile.id != currentID && workspace.hasDesktop(on: stored)
                                            Button {
                                                _ = model.switchComputer(of: block.id, to: profile.id)
                                            } label: {
                                                if profile.id == currentID { Label(profile.name, systemImage: "checkmark") }
                                                else { Label(profile.name, systemImage: "desktopcomputer") }
                                            }
                                            .disabled(blocked)
                                        }
                                    } label: {
                                        Label("Switch computer", systemImage: "desktopcomputer")
                                    }
                                }
                                if workspace.blocks.count > 1 {
                                    Button { model.remove(block.id) } label: {
                                        Label("Remove from workspace", systemImage: "minus.rectangle")
                                    }
                                }
                                if case .terminal = block.kind, let bs = blockSession, let tid = model.pane(for: block.id)?.terminalID {
                                    Divider()
                                    Button(role: .destructive) {
                                        Task { await bs.destroyTerminal(tid) }
                                    } label: {
                                        Label("Delete session", systemImage: "trash")
                                    }
                                }
                            }
                            .id(block.id)
                            .accessibilityIdentifier("workspace-tab")
                        }
                    }
                }
                .onAppear {
                    if let id = activeID {
                        Task { @MainActor in
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
                .onChange(of: activeID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
                }
                .onChange(of: workspace.blocks.map(\.id)) { _, _ in
                    if let id = workspace.activeTabID {
                        Task { @MainActor in
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
                .onChange(of: workspace.mode) { _, _ in
                    if let id = workspace.activeTabID {
                        Task { @MainActor in
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            }
            .accessibilityIdentifier("workspace-tab-bar")

            addMenu
                .frame(width: 42, height: 40)
        }
        .background(theme.swiftUISurface.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private func sessionDotColor(_ hostSession: HostSession?) -> Color {
        CalmStatusColor.color(for: hostSession, theme: theme)
    }

    /// Row 2: slim status & quick action sub-bar (calm status dot + optional computer/folder switcher + active block title +
    /// divider sync toggle in tiled modes + sync + layout + files + desktop + smooth progress track while reconnecting).
    private var subStatusBar: some View {
        let isWaitingConnection = activeSession.phase == .connecting || activeSession.isReconnecting || activeSession.isRetrying
        // The running badge can make the controls wider than the window. Only the toolbar should scroll.
        return GeometryReader { viewport in
            ScrollView(.horizontal) {
                statusBarControls(isWaitingConnection: isWaitingConnection)
                    .padding(.horizontal, 12)
                    .frame(minWidth: viewport.size.width, minHeight: 32)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .frame(height: 32)
        .background(theme.swiftUIBackground)
        .overlay(alignment: .bottom) {
            if isWaitingConnection {
                CalmProgressTrack(height: 2.5, accent: theme.swiftUIAccent)
            } else {
                theme.swiftUIBorder.frame(height: 0.5)
            }
        }
    }

    private func statusBarControls(isWaitingConnection: Bool) -> some View {
        let currentSession = activeSession
        let targetComputerID = activeBlock.map { model.effectiveComputerID(for: $0) } ?? model.computer
        let primaryWorkspaces = session.workspaces.isEmpty ? session.cachedWorkspaces : session.workspaces
        let showFolderPicker = targetComputerID == model.computer && !primaryWorkspaces.isEmpty

        return HStack(spacing: 6) {
            Circle()
                .fill(sessionDotColor(currentSession))
                .frame(width: 7, height: 7)

            if app.profiles.count > 1 {
                Button {
                    dismissKeyboard()
                    var sections: [VibeMenuSection] = [
                        VibeMenuSection(
                            id: "switch-computer",
                            title: String(appLocalized: "Switch computer"),
                            items: app.profiles.map { profile in
                                VibeMenuItem(
                                    id: "comp-\(profile.id.uuidString)",
                                    title: profile.name,
                                    symbol: "desktopcomputer",
                                    isSelected: profile.id == model.computer,
                                    action: { app.open(profile, connect: true) }
                                )
                            }
                        )
                    ]
                    if let block = activeBlock, !block.kind.isNote {
                        sections.append(VibeMenuSection(
                            id: "move-block",
                            title: String(appLocalized: "Move block to"),
                            items: app.profiles.map { profile in
                                let stored = model.storedComputerID(for: profile.id)
                                let blocked = block.kind.isDesktop && profile.id != targetComputerID && workspace.hasDesktop(on: stored)
                                return VibeMenuItem(
                                    id: "move-\(profile.id.uuidString)",
                                    title: profile.name,
                                    symbol: "rectangle.portrait.and.arrow.right",
                                    isSelected: profile.id == targetComputerID,
                                    isDisabled: blocked,
                                    action: { _ = model.switchComputer(of: block.id, to: profile.id) }
                                )
                            }
                        ))
                    }
                    activeMenuSheet = VibeMenuSpec(
                        title: String(appLocalized: "Switch computer"),
                        subtitle: currentSession.profile.name,
                        symbol: "desktopcomputer",
                        accessibilityID: "computer-picker-sheet",
                        sections: sections
                    )
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: currentSession.profile.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIForeground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(theme.swiftUISurfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("active-computer-picker")
            }

            if showFolderPicker {
                folderScopeMenu(workspaces: primaryWorkspaces)
            }

            if isWaitingConnection {
                Text("Reconnecting…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.swiftUIAccent)
                    .lineLimit(1)
            } else if let block = activeBlock, case .terminal = block.kind,
                      let pane = model.pane(for: block.id),
                      let agentStatus = currentSession.agentStatus(for: pane.terminalID) {
                AgentStatusBadge(state: agentStatus.state, compact: true)
            }

            Spacer(minLength: 4)

            // 1-tap Chat (GUI) / Terminal (CLI) mode switcher for the active terminal window (matching Desktop Workbench)
            if workspace.mode == .tabs, let block = activeBlock, case .terminal = block.kind {
                let currentMode = model.displayMode(for: block.id)
                HStack(spacing: 1.5) {
                    Button {
                        dismissKeyboard()
                        model.setDisplayMode(.gui, for: block.id)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Chat")
                                .font(.system(size: 10.5, weight: currentMode == .gui ? .semibold : .medium))
                        }
                        .foregroundStyle(currentMode == .gui ? theme.swiftUIForeground : theme.swiftUIMuted)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(currentMode == .gui ? theme.swiftUIForeground.opacity(0.14) : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("canvas-mode-gui")

                    Button {
                        dismissKeyboard()
                        model.setDisplayMode(.cli, for: block.id)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "terminal")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Terminal")
                                .font(.system(size: 10.5, weight: currentMode == .cli ? .semibold : .medium))
                        }
                        .foregroundStyle(currentMode == .cli ? theme.swiftUIForeground : theme.swiftUIMuted)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(currentMode == .cli ? theme.swiftUIForeground.opacity(0.14) : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("canvas-mode-cli")
                }
                .padding(2)
                .background(theme.swiftUISurfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.75))
                .accessibilityIdentifier("canvas-mode-switcher")

                if let terminalID = model.pane(for: block.id)?.terminalID {
                    Button {
                        dismissKeyboard()
                        app.showOnComputer(currentSession, terminalID: terminalID)
                    } label: {
                        Image(systemName: "display")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                            .frame(width: 26, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show on computer")
                    .accessibilityIdentifier("canvas-show-on-computer")
                }
            }

            if workspace.activeTiledArrangement != nil {
                Button {
                    syncDividers.toggle()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: syncDividers ? "link" : "arrow.up.and.down")
                            .font(.system(size: 10, weight: .semibold))
                        Text(syncDividers ? "Sync" : "Single")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(syncDividers ? theme.swiftUIAccent : theme.swiftUIMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(
                        (syncDividers ? theme.swiftUIAccent.opacity(0.14) : theme.swiftUISurfaceElevated),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            syncDividers ? theme.swiftUIAccent.opacity(0.45) : theme.swiftUIBorder,
                            lineWidth: 0.8
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(syncDividers ? "Sync all borders" : "Resize single border")
                .accessibilityIdentifier("divider-sync-toggle")
            } else if workspace.mode == .windows && workspace.maximised == nil && workspace.blocks.count > 1 {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeOut(duration: 0.22)) {
                        model.update { $0.spreadWindows() }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Spread")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(theme.swiftUIAccent.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.swiftUIAccent.opacity(0.45), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Spread windows")
                .accessibilityIdentifier("windows-spread-button")
            }

            if workspace.mode == .tabs, let block = activeBlock, case .terminal = block.kind, let pane = model.pane(for: block.id) {
                TerminalMenu(
                    model: model,
                    session: currentSession,
                    pane: pane,
                    onNewTerminal: { presentNewTerminalSheet(on: currentSession.profile.id, replacePane: pane) },
                    onShowTranscript: { presentTranscript(session: currentSession, pane: pane) },
                    onShowQuota: {
                        dismissKeyboard()
                        quotaTarget = QuotaSheetTarget(session: currentSession)
                    }
                )
            }

            if workspace.mode == .tabs, let block = activeBlock, workspace.blocks.count > 1 {
                Button { model.remove(block.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove from workspace")
                .accessibilityIdentifier("block-close")
            }

            syncStatusMenu

            layoutMenu

            Button { presentGitSheet(for: targetComputerID) } label: {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    .frame(width: 26, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Source control")
            .accessibilityIdentifier("subbar-git")

            Button { model.openFiles(path: nil, on: targetComputerID) } label: {
                Image(systemName: "folder")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Files")
            .accessibilityIdentifier("subbar-files")

            Button {
                let stored = model.storedComputerID(for: targetComputerID)
                if let existing = workspace.blocks.first(where: { $0.kind.isDesktop && $0.computerID == stored }) {
                    model.update { $0.focus(existing.id) }
                } else {
                    model.add(.desktop, on: targetComputerID)
                }
            } label: {
                Image(systemName: "display")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remote desktop")
            .accessibilityIdentifier("subbar-desktop")
        }
    }

    private func folderScopeMenu(workspaces: [TerminalSession.HostWorkspace]) -> some View {
        let labelText = model.activeFolderName ?? String(appLocalized: "All folders")
        let knownIDs = Set(workspaces.map(\.id))
        let hasOtherTerminals = session.terminals.contains { t in
            guard let wsId = t.workspaceId else { return true }
            return !knownIDs.contains(wsId)
        }
        return Button {
            dismissKeyboard()
            var items: [VibeMenuItem] = workspaces.map { ws in
                VibeMenuItem(
                    id: "ws-\(ws.id)",
                    title: ws.name,
                    subtitle: ws.path,
                    symbol: "folder",
                    isSelected: model.folderScope == .folder(id: ws.id),
                    action: { model.setFolderScope(.folder(id: ws.id)) }
                )
            }
            if hasOtherTerminals || model.folderScope == .folder(id: nil) {
                items.append(VibeMenuItem(
                    id: "ws-other",
                    title: String(appLocalized: "Other terminals"),
                    symbol: "terminal",
                    isSelected: model.folderScope == .folder(id: nil),
                    action: { model.setFolderScope(.folder(id: nil)) }
                ))
            }
            activeMenuSheet = VibeMenuSpec(
                title: String(appLocalized: "Workspace folder"),
                subtitle: session.profile.name,
                symbol: "folder",
                accessibilityID: "folder-scope-sheet",
                sections: [VibeMenuSection(items: items)]
            )
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "folder")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                Text(verbatim: labelText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .foregroundStyle(theme.swiftUIForeground)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(theme.swiftUISurfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Workspace folder")
        .accessibilityIdentifier("active-folder-picker")
    }

    private var syncStatusMenu: some View {
        let isSyncing = model.syncStatus == .syncing || app.cloudSyncStatus == .syncing
        let hasError: Bool = {
            if case .error = model.syncStatus { return true }
            if case .error = app.cloudSyncStatus { return true }
            return false
        }()
        let isSynced: Bool = {
            if case .synced = model.syncStatus { return true }
            if case .synced = app.cloudSyncStatus { return true }
            return false
        }()
        let icon: String = if isSyncing {
            "arrow.triangle.2.circlepath"
        } else if hasError {
            "exclamationmark.icloud"
        } else if isSynced {
            "checkmark.icloud"
        } else {
            "icloud.slash"
        }
        let tint: Color = if isSyncing {
            theme.swiftUIAccent
        } else if hasError {
            .orange
        } else if isSynced {
            .green
        } else {
            theme.swiftUIMuted
        }

        return Button {
            dismissKeyboard()
            let hostLine: String = switch model.syncStatus {
            case .synced(let rev): String(appLocalized: "Synced with \(session.profile.name) (rev #\(rev))")
            case .syncing: String(appLocalized: "Syncing workspace…")
            case .localOnly: String(appLocalized: "Saved locally (offline or host sync unavailable)")
            case .error(let msg): String(appLocalized: "Sync issue: \(msg)")
            }
            var cloudLines: [String] = []
            if app.isCloudSyncEnabled {
                switch app.cloudSyncStatus {
                case .synced(let rev, _):
                    cloudLines.append(rev > 0
                        ? String(appLocalized: "Encrypted cloud vault synced (rev #\(rev))")
                        : String(appLocalized: "Encrypted cloud vault ready"))
                case .syncing:
                    cloudLines.append(String(appLocalized: "Syncing encrypted cloud vault…"))
                case .idle, .disabled:
                    cloudLines.append(String(appLocalized: "Encrypted cloud vault ready"))
                case .error(let msg):
                    cloudLines.append(String(appLocalized: "Cloud sync issue: \(msg)"))
                }
            } else {
                cloudLines.append(String(appLocalized: "Cloud Sync off — enable in Settings"))
                if model.isMultiComputer {
                    cloudLines.append(String(appLocalized: "Blocks on other computers remain local until Cloud Sync is enabled."))
                }
            }
            activeMenuSheet = VibeMenuSpec(
                title: String(appLocalized: "Workspace sync"),
                subtitle: session.profile.name,
                symbol: icon,
                accessibilityID: "workspace-sync-sheet",
                sections: [
                    VibeMenuSection(id: "host-sync", title: String(appLocalized: "Host sync"), infoLines: [hostLine]),
                    VibeMenuSection(id: "cloud-sync", title: String(appLocalized: "Cloud Sync"), infoLines: cloudLines),
                    VibeMenuSection(id: "sync-actions", items: [
                        VibeMenuItem(
                            id: "sync-now",
                            title: String(appLocalized: "Sync now"),
                            symbol: "arrow.triangle.2.circlepath",
                            isDisabled: session.phase != .connected && !app.isCloudSyncEnabled,
                            action: {
                                Task {
                                    if session.phase == .connected { await model.syncNow() }
                                    if app.isCloudSyncEnabled { await app.syncCloudNow() }
                                }
                            }
                        )
                    ])
                ]
            )
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Workspace sync")
        .accessibilityIdentifier("workspace-sync-button")
    }

    private func blockView(_ block: Block, size: CGSize, tiled: TiledLayout, hidden: Bool,
                           disableHeaderDrag: Bool = false,
                           allowTerminalScrollHandoff: Bool = false) -> some View {
        let showingCommandBar = activeCommandBarTarget != nil
        let effectiveHidden = hidden || !isCanvasVisible
        let isFocusedBlock: Bool = {
            guard isCanvasVisible else { return false }
            if workspace.mode == .tabs {
                return workspace.activeTabID == block.id || workspace.focused == block.id
            }
            return workspace.focused == block.id
        }()
        return BlockView(block: block, model: model, focused: isFocusedBlock, maximised: workspace.maximised == block.id,
                         mode: workspace.mode, hidden: effectiveHidden, hasCommandBar: showingCommandBar,
                         commandBarHeight: showingCommandBar ? commandBarHeight : 0,
                         disableHeaderDrag: disableHeaderDrag,
                         allowTerminalScrollHandoff: allowTerminalScrollHandoff,
                         onDrag: { value in titleDragged(block.id, value, size: size, tiled: tiled) },
                         onDragEnd: { value in titleDropped(block.id, value) },
                         onResize: { value in cornerDragged(block.id, value, size: size) },
                         onResizeEnd: { _ in dragStart = nil; model.persist() },
                         onNewTerminal: { hostSession, pane in
                             presentNewTerminalSheet(on: hostSession.profile.id, replacePane: pane)
                         },
                         onShowTranscript: { hostSession, pane in
                             presentTranscript(session: hostSession, pane: pane)
                         })
    }

    // MARK: fingers

    private func titleDragged(_ id: UUID, _ value: DragGesture.Value, size: CGSize, tiled: TiledLayout) {
        guard workspace.maximised == nil else { return }
        switch workspace.mode {
        case .tabs:
            return
        case .tiled:
            docking = Docking(id: id, target: tiled.dropTarget(at: value.location))
        case .windows:
            guard size.width > 0, size.height > 0, let frame = dragStart ?? workspace.window(id)?.frame else { return }
            if dragStart == nil {
                dragStart = frame
                model.update(save: false) { $0.focus(id) }
            }
            let origin = CGPoint(x: frame.minX + value.translation.width / size.width, y: frame.minY + value.translation.height / size.height)
            model.update(save: false) { $0.moveWindow(id, to: origin) }
        }
    }

    private func titleDropped(_ id: UUID, _ value: DragGesture.Value) {
        defer { docking = nil; dragStart = nil }
        guard workspace.maximised == nil else { return }
        switch workspace.mode {
        case .tabs:
            return
        case .tiled:
            guard let target = docking?.target, target.id != id else { return }
            model.update { $0.dock(id, onto: target.id, edge: target.edge) }
        case .windows:
            model.persist()
        }
    }

    private func cornerDragged(_ id: UUID, _ value: DragGesture.Value, size: CGSize) {
        guard size.width > 0, size.height > 0, let frame = dragStart ?? workspace.window(id)?.frame else { return }
        if dragStart == nil {
            dragStart = frame
            model.update(save: false) { $0.focus(id) }
        }
        let target = CGSize(width: frame.width + value.translation.width / size.width, height: frame.height + value.translation.height / size.height)
        let minimum = CGSize(width: Self.minWindow.width / size.width, height: Self.minWindow.height / size.height)
        model.update(save: false) { $0.resizeWindow(id, to: target, minimum: minimum) }
    }

    private func dockHint(_ frame: CGRect, _ edge: DockEdge) -> some View {
        let half: CGRect = switch edge {
        case .leading: CGRect(x: frame.minX, y: frame.minY, width: frame.width / 2, height: frame.height)
        case .trailing: CGRect(x: frame.midX, y: frame.minY, width: frame.width / 2, height: frame.height)
        case .top: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height / 2)
        case .bottom: CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: frame.height / 2)
        }
        return RoundedRectangle(cornerRadius: 8)
            .fill(Color.accentColor.opacity(0.3))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2))
            .frame(width: half.width, height: half.height)
            .offset(x: half.minX, y: half.minY)
            .allowsHitTesting(false)
    }

    // MARK: chrome

    private var minimisedDock: some View {
        let ids = workspace.minimisedIDs
        return Group {
            if !ids.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ids, id: \.self) { id in
                            if let block = workspace.block(id) {
                                Button { model.update { $0.restore(id) } } label: {
                                    HStack(spacing: 6) {
                                        dockIcon(block)
                                        Text(verbatim: dockTitle(block))
                                    }
                                    .font(.footnote.weight(.medium)).lineLimit(1)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(.thinMaterial, in: Capsule())
                                }
                                .accessibilityIdentifier("dock-item")
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder
    private func dockIcon(_ block: Block) -> some View {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let blockSession = model.session(for: block)
            let summary = blockSession?.summary(for: pane?.terminalID)
            let status = blockSession?.agentStatus(for: pane?.terminalID)
            let raw = pane?.title ?? summary?.name
            let tabKinds = AgentKind.resolveAll(agentsUsed: summary?.agentsUsed, agent: summary?.agent ?? status?.tool, title: raw)
            ZStack(alignment: .bottomTrailing) {
                StackedAgentIconsView(kinds: tabKinds.isEmpty ? [AgentKind.from(agent: summary?.agent ?? status?.tool, title: raw)] : tabKinds, size: 14, maxVisible: 3)
                AgentStatusDot(state: status?.state, size: 5.5, hideWhenIdle: true)
                    .offset(x: 2, y: 2)
            }
        case .files, .desktop, .port, .note:
            Image(systemName: BlockView.symbol(for: block.kind))
                .font(.system(size: 13))
        }
    }

    private func dockTitle(_ block: Block) -> String {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let summary = model.session(for: block)?.summary(for: pane?.terminalID)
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

    private var addMenu: some View {
        let targetID = activeBlock.map { model.effectiveComputerID(for: $0) } ?? model.computer
        let storedTarget = model.storedComputerID(for: targetID)
        let targetName = model.session(forComputer: targetID)?.profile.name ?? session.profile.name
        let others = app.profiles.filter { $0.id != targetID }
        return Button {
            dismissKeyboard()
            var sections: [VibeMenuSection] = [
                VibeMenuSection(
                    id: "add-primary",
                    title: others.isEmpty ? nil : targetName,
                    items: [
                        VibeMenuItem(
                            id: "add-terminal",
                            title: String(appLocalized: "Terminal"),
                            symbol: "terminal",
                            isDisabled: !workspace.canAdd(.terminal(sessionID: nil), on: storedTarget),
                            deferAction: true,
                            accessibilityID: "add-terminal",
                            action: { presentNewTerminalSheet(on: targetID) }
                        ),
                        VibeMenuItem(
                            id: "add-files",
                            title: String(appLocalized: "Files"),
                            symbol: "folder",
                            isDisabled: !workspace.canAdd(.files(path: nil), on: storedTarget),
                            accessibilityID: "add-files",
                            action: { model.add(.files(path: nil), on: targetID) }
                        ),
                        VibeMenuItem(
                            id: "add-desktop",
                            title: String(appLocalized: "Remote desktop"),
                            symbol: "display",
                            isDisabled: !workspace.canAdd(.desktop, on: storedTarget),
                            accessibilityID: "add-desktop",
                            action: { model.add(.desktop, on: targetID) }
                        ),
                        VibeMenuItem(
                            id: "add-port",
                            title: String(appLocalized: "Port page"),
                            symbol: "network",
                            isDisabled: !workspace.canAdd(.port(number: nil, path: nil), on: storedTarget),
                            accessibilityID: "add-port",
                            action: { model.openPort(on: targetID) }
                        ),
                        VibeMenuItem(
                            id: "add-note",
                            title: String(appLocalized: "Note"),
                            symbol: "note.text",
                            isDisabled: !workspace.canAdd(.note(title: "", text: "")),
                            accessibilityID: "add-note",
                            action: { model.addNote() }
                        ),
                    ]
                )
            ]
            for other in others {
                let otherStored = model.storedComputerID(for: other.id)
                sections.append(VibeMenuSection(
                    id: "add-other-\(other.id.uuidString)",
                    title: other.name,
                    items: [
                        VibeMenuItem(
                            id: "add-term-\(other.id.uuidString)",
                            title: String(appLocalized: "Terminal"),
                            symbol: "terminal",
                            isDisabled: !workspace.canAdd(.terminal(sessionID: nil), on: otherStored),
                            deferAction: true,
                            action: { presentNewTerminalSheet(on: other.id) }
                        ),
                        VibeMenuItem(
                            id: "add-files-\(other.id.uuidString)",
                            title: String(appLocalized: "Files"),
                            symbol: "folder",
                            isDisabled: !workspace.canAdd(.files(path: nil), on: otherStored),
                            action: { model.add(.files(path: nil), on: other.id) }
                        ),
                        VibeMenuItem(
                            id: "add-desk-\(other.id.uuidString)",
                            title: String(appLocalized: "Remote desktop"),
                            symbol: "display",
                            isDisabled: !workspace.canAdd(.desktop, on: otherStored),
                            action: { model.add(.desktop, on: other.id) }
                        ),
                        VibeMenuItem(
                            id: "add-port-\(other.id.uuidString)",
                            title: String(appLocalized: "Port page"),
                            symbol: "network",
                            isDisabled: !workspace.canAdd(.port(number: nil, path: nil), on: otherStored),
                            action: { model.openPort(on: other.id) }
                        ),
                    ]
                ))
            }
            activeMenuSheet = VibeMenuSpec(
                title: String(appLocalized: "Add block"),
                subtitle: targetName,
                symbol: "plus.rectangle.on.rectangle",
                accessibilityID: "workspace-add-sheet",
                sections: sections
            )
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add block")
        .accessibilityIdentifier("workspace-add")
    }

    /// Opens the custom themed layout switcher sheet (Tabs, Stacked, Main & Stack, Grid, Windows).
    private var layoutMenu: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showingLayoutPicker = true
        } label: {
            Image(systemName: layoutIcon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(showingLayoutPicker ? theme.swiftUIAccent : theme.swiftUIForeground.opacity(0.85))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Layout")
        .accessibilityIdentifier("workspace-layout")
    }

    private var layoutIcon: String {
        switch workspace.mode {
        case .tabs: "rectangle.topthird.inset.filled"
        case .tiled: "square.grid.2x2"
        case .windows: "macwindow.on.rectangle"
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Nothing open", systemImage: "square.dashed")
        } description: {
            Text("Add a terminal, the files or the remote desktop of this computer.")
        } actions: {
            Button { presentNewTerminalSheet(on: model.computer) } label: { Label("Terminal", systemImage: "terminal") }.buttonStyle(.borderedProminent)
            Button { model.add(.files(path: nil)) } label: { Label("Files", systemImage: "folder") }
            Button { model.add(.desktop) } label: { Label("Remote desktop", systemImage: "display") }
        }
    }
}

/// Native UIKit pan + double-tap receiver for structured tiled dividers.
/// Using a real `UIPanGestureRecognizer` inside a SwiftUI `ScrollView` guarantees that grabbing a border pill ALWAYS
/// takes priority over the enclosing `UIScrollView`'s pan gesture along the divider's resize axis while yielding
/// orthogonal swipes (e.g., vertical scrolling over a center column divider in Grid mode), and tracking delta in
/// window coordinates eliminates jitter while the divider moves under the user's finger.
private struct DividerPanCatcher: UIViewRepresentable {
    let axis: VibeWorkspace.Axis
    var onBegin: () -> Void
    var onChange: (CGSize) -> Void
    var onEnd: () -> Void
    var onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delegate = context.coordinator
        context.coordinator.panGesture = pan
        view.addGestureRecognizer(pan)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: DividerPanCatcher
        weak var panGesture: UIPanGestureRecognizer?
        private var startInWindow: CGPoint?

        init(parent: DividerPanCatcher) { self.parent = parent }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            switch parent.axis {
            case .horizontal:
                // Vertical column divider: only claim predominantly horizontal drags so vertical swipes scroll Grid/Stack cleanly.
                return abs(v.x) > abs(v.y) * 1.1
            case .vertical:
                // Horizontal row divider: only claim predominantly vertical drags.
                return abs(v.y) > abs(v.x) * 1.1
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Ensure enclosing ScrollView pan waits for our axis-locked divider pan to decide:
            // matching-axis drags ALWAYS resize the divider; orthogonal drags immediately fail and scroll smoothly.
            guard gestureRecognizer === panGesture else { return false }
            return otherGestureRecognizer is UIPanGestureRecognizer
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            let ref = recognizer.view?.window
            let current = recognizer.location(in: ref)
            switch recognizer.state {
            case .began:
                startInWindow = current
                parent.onBegin()
            case .changed:
                guard let start = startInWindow else { return }
                parent.onChange(CGSize(width: current.x - start.x, height: current.y - start.y))
            case .ended, .cancelled, .failed:
                startInWindow = nil
                parent.onEnd()
            default:
                break
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            parent.onDoubleTap()
        }
    }
}

/// Custom themed layout picker sheet matching 9Vibe's overall visual language (`NewTerminalSheet`, `DirectoryPickerSheet`,
/// `ThemeGalleryView`): crisp 2-column miniature wireframe cards for Tabs, Stacked, Main & Stack, Grid, and Windows, plus
/// contextual border-sync / reset / spread controls.
private struct LayoutPickerSheet: View {
    enum LayoutChoice: String, Identifiable {
        case tabs, stacked, mainAndStack, grid, windows
        var id: String { rawValue }
    }

    let workspace: Workspace
    @Binding var syncDividers: Bool
    let onSelectTabs: () -> Void
    let onSelectArrangement: (Workspace.Arrangement) -> Void
    let onSelectWindows: () -> Void
    let onSpreadWindows: () -> Void
    let onResetSizing: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private var activeArrangement: Workspace.Arrangement? { workspace.activeTiledArrangement }
    private var canSplit: Bool { workspace.blocks.count > 1 }

    private var selectedChoice: LayoutChoice {
        switch workspace.mode {
        case .tabs: return .tabs
        case .windows: return .windows
        case .tiled:
            switch activeArrangement {
            case .rows: return .stacked
            case .mainAndStack: return .mainAndStack
            case .grid: return .grid
            default: return .grid
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Sheet header (consistent with DirectoryPickerSheet & NewTerminalSheet)
            HStack(spacing: 8) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                Text("Canvas layout")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Text(verbatim: "\(workspace.blocks.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(theme.swiftUISurfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 30, height: 30)
                        .background(theme.swiftUISurfaceElevated, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("layout-picker-close")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(theme.swiftUISurface)
            .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 10) {
                        layoutCard(
                            choice: .tabs,
                            title: "Tabs",
                            subtitle: "Single full screen",
                            enabled: true,
                            action: onSelectTabs
                        )
                        layoutCard(
                            choice: .stacked,
                            title: "Stacked",
                            subtitle: "3 panes per screen",
                            enabled: canSplit,
                            action: { onSelectArrangement(.rows) }
                        )
                        layoutCard(
                            choice: .mainAndStack,
                            title: "Main & Stack",
                            subtitle: "Left main, right stack",
                            enabled: canSplit,
                            action: { onSelectArrangement(.mainAndStack) }
                        )
                        layoutCard(
                            choice: .grid,
                            title: "Grid",
                            subtitle: "2 columns, max 4 rows",
                            enabled: canSplit,
                            action: { onSelectArrangement(.grid) }
                        )
                        layoutCard(
                            choice: .windows,
                            title: "Windows",
                            subtitle: "Dispersed floating cards",
                            enabled: true,
                            action: onSelectWindows
                        )
                    }

                    if !canSplit {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.caption)
                                .foregroundStyle(theme.swiftUIMuted)
                            Text("Open 2 or more blocks to use split layouts.")
                                .font(.caption)
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                        .padding(.horizontal, 4)
                    }

                    if activeArrangement != nil {
                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                Image(systemName: syncDividers ? "link" : "arrow.up.and.down")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(syncDividers ? theme.swiftUIAccent : theme.swiftUIMuted)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Sync all borders")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(theme.swiftUIForeground)
                                    Text(syncDividers ? "Keep all windows equal height when dragging" : "Resize only the single border being dragged")
                                        .font(.caption2)
                                        .foregroundStyle(theme.swiftUIMuted)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 6)
                                Toggle("", isOn: $syncDividers)
                                    .labelsHidden()
                                    .tint(theme.swiftUIAccent)
                                    .accessibilityIdentifier("layout-sync-borders-toggle")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)

                            if !workspace.tiledSizing.isDefault {
                                theme.swiftUIBorder.frame(height: 0.5)
                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    onResetSizing()
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.counterclockwise")
                                            .font(.system(size: 13, weight: .semibold))
                                        Text("Reset proportions")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .foregroundStyle(theme.swiftUIAccent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Reset proportions")
                                .accessibilityIdentifier("layout-reset-proportions")
                            }
                        }
                        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                    }

                    if workspace.mode == .windows && canSplit {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onSpreadWindows()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "rectangle.3.group")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Spread windows")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(theme.swiftUIAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(theme.swiftUIAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.swiftUIAccent.opacity(0.4), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Spread windows")
                        .accessibilityIdentifier("layout-spread-windows")
                    }
                }
                .padding(16)
            }
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layout-picker-sheet")
    }

    private func layoutCard(choice: LayoutChoice, title: LocalizedStringKey, subtitle: LocalizedStringKey,
                            enabled: Bool, action: @escaping () -> Void) -> some View {
        let selected = selectedChoice == choice
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                wireframePreview(choice, selected: selected)
                    .frame(height: 46)
                    .frame(maxWidth: .infinity)
                    .padding(6)
                    .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? theme.swiftUIAccent.opacity(0.45) : theme.swiftUIBorder.opacity(0.75), lineWidth: 0.8))

                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(title)
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .foregroundStyle(theme.swiftUIForeground)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                    }
                }
            }
            .padding(10)
            .background(selected ? theme.swiftUIAccent.opacity(0.12) : theme.swiftUISurfaceElevated,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? theme.swiftUIAccent : theme.swiftUIBorder, lineWidth: selected ? 1.5 : 1)
            )
            .opacity(enabled ? 1 : 0.42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier("layout-option-\(choice.rawValue)")
    }

    @ViewBuilder
    private func wireframePreview(_ choice: LayoutChoice, selected: Bool) -> some View {
        let fill = selected ? theme.swiftUIAccent.opacity(0.24) : theme.swiftUISurfaceElevated
        let stroke = selected ? theme.swiftUIAccent.opacity(0.85) : theme.swiftUIBorder
        let accentBar = selected ? theme.swiftUIAccent : theme.swiftUIMuted.opacity(0.55)

        switch choice {
        case .tabs:
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(accentBar).frame(width: 24, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(stroke.opacity(0.55)).frame(width: 20, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(stroke.opacity(0.35)).frame(width: 20, height: 5)
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 4)
                    .fill(fill)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 0.9))
            }

        case .stacked:
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { idx in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(fill)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(stroke, lineWidth: 0.85))
                    if idx < 2 {
                        Capsule().fill(accentBar).frame(width: 18, height: 2)
                    }
                }
            }

        case .mainAndStack:
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(fill)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 0.9))
                Capsule().fill(accentBar).frame(width: 2, height: 18)
                VStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(fill)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(stroke, lineWidth: 0.85))
                    }
                }
            }

        case .grid:
            VStack(spacing: 4) {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(fill)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(stroke, lineWidth: 0.85))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(fill)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(stroke, lineWidth: 0.85))
                    }
                }
            }

        case .windows:
            GeometryReader { geo in
                let w = geo.size.width * 0.44
                let h = geo.size.height * 0.46
                ZStack(alignment: .topLeading) {
                    miniWindow(fill: fill, stroke: stroke, bar: accentBar)
                        .frame(width: w, height: h)
                        .offset(x: 2, y: 1)
                    miniWindow(fill: fill, stroke: stroke, bar: accentBar)
                        .frame(width: w, height: h)
                        .offset(x: geo.size.width - w - 2, y: 5)
                    miniWindow(fill: fill, stroke: stroke, bar: accentBar)
                        .frame(width: w, height: h)
                        .offset(x: geo.size.width * 0.27, y: geo.size.height - h - 1)
                }
            }
        }
    }

    private func miniWindow(fill: Color, stroke: Color, bar: Color) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Circle().fill(bar).frame(width: 3, height: 3)
                Spacer()
            }
            .padding(.horizontal, 3)
            .frame(height: 6)
            .background(stroke.opacity(0.35))
            Rectangle().fill(fill)
        }
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(stroke, lineWidth: 0.85))
    }
}

private struct CanvasTabReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let onReorder: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingID, dragged != targetID else { return }
        onReorder(dragged, targetID)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
