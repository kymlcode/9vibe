import AppKit
import MacCore
import SwiftUI
import UniformTypeIdentifiers
import VibeTransport
import WorkbenchCore

/// Left sidebar:
/// - Flush surface with NO separate outer border (only one crisp vertical divider to the center pane, like T3 Code).
/// - Two browse modes matching the iOS app (`HomeHubView`): **List (file-tree)** and **Window Cards (grid)**.
/// - **Computer workspaces & sessions** appear ABOVE **Connected Mobile Devices**.
/// - Workspace sessions support **drag-to-reorder**, synced through the host (`reorderSession`) to the iOS Hub and Canvas tab bar.
/// - Settings / Host Dashboard button sits in the bottom-left footer (like T3 Code).
struct SidebarView: View {
    enum BrowseMode: String { case list, window }

    @Bindable var model: WorkbenchModel
    let host: HostModel
    let sidebarWidth: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("workbenchSidebarBrowseMode") private var browseModeRaw: String = BrowseMode.list.rawValue

    @State private var collapsedComputers: Set<UUID> = []
    @State private var collapsedWorkspaces: Set<String> = []
    @State private var collapsedPhones: Set<String> = []
    @State private var visibleHistoryWorkspaces: Set<String> = []
    @State private var expandedHistoryWorkspaces: Set<String> = []
    @State private var resumingHistoryID: String?
    @State private var draggingTerminalID: String?

    @State private var renaming: SessionRow?
    @State private var renameText = ""
    @State private var renamingComputer: ComputerProfile?
    @State private var renamingWorkspace: (session: ComputerSession, id: String, name: String)?
    @State private var newWorkspaceSession: ComputerSession?
    @State private var closing: ClosingSession?
    @State private var workingFolders: WorkingFoldersTarget?
    @State private var newAgentAfterFolders: NewAgentPreset?
    @State private var folderError: String?
    @State private var closingOther: (session: ComputerSession, ids: [String])?

    private var browseMode: BrowseMode { BrowseMode(rawValue: browseModeRaw) ?? .list }

    /// Online mobile/external devices connected to this Mac's host (excluding this Mac's own workbench deviceId).
    private var connectedPhones: [(deviceId: String, label: String, ip: String?)] {
        var seen = Set<String>()
        var out: [(String, String, String?)] = []
        for conn in host.connections {
            guard let devId = conn.deviceId, !devId.isEmpty, devId != model.deviceId, !seen.contains(devId) else { continue }
            seen.insert(devId)
            let approvedLabel = host.approved.first { $0.deviceId == devId }?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultName: String = devId.lowercased().hasPrefix("ios")
                ? String(appLocalized: "iPhone / iPad")
                : String(appLocalized: "Mobile Device")
            let name = (approvedLabel?.isEmpty == false) ? approvedLabel! : "\(defaultName) (\(devId.prefix(8)))"
            out.append((devId, name, conn.ip))
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            sidebarTopHeader
            searchField

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.thisMac == nil {
                        ThisMacPairingCard(model: model, host: host)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    }

                    // Computer workspaces & sessions ALWAYS appear ABOVE connected mobile devices.
                    ForEach(model.computers) { profile in
                        computerSection(profile)
                    }

                    if !connectedPhones.isEmpty {
                        Divider().opacity(0.45).padding(.horizontal, 10).padding(.vertical, 6)
                        connectedPhonesSection
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(SidebarScrollerHider().frame(width: 0, height: 0))
            }
            .scrollIndicators(.hidden)
            .overlay(alignment: .top) { SidebarScrollEdgeFade(edge: .top, height: 12) }
            .overlay(alignment: .bottom) { SidebarScrollEdgeFade(edge: .bottom, height: 14) }

            footer
        }
        .sheet(item: Binding(
            get: { newWorkspaceSession.map { NewWorkspaceTarget(session: $0) } },
            set: { newWorkspaceSession = $0?.session }
        )) { target in
            NewWorkspaceSheet(session: target.session)
        }
        .alert("Rename session", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let row = renaming, let session = model.session(for: row.computerID) {
                    let text = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { Task { try? await session.renameTerminal(row.terminalID, to: text) } }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Rename computer", isPresented: Binding(get: { renamingComputer != nil }, set: { if !$0 { renamingComputer = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let p = renamingComputer { model.renameComputer(p, to: renameText) }
                renamingComputer = nil
            }
            Button("Cancel", role: .cancel) { renamingComputer = nil }
        }
        .alert("Rename folder", isPresented: Binding(get: { renamingWorkspace != nil }, set: { if !$0 { renamingWorkspace = nil } })) {
            TextField("Folder name", text: $renameText)
            Button("Save") {
                if let target = renamingWorkspace {
                    let next = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty { Task { try? await target.session.renameWorkspace(target.id, to: next) } }
                }
                renamingWorkspace = nil
            }
            Button("Cancel", role: .cancel) { renamingWorkspace = nil }
        }
        .confirmationDialog("Close this session?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                            titleVisibility: .visible) {
            if let item = closing {
                Button(item.folder == nil ? "Close Session" : "Close Session, Keep Folder", role: .destructive) {
                    closing = nil
                    Task { await model.closeTerminal(item.row) }
                }
                if let folder = item.folder {
                    Button("Close Session and Delete Folder", role: .destructive) {
                        closing = nil
                        Task {
                            do { try await model.closeTerminal(item.row, deleting: folder.worktree, losses: folder.losses) } catch {
                                folderError = WorkbenchModel.describe(error)
                            }
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) { closing = nil }
        } message: {
            if let item = closing, let folder = item.folder {
                Text(verbatim: String(appLocalized: "This ends the terminal (and the agent in it) on the computer.") + "\n\n"
                    + folder.losses.text(branch: item.row.summary.git?.branch, besides: item.row.terminalID))
            } else {
                Text("This ends the terminal (and the agent in it) on the computer.")
            }
        }
        .alert("The working folder was not deleted", isPresented: Binding(get: { folderError != nil }, set: { if !$0 { folderError = nil } })) {
            Button("OK") { folderError = nil }
        } message: {
            Text(verbatim: folderError ?? "")
        }
        .sheet(item: $workingFolders, onDismiss: {
            if let preset = newAgentAfterFolders { model.presentNewAgent(preset: preset) }
            newAgentAfterFolders = nil
        }) { target in
            WorkingFoldersSheet(target: target) { newAgentAfterFolders = $0 }
        }
        .confirmationDialog("Close all terminals outside workspaces?",
                            isPresented: Binding(get: { closingOther != nil }, set: { if !$0 { closingOther = nil } }),
                            titleVisibility: .visible) {
            if let target = closingOther {
                Button("Close all (\(target.ids.count))", role: .destructive) {
                    let s = target.session
                    let ids = target.ids
                    closingOther = nil
                    Task { await s.closeTerminals(ids) }
                }
            }
            Button("Cancel", role: .cancel) { closingOther = nil }
        } message: {
            Text("Ends all terminal sessions not belonging to any workspace folder. Sessions inside workspace folders stay untouched.")
        }
    }

    // MARK: top header (with List / Window browse mode toggle) & search

    private var sidebarTopHeader: some View {
        HStack(spacing: 5) {
            // Leave comfortable breathing room clear of macOS traffic lights (x = 14...66).
            Spacer().frame(width: 74)
            Image("TaoHorizontal")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(height: 24)
                .allowsHitTesting(false)
                .accessibilityLabel("TAO")
            Circle()
                .fill(host.isRunning ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
                .allowsHitTesting(false)
            Spacer()
            // Switch between File-list mode and Window-card mode (matching iOS HomeHubView)
            TopBarIconButton(
                symbol: browseMode == .list ? "square.grid.2x2" : "list.bullet",
                active: false,
                help: browseMode == .list ? "Switch to window mode" : "Switch to list mode"
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    browseModeRaw = (browseMode == .list ? BrowseMode.window : BrowseMode.list).rawValue
                }
            }
            TopBarIconButton(symbol: "sidebar.left", help: "Hide sidebar", shortcut: "⌥⌘S") {
                withAnimation(WorkbenchTheme.panelAnimation) { model.showSidebar = false }
            }
        }
        .padding(.trailing, 8)
        .frame(height: 40)
        .background(WindowDragArea())
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("Filter sessions", text: $model.sidebarFilter)
                .textFieldStyle(.plain)
                .font(.callout)
                .t3IBeamCursor()
            if !model.sidebarFilter.isEmpty {
                Button { model.sidebarFilter = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .t3Tooltip("Clear filter")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    // MARK: computers → iOS-style workspaces → sessions (with drag-to-reorder)

    @ViewBuilder
    private func computerSection(_ profile: ComputerProfile) -> some View {
        let session = model.session(for: profile.id)
        let isExpanded = !collapsedComputers.contains(profile.id)

        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded { collapsedComputers.insert(profile.id) } else { collapsedComputers.remove(profile.id) }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)

                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: profile.kind == .thisMac ? "laptopcomputer" : "desktopcomputer")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.9))
                        Circle()
                            .fill(dotColor(for: session))
                            .frame(width: 6.5, height: 6.5)
                            .offset(x: 2, y: 1.5)
                    }

                    Text(profile.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)

                    if let session, session.isConnected {
                        let counts = session.activityCounts
                        if counts.blocked > 0 {
                            activityChip(count: counts.blocked, symbol: "exclamationmark.bubble.fill", tint: .orange)
                        }
                        if counts.working > 0 {
                            activityChip(count: counts.working, symbol: "sparkles", tint: .accentColor)
                        }
                        if counts.done > 0 {
                            activityChip(count: counts.done, symbol: "checkmark.circle.fill", tint: .green)
                        }
                    }

                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(isExpanded ? "Collapse computer" : "Expand computer")

            if let session, session.isConnected {
                Button {
                    model.requireSignIn(reason: String(appLocalized: "Sign in to create a workspace folder.")) {
                        newWorkspaceSession = session
                    }
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .t3Tooltip("New workspace folder")

                Button {
                    model.openInspectorPanel(.files)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .t3Tooltip("Browse Files")
            }

            Menu {
                if let session, session.isConnected {
                    Button {
                        model.requireSignIn(reason: String(appLocalized: "Sign in to create a workspace folder.")) {
                            newWorkspaceSession = session
                        }
                    } label: { Label("New workspace folder", systemImage: "folder.badge.plus") }
                    Button {
                        model.presentNewAgent(preset: NewAgentPreset(computerID: profile.id, workspaceId: nil, workspaceName: nil, cwd: nil))
                    } label: { Label("New terminal", systemImage: "plus") }
                    Button { model.openInspectorPanel(.desktop) } label: { Label("Remote Desktop", systemImage: "display") }
                    Button { model.openInspectorPanel(.quota) } label: { Label("Usage", systemImage: "chart.xyaxis.line") }
                    let ungrouped = ungroupedIDs(for: session)
                    if !ungrouped.isEmpty {
                        Button(role: .destructive) { closingOther = (session, ungrouped) } label: {
                            Label("Close all other terminals", systemImage: "xmark.circle")
                        }
                    }
                    Divider()
                }
                Button { renameText = profile.name; renamingComputer = profile } label: { Label("Rename computer", systemImage: "pencil") }
                if let session {
                    if session.isConnected {
                        Button { Task { await session.refreshTerminals() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    } else {
                        Button { Task { await session.retry() } } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    }
                }
                Divider()
                Button(role: .destructive) { model.removeComputer(profile) } label: { Label("Remove from Workbench", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .t3Tooltip("Computer actions")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)

        if isExpanded {
            if let session, session.isConnected || session.showsRememberedLists {
                let groups = SessionGrouping.byWorkspace(
                    rows: model.rows(for: profile.id),
                    workspaces: session.workspaces,
                    emptyWorkspaceTitle: String(appLocalized: "Workspace"),
                    otherTerminalsTitle: String(appLocalized: "Other terminals")
                )
                // Last time's list while the connection is on its way: to look at, not yet to use.
                ForEach(groups) { group in
                    workspaceGroupView(group, profile: profile, session: session)
                }
                .disabled(!session.isConnected)
                .opacity(session.isConnected ? 1 : 0.6)
            } else if let session {
                ComputerPhaseRow(session: session)
                    .padding(.leading, 26)
                    .padding(.trailing, 10)
                    .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private func workspaceGroupView(_ group: SessionGrouping.WorkspaceGroup, profile: ComputerProfile, session: ComputerSession) -> some View {
        let key = "\(profile.id.uuidString):\(group.id)"
        let expanded = !collapsedWorkspaces.contains(key)
        let discovered = session.visibleHistory(forWorkspaceKey: group.id)
        let isHistoryVisible = visibleHistoryWorkspaces.contains(key)
        let canToggleHistory = group.workspaceId != nil || !discovered.isEmpty
        let isOtherWithSessions = group.workspaceId == nil && !group.rows.isEmpty

        HStack(spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if expanded { collapsedWorkspaces.insert(key) } else { collapsedWorkspaces.remove(key) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 11)
                    Image(systemName: group.workspaceId == nil ? "terminal" : "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(verbatim: group.title.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                    Text(verbatim: "\(group.rows.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(expanded ? "Collapse workspace" : "Expand workspace")

            if isOtherWithSessions {
                Button {
                    closingOther = (session, group.rows.map(\.terminalID))
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "xmark.circle").font(.system(size: 10, weight: .semibold))
                        Text("Close all").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .t3Tooltip("Close all terminals outside workspaces")
            }

            if canToggleHistory {
                Button {
                    toggleHistory(key: key, group: group, session: session)
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 9.5, weight: .semibold))
                        Text("History").font(.system(size: 10, weight: .semibold))
                        if !discovered.isEmpty {
                            Text(verbatim: "\(discovered.count)").font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        }
                    }
                    .foregroundStyle(isHistoryVisible ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(isHistoryVisible ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .t3Tooltip(isHistoryVisible ? "Hide external & past sessions" : "Show external & past sessions")
            }

            Button {
                model.presentNewAgent(preset: NewAgentPreset(computerID: profile.id, workspaceId: group.workspaceId,
                                                             workspaceName: group.title, cwd: group.path))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .t3Tooltip("New terminal in this workspace")

            Menu {
                Button {
                    model.presentNewAgent(preset: NewAgentPreset(computerID: profile.id, workspaceId: group.workspaceId,
                                                                 workspaceName: group.title, cwd: group.path))
                } label: { Label("New terminal", systemImage: "plus") }
                if canToggleHistory {
                    Button { toggleHistory(key: key, group: group, session: session) } label: {
                        Label(isHistoryVisible ? "Hide external & past sessions" : "Show external & past sessions",
                              systemImage: "clock.arrow.circlepath")
                    }
                }
                if isOtherWithSessions {
                    Button(role: .destructive) { closingOther = (session, group.rows.map(\.terminalID)) } label: {
                        Label("Close all other terminals", systemImage: "xmark.circle")
                    }
                }
                if let path = group.path {
                    Button { model.openInspectorPanel(.files, focusPath: path) } label: { Label("Open folder", systemImage: "folder") }
                    Button {
                        workingFolders = WorkingFoldersTarget(session: session, project: path, title: group.title, workspaceId: group.workspaceId)
                    } label: { Label("Working Folders…", systemImage: "arrow.triangle.branch") }
                    if profile.kind == .thisMac {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                            Label("Reveal in Finder", systemImage: "finder")
                        }
                    }
                }
                if let wsId = group.workspaceId {
                    Divider()
                    Button {
                        renameText = group.title
                        renamingWorkspace = (session, wsId, group.title)
                    } label: { Label("Rename folder", systemImage: "pencil") }
                    Button(role: .destructive) {
                        Task { try? await session.deleteWorkspace(wsId) }
                    } label: { Label("Delete folder", systemImage: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .t3Tooltip("Workspace actions")
        }
        .padding(.leading, browseMode == .window ? 12 : 20)
        .padding(.trailing, 8)
        .padding(.top, 5)
        .padding(.bottom, 2)

        if expanded {
            if browseMode == .window {
                windowGridContent(group, profile: profile, session: session)
            } else {
                ForEach(group.rows) { row in
                    sessionRowView(row, group: group, profile: profile, session: session)
                }
            }

            if isHistoryVisible {
                workspaceHistoryView(discovered, group: group, key: key, profile: profile, session: session)
            }

            Button {
                model.presentNewAgent(preset: NewAgentPreset(computerID: profile.id, workspaceId: group.workspaceId,
                                                             workspaceName: group.title, cwd: group.path))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 11))
                    Text("New terminal").font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(.leading, browseMode == .window ? 16 : 38)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Start a new terminal or agent in this workspace")
        }
    }

    // MARK: list row & window card (both drag-to-reorderable, synced across devices)

    private func sessionRowView(_ row: SessionRow, group: SessionGrouping.WorkspaceGroup, profile: ComputerProfile, session: ComputerSession) -> some View {
        let sel = SessionSelection(computerID: row.computerID, terminalID: row.terminalID)
        let isSelected = model.selection == sel
        let cleanName = AgentKind.cleanTitle(row.summary.name, agent: row.agent)
        let rowAgents = AgentKind.resolveAll(agentsUsed: row.summary.agentsUsed, agent: row.summary.agent ?? row.agent?.id)

        return HStack(spacing: 8) {
            Button { model.selection = sel } label: {
                HStack(spacing: 8) {
                    AgentStatusDot(state: row.status?.state, size: 6.5)
                    StackedAgentIconsView(agents: rowAgents, size: 16)
                    Text(verbatim: cleanName)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let branch = row.ownBranch {
                        Label { Text(verbatim: branch).truncationMode(.middle) } icon: { Image(systemName: "arrow.triangle.branch").font(.system(size: 8.5)) }
                            .labelStyle(TightLabelStyle())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(minWidth: 28)
                    }
                    Spacer(minLength: 4)
                    AgentStatusBadge(state: row.status?.state)
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(verbatim: cleanName, side: .right)
        }
        .padding(.leading, 32)
        .padding(.trailing, 10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                .padding(.horizontal, 6)
        )
        .opacity(draggingTerminalID == row.terminalID ? 0.45 : 1)
        .onDrag {
            draggingTerminalID = row.terminalID
            return NSItemProvider(object: row.terminalID as NSString)
        }
        .onDrop(of: [.plainText], delegate: SessionReorderDropDelegate(
            targetID: row.terminalID,
            groupIDs: group.rows.map(\.terminalID),
            draggingID: $draggingTerminalID,
            onReorder: { newOrder in
                Task { try? await session.reorderTerminals(newOrder) }
            }
        ))
        .contextMenu { rowMenu(row, profile: profile, session: session) }
    }

    private func windowGridContent(_ group: SessionGrouping.WorkspaceGroup, profile: ComputerProfile, session: ComputerSession) -> some View {
        // Compute exact equal-pixel column widths from `sidebarWidth` rather than `.adaptive(minimum:)`,
        // avoiding macOS SwiftUI's bug where column 0 stretches wider than subsequent columns while resizing.
        let horizontalPadding: CGFloat = 10
        let spacing: CGFloat = 8
        let minCardWidth: CGFloat = 112
        let innerWidth = max(minCardWidth, sidebarWidth - horizontalPadding * 2)
        let columnCount = max(1, Int(floor((innerWidth + spacing) / (minCardWidth + spacing))))
        let cardWidth = floor((innerWidth - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount))
        let columns = Array(
            repeating: GridItem(.fixed(cardWidth), spacing: spacing, alignment: .top),
            count: columnCount
        )
        return LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
            ForEach(group.rows) { row in
                sessionWindowCard(row, group: group, profile: profile, session: session, cardWidth: cardWidth)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 4)
    }

    private func sessionWindowCard(
        _ row: SessionRow,
        group: SessionGrouping.WorkspaceGroup,
        profile: ComputerProfile,
        session: ComputerSession,
        cardWidth: CGFloat
    ) -> some View {
        let sel = SessionSelection(computerID: row.computerID, terminalID: row.terminalID)
        let isSelected = model.selection == sel
        let cleanName = AgentKind.cleanTitle(row.summary.name, agent: row.agent)
        let cardTheme = WorkbenchTheme.IOSCardPalette.forScheme(colorScheme)
        let cardAgents = AgentKind.resolveAll(agentsUsed: row.summary.agentsUsed, agent: row.summary.agent ?? row.agent?.id)

        return Button { model.selection = sel } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Miniature window titlebar with traffic lights & exact iOS AppTheme.surfaceElevated chrome
                HStack(spacing: 4) {
                    HStack(spacing: 3) {
                        Circle().fill(Color(red: 1, green: 95 / 255, blue: 86 / 255)).frame(width: 6, height: 6)
                        Circle().fill(Color(red: 1, green: 189 / 255, blue: 46 / 255)).frame(width: 6, height: 6)
                        Circle().fill(Color(red: 39 / 255, green: 201 / 255, blue: 63 / 255)).frame(width: 6, height: 6)
                    }
                    StackedAgentIconsView(agents: cardAgents, size: 11.5, maxVisible: 3)
                    Text(verbatim: cleanName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(cardTheme.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 7)
                .frame(height: 25)
                .background(cardTheme.surfaceElevated)

                // Card interior matching iOS HomeHubView.sessionGridCard (AppTheme.background / muted / accent)
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if let branch = row.ownBranch {
                            Label { Text(verbatim: branch) } icon: { Image(systemName: "arrow.triangle.branch").font(.system(size: 9)) }
                                .labelStyle(TightLabelStyle())
                        } else {
                            Text(verbatim: shortFolder(row.folder))
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(cardTheme.muted)
                    .lineLimit(1)
                    Text(verbatim: row.agent?.command.map { "$ \($0)" } ?? "$ \(row.summary.shellLabel ?? "zsh")")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(row.agent == .claude ? ClaudePixelMascot.terracotta : cardTheme.accent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        AgentStatusDot(state: row.status?.state, size: 5.5)
                        Text(row.section.title)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(row.section == .needsInput ? .orange : (row.section == .working ? cardTheme.accent : cardTheme.muted))
                            .lineLimit(1)
                    }
                }
                .padding(7.5)
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
                .background(cardTheme.background)
            }
            .frame(width: cardWidth)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? cardTheme.foreground.opacity(0.42) : cardTheme.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(isSelected ? 0.12 : 0.035), radius: isSelected ? 3 : 1, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .t3Tooltip(verbatim: cleanName, side: .top)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .opacity(draggingTerminalID == row.terminalID ? 0.45 : 1)
        .onDrag {
            draggingTerminalID = row.terminalID
            return NSItemProvider(object: row.terminalID as NSString)
        }
        .onDrop(of: [.plainText], delegate: SessionReorderDropDelegate(
            targetID: row.terminalID,
            groupIDs: group.rows.map(\.terminalID),
            draggingID: $draggingTerminalID,
            onReorder: { newOrder in
                Task { try? await session.reorderTerminals(newOrder) }
            }
        ))
        .contextMenu { rowMenu(row, profile: profile, session: session) }
    }

    /// A session with a folder of its own is asked about together with it, so the person first sees what is in there.
    private func askToClose(_ row: SessionRow, session: ComputerSession) {
        guard let worktree = row.taskFolder else { closing = ClosingSession(row: row); return }
        Task {
            let losses = try? await session.git.losses(removing: worktree.path, of: worktree.main, timeout: 5)
            // Another session may have been asked about meanwhile.
            if closing == nil { closing = ClosingSession(row: row, folder: losses.map { (worktree, $0) }) }
        }
    }

    private func shortFolder(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "~" }
        let parts = path.split(separator: "/")
        if parts.count <= 2 { return path }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }

    // MARK: connected mobile devices (positioned BELOW computer workspaces)

    @ViewBuilder
    private var connectedPhonesSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Connected Mobile Devices")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(connectedPhones.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 2)

            ForEach(connectedPhones, id: \.deviceId) { phone in
                connectedPhoneGroup(phone)
            }
        }
    }

    @ViewBuilder
    private func connectedPhoneGroup(_ phone: (deviceId: String, label: String, ip: String?)) -> some View {
        let expanded = !collapsedPhones.contains(phone.deviceId)
        let phoneSessions = filteredLocalSessionsForPhone()

        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if expanded { collapsedPhones.insert(phone.deviceId) } else { collapsedPhones.remove(phone.deviceId) }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "iphone")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.9))
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                        .offset(x: 2, y: 1)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(phone.label)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if let ip = phone.ip, !ip.isEmpty {
                        Text(ip)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text("\(phoneSessions.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .t3Tooltip(expanded ? "Collapse device sessions" : "Expand device sessions")

        if expanded {
            if phoneSessions.isEmpty {
                Text("No active sessions on this device")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 32)
                    .padding(.vertical, 3)
            } else {
                ForEach(phoneSessions) { item in
                    let isSelected = model.thisMac.map { model.selection == SessionSelection(computerID: $0.id, terminalID: item.id) } ?? false
                    Button {
                        model.openLocalHostSession(item.id)
                    } label: {
                        HStack(spacing: 8) {
                            AgentStatusDot(state: item.state, size: 6.5)
                            AgentIconView(agent: item.agent, size: 16)
                            Text(verbatim: AgentKind.cleanTitle(item.name, agent: item.agent))
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            AgentStatusBadge(state: item.state)
                        }
                        .padding(.leading, 28)
                        .padding(.trailing, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip(verbatim: AgentKind.cleanTitle(item.name, agent: item.agent), side: .right)
                }
            }
        }
    }

    private struct PhoneSessionDisplay: Identifiable {
        let id: String
        let name: String
        let agent: AgentKind?
        let state: TerminalSession.AgentStatus.State?
    }

    private func filteredLocalSessionsForPhone() -> [PhoneSessionDisplay] {
        let q = model.sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mac = model.thisMac, let s = model.session(for: mac.id), s.isConnected {
            return model.rows(for: mac.id).map { row in
                PhoneSessionDisplay(id: row.terminalID, name: row.summary.name, agent: row.agent, state: row.status?.state)
            }
        }
        let raw = host.sessions.map { item in
            PhoneSessionDisplay(
                id: item.id,
                name: item.name,
                agent: AgentKind.resolve(item.agent),
                state: TerminalSession.AgentStatus.State(rawValue: item.normalizedStatus)
            )
        }
        guard !q.isEmpty else { return raw }
        return raw.filter {
            $0.name.localizedCaseInsensitiveContains(q) || ($0.agent?.displayName.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    // MARK: history & context menu

    @ViewBuilder
    private func workspaceHistoryView(
        _ items: [TerminalSession.AgentHistoryItem],
        group: SessionGrouping.WorkspaceGroup,
        key: String,
        profile: ComputerProfile,
        session: ComputerSession
    ) -> some View {
        let showAll = expandedHistoryWorkspaces.contains(key)
        let visible = showAll ? items : Array(items.prefix(5))

        HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 10)).foregroundStyle(.secondary)
            Text("External & past sessions").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text("(\(items.count))").font(.caption2.monospaced()).foregroundStyle(.secondary)
            Spacer()
            if items.count > 5 {
                Button(showAll ? "Less" : "Show all") {
                    if showAll { expandedHistoryWorkspaces.remove(key) } else { expandedHistoryWorkspaces.insert(key) }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .t3Tooltip(showAll ? "Show fewer history items" : "Show all history items")
            }
        }
        .padding(.leading, 34)
        .padding(.trailing, 12)
        .padding(.top, 4)

        if items.isEmpty {
            Text("No external or past sessions in this folder yet")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.leading, 34)
                .padding(.vertical, 3)
        } else {
            ForEach(visible) { item in
                let kind = AgentKind.resolve(item.agent)
                let isBusy = resumingHistoryID == item.id
                Button {
                    guard !isBusy else { return }
                    model.requireSignIn(reason: String(appLocalized: "Sign in to resume an agent session.")) {
                        resumingHistoryID = item.id
                        Task {
                            defer { resumingHistoryID = nil }
                            try? await model.resume(item, on: profile.id, workspaceId: group.workspaceId, cwd: group.path)
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        if item.isLive {
                            Circle().fill(Color.cyan).frame(width: 6, height: 6)
                        } else {
                            Image(systemName: "clock").font(.system(size: 9.5)).foregroundStyle(.secondary).frame(width: 6)
                        }
                        AgentIconView(agent: kind, size: 14)
                        Text(verbatim: item.title).font(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        if isBusy {
                            TaoGeometricLoader(size: .mini)
                        } else {
                            Text(item.agent == "tmux" ? "Attach" : "Resume")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.leading, 32)
                    .padding(.trailing, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .t3Tooltip(item.agent == "tmux" ? "Attach to tmux session" : "Resume past agent conversation", side: .right)
                .disabled((item.resume == nil && item.openSessionId == nil) || isBusy)
            }
        }
    }

    @ViewBuilder
    private func rowMenu(_ row: SessionRow, profile: ComputerProfile, session: ComputerSession) -> some View {
        Button("Open as Conversation") {
            model.selection = SessionSelection(computerID: row.computerID, terminalID: row.terminalID)
            model.centerMode = .conversation
        }
        Button("Open as Terminal") {
            model.selection = SessionSelection(computerID: row.computerID, terminalID: row.terminalID)
            model.centerMode = .terminal
        }
        Divider()
        Button("Rename…") { renameText = row.summary.name; renaming = row }
        if !session.workspaces.isEmpty {
            Menu("Move to Workspace") {
                ForEach(session.workspaces) { ws in
                    Button(ws.name) { Task { try? await session.moveTerminal(row.terminalID, toWorkspace: ws.id) } }
                }
                Divider()
                Button("Other terminals") { Task { try? await session.moveTerminal(row.terminalID, toWorkspace: nil) } }
            }
        }
        if let folder = row.folder {
            Button("Open Folder in Files") { model.openInspectorPanel(.files, focusPath: folder) }
            Button("Copy Folder Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder, forType: .string)
            }
            if profile.kind == .thisMac {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
            }
        }
        Divider()
        Button("Close Session…", role: .destructive) { askToClose(row, session: session) }
    }

    // MARK: bottom-left footer (Settings on bottom-left, like T3 Code)

    private var footer: some View {
        HStack(spacing: 6) {
            // T3 Code-style Account / Sign In trigger in bottom-left sidebar footer
            Button {
                if model.auth.isSignedIn {
                    model.showingAccountSheet = true
                } else {
                    model.openWelcomeSignIn()
                }
            } label: {
                HStack(spacing: 7) {
                    if let user = model.auth.user {
                        MacUserAvatarView(user: user, size: 22)
                        Text(verbatim: user.primaryLabel)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(1)
                    } else {
                        Image(systemName: "arrow.right.to.line")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Sign In")
                            .font(.callout)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(model.auth.isSignedIn ? "Account & Subscription" : "Sign in to TAO")

            Spacer(minLength: 2)

            Button { MainWindow.show() } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                    Circle()
                        .fill(host.isRunning ? Color.green : Color.orange)
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: -2, y: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Settings & Host Dashboard", shortcut: "⌘,")

            Button { model.requestAddComputer() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Add Computer")
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    // MARK: helpers

    private func toggleHistory(key: String, group: SessionGrouping.WorkspaceGroup, session: ComputerSession) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if visibleHistoryWorkspaces.contains(key) {
                visibleHistoryWorkspaces.remove(key)
                expandedHistoryWorkspaces.remove(key)
            } else {
                collapsedWorkspaces.remove(key)
                visibleHistoryWorkspaces.insert(key)
                Task { await session.refreshHistory(forWorkspaceKey: group.id, cwd: group.path) }
            }
        }
    }

    private func ungroupedIDs(for session: ComputerSession) -> [String] {
        let known = Set(session.workspaces.map(\.id))
        return session.terminals.filter { t in
            guard let wsId = t.workspaceId else { return true }
            return !known.contains(wsId)
        }.map(\.id)
    }

    private func activityChip(count: Int, symbol: String, tint: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold))
            Text(verbatim: "\(count)").font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(tint.opacity(0.14), in: Capsule())
    }

    private func dotColor(for session: ComputerSession?) -> Color {
        switch session?.phase {
        case .connected: .green
        case .connecting, .awaitingApproval: .yellow
        case .failed: session?.isReconnecting == true ? .yellow : .red
        default: .gray
        }
    }
}

/// Handles drag-and-drop session reordering inside a workspace group.
private struct SessionReorderDropDelegate: DropDelegate {
    let targetID: String
    let groupIDs: [String]
    @Binding var draggingID: String?
    let onReorder: ([String]) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingID, dragged != targetID,
              let from = groupIDs.firstIndex(of: dragged),
              let to = groupIDs.firstIndex(of: targetID) else { return }
        var updated = groupIDs
        let item = updated.remove(at: from)
        updated.insert(item, at: to)
        withAnimation(.easeInOut(duration: 0.15)) {
            onReorder(updated)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

private struct NewWorkspaceTarget: Identifiable {
    let id = UUID()
    let session: ComputerSession
}

/// Create a new workspace folder on the chosen computer (matches iOS `DirectoryPickerSheet`).
private struct NewWorkspaceSheet: View {
    let session: ComputerSession
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var path = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Workspace Folder").font(.title3.weight(.semibold))
            TextField("Folder path", text: $path)
                .textFieldStyle(.roundedBorder)
                .t3IBeamCursor()
                .onChange(of: path) { _, next in
                    let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name.isEmpty && !trimmed.isEmpty {
                        name = (trimmed as NSString).lastPathComponent
                    }
                }
            if session.profile.kind == .thisMac {
                Button("Choose Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url {
                        path = url.path
                        if name.isEmpty { name = url.lastPathComponent }
                    }
                }
                .t3Tooltip("Browse local folders in Finder")
            }
            TextField("Workspace name", text: $name)
                .textFieldStyle(.roundedBorder)
                .t3IBeamCursor()
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .t3Tooltip("Cancel", shortcut: "Esc")
                Button {
                    busy = true
                    error = nil
                    let wsName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let wsPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        do {
                            try await session.createWorkspace(name: wsName, path: wsPath.isEmpty ? nil : wsPath)
                            dismiss()
                        } catch {
                            self.error = String(describing: error)
                        }
                        busy = false
                    }
                } label: {
                    if busy { TaoGeometricLoader(size: .small) } else { Text("Create") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .t3Tooltip("Create workspace folder", shortcut: "⏎")
                .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

extension SessionSection {
    var title: LocalizedStringKey {
        switch self {
        case .needsInput: "Needs you"
        case .working: "Working"
        case .done: "Finished"
        case .idle: "Idle"
        }
    }

    var tint: Color {
        switch self {
        case .needsInput: .orange
        case .working: .blue
        case .done: .green
        case .idle: .secondary
        }
    }
}

struct ComputerPhaseRow: View {
    let session: ComputerSession

    var body: some View {
        HStack(spacing: 8) {
            switch session.phase {
            case .connecting, .idle:
                if session.profile.kind == .thisMac, HostModel.shared.isStopped {
                    Image(systemName: "power")
                    Text("TAO is not running on this Mac")
                } else {
                    TaoGeometricLoader(size: .small)
                    Text("Connecting…")
                }
            case .awaitingApproval:
                Image(systemName: "lock.shield")
                Text("Waiting for approval (\(session.deviceCode))")
            case .failed(let f):
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(WorkbenchModel.describe(f)).lineLimit(2)
                Spacer()
                Button("Retry") { Task { await session.retry() } }.controlSize(.small)
                    .t3Tooltip("Retry connection")
            case .connected:
                EmptyView()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct ThisMacPairingCard: View {
    let model: WorkbenchModel
    let host: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Connect this Mac", systemImage: "laptopcomputer.and.arrow.down")
                .font(.callout.weight(.semibold))
            Text("Pair the workbench with the host running here to see and drive its agents.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                model.requestPairThisMac()
            } label: {
                if model.pairingThisMac { TaoGeometricLoader(size: .small) } else { Text("Connect") }
            }
            .controlSize(.small)
            .t3Tooltip("Connect the workbench to this Mac's host")
            .disabled(model.pairingThisMac || (model.auth.isSignedIn && !host.isRunning))
            if let error = model.pairingError {
                Text(error).font(.caption2).foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// AppKit-level scroller suppressor that guarantees the left sidebar `ScrollView` never renders a vertical
/// or horizontal scrollbar, even when macOS system scroller style is set to "Always" (mouse connected).
private struct SidebarScrollerHider: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = PassthroughAnchorNSView(frame: .zero)
        DispatchQueue.main.async { context.coordinator.attach(from: v) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { context.coordinator.attach(from: nsView) }
    }

    final class Coordinator: NSObject {
        weak var scrollView: NSScrollView?

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func attach(from view: NSView) {
            var cur: NSView? = view.superview
            while let v = cur {
                if let sv = v as? NSScrollView {
                    apply(to: sv)
                    guard sv !== scrollView else { return }
                    NotificationCenter.default.removeObserver(self)
                    scrollView = sv
                    sv.postsFrameChangedNotifications = true
                    NotificationCenter.default.addObserver(
                        self,
                        selector: #selector(reapply),
                        name: NSView.frameDidChangeNotification,
                        object: sv
                    )
                    NotificationCenter.default.addObserver(
                        self,
                        selector: #selector(reapply),
                        name: NSScroller.preferredScrollerStyleDidChangeNotification,
                        object: nil
                    )
                    return
                }
                cur = v.superview
            }
        }

        @objc private func reapply() {
            if let sv = scrollView { apply(to: sv) }
        }

        private func apply(to sv: NSScrollView) {
            if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
            if !sv.autohidesScrollers { sv.autohidesScrollers = true }
            if sv.hasVerticalScroller { sv.hasVerticalScroller = false }
            if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false }
            sv.verticalScroller?.alphaValue = 0
            sv.verticalScroller?.isHidden = true
            sv.horizontalScroller?.alphaValue = 0
            sv.horizontalScroller?.isHidden = true
        }
    }
}

/// Icon and text close together, for a branch inside a row.
private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2.5) { configuration.icon; configuration.title }
    }
}
