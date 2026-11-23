import SwiftUI
import VibeTransport
import VibeWorkspace

/// The open computer's workspace: its blocks tiled (drag a divider to resize, drag a title bar onto another block's edge
/// to dock it there) or as windows (drag a title bar to move, the corner to resize, tap to bring to the front, minimise
/// to the dock at the bottom). Held upright on a phone, tiled blocks are stacked. The rules and geometry are in
/// `VibeWorkspace` (unit tested); this only turns fingers into those calls.
struct WorkspaceView: View {
    let model: WorkspaceModel
    @State private var docking: Docking?
    /// The window's frame (unit coordinates) when a move or resize began.
    @State private var dragStart: CGRect?

    struct Docking {
        let id: UUID
        /// Where the block would go if let go now: the block under the finger and its nearest edge.
        var target: (id: UUID, edge: DockEdge)?
    }

    static let space = "workspace"
    static let gap: CGFloat = 6
    /// A window is never made smaller than this, in points.
    static let minWindow = CGSize(width: 150, height: 120)

    private var workspace: Workspace { model.workspace }
    private var session: HostSession { model.session }

    var body: some View {
        VStack(spacing: 0) {
            if workspace.mode == .tabs && !workspace.blocks.isEmpty {
                topTabBar
            }
            GeometryReader { geo in
                let rect = CGRect(origin: .zero, size: geo.size).insetBy(dx: Self.gap / 2, dy: Self.gap / 2)
                let stacked = false
                let tiled = workspace.tiledLayout(in: rect, gap: Self.gap, stacked: stacked)
                let shown: [TiledLayout.Placement] = switch workspace.mode {
                case .tabs: workspace.tabLayout(in: rect)
                case .tiled: tiled.frames
                case .windows: workspace.windowLayout(in: rect)
                }
                let hidden = workspace.hiddenPlacements(in: rect, gap: Self.gap, stacked: stacked)
                let shownOrder = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($1.id, $0) })
                let frames = Dictionary(uniqueKeysWithValues: (shown + hidden).map { ($0.id, $0.frame) })
                ZStack(alignment: .topLeading) {
                    Color.black.zIndex(0)
                    // One ForEach over all blocks keeps each block's view identity across tab switches and maximise/minimise,
                    // so terminals stay attached at full size and files views keep their folder instead of being torn down.
                    ForEach(workspace.blocks) { block in
                        if let frame = frames[block.id] {
                            let order = shownOrder[block.id]
                            let isHidden = order == nil
                            blockView(block, size: rect.size, tiled: tiled, hidden: isHidden)
                                .frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY)
                                .opacity(isHidden ? 0 : 1)
                                .allowsHitTesting(!isHidden)
                                .accessibilityHidden(isHidden)
                                .zIndex(order.map { Double($0 + 1) } ?? -1)
                        }
                    }
                    if workspace.mode == .tiled && workspace.maximised == nil && !stacked {
                        ForEach(tiled.dividers, id: \.path) { divider in dividerHandle(divider) }
                            .zIndex(Double(shown.count) + 2)
                    }
                    if let docking, let target = docking.target, target.id != docking.id, let frame = tiled.frame(of: target.id) {
                        dockHint(frame, target.edge).zIndex(Double(shown.count) + 3)
                    }
                }
                .coordinateSpace(name: Self.space)
            }
        }
        .background(Color.black)
        .overlay(alignment: .bottom) { if workspace.mode == .windows && workspace.maximised == nil { minimisedDock } }
        .overlay { if workspace.blocks.isEmpty { emptyState } }
        .overlay(alignment: .top) { reconnectBanner }
        .onChange(of: workspace.mode) { _, _ in dismissKeyboard() }
        .onChange(of: workspace.activeTabID) { _, _ in dismissKeyboard() }
        // The workspace is always black. With the system's light bar, the status bar text (time, battery) and the
        // title are dark on black and cannot be seen; the dark bar style keeps them white.
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { layoutMenu }
            ToolbarItem(placement: .topBarTrailing) { addMenu }
        }
        .alert("Could not save the layout", isPresented: Binding(get: { model.storageProblem != nil }, set: { if !$0 { model.storageProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.storageProblem ?? "")
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Top horizontal tab bar for `.tabs` mode: each block owns the full canvas below and switches cleanly on tap.
    private var topTabBar: some View {
        let activeID = workspace.activeTabID
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(workspace.blocks) { block in
                        let selected = block.id == activeID
                        HStack(spacing: 6) {
                            Button {
                                model.update { $0.focus(block.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    dockIcon(block)
                                    Text(verbatim: dockTitle(block))
                                        .font(.caption.weight(selected ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? .white : .white.opacity(0.68))
                                .padding(.leading, 10)
                                .padding(.trailing, selected && workspace.blocks.count > 1 ? 4 : 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("workspace-tab")

                            if selected && workspace.blocks.count > 1 {
                                Button { model.remove(block.id) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.75))
                                        .frame(width: 22, height: 26)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove from workspace")
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.32) : Color.white.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.12), lineWidth: 1)
                        )
                        .id(block.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .background(Color(white: 0.06))
            .overlay(alignment: .bottom) { Color.white.opacity(0.1).frame(height: 0.5) }
            .onChange(of: activeID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .accessibilityIdentifier("workspace-tab-bar")
    }

    private func blockView(_ block: Block, size: CGSize, tiled: TiledLayout, hidden: Bool) -> some View {
        BlockView(block: block, model: model, focused: workspace.focused == block.id, maximised: workspace.maximised == block.id,
                  mode: workspace.mode, hidden: hidden,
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
            // Nothing moves while docking, so the layout this drag started on is still the one on screen.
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

    private func dividerHandle(_ divider: TiledLayout.Divider) -> some View {
        let horizontal = divider.axis == .horizontal
        // A finger is wider than the gap: the handle reaches 10 points into each block.
        let hit = horizontal ? divider.frame.insetBy(dx: -10, dy: 0) : divider.frame.insetBy(dx: 0, dy: -10)
        return ZStack {
            Color.white.opacity(0.001)
            Capsule().fill(Color.white.opacity(0.55))
                .frame(width: horizontal ? 4 : 36, height: horizontal ? 36 : 4)
        }
        .frame(width: hit.width, height: hit.height)
        .contentShape(Rectangle())
        .offset(x: hit.minX, y: hit.minY)
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in model.update(save: false) { $0.setRatio(divider.ratio(at: value.location), at: divider.path) } }
            .onEnded { _ in model.persist() })
        .accessibilityElement()
        .accessibilityLabel("Divider")
        .accessibilityIdentifier("workspace-divider")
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
                .environment(\.colorScheme, .dark)
            }
        }
    }

    @ViewBuilder
    private func dockIcon(_ block: Block) -> some View {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let summary = session.summary(for: pane?.terminalID)
            let raw = pane?.title ?? summary?.name
            AgentIconView(kind: AgentKind.from(agent: summary?.agent, title: raw), size: 14)
        case .files, .desktop:
            Image(systemName: BlockView.symbol(for: block.kind))
        }
    }

    private func dockTitle(_ block: Block) -> String {
        switch block.kind {
        case .terminal:
            let pane = model.pane(for: block.id)
            let summary = session.summary(for: pane?.terminalID)
            let raw = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? summary?.name ?? String(localized: "Terminal")
            return AgentKind.cleanTitle(raw, kind: AgentKind.from(agent: summary?.agent, title: raw))
        case .files: return String(localized: "Files")
        case .desktop: return String(localized: "Remote desktop")
        }
    }

    private var addMenu: some View {
        Menu {
            Button { model.add(.terminal(sessionID: nil)) } label: { Label("Terminal", systemImage: "terminal") }
                .disabled(!workspace.canAdd(.terminal(sessionID: nil)))
                .accessibilityIdentifier("add-terminal")
            Button { model.add(.files(path: nil)) } label: { Label("Files", systemImage: "folder") }
                .disabled(!workspace.canAdd(.files(path: nil)))
                .accessibilityIdentifier("add-files")
            Button { model.add(.desktop) } label: { Label("Remote desktop", systemImage: "display") }
                .disabled(!workspace.canAdd(.desktop))
                .accessibilityIdentifier("add-desktop")
        } label: {
            Image(systemName: "plus.rectangle.on.rectangle").accessibilityLabel("Add block").accessibilityIdentifier("workspace-add")
        }
    }

    private var layoutMenu: some View {
        Menu {
            Picker("Layout", selection: Binding(get: { workspace.mode }, set: { mode in model.update { $0.mode = mode } })) {
                Label("Tabs", systemImage: "rectangle.topthird.inset.filled").tag(Workspace.Mode.tabs)
                Label("Tiled", systemImage: "rectangle.split.2x2").tag(Workspace.Mode.tiled)
                Label("Windows", systemImage: "macwindow.on.rectangle").tag(Workspace.Mode.windows)
            }
            if workspace.blocks.count > 1 {
                Section("Arrange") {
                    Button { model.update { $0.mode = .tabs } } label: { Label("Side by side", systemImage: "rectangle.topthird.inset.filled") }
                    Button { model.update { $0.arrange(.rows) } } label: { Label("Stacked", systemImage: "rectangle.split.1x2") }
                    Button { model.update { $0.arrange(.mainAndStack) } } label: { Label("One large, others stacked", systemImage: "rectangle.leadinghalf.inset.filled") }
                    Button { model.update { $0.arrange(.grid) } } label: { Label("Grid", systemImage: "square.grid.2x2") }
                    Button { model.update { $0.arrange(.columns) } } label: { Label("Split columns", systemImage: "rectangle.split.3x1") }
                }
            }
        } label: {
            Image(systemName: layoutIcon)
                .accessibilityLabel("Layout").accessibilityIdentifier("workspace-layout")
        }
    }

    private var layoutIcon: String {
        switch workspace.mode {
        case .tabs: "rectangle.topthird.inset.filled"
        case .tiled: "rectangle.split.2x2"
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
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var reconnectBanner: some View {
        if session.phase != .connected {
            Label("Reconnecting…", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.thinMaterial, in: Capsule())
                .padding(.top, 8)
                .accessibilityIdentifier("reconnecting")
        }
    }
}
