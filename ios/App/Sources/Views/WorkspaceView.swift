import SwiftUI
import UIKit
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

    var body: some View {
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

            if let block = activeBlock, case .terminal = block.kind,
               let blockSession = model.session(for: block), blockSession.phase == .connected,
               let pane = model.pane(for: block.id) {
                let cwd = blockSession.summary(for: pane.terminalID)?.cwd ?? blockSession.summary(for: pane.terminalID)?.workspacePath
                TerminalCommandBar(pane: pane, cwd: cwd)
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
        .onChange(of: workspace.activeTabID) { _, _ in dismissKeyboard() }
        .onAppear {
            if workspace.mode == .windows && workspace.windowsAreClustered {
                model.update { $0.spreadWindows() }
            }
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
                        hidden: false,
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
                                    hidden: false,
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
                    blockView(block, size: rect.size, tiled: tiled, hidden: isHidden)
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
        dismiss()
    }

    /// Center horizontal swipe in Tabs mode switches adjacent blocks (disabled on Remote Desktop so touchpad drags stay intact).
    private var canvasSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.4 else { return }
                if value.startLocation.x <= 24 && dx > 56 {
                    triggerEdgeExit()
                    return
                }
                guard workspace.mode == .tabs, activeBlock?.kind.isDesktop != true else { return }
                if dx < -56 {
                    triggerTabSwipe(delta: 1)
                } else if dx > 56 {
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
            Button { dismiss() } label: {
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
                                                    .fill(phaseDotColor(blockSession?.phase))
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
                .onChange(of: activeID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            .accessibilityIdentifier("workspace-tab-bar")

            addMenu
                .frame(width: 42, height: 40)
        }
        .background(theme.swiftUISurface.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private func phaseDotColor(_ phase: HostSession.Phase?) -> Color {
        switch phase {
        case .connected: .green
        case .connecting, .awaitingApproval: .orange
        case .failed: .red
        default: .gray
        }
    }

    /// Row 2: slim status & quick action sub-bar (live dot + optional computer switcher + active block title +
    /// divider sync toggle in tiled modes + sync + layout + files + desktop).
    private var subStatusBar: some View {
        let currentSession = activeSession
        let targetComputerID = activeBlock.map { model.effectiveComputerID(for: $0) } ?? model.computer
        return HStack(spacing: 6) {
            Circle()
                .fill(phaseDotColor(currentSession.phase))
                .frame(width: 7, height: 7)

            if app.profiles.count > 1 {
                Menu {
                    Section("Switch computer") {
                        ForEach(app.profiles) { profile in
                            Button {
                                app.open(profile)
                            } label: {
                                if profile.id == model.computer { Label(profile.name, systemImage: "checkmark") }
                                else { Label(profile.name, systemImage: "desktopcomputer") }
                            }
                        }
                    }
                    if let block = activeBlock, !block.kind.isNote {
                        Menu {
                            ForEach(app.profiles) { profile in
                                let stored = model.storedComputerID(for: profile.id)
                                let blocked = block.kind.isDesktop && profile.id != targetComputerID && workspace.hasDesktop(on: stored)
                                Button {
                                    _ = model.switchComputer(of: block.id, to: profile.id)
                                } label: {
                                    if profile.id == targetComputerID { Label(profile.name, systemImage: "checkmark") }
                                    else { Label(profile.name, systemImage: "rectangle.portrait.and.arrow.right") }
                                }
                                .disabled(blocked)
                            }
                        } label: {
                            Label("Move block to", systemImage: "arrow.left.arrow.right")
                        }
                    }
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
                .accessibilityIdentifier("active-computer-picker")
            }

            Text(verbatim: activeBlock.map(dockTitle) ?? currentSession.profile.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
                .lineLimit(1)

            Spacer(minLength: 4)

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
                TerminalMenu(model: model, session: currentSession, pane: pane)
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
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(theme.swiftUIBackground)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private var syncStatusMenu: some View {
        let icon: String
        let tint: Color
        switch model.syncStatus {
        case .synced:
            icon = "checkmark.icloud"
            tint = .green
        case .syncing:
            icon = "arrow.triangle.2.circlepath"
            tint = theme.swiftUIAccent
        case .localOnly:
            icon = "icloud.slash"
            tint = theme.swiftUIMuted
        case .error:
            icon = "exclamationmark.icloud"
            tint = .orange
        }
        return Menu {
            switch model.syncStatus {
            case .synced(let rev):
                Text("Synced with \(session.profile.name) (rev #\(rev))")
            case .syncing:
                Text("Syncing workspace…")
            case .localOnly:
                Text("Saved locally (offline or host sync unavailable)")
            case .error(let msg):
                Text("Sync issue: \(msg)")
            }
            if model.isMultiComputer {
                Text("Blocks on other computers remain local to this device.")
            }
            Divider()
            Button {
                Task { await model.syncNow() }
            } label: {
                Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(session.phase != .connected)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 28)
        }
        .accessibilityLabel("Workspace sync")
        .accessibilityIdentifier("workspace-sync-button")
    }

    private func blockView(_ block: Block, size: CGSize, tiled: TiledLayout, hidden: Bool,
                           disableHeaderDrag: Bool = false,
                           allowTerminalScrollHandoff: Bool = false) -> some View {
        let showingCommandBar: Bool = {
            if let active = activeBlock, case .terminal = active.kind,
               let bs = model.session(for: active), bs.phase == .connected,
               model.pane(for: active.id) != nil { return true }
            return false
        }()
        return BlockView(block: block, model: model, focused: workspace.focused == block.id, maximised: workspace.maximised == block.id,
                         mode: workspace.mode, hidden: hidden, hasCommandBar: showingCommandBar,
                         disableHeaderDrag: disableHeaderDrag,
                         allowTerminalScrollHandoff: allowTerminalScrollHandoff,
                         onDrag: { value in titleDragged(block.id, value, size: size, tiled: tiled) },
                         onDragEnd: { value in titleDropped(block.id, value) },
                         onResize: { value in cornerDragged(block.id, value, size: size) },
                         onResizeEnd: { _ in dragStart = nil; model.persist() })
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
            let summary = model.session(for: block)?.summary(for: pane?.terminalID)
            let raw = pane?.title ?? summary?.name
            AgentIconView(kind: AgentKind.from(agent: summary?.agent, title: raw), size: 14)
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
            let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name ?? String(localized: "Terminal")
            return AgentKind.cleanTitle(raw, kind: AgentKind.from(agent: summary?.agent, title: raw))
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

    private var addMenu: some View {
        let targetID = activeBlock.map { model.effectiveComputerID(for: $0) } ?? model.computer
        let storedTarget = model.storedComputerID(for: targetID)
        let others = app.profiles.filter { $0.id != targetID }
        return Menu {
            Button { model.add(.terminal(sessionID: nil), on: targetID) } label: { Label("Terminal", systemImage: "terminal") }
                .disabled(!workspace.canAdd(.terminal(sessionID: nil), on: storedTarget))
                .accessibilityIdentifier("add-terminal")
            Button { model.add(.files(path: nil), on: targetID) } label: { Label("Files", systemImage: "folder") }
                .disabled(!workspace.canAdd(.files(path: nil), on: storedTarget))
                .accessibilityIdentifier("add-files")
            Button { model.add(.desktop, on: targetID) } label: { Label("Remote desktop", systemImage: "display") }
                .disabled(!workspace.canAdd(.desktop, on: storedTarget))
                .accessibilityIdentifier("add-desktop")
            Button { model.openPort(on: targetID) } label: { Label("Port page", systemImage: "network") }
                .disabled(!workspace.canAdd(.port(number: nil, path: nil), on: storedTarget))
                .accessibilityIdentifier("add-port")
            Button { model.addNote() } label: { Label("Note", systemImage: "note.text") }
                .disabled(!workspace.canAdd(.note(title: "", text: "")))
                .accessibilityIdentifier("add-note")

            if !others.isEmpty {
                Section("Other computers") {
                    ForEach(others) { other in
                        let otherStored = model.storedComputerID(for: other.id)
                        Menu {
                            Button { model.add(.terminal(sessionID: nil), on: other.id) } label: { Label("Terminal", systemImage: "terminal") }
                                .disabled(!workspace.canAdd(.terminal(sessionID: nil), on: otherStored))
                            Button { model.add(.files(path: nil), on: other.id) } label: { Label("Files", systemImage: "folder") }
                                .disabled(!workspace.canAdd(.files(path: nil), on: otherStored))
                            Button { model.add(.desktop, on: other.id) } label: { Label("Remote desktop", systemImage: "display") }
                                .disabled(!workspace.canAdd(.desktop, on: otherStored))
                            Button { model.openPort(on: other.id) } label: { Label("Port page", systemImage: "network") }
                                .disabled(!workspace.canAdd(.port(number: nil, path: nil), on: otherStored))
                        } label: {
                            Label(other.name, systemImage: "desktopcomputer")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
                .accessibilityLabel("Add block")
                .accessibilityIdentifier("workspace-add")
        }
    }

    /// Flat, non-overlapping layout menu: Tabs, Stacked, Main & Stack, Grid, Windows — plus border sync & reset controls.
    private var layoutMenu: some View {
        let activeArrangement = workspace.activeTiledArrangement
        return Menu {
            Button { model.update { $0.mode = .tabs } } label: {
                if workspace.mode == .tabs { Label("Tabs", systemImage: "checkmark") }
                else { Label("Tabs", systemImage: "rectangle.topthird.inset.filled") }
            }
            if workspace.blocks.count > 1 {
                Button { model.update { $0.arrange(.rows) } } label: {
                    if activeArrangement == .rows { Label("Stacked", systemImage: "checkmark") }
                    else { Label("Stacked", systemImage: "rectangle.split.1x2") }
                }
                Button { model.update { $0.arrange(.mainAndStack) } } label: {
                    if activeArrangement == .mainAndStack { Label("Main & Stack", systemImage: "checkmark") }
                    else { Label("Main & Stack", systemImage: "rectangle.leadinghalf.inset.filled") }
                }
                Button { model.update { $0.arrange(.grid) } } label: {
                    if activeArrangement == .grid { Label("Grid", systemImage: "checkmark") }
                    else { Label("Grid", systemImage: "square.grid.2x2") }
                }
            }
            Button { model.update { $0.enterWindowsMode() } } label: {
                if workspace.mode == .windows { Label("Windows", systemImage: "checkmark") }
                else { Label("Windows", systemImage: "macwindow.on.rectangle") }
            }
            if workspace.mode == .windows && workspace.blocks.count > 1 {
                Divider()
                Button {
                    withAnimation(.easeOut(duration: 0.22)) {
                        model.update { $0.spreadWindows() }
                    }
                } label: {
                    Label("Spread windows", systemImage: "rectangle.3.group")
                }
            }
            if activeArrangement != nil {
                Divider()
                Toggle(isOn: $syncDividers) {
                    Label("Sync all borders", systemImage: "link")
                }
                if !workspace.tiledSizing.isDefault {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            model.update { $0.resetTiledSizing() }
                        }
                    } label: {
                        Label("Reset proportions", systemImage: "arrow.counterclockwise")
                    }
                }
            }
        } label: {
            Image(systemName: layoutIcon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                .frame(width: 28, height: 28)
                .accessibilityLabel("Layout")
                .accessibilityIdentifier("workspace-layout")
        }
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
            Button { model.add(.terminal(sessionID: nil)) } label: { Label("Terminal", systemImage: "terminal") }.buttonStyle(.borderedProminent)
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
