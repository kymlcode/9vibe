import SwiftUI
import VibeTransport

/// Default home screen: shows saved computers, their project workspaces and live sessions (in Tree List or 2-column
/// Grid preview cards), with rename computer, new workspace folder, new terminal (Terminal / Claude CLI / ChatGPT CLI +
/// custom name), and a floating bottom bar to switch between Sessions, Canvas, Remote Desktop and Settings.
struct HomeHubView: View {
    enum ViewMode: String { case list, grid }

    private struct TerminalTarget: Identifiable {
        let id = UUID()
        let profile: HostProfile
        let session: HostSession
        let workspaceId: String?
        let workspaceName: String?
        let cwd: String?
    }

    private struct WorkspaceTarget: Identifiable {
        let id = UUID()
        let session: HostSession
    }

    private struct RenameWorkspaceTarget: Identifiable {
        let id: String
        let session: HostSession
        let currentName: String
    }

    @Environment(AppModel.self) private var app
    @AppStorage("hubViewMode") private var viewModeRaw: String = ViewMode.list.rawValue
    @State private var adding = false
    @State private var collapsedComputers: Set<UUID> = []
    @State private var collapsedWorkspaces: Set<String> = []
    @State private var didAutoActivate = false

    @State private var newTerminalTarget: TerminalTarget?
    @State private var newWorkspaceTarget: WorkspaceTarget?
    @State private var renamingComputer: HostProfile?
    @State private var renameComputerText = ""
    @State private var renamingWorkspace: RenameWorkspaceTarget?
    @State private var renameWorkspaceText = ""

    private var viewMode: ViewMode { ViewMode(rawValue: viewModeRaw) ?? .list }

    private static let surface = Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255)
    private static let activeAmber = Color(red: 235 / 255, green: 164 / 255, blue: 68 / 255)

    var body: some View {
        ZStack(alignment: .bottom) {
            Self.surface.ignoresSafeArea()

            VStack(spacing: 0) {
                if app.activeTab != .desktop {
                    topBar
                }
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !app.profiles.isEmpty {
                floatingTabBar
                    .padding(.bottom, 10)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $adding) { AddHostView() }
        .sheet(item: $newTerminalTarget) { target in
            NewTerminalSheet(workspaceName: target.workspaceName) { name, kind in
                let agentTag: String? = switch kind {
                case .terminal: nil
                case .claude: "claude"
                case .codex: "codex"
                }
                let launchCmd: String? = switch kind {
                case .terminal: nil
                case .claude: "claude"
                case .codex: "codex"
                }
                if let created = await target.session.createTerminal(
                    name: name, workspaceId: target.workspaceId, cwd: target.cwd,
                    agent: agentTag, launchCommand: launchCmd
                ) {
                    app.openTerminal(created, on: target.profile)
                }
            }
        }
        .sheet(item: $newWorkspaceTarget) { target in
            NewWorkspaceSheet { name, path in
                _ = try await target.session.createWorkspace(name: name, path: path)
            }
        }
        .alert("Rename computer", isPresented: Binding(
            get: { renamingComputer != nil },
            set: { if !$0 { renamingComputer = nil } }
        )) {
            TextField("Computer name", text: $renameComputerText)
            Button("Save") {
                if let profile = renamingComputer { app.rename(profile, to: renameComputerText) }
                renamingComputer = nil
            }
            Button("Cancel", role: .cancel) { renamingComputer = nil }
        }
        .alert("Rename folder", isPresented: Binding(
            get: { renamingWorkspace != nil },
            set: { if !$0 { renamingWorkspace = nil } }
        )) {
            TextField("Folder name", text: $renameWorkspaceText)
            Button("Save") {
                if let target = renamingWorkspace {
                    let next = renameWorkspaceText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty { Task { await target.session.renameWorkspace(target.id, to: next) } }
                }
                renamingWorkspace = nil
            }
            Button("Cancel", role: .cancel) { renamingWorkspace = nil }
        }
        .task {
            guard !didAutoActivate else { return }
            didAutoActivate = true
            if app.session == nil, let first = app.profiles.first, first.isPinned {
                app.activate(first, connect: true)
            }
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.1))
                    Text(verbatim: "9V")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .frame(width: 26, height: 26)

                Text(verbatim: "9vibe.cc")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)

                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
            }

            Spacer()

            if app.activeTab == .sessions && !app.profiles.isEmpty {
                Button {
                    viewModeRaw = (viewMode == .list ? ViewMode.grid : ViewMode.list).rawValue
                } label: {
                    Image(systemName: viewMode == .list ? "square.grid.2x2" : "list.bullet")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel(viewMode == .list ? "Grid view" : "List view")
                .accessibilityIdentifier("hub-view-mode")
            }

            if let session = app.session {
                Button {
                    Task {
                        if session.phase == .connected { await session.refreshTerminals() }
                        else { await session.retry() }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Refresh")
                .accessibilityIdentifier("hub-refresh")
            }

            Button { adding = true } label: {
                Image(systemName: "key")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Add computer")
            .accessibilityIdentifier("add-computer")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var statusDotColor: Color {
        guard let phase = app.session?.phase else { return .gray.opacity(0.6) }
        switch phase {
        case .connected: return .green
        case .connecting, .awaitingApproval: return .orange
        case .idle: return .gray.opacity(0.6)
        case .failed: return .red
        }
    }

    // MARK: tabs

    @ViewBuilder
    private var tabContent: some View {
        switch app.activeTab {
        case .sessions:
            sessionsTab
        case .desktop:
            desktopTab
        case .settings:
            settingsTab
        }
    }

    private var sessionsTab: some View {
        Group {
            if app.profiles.isEmpty {
                emptyComputersView
            } else {
                List {
                    ForEach(app.profiles) { profile in
                        computerSection(profile)
                    }
                    Color.clear
                        .frame(height: 84)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable {
                    if let session = app.session {
                        if session.phase == .connected { await session.refreshTerminals() }
                        else { await session.retry() }
                    } else if let first = app.profiles.first {
                        app.activate(first, connect: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func computerSection(_ profile: HostProfile) -> some View {
        let isActive = app.session?.profile.id == profile.id
        let activeSession = isActive ? app.session : nil
        let isExpanded = !collapsedComputers.contains(profile.id)

        HStack(spacing: 8) {
            Button {
                if isActive {
                    toggleComputer(profile.id)
                } else {
                    collapsedComputers.remove(profile.id)
                    app.activate(profile, connect: true)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)

                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                        if isActive {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 7, height: 7)
                                .offset(x: 2, y: 2)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if !isActive || activeSession?.phase != .connected {
                            Text(profile.serverURL.absoluteString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !profile.isPinned {
                            Label("Key sent without extra encryption", systemImage: "exclamationmark.triangle")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("host-row")

            if let session = activeSession, session.phase == .connected {
                Button { newWorkspaceTarget = WorkspaceTarget(session: session) } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New workspace folder")
                .accessibilityIdentifier("hub-new-workspace")

                Button { app.openFiles(path: nil, on: profile) } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Files")
            }

            Menu {
                Button { app.open(profile) } label: { Label("Open canvas", systemImage: "rectangle.split.2x2") }
                Button {
                    app.activate(profile, connect: true)
                    app.activeTab = .desktop
                } label: { Label("Remote desktop", systemImage: "display") }
                if let session = activeSession, session.phase == .connected {
                    Button { newWorkspaceTarget = WorkspaceTarget(session: session) } label: {
                        Label("New workspace folder", systemImage: "folder.badge.plus")
                    }
                    Button {
                        newTerminalTarget = TerminalTarget(profile: profile, session: session, workspaceId: nil, workspaceName: nil, cwd: nil)
                    } label: {
                        Label("New terminal", systemImage: "plus")
                    }
                }
                Divider()
                Button {
                    renameComputerText = profile.name
                    renamingComputer = profile
                } label: { Label("Rename computer", systemImage: "pencil") }
                if let session = activeSession {
                    if session.phase == .connected {
                        Button { Task { await session.refreshTerminals() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        Button { app.closeSession() } label: { Label("Disconnect", systemImage: "bolt.slash") }
                    } else {
                        Button { Task { await session.retry() } } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    }
                } else {
                    Button { app.activate(profile, connect: true) } label: { Label("Connect", systemImage: "bolt.fill") }
                }
                Divider()
                Button(role: .destructive) { app.delete(profile) } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 10))
        .swipeActions { Button("Delete", role: .destructive) { app.delete(profile) } }

        if isExpanded, let session = activeSession {
            computerBody(profile: profile, session: session)
        }
    }

    @ViewBuilder
    private func computerBody(profile: HostProfile, session: HostSession) -> some View {
        switch session.phase {
        case .idle:
            Button { Task { await session.connect() } } label: {
                Label("Connect", systemImage: "bolt.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Self.activeAmber)
                    .padding(.leading, 32)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

        case .connecting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Connecting to \(profile.name)…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 32)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

        case .awaitingApproval:
            VStack(alignment: .leading, spacing: 6) {
                Label("Waiting for approval", systemImage: "lock.shield")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Self.activeAmber)
                Text("On your computer, allow this device to connect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("Your computer shows this device as")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(verbatim: session.deviceCode)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .padding(.leading, 28)
            .padding(.trailing, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

        case .failed(let failure):
            VStack(alignment: .leading, spacing: 8) {
                Text(SessionView.message(for: failure))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Retry") { Task { await session.retry() } }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .padding(.leading, 28)
            .padding(.trailing, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

        case .connected:
            let groups = groupedSessions(session)
            ForEach(groups) { group in
                workspaceGroupRows(group, profile: profile, session: session)
            }
        }
    }

    private struct SessionGroup: Identifiable {
        let id: String
        let workspaceId: String?
        let title: String
        let path: String?
        let sessions: [TerminalSession.Summary]
    }

    private func groupedSessions(_ session: HostSession) -> [SessionGroup] {
        var result: [SessionGroup] = []
        var claimed = Set<String>()
        for ws in session.workspaces {
            let matching = session.terminals.filter { $0.workspaceId == ws.id }
            for s in matching { claimed.insert(s.id) }
            result.append(SessionGroup(id: ws.id, workspaceId: ws.id, title: ws.name, path: ws.path, sessions: matching))
        }
        let ungrouped = session.terminals.filter { !claimed.contains($0.id) }
        if !ungrouped.isEmpty || result.isEmpty {
            let fallbackTitle = result.isEmpty ? String(localized: "Workspace") : String(localized: "Other terminals")
            result.append(SessionGroup(id: "__other__", workspaceId: nil, title: fallbackTitle, path: nil, sessions: ungrouped))
        }
        return result
    }

    @ViewBuilder
    private func workspaceGroupRows(_ group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let key = "\(profile.id.uuidString):\(group.id)"
        let expanded = !collapsedWorkspaces.contains(key)

        // Folder workspace header
        HStack(spacing: 8) {
            Button { toggleWorkspace(key) } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Image(systemName: "folder")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    Text(verbatim: group.title.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Text(verbatim: "\(group.sessions.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                newTerminalTarget = TerminalTarget(
                    profile: profile, session: session,
                    workspaceId: group.workspaceId, workspaceName: group.title, cwd: group.path
                )
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New terminal")

            Menu {
                Button {
                    newTerminalTarget = TerminalTarget(
                        profile: profile, session: session,
                        workspaceId: group.workspaceId, workspaceName: group.title, cwd: group.path
                    )
                } label: { Label("New terminal", systemImage: "plus") }
                if let path = group.path {
                    Button { app.openFiles(path: path, on: profile) } label: { Label("Open folder", systemImage: "folder") }
                }
                if let wsId = group.workspaceId {
                    Divider()
                    Button {
                        renameWorkspaceText = group.title
                        renamingWorkspace = RenameWorkspaceTarget(id: wsId, session: session, currentName: group.title)
                    } label: { Label("Rename folder", systemImage: "pencil") }
                    Button(role: .destructive) {
                        Task { await session.deleteWorkspace(wsId) }
                    } label: { Label("Delete folder", systemImage: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, viewMode == .grid ? 8 : 22)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 2, trailing: 10))

        if expanded {
            if viewMode == .grid {
                gridGroupContent(group, profile: profile, session: session)
            } else {
                ForEach(group.sessions, id: \.id) { item in
                    sessionRow(item, profile: profile, session: session)
                }
                Button {
                    newTerminalTarget = TerminalTarget(
                        profile: profile, session: session,
                        workspaceId: group.workspaceId, workspaceName: group.title, cwd: group.path
                    )
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.system(size: 13))
                        Text("New terminal")
                            .font(.subheadline)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.leading, 46)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 4, trailing: 12))
            }
        }
    }

    // MARK: grid view (2-column terminal preview cards)

    private func gridGroupContent(_ group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(group.sessions, id: \.id) { item in
                sessionGridCard(item, profile: profile, session: session)
            }
            Button {
                newTerminalTarget = TerminalTarget(
                    profile: profile, session: session,
                    workspaceId: group.workspaceId, workspaceName: group.title, cwd: group.path
                )
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                    Text("New terminal")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 126)
                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .foregroundStyle(Color.white.opacity(0.16))
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-grid-new-terminal")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
    }

    private func sessionGridCard(_ item: TerminalSession.Summary, profile: HostProfile, session: HostSession) -> some View {
        let pane = session.panes.first { $0.terminalID == item.id }
        let rawTitle = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? item.name
        let kind = AgentKind.from(agent: item.agent, title: rawTitle)
        let label = AgentKind.cleanTitle(rawTitle, kind: kind)
        let preview = pane?.previewLines ?? []
        let timeText = Self.relativeTime(from: item.createdAt)

        return VStack(spacing: 0) {
            // Card top chrome: macOS traffic lights + agent icon + title + menu
            HStack(spacing: 5) {
                HStack(spacing: 3.5) {
                    Circle().fill(Color(red: 1, green: 95 / 255, blue: 86 / 255)).frame(width: 6.5, height: 6.5)
                    Circle().fill(Color(red: 1, green: 189 / 255, blue: 46 / 255)).frame(width: 6.5, height: 6.5)
                    Circle().fill(Color(red: 39 / 255, green: 201 / 255, blue: 63 / 255)).frame(width: 6.5, height: 6.5)
                }
                AgentIconView(kind: kind, size: 12)
                Text(verbatim: label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Menu {
                    Button { app.openTerminal(item.id, on: profile) } label: { Label("Open in canvas", systemImage: "terminal") }
                    Button { app.addTerminalToCanvas(item.id, on: profile) } label: { Label("Add to canvas", systemImage: "plus.rectangle.on.rectangle") }
                    Divider()
                    Button(role: .destructive) { Task { await session.destroyTerminal(item.id) } } label: {
                        Label("Close this terminal", systemImage: "xmark")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Color(white: 0.13))

            // Card interior: live terminal lines or status + timestamp
            Button { app.openTerminal(item.id, on: profile) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if !preview.isEmpty {
                        ForEach(Array(preview.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    } else {
                        Text(verbatim: Self.shortPath(item.cwd ?? item.workspacePath) ?? "~")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                        Text(verbatim: Self.statusLine(for: kind, shell: item.shellLabel))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(kind == .claude ? ClaudePixelMascot.terracotta : .white.opacity(0.8))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text("Active")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let timeText {
                            Text(verbatim: timeText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 98)
                .background(Color(red: 11 / 255, green: 12 / 255, blue: 15 / 255))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-session-card")
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private static func shortPath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let parts = path.split(separator: "/")
        if parts.count <= 2 { return path }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }

    private static func statusLine(for kind: AgentKind, shell: String?) -> String {
        switch kind {
        case .claude: "$ claude"
        case .codex: "$ codex"
        case .terminal: "$ \(shell ?? "zsh")"
        }
    }

    private static func relativeTime(from epochMs: Double?) -> String? {
        guard let epochMs, epochMs > 0 else { return nil }
        let date = Date(timeIntervalSince1970: epochMs > 1e12 ? epochMs / 1000 : epochMs)
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return String(localized: "Just now") }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd"
        return fmt.string(from: date)
    }

    // MARK: tree list row

    private func sessionRow(_ item: TerminalSession.Summary, profile: HostProfile, session: HostSession) -> some View {
        let pane = session.panes.first { $0.terminalID == item.id }
        let rawTitle = (pane?.title?.isEmpty == false ? pane?.title : nil) ?? item.name
        let kind = AgentKind.from(agent: item.agent, title: rawTitle)
        let label = AgentKind.cleanTitle(rawTitle, kind: kind)
        let inCanvas = app.workspace?.workspace.holder(of: item.id) != nil

        return HStack(spacing: 10) {
            Button { app.openTerminal(item.id, on: profile) } label: {
                HStack(spacing: 9) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    AgentIconView(kind: kind, size: 17)
                    Text(verbatim: label)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                    if inCanvas {
                        Image(systemName: "rectangle.inset.filled")
                            .font(.system(size: 10))
                            .foregroundStyle(Self.activeAmber.opacity(0.85))
                    }
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-session-row")

            Menu {
                Button { app.openTerminal(item.id, on: profile) } label: { Label("Open in canvas", systemImage: "terminal") }
                Button { app.addTerminalToCanvas(item.id, on: profile) } label: { Label("Add to canvas", systemImage: "plus.rectangle.on.rectangle") }
                Divider()
                Button(role: .destructive) { Task { await session.destroyTerminal(item.id) } } label: {
                    Label("Close this terminal", systemImage: "xmark")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 40)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 10))
    }

    // MARK: remote desktop tab

    @ViewBuilder
    private var desktopTab: some View {
        if let session = app.session {
            if session.phase == .connected {
                RemoteDesktopView(session: session, embedded: true, focused: true)
                    .padding(.bottom, 72)
            } else {
                VStack(spacing: 16) {
                    topBar
                    Spacer()
                    if session.phase == .connecting {
                        ProgressView().controlSize(.large)
                        Text("Connecting to \(session.profile.name)…").foregroundStyle(.secondary)
                    } else if session.phase == .awaitingApproval {
                        Image(systemName: "lock.shield").font(.system(size: 40)).foregroundStyle(Self.activeAmber)
                        Text("Waiting for approval").font(.headline)
                        Text(verbatim: session.deviceCode).font(.title3.monospaced())
                    } else {
                        Image(systemName: "display").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("Not connected").font(.headline)
                        Button("Connect") { Task { await session.retry() } }.buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
            }
        } else if let first = app.profiles.first {
            VStack(spacing: 14) {
                topBar
                Spacer()
                Image(systemName: "display").font(.system(size: 42)).foregroundStyle(.secondary)
                Text("Connect to \(first.name) to view its screen.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Connect") { app.activate(first, connect: true) }
                    .buttonStyle(.borderedProminent)
                Spacer()
            }
            .onAppear { app.activate(first, connect: true) }
        } else {
            emptyComputersView
        }
    }

    // MARK: settings tab

    private var settingsTab: some View {
        List {
            Section("Computers") {
                ForEach(app.profiles) { profile in
                    HStack(spacing: 12) {
                        Image(systemName: "desktopcomputer").foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name).font(.headline)
                            Text(profile.serverURL.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if app.session?.profile.id == profile.id && app.session?.phase == .connected {
                            Text("Connected").font(.caption).foregroundStyle(.green)
                        }
                        Button {
                            renameComputerText = profile.name
                            renamingComputer = profile
                        } label: {
                            Image(systemName: "pencil").font(.footnote).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        app.activate(profile, connect: true)
                        app.activeTab = .sessions
                    }
                    .swipeActions { Button("Delete", role: .destructive) { app.delete(profile) } }
                }
                Button { adding = true } label: {
                    Label("Add computer", systemImage: "plus")
                }
            }
            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(verbatim: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.8")
                        .foregroundStyle(.secondary)
                }
            }
            Color.clear
                .frame(height: 84)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: floating capsule switcher

    private var floatingTabBar: some View {
        HStack(spacing: 4) {
            tabPill(tab: .sessions, symbol: "checklist", title: "Sessions", id: "tab-sessions")
            canvasPill
            tabPill(tab: .desktop, symbol: "display", title: "Remote Desktop", id: "tab-desktop")
            tabPill(tab: .settings, symbol: "gearshape", title: "Settings", id: "tab-settings")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        .padding(.horizontal, 16)
    }

    private func tabPill(tab: AppModel.HomeTab, symbol: String, title: LocalizedStringKey, id: String) -> some View {
        let selected = app.activeTab == tab
        return Button {
            app.activeTab = tab
            if tab == .desktop, app.session == nil, let first = app.profiles.first {
                app.activate(first, connect: true)
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? Self.activeAmber : Color.white.opacity(0.72))
            .frame(minWidth: 64)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var canvasPill: some View {
        Button {
            if let profile = app.session?.profile ?? app.profiles.first {
                app.open(profile)
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "rectangle.split.2x2")
                    .font(.system(size: 17, weight: .medium))
                Text("Canvas")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.72))
            .frame(minWidth: 64)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tab-canvas")
    }

    private var emptyComputersView: some View {
        ContentUnavailableView {
            Label("No computers yet", systemImage: "desktopcomputer")
        } description: {
            Text("Add the computer you want to control.")
        } actions: {
            Button("Add computer") { adding = true }.buttonStyle(.borderedProminent)
        }
    }

    private func toggleComputer(_ id: UUID) {
        if collapsedComputers.contains(id) { collapsedComputers.remove(id) } else { collapsedComputers.insert(id) }
    }

    private func toggleWorkspace(_ key: String) {
        if collapsedWorkspaces.contains(key) { collapsedWorkspaces.remove(key) } else { collapsedWorkspaces.insert(key) }
    }
}

// MARK: sheets

private struct NewTerminalSheet: View {
    let workspaceName: String?
    let onCreate: (String?, AgentKind) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: AgentKind = .terminal
    @State private var creating = false

    var body: some View {
        NavigationStack {
            Form {
                if let workspaceName {
                    Section("Workspace") {
                        Label(workspaceName, systemImage: "folder")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Terminal name") {
                    TextField("Optional (auto-named if empty)", text: $name)
                        .accessibilityIdentifier("new-terminal-name")
                }
                Section("Launch") {
                    optionRow(.terminal, title: "Terminal", subtitle: "Standard shell")
                    optionRow(.claude, title: "Claude CLI", subtitle: "Launch Claude Code")
                    optionRow(.codex, title: "ChatGPT / Codex CLI", subtitle: "Launch Codex CLI")
                }
            }
            .navigationTitle("New terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        creating = true
                        Task {
                            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            await onCreate(trimmed.isEmpty ? nil : trimmed, kind)
                            dismiss()
                        }
                    }
                    .disabled(creating)
                    .accessibilityIdentifier("new-terminal-confirm")
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func optionRow(_ value: AgentKind, title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        Button { kind = value } label: {
            HStack(spacing: 12) {
                AgentIconView(kind: value, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.white)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if kind == value {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct NewWorkspaceSheet: View {
    let onCreate: (String, String?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var path = ""
    @State private var error: String?
    @State private var creating = false

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Section {
                        Text(verbatim: error).font(.footnote).foregroundStyle(.red)
                    }
                }
                Section("Folder name") {
                    TextField("e.g. My Project", text: $name)
                        .accessibilityIdentifier("new-workspace-name")
                }
                Section {
                    TextField("Optional path on computer (e.g. /Users/you/app)", text: $path)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("new-workspace-path")
                } header: {
                    Text("Directory path")
                } footer: {
                    Text("Leave blank to create a virtual folder, or enter an existing folder on your computer.")
                }
            }
            .navigationTitle("New workspace folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        creating = true
                        error = nil
                        Task {
                            do {
                                let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
                                try await onCreate(n.isEmpty ? "Workspace" : n, p.isEmpty ? nil : p)
                                dismiss()
                            } catch {
                                self.error = String(describing: error)
                                creating = false
                            }
                        }
                    }
                    .disabled(creating || (name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .accessibilityIdentifier("new-workspace-confirm")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
