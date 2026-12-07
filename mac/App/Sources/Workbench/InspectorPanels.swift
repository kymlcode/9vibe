import AppKit
import SwiftUI
import VibeTransport
import WorkbenchCore

/// T3-style right sidebar:
/// - Opening the right sidebar shows a centered "Open a panel" launcher until the user picks a feature panel.
/// - Opened panels live as closable tabs in the top bar with a reliable `+` popover button to add more panels,
///   plus Maximize & Close sidebar controls.
struct InspectorView: View {
    @Bindable var model: WorkbenchModel
    @State private var showingAddPanel = false
    private var dualSplitRatio: CGFloat {
        get { model.dualSplitRatio }
        nonmutating set { model.dualSplitRatio = newValue }
    }
    @State private var dragStartDualRatio: CGFloat?

    private var addMenuChoices: [InspectorTab] {
        var list = InspectorTab.primaryLauncherCases
        if model.openInspectorTabs.contains(.files) && !model.openInspectorTabs.contains(.files2) {
            if let idx = list.firstIndex(of: .files) {
                list.insert(.files2, at: idx + 1)
            }
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: top tab bar (matches T3 Code RightPanelTabs — `+` hugs the open tabs instead of sitting on the far right)

    private var tabBar: some View {
        HStack(spacing: 4) {
            if !model.openInspectorTabs.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        ForEach(model.openInspectorTabs) { tab in
                            rightPanelTab(tab)
                        }
                    }
                    .padding(.vertical, 6)
                    .fixedSize(horizontal: true, vertical: false)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 3) {
                            ForEach(model.openInspectorTabs) { tab in
                                rightPanelTab(tab)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }

            // Hugs the right edge of the tabs (never pushed to the far right) and uses `.popover` so clicks work over the titlebar.
            Button {
                showingAddPanel.toggle()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Open another panel", side: .bottom)
            .popover(isPresented: $showingAddPanel, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(addMenuChoices) { tab in
                        Button {
                            model.addInspectorPanelFromMenu(tab)
                            showingAddPanel = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: tab.symbol)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(model.activeInspectorTab == tab ? Color.accentColor : Color.secondary)
                                    .frame(width: 18)
                                Text(tab == .files2 ? LocalizedStringKey("New Files Panel (2nd)") : tab.title)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 16)
                                Text(tab.shortcutLetter)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .t3Tooltip(tab.subtitle, side: .right)
                    }
                }
                .padding(6)
                .frame(width: 232)
            }

            Spacer(minLength: 4)

            if model.activeInspectorTab?.isFilesSurface == true
                || (model.openInspectorTabs.contains(.files) && model.openInspectorTabs.contains(.files2)) {
                TopBarIconButton(
                    symbol: "rectangle.split.2x1",
                    active: model.dualFilesSplit && model.openInspectorTabs.contains(.files) && model.openInspectorTabs.contains(.files2),
                    help: model.dualFilesSplit ? "Single Files panel view" : "Split two Files panels side by side"
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.toggleDualFilesSplit()
                    }
                }
            }

            TopBarIconButton(
                symbol: model.inspectorMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                active: model.inspectorMaximized,
                help: model.inspectorMaximized ? "Restore panel size" : "Maximize panel"
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { model.inspectorMaximized.toggle() }
            }

            TopBarIconButton(
                symbol: "sidebar.right",
                active: true,
                help: "Hide right sidebar",
                shortcut: "⌥⌘I"
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { model.toggleInspector() }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(WindowDragArea())
    }

    private func rightPanelTab(_ tab: InspectorTab) -> some View {
        let isActive = model.activeInspectorTab == tab
        return HStack(spacing: 5) {
            Button {
                model.activeInspectorTab = tab
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 11, weight: .medium))
                    Text(tab.title)
                        .font(.caption.weight(isActive ? .semibold : .regular))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(tab.subtitle, side: .bottom)

            Button {
                model.closeInspectorTab(tab)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Close panel", side: .bottom)
        }
        .foregroundStyle(isActive ? Color.primary : Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? Color.primary.opacity(0.09) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isActive ? Color.primary.opacity(0.12) : Color.clear, lineWidth: 0.7)
        )
    }

    // MARK: panel content or T3 "Open a panel" launcher

    @ViewBuilder
    private var content: some View {
        if let active = model.activeInspectorTab {
            let session = model.selectedSession ?? model.computers.compactMap { model.session(for: $0.id) }.first { $0.isConnected }
            if let session, session.isConnected {
                let showDualFiles = active.isFilesSurface
                    && model.dualFilesSplit
                    && model.openInspectorTabs.contains(.files)
                    && model.openInspectorTabs.contains(.files2)
                if showDualFiles {
                    dualFilesSurface(session: session)
                } else {
                    switch active {
                    case .diff:
                        DiffChangesPanel(model: model, session: session, folder: model.selectedRow?.folder)
                            .id("diff-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                    case .files:
                        FilesPanel(model: model, session: session, startPath: model.selectedRow?.folder, slot: .primary)
                            .id("files-1-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                    case .files2:
                        FilesPanel(model: model, session: session, startPath: model.selectedRow?.folder, slot: .secondary)
                            .id("files-2-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                    case .review:
                        ReviewPanel(model: model, session: session, folder: model.selectedRow?.folder)
                            .id("review-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                    case .desktop:
                        DesktopPanel(model: model)
                    case .browser:
                        BrowserPanel(model: model)
                    case .quota:
                        UsagePanel(session: session)
                            .id("usage-\(session.profile.id)")
                    }
                }
            } else if active == .desktop {
                DesktopPanel(model: model)
            } else if active == .browser {
                // This Mac's own pages, so it needs no connection.
                BrowserPanel(model: model)
            } else {
                EmptyStateView(symbol: "bolt.horizontal.circle", title: "Not connected",
                               detail: "Connect a computer to use this panel.") { EmptyView() }
            }
        } else {
            RightPanelLauncherView(model: model)
        }
    }

    @ViewBuilder
    private func dualFilesSurface(session: ComputerSession) -> some View {
        GeometryReader { geo in
            let horizontal = geo.size.width >= 620
            if horizontal {
                let totalW = max(320, geo.size.width)
                let firstW = min(max(240, totalW * dualSplitRatio), max(240, totalW - 240))
                HStack(spacing: 0) {
                    FilesPanel(model: model, session: session, startPath: model.selectedRow?.folder, slot: .primary)
                        .id("files-1-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                        .frame(width: firstW)
                        .frame(maxHeight: .infinity)

                    ZStack {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
                        Color.clear
                            .frame(width: 7)
                            .contentShape(Rectangle())
                            .t3Cursor(.resizeLeftRight)
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { val in
                                        if dragStartDualRatio == nil {
                                            T3TooltipController.shared.beginSplitterDrag(.resizeLeftRight)
                                            dragStartDualRatio = dualSplitRatio
                                        }
                                        let base = dragStartDualRatio ?? dualSplitRatio
                                        dualSplitRatio = min(0.78, max(0.22, base + val.translation.width / totalW))
                                    }
                                    .onEnded { _ in
                                        dragStartDualRatio = nil
                                        T3TooltipController.shared.endSplitterDrag()
                                    }
                            )
                    }
                    .frame(width: 1)
                    .zIndex(15)

                    FilesPanel(model: model, session: session, startPath: model.selectedRow?.folder, slot: .secondary)
                        .id("files-2-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                let totalH = max(300, geo.size.height)
                let firstH = min(max(140, totalH * dualSplitRatio), max(140, totalH - 140))
                VStack(spacing: 0) {
                    FilesPanel(model: model, session: session, startPath: model.selectedRow?.folder, slot: .primary)
                        .id("files-1-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                        .frame(height: firstH)
                        .frame(maxWidth: .infinity)

                    ZStack {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
                        Color.clear
                            .frame(height: 7)
                            .contentShape(Rectangle())
                            .t3Cursor(.resizeUpDown)
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { val in
                                        if dragStartDualRatio == nil {
                                            T3TooltipController.shared.beginSplitterDrag(.resizeUpDown)
                                            dragStartDualRatio = dualSplitRatio
                                        }
                                        let base = dragStartDualRatio ?? dualSplitRatio
                                        dualSplitRatio = min(0.78, max(0.22, base + val.translation.height / totalH))
                                    }
                                    .onEnded { _ in
                                        dragStartDualRatio = nil
                                        T3TooltipController.shared.endSplitterDrag()
                                    }
                            )
                    }
                    .frame(height: 1)
                    .zIndex(15)

                    FilesPanel(model: model, session: session, startPath: model.selectedRow?.folder, slot: .secondary)
                        .id("files-2-\(session.profile.id)-\(model.selectedRow?.folder ?? "")")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// T3 Code's "Open a surface" centered picker shown after opening the right sidebar (or closing all panel tabs).
struct RightPanelLauncherView: View {
    let model: WorkbenchModel
    @State private var hovered: InspectorTab?

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                Text("Open a panel")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, 8)

                ForEach(InspectorTab.primaryLauncherCases) { tab in
                    Button {
                        model.openInspectorPanel(tab)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(hovered == tab ? Color.accentColor : Color.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(tab.title)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(tab.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(tab.shortcutLetter)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.6))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(hovered == tab ? Color.primary.opacity(0.07) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in hovered = inside ? tab : (hovered == tab ? nil : hovered) }
                    .t3Tooltip(tab.subtitle, shortcut: tab.shortcutLetter)
                }
            }
            .frame(maxWidth: 340)
            .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared Git Repo Auto-Resolution (handles multi-repo workspaces like `remotecoding/` → `9vibe/`)

private enum GitRepoResolver {
    struct Resolution {
        let repoPath: String?
        let branch: RemoteGit.BranchInfo?
        let nestedRepos: [RemoteGit.RepoSummary]
        let error: String?
    }

    @MainActor
    static func resolve(folder: String, git: RemoteGit) async -> Resolution {
        if let branch = try? await git.branch(repoPath: folder) {
            return Resolution(repoPath: folder, branch: branch, nestedRepos: [], error: nil)
        }
        let scanned = (try? await git.scanRepos(rootPath: folder)) ?? []
        guard !scanned.isEmpty else {
            return Resolution(
                repoPath: nil,
                branch: nil,
                nestedRepos: [],
                error: String(appLocalized: "\(folder) is not inside a Git repository.")
            )
        }
        // Automatically enter the best nested repo (prefer non-upstream repo with uncommitted changes, like `9vibe/`).
        let sorted = scanned.sorted { lhs, rhs in
            let lUpstream = lhs.path.localizedCaseInsensitiveContains("/upstream/")
            let rUpstream = rhs.path.localizedCaseInsensitiveContains("/upstream/")
            if lUpstream != rUpstream { return !lUpstream }
            if lhs.changedCount != rhs.changedCount { return lhs.changedCount > rhs.changedCount }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        let best = sorted[0]
        let branch = try? await git.branch(repoPath: best.path)
        return Resolution(repoPath: best.path, branch: branch, nestedRepos: sorted, error: nil)
    }
}

// MARK: - Code Diff Panel (T3-style Code Additions & Unified Diff Viewer)

/// Dedicated panel for inspecting code additions and file diffs, with auto-repo resolution for multi-repo workspaces,
/// filter modes (All / Additions Only / New Files), total +/− stat summary, collapsible file navigator, Jump-to-Files,
/// and line-selection review comments.
struct DiffChangesPanel: View {
    enum FilterMode: String, CaseIterable, Identifiable {
        case all
        case additionsOnly
        case newFilesOnly
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .all: "All Changes"
            case .additionsOnly: "Additions"
            case .newFilesOnly: "New Files"
            }
        }
    }

    let model: WorkbenchModel
    let session: ComputerSession
    let folder: String?

    @State private var repoPath: String?
    @State private var repos: [RemoteGit.RepoSummary] = []
    @State private var branch: RemoteGit.BranchInfo?
    @State private var changes: [RemoteGit.ChangedFile] = []
    @State private var selectedFile: RemoteGit.ChangedFile?
    @State private var diffFiles: [DiffFile] = []
    @State private var filterMode: FilterMode = .all
    @State private var showFileStrip = true
    @State private var collapseAll = false
    @State private var loading = false
    @State private var diffLoading = false
    @State private var error: String?
    @State private var selectedLines: Set<Int> = []
    @State private var commentNote = ""

    private var git: RemoteGit { session.git }

    private var filteredChanges: [RemoteGit.ChangedFile] {
        switch filterMode {
        case .all: changes
        case .additionsOnly: changes.filter { $0.added > 0 || $0.status == .added || $0.status == .untracked }
        case .newFilesOnly: changes.filter { $0.status == .added || $0.status == .untracked }
        }
    }

    private var visibleDiffFiles: [DiffFile] {
        switch filterMode {
        case .all:
            return diffFiles
        case .additionsOnly:
            return diffFiles.filter { $0.additions > 0 || $0.isNew }
        case .newFilesOnly:
            let newPaths = Set(changes.filter { $0.status == .added || $0.status == .untracked }.map(\.path))
            return diffFiles.filter { $0.isNew || newPaths.contains($0.path) }
        }
    }

    private var totalAdditions: Int { changes.reduce(0) { $0 + $1.added } }
    private var totalDeletions: Int { changes.reduce(0) { $0 + $1.deleted } }

    var body: some View {
        VStack(spacing: 0) {
            if folder == nil && repoPath == nil {
                EmptyStateView(symbol: "doc.badge.plus", title: "No folder",
                               detail: "Select a session with a working folder to inspect code additions and diffs.") { EmptyView() }
            } else if let error, changes.isEmpty, repoPath == nil {
                EmptyStateView(symbol: "arrow.triangle.branch", title: "Not a Git repository",
                               detail: LocalizedStringKey(error)) { EmptyView() }
            } else {
                headerBar
                Divider()
                if showFileStrip && !filteredChanges.isEmpty {
                    changedFilesStrip
                    Divider()
                }
                diffBody
            }
        }
        .task { await load() }
    }

    private var headerBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if !repos.isEmpty {
                    Menu {
                        ForEach(repos) { repo in
                            Button {
                                repoPath = repo.path
                                selectedFile = nil
                                Task { await reload() }
                            } label: {
                                Text("\(repo.name) (\(repo.changedCount))")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "shippingbox").font(.caption2)
                            Text((repoPath as NSString?)?.lastPathComponent ?? String(appLocalized: "Repo"))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .t3Tooltip("Switch Git repository")
                }

                if let name = branch?.name {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch").font(.caption2)
                        Text(name).font(.caption.weight(.medium)).lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }

                HStack(spacing: 5) {
                    Text("\(filteredChanges.count) files")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if totalAdditions > 0 {
                        Text("+\(totalAdditions)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    if totalDeletions > 0 {
                        Text("−\(totalDeletions)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }

                Spacer()

                if loading || diffLoading { TaoGeometricLoader(size: .mini) }

                Button { showFileStrip.toggle() } label: {
                    Image(systemName: "list.bullet.indent")
                        .foregroundStyle(showFileStrip ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .t3Tooltip("Toggle changed files list")

                Button { collapseAll.toggle() } label: {
                    Image(systemName: collapseAll ? "chevron.down.square" : "chevron.up.square")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .t3Tooltip(collapseAll ? "Expand all files" : "Collapse all files")

                Button { Task { await reload() } } label: {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .t3Tooltip("Refresh diffs")
            }

            HStack(spacing: 8) {
                Picker("Filter", selection: $filterMode) {
                    ForEach(FilterMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .t3PointerCursor()

                if selectedFile != nil {
                    Button("Show All") {
                        selectedFile = nil
                        Task { await loadDiff() }
                    }
                    .controlSize(.small)
                    .t3Tooltip("Show diffs for all changed files")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var changedFilesStrip: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(filteredChanges) { file in
                    let isSelected = selectedFile?.id == file.id
                    Button {
                        selectedFile = isSelected ? nil : file
                        Task { await loadDiff() }
                    } label: {
                        HStack(spacing: 6) {
                            Text(file.status.rawValue)
                                .font(.caption2.monospaced().weight(.bold))
                                .foregroundStyle(statusColor(file.status))
                                .frame(width: 14)
                            PierreFileIconView(path: file.path, size: 13.5)
                            Text(file.path)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.head)
                            Spacer()
                            if file.added > 0 {
                                Text("+\(file.added)").font(.caption2.monospacedDigit()).foregroundStyle(.green)
                            }
                            if file.deleted > 0 {
                                Text("−\(file.deleted)").font(.caption2.monospacedDigit()).foregroundStyle(.red)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip(verbatim: file.path)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .frame(maxHeight: 150)
    }

    private var diffBody: some View {
        VStack(spacing: 0) {
            if (loading || diffLoading) && diffFiles.isEmpty {
                TaoGeometricLoader(size: .regular).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleDiffFiles.isEmpty {
                EmptyStateView(
                    symbol: "checkmark.seal",
                    title: changes.isEmpty ? "Working tree clean" : "No matching diffs",
                    detail: changes.isEmpty
                        ? "No uncommitted code additions or modifications in this repository."
                        : "Switch the filter to All Changes to see other modified files."
                ) { EmptyView() }
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(visibleDiffFiles) { file in
                            DiffFileView(
                                file: file,
                                selectedLines: $selectedLines,
                                additionsOnly: filterMode == .additionsOnly,
                                forceCollapsed: collapseAll,
                                onOpenInFiles: { openInFiles(file.path) }
                            ).keepsLeftToRight()
                        }
                    }
                    .padding(10)
                }
                if !selectedLines.isEmpty { commentBar }
            }
        }
    }

    private var commentBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.bubble").foregroundStyle(.tint)
            TextField("Comment on \(selectedLines.count) selected lines…", text: $commentNote)
                .textFieldStyle(.roundedBorder)
                .t3IBeamCursor()
                .onSubmit { addComment() }
            Button("Add") { addComment() }
                .t3Tooltip("Attach review comment to composer")
            Button { selectedLines = [] } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                .t3Tooltip("Clear line selection")
        }
        .padding(8)
        .background(.bar)
    }

    private func openInFiles(_ relativePath: String) {
        guard let base = repoPath ?? folder else { return }
        let full = (base as NSString).appendingPathComponent(relativePath)
        model.openInspectorPanel(.files, focusPath: full)
    }

    private func load() async {
        guard repoPath == nil, let folder else { return }
        loading = true
        let resolved = await GitRepoResolver.resolve(folder: folder, git: git)
        repos = resolved.nestedRepos
        branch = resolved.branch
        repoPath = resolved.repoPath
        error = resolved.error
        loading = false
        if repoPath != nil {
            await reload()
        }
    }

    private func reload() async {
        guard let path = repoPath else { return }
        loading = true
        defer { loading = false }
        do {
            async let st = git.status(repoPath: path)
            async let br = git.branch(repoPath: path)
            changes = try await st
            branch = try? await br
            error = nil
            if let sel = selectedFile, !changes.contains(sel) { selectedFile = nil }
            await loadDiff()
        } catch {
            self.error = String(describing: error)
        }
    }

    private func loadDiff() async {
        guard let path = repoPath else { return }
        diffLoading = true
        defer { diffLoading = false }
        selectedLines = []
        let text = (try? await git.diff(repoPath: path, file: selectedFile?.path, status: selectedFile?.status)) ?? ""
        diffFiles = UnifiedDiff.parse(text)
    }

    private func addComment() {
        let all = diffFiles.flatMap { f in f.hunks.flatMap { h in h.lines.map { (f, $0) } } }
        let picked = all.filter { selectedLines.contains($0.1.id) }
        guard let file = picked.first?.0 else { return }
        let numbers = picked.compactMap { $0.1.newNumber ?? $0.1.oldNumber }
        let range = numbers.min().flatMap { lo in numbers.max().map { lo...$0 } }
        let snippet = picked.map { line in
            (line.1.kind == .addition ? "+" : line.1.kind == .deletion ? "-" : " ") + line.1.text
        }.joined(separator: "\n")
        model.addReviewComment(ReviewComment(path: file.path, lineRange: range, snippet: snippet, note: commentNote))
        commentNote = ""
        selectedLines = []
    }

    private func statusColor(_ status: RemoteGit.FileStatus) -> Color {
        switch status {
        case .added, .untracked: .green
        case .deleted: .red
        case .modified, .renamed, .copied: .orange
        case .unmerged: .purple
        case .unknown: .secondary
        }
    }
}

// MARK: - Git & Review Panel

struct ReviewPanel: View {
    let model: WorkbenchModel
    let session: ComputerSession
    let folder: String?

    @State private var repoPath: String?
    @State private var repos: [RemoteGit.RepoSummary] = []
    @State private var branch: RemoteGit.BranchInfo?
    @State private var changes: [RemoteGit.ChangedFile] = []
    @State private var selectedFile: RemoteGit.ChangedFile?
    @State private var diffFiles: [DiffFile] = []
    @State private var loading = false
    @State private var diffLoading = false
    @State private var error: String?
    @State private var commitMessage = ""
    @State private var busy = false
    @State private var output: String?
    @State private var selectedLines: Set<Int> = []
    @State private var commentNote = ""
    @State private var showHistory = false
    @State private var commits: [RemoteGit.CommitEntry] = []
    @State private var branches: [RemoteGit.BranchEntry] = []
    @State private var prStatus: RemoteGit.PullRequestStatus?
    @State private var showPrForm = false

    private var git: RemoteGit { session.git }

    var body: some View {
        VStack(spacing: 0) {
            if folder == nil && repoPath == nil {
                EmptyStateView(symbol: "folder.badge.questionmark", title: "No folder",
                               detail: "This session has no working folder, so there is nothing to review.") { EmptyView() }
            } else if let error, changes.isEmpty, repoPath == nil {
                EmptyStateView(symbol: "arrow.triangle.branch", title: "Not a Git repository",
                               detail: LocalizedStringKey(error)) { EmptyView() }
            } else {
                toolbar
                Divider()
                VSplitView {
                    fileList
                        .frame(minHeight: 120, idealHeight: 200)
                    diffView
                        .frame(minHeight: 200)
                }
                Divider()
                commitBox
            }
        }
        .task { await load() }
        .task(id: "\(repoPath ?? "")|\(branch?.name ?? "")") { await refreshPullRequest() }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            if !repos.isEmpty {
                Menu {
                    ForEach(repos) { repo in
                        Button("\(repo.name) (\(repo.changedCount))") {
                            repoPath = repo.path
                            selectedFile = nil
                            Task { await reload() }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "shippingbox").font(.caption2)
                        Text((repoPath as NSString?)?.lastPathComponent ?? String(appLocalized: "Repo"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            Menu {
                ForEach(branches.filter { !$0.isRemote }) { b in
                    Button(b.name) { Task { await checkout(b.name) } }
                }
                if branches.isEmpty { Text("No branches") }
            } label: {
                Label(branch?.name ?? "…", systemImage: "arrow.triangle.branch")
                    .lineLimit(1)
            }
            .fixedSize()
            .t3Tooltip("Switch Git branch")
            if let b = branch, (b.ahead ?? 0) > 0 || (b.behind ?? 0) > 0 {
                Text("↑\(b.ahead ?? 0) ↓\(b.behind ?? 0)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button { Task { await run { try await git.pull(repoPath: $0) } } } label: { Image(systemName: "arrow.down.circle") }
                .t3Tooltip("Pull latest changes")
            Button { Task { await run { try await git.push(repoPath: $0) } } } label: { Image(systemName: "arrow.up.circle") }
                .t3Tooltip("Push commits to remote")
            Button { showHistory.toggle() } label: { Image(systemName: "clock.arrow.circlepath") }
                .t3Tooltip("Recent commits")
                .popover(isPresented: $showHistory) { historyList }
            Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                .t3Tooltip("Refresh Git status")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var historyList: some View {
        List(commits) { c in
            VStack(alignment: .leading) {
                Text(c.message).lineLimit(2)
                Text(c.hash.prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .frame(width: 360, height: 300)
        .task { commits = (try? await git.log(repoPath: repoPath ?? folder ?? "", limit: 30)) ?? [] }
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(changes.count) changed files").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if loading { TaoGeometricLoader(size: .mini) }
                Spacer()
                Button("Diff All") { selectedFile = nil; Task { await loadDiff() } }
                    .controlSize(.small)
                    .t3Tooltip("Show combined diff for all changed files")
                    .disabled(changes.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            List(changes, selection: Binding(get: { selectedFile?.id }, set: { id in
                selectedFile = changes.first { $0.id == id }
                Task { await loadDiff() }
            })) { file in
                HStack(spacing: 6) {
                    Text(file.status.rawValue)
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(color(for: file.status))
                        .frame(width: 14)
                    PierreFileIconView(path: file.path, size: 14)
                    Text(file.path).font(.callout).lineLimit(1).truncationMode(.head)
                    Spacer()
                    if file.added > 0 { Text("+\(file.added)").font(.caption.monospacedDigit()).foregroundStyle(.green) }
                    if file.deleted > 0 { Text("−\(file.deleted)").font(.caption.monospacedDigit()).foregroundStyle(.red) }
                }
                .tag(file.id)
                .contextMenu {
                    Button("Stage") { Task { await run { try await git.stage(repoPath: $0, files: [file.path]); return "" } } }
                    Button("Unstage") { Task { await run { try await git.unstage(repoPath: $0, files: [file.path]); return "" } } }
                    Divider()
                    Button("Discard Changes…", role: .destructive) { confirmDiscard(file) }
                }
            }
            .listStyle(.inset)
        }
    }

    private var diffView: some View {
        VStack(spacing: 0) {
            if diffLoading {
                TaoGeometricLoader(size: .regular).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if diffFiles.isEmpty {
                Text(changes.isEmpty ? "Working tree clean" : "Select a file to see its changes")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(diffFiles) { file in
                            DiffFileView(file: file, selectedLines: $selectedLines).keepsLeftToRight()
                        }
                    }
                    .padding(8)
                }
                if !selectedLines.isEmpty { commentBar }
            }
        }
    }

    private var commentBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.bubble").foregroundStyle(.tint)
            TextField("Comment on \(selectedLines.count) selected lines…", text: $commentNote)
                .textFieldStyle(.roundedBorder)
                .t3IBeamCursor()
                .onSubmit { addComment() }
            Button("Add") { addComment() }
                .t3Tooltip("Attach review comment to composer")
            Button { selectedLines = [] } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                .t3Tooltip("Clear line selection")
        }
        .padding(8)
        .background(.bar)
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Commit message", text: $commitMessage, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .t3IBeamCursor()
            HStack(spacing: 6) {
                Button("Stage All") { Task { await run { try await git.stage(repoPath: $0); return "" } } }
                    .t3Tooltip("Stage all modified and untracked files")
                Button("Commit") {
                    let message = commitMessage
                    Task {
                        await run { path in
                            try await git.stage(repoPath: path)
                            return try await git.commit(repoPath: path, message: message)
                        }
                        commitMessage = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .t3Tooltip("Stage all changes and create a Git commit")
                .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || changes.isEmpty)
                pullRequestButton
                Spacer()
                Menu("Ask Agent") {
                    Button("Review these changes") {
                        model.sendToSelectedAgent(String(appLocalized: "Please review the uncommitted changes in this repository (git diff). List bugs, risks and missing tests first, then suggest fixes."))
                    }
                    Button("Write the commit message and commit") {
                        model.sendToSelectedAgent(String(appLocalized: "Please write a concise commit message for the current uncommitted changes, then stage and commit them."))
                    }
                    Button("Commit and push") {
                        model.sendToSelectedAgent(String(appLocalized: "Please commit the current changes with a good message and push the branch."))
                    }
                }
                .fixedSize()
                .t3Tooltip("Ask the selected agent to review or commit these changes")
                .disabled(model.selection == nil)
            }
            .controlSize(.small)
            .disabled(busy)
            if let output, !output.isEmpty {
                Text(output).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
        }
        .padding(12)
    }

    // MARK: pull request (GitHub CLI on the computer)

    @ViewBuilder
    private var pullRequestButton: some View {
        if let pr = prStatus?.pullRequest, pr.isOpen {
            Button {
                NSWorkspace.shared.open(pr.url)
            } label: {
                Label(pr.number.map { String(appLocalized: "PR #\($0)") } ?? String(appLocalized: "Open PR"), systemImage: "arrow.up.forward.square")
            }
            .t3Tooltip("Open this branch's pull request in the browser")
        } else {
            Button {
                showPrForm = true
            } label: {
                Label("Create PR", systemImage: "arrow.triangle.pull")
            }
            .t3Tooltip("Push this branch and open a pull request on GitHub")
            .disabled(repoPath == nil || branch?.name.isEmpty != false)
            .popover(isPresented: $showPrForm, arrowEdge: .top) {
                PullRequestForm(status: prStatus, branch: branch?.name ?? "") { title, body, base, draft in
                    showPrForm = false
                    Task { await createPullRequest(title: title, body: body, base: base, draft: draft) }
                }
            }
        }
    }

    private func refreshPullRequest() async {
        guard let path = repoPath else { return }
        prStatus = nil
        prStatus = try? await git.pullRequestStatus(repoPath: path)
    }

    private func createPullRequest(title: String, body: String, base: String, draft: Bool) async {
        let into = base.trimmingCharacters(in: .whitespaces)
        await run { path in
            let made = try await git.createPullRequest(
                repoPath: path, title: title, body: body.isEmpty ? nil : body, base: into.isEmpty ? nil : into, draft: draft
            )
            NSWorkspace.shared.open(made.url)
            return made.existing
                ? String(appLocalized: "This branch already has a pull request: \(made.url.absoluteString)")
                : String(appLocalized: "Pull request opened: \(made.url.absoluteString)")
        }
        await refreshPullRequest()
    }

    // MARK: actions

    private func load() async {
        guard repoPath == nil, let folder else { return }
        loading = true
        let resolved = await GitRepoResolver.resolve(folder: folder, git: git)
        repos = resolved.nestedRepos
        branch = resolved.branch
        repoPath = resolved.repoPath
        error = resolved.error
        loading = false
        if repoPath != nil {
            await reload()
        }
    }

    private func reload() async {
        guard let path = repoPath else { return }
        loading = true
        defer { loading = false }
        do {
            async let st = git.status(repoPath: path)
            async let br = git.branch(repoPath: path)
            changes = try await st
            branch = try? await br
            branches = (try? await git.branches(repoPath: path)) ?? []
            error = nil
            if let sel = selectedFile, !changes.contains(sel) { selectedFile = nil }
            await loadDiff()
        } catch {
            self.error = String(describing: error)
        }
    }

    private func loadDiff() async {
        guard let path = repoPath else { return }
        diffLoading = true
        defer { diffLoading = false }
        selectedLines = []
        let text = (try? await git.diff(repoPath: path, file: selectedFile?.path, status: selectedFile?.status)) ?? ""
        diffFiles = UnifiedDiff.parse(text)
    }

    private func run(_ action: @escaping (String) async throws -> String) async {
        guard let path = repoPath else { return }
        busy = true
        defer { busy = false }
        do {
            output = try await action(path)
            error = nil
        } catch {
            self.error = error is RemoteGit.GitError ? WorkbenchModel.describe(error) : String(describing: error)
        }
        await reload()
    }

    private func checkout(_ name: String) async {
        await run { path in try await git.checkout(repoPath: path, branch: name); return "" }
    }

    private func confirmDiscard(_ file: RemoteGit.ChangedFile) {
        let alert = NSAlert()
        alert.messageText = String(appLocalized: "Discard changes to \(file.path)?")
        alert.informativeText = String(appLocalized: "This cannot be undone.")
        alert.addButton(withTitle: String(appLocalized: "Discard"))
        alert.addButton(withTitle: String(appLocalized: "Cancel"))
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await run { try await git.discard(repoPath: $0, file: file.path, status: file.status); return "" } }
        }
    }

    private func addComment() {
        let all = diffFiles.flatMap { f in f.hunks.flatMap { h in h.lines.map { (f, $0) } } }
        let picked = all.filter { selectedLines.contains($0.1.id) }
        guard let file = picked.first?.0 else { return }
        let numbers = picked.compactMap { $0.1.newNumber ?? $0.1.oldNumber }
        let range = numbers.min().flatMap { lo in numbers.max().map { lo...$0 } }
        let snippet = picked.map { line in
            (line.1.kind == .addition ? "+" : line.1.kind == .deletion ? "-" : " ") + line.1.text
        }.joined(separator: "\n")
        model.addReviewComment(ReviewComment(path: file.path, lineRange: range, snippet: snippet, note: commentNote))
        commentNote = ""
        selectedLines = []
    }

    private func color(for status: RemoteGit.FileStatus) -> Color {
        switch status {
        case .added, .untracked: .green
        case .deleted: .red
        case .modified, .renamed, .copied: .orange
        case .unmerged: .purple
        case .unknown: .secondary
        }
    }
}

struct DiffFileView: View {
    let file: DiffFile
    @Binding var selectedLines: Set<Int>
    var additionsOnly: Bool = false
    var forceCollapsed: Bool = false
    var onOpenInFiles: (() -> Void)? = nil
    @State private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button { collapsed.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.caption2)
                        PierreFileIconView(path: file.path, size: 14)
                        if file.isNew {
                            Text("NEW")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                        }
                        Text(file.path).font(.callout.monospaced().weight(.semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .t3Tooltip(collapsed ? "Expand file diff" : "Collapse file diff")

                Spacer()
                Text("+\(file.additions)").foregroundStyle(.green)
                if !additionsOnly {
                    Text("−\(file.deletions)").foregroundStyle(.red)
                }

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(file.path, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").font(.caption2)
                }
                .buttonStyle(.borderless)
                .t3Tooltip("Copy path")

                if let onOpenInFiles {
                    Button(action: onOpenInFiles) {
                        Image(systemName: "arrow.up.right.square").font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .t3Tooltip("Open in Files")
                }
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.09))

            if !collapsed {
                if file.isBinary {
                    Text("Binary file").font(.caption).foregroundStyle(.secondary).padding(10)
                }
                ForEach(file.hunks) { hunk in
                    let lines = additionsOnly ? hunk.lines.filter { $0.kind == .addition } : hunk.lines
                    if !lines.isEmpty {
                        Text(hunk.header)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.blue.opacity(0.06))
                        ForEach(lines) { line in
                            DiffLineRow(line: line, selected: selectedLines.contains(line.id))
                                .onTapGesture {
                                    if NSEvent.modifierFlags.contains(.shift), let last = selectedLines.max() {
                                        let ids = lines.map(\.id).filter { $0 >= min(last, line.id) && $0 <= max(last, line.id) }
                                        selectedLines.formUnion(ids)
                                    } else if selectedLines.contains(line.id) {
                                        selectedLines.remove(line.id)
                                    } else {
                                        selectedLines.insert(line.id)
                                    }
                                }
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.7))
        .onChange(of: forceCollapsed) { _, next in collapsed = next }
    }
}

struct DiffLineRow: View {
    let line: DiffFile.Line
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            Text(line.oldNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing).foregroundStyle(.secondary)
            Text(line.newNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing).foregroundStyle(.secondary)
            Text(prefix).frame(width: 16).foregroundStyle(prefixColor)
            Text(line.text.isEmpty ? " " : line.text)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .foregroundStyle(line.kind == .note ? .secondary : .primary)
        .padding(.vertical, 0.5)
        .background(selected ? Color.accentColor.opacity(0.28) : background)
        .contentShape(Rectangle())
        .t3PointerCursor()
    }

    private var prefix: String {
        switch line.kind {
        case .addition: "+"
        case .deletion: "−"
        default: ""
        }
    }

    private var prefixColor: Color {
        switch line.kind {
        case .addition: .green
        case .deletion: .red
        default: .secondary
        }
    }

    private var background: Color {
        switch line.kind {
        case .addition: Color.green.opacity(0.12)
        case .deletion: Color.red.opacity(0.12)
        default: .clear
        }
    }
}

/// What a new pull request is called and where it goes. Empty title: the GitHub CLI takes title and description from the commits.
private struct PullRequestForm: View {
    let status: RemoteGit.PullRequestStatus?
    let branch: String
    let onCreate: (String, String, String, Bool) -> Void

    @State private var title = ""
    @State private var bodyText = ""
    @State private var base = ""
    @State private var draft = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pull request from \(branch)").font(.headline)
            switch status?.cli {
            case .missing?:
                Text("The GitHub CLI (gh) is not installed on that computer. Install it (brew install gh), then sign in with gh auth login.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .loggedOut?:
                Text("The GitHub CLI on that computer is not signed in. Run gh auth login there once.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let problem = status?.problem {
                    Text(problem).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(6)
                }
            default:
                if let problem = status?.problem {
                    Text(problem).font(.caption).foregroundStyle(.orange).lineLimit(4)
                }
                TextField("Title (empty: from the commits)", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .t3IBeamCursor()
                TextField("Description", text: $bodyText, axis: .vertical)
                    .lineLimit(3...8)
                    .textFieldStyle(.roundedBorder)
                    .t3IBeamCursor()
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                TextField("Into branch (empty: the repository's default)", text: $base)
                    .textFieldStyle(.roundedBorder)
                    .t3IBeamCursor()
                Toggle("Draft", isOn: $draft)
                HStack {
                    Spacer()
                    Button("Push and Create") { onCreate(title, bodyText, base, draft) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}
