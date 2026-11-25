import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import VibeProtocol
import VibeTransport

/// Default home screen: shows saved computers, their project workspaces and live sessions (in Tree List or 2-column
/// Grid preview cards), with rename computer, new workspace folder, new terminal (Terminal / Claude CLI / ChatGPT CLI +
/// custom name), and a floating bottom bar to switch between Sessions, Canvas, Remote Desktop and Settings.
struct HomeHubView: View {
    enum ViewMode: String { case list, grid }
    typealias SettingsSection = AppModel.SettingsSection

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
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hubViewMode") private var viewModeRaw: String = ViewMode.list.rawValue
    @State private var adding = false
    @State private var collapsedComputers: Set<UUID> = []
    @State private var collapsedWorkspaces: Set<String> = []
    /// Workspace keys (`"<profileID>:<groupID>"`) whose "External & past sessions" section is currently visible (hidden by default).
    @State private var visibleHistoryWorkspaces: Set<String> = []
    @State private var expandedHistoryWorkspaces: Set<String> = []
    @State private var resumingHistoryID: String?
    @State private var closingOtherTerminals: (session: HostSession, ids: [String])?
    @State private var didAutoActivate = false

    @State private var newTerminalTarget: TerminalTarget?
    @State private var newWorkspaceTarget: WorkspaceTarget?
    @State private var renamingComputer: HostProfile?
    @State private var renameComputerText = ""
    @State private var renamingWorkspace: RenameWorkspaceTarget?
    @State private var renameWorkspaceText = ""
    @State private var renamingSession: (session: HostSession, id: String)?
    @State private var renameSessionText = ""
    @State private var joinKeyText = ""
    @State private var cloudSyncError: String?
    @State private var revealSyncKey = false
    @State private var showSyncKeyQR = false
    @State private var copiedSyncKey = false
    @State private var scanningSyncKey = false
    @State private var confirmWipeCloud = false
    @State private var deletingSyncedComputer: HostProfile?
    @State private var syncFeedbackText: String?
    @State private var desktopImmersive = false
    /// Latches true on first visit to Remote Desktop so `RemoteDesktopView` mounts once and stays warm across tab switches.
    @State private var hasMountedDesktopTab = false

    private var terminalSettings: TerminalSettings { TerminalSettings.shared }
    private var theme: AppTheme { terminalSettings.appTheme }
    private var viewMode: ViewMode { ViewMode(rawValue: viewModeRaw) ?? .list }

    private var rootLayout: some View {
        GeometryReader { geo in
            let isDesktopLandscape = app.activeTab == .desktop && geo.size.width > geo.size.height
            let isDesktopImmersive = app.activeTab == .desktop && desktopImmersive && app.desktopSession?.phase == .connected
            ZStack(alignment: isDesktopLandscape ? .leading : .bottom) {
                theme.swiftUIBackground.ignoresSafeArea()

                tabContent(isDesktopLandscape: isDesktopLandscape)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !isDesktopImmersive {
                    floatingTabBar(vertical: isDesktopLandscape)
                        .padding(.leading, isDesktopLandscape ? 6 : 0)
                        .padding(.bottom, isDesktopLandscape ? 0 : 10)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                        .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: isDesktopLandscape)
            .animation(.spring(response: 0.30, dampingFraction: 0.86), value: isDesktopImmersive)
            .statusBarHidden(isDesktopImmersive)
            .persistentSystemOverlays(isDesktopImmersive ? .hidden : .automatic)
        }
    }

    private var rootWithSheets: some View {
        rootLayout
        .onChange(of: app.activeTab) { _, tab in
            if tab == .desktop { hasMountedDesktopTab = true }
            if tab != .desktop && desktopImmersive { desktopImmersive = false }
        }
        .onAppear {
            if app.activeTab == .desktop { hasMountedDesktopTab = true }
        }
        .onChange(of: app.desktopSession?.phase) { _, phase in
            if phase != .connected && desktopImmersive { desktopImmersive = false }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $adding) { AddHostView() }
        .sheet(item: $newTerminalTarget) { target in
            NewTerminalSheet(
                session: target.session,
                workspaceName: target.workspaceName,
                cwd: target.cwd,
                nextNumber: target.session.terminals.count + 1,
                onCreate: { name, agentTag, launchCmd in
                    if let created = await target.session.createTerminal(
                        name: name, workspaceId: target.workspaceId, cwd: target.cwd,
                        agent: agentTag, launchCommand: launchCmd
                    ) {
                        app.openTerminal(created, on: target.profile, workspaceFolderID: target.workspaceId)
                    }
                },
                onResumeHistory: { item in
                    if let resumed = await target.session.resumeHistoryItem(
                        item, workspaceId: target.workspaceId, cwd: target.cwd
                    ) {
                        app.openTerminal(resumed, on: target.profile, workspaceFolderID: target.workspaceId)
                    }
                }
            )
        }
        .sheet(item: $newWorkspaceTarget) { target in
            DirectoryPickerSheet(session: target.session) { name, path in
                _ = try await target.session.createWorkspace(name: name, path: path)
            }
        }
        .sheet(isPresented: $scanningSyncKey) {
            QRScannerView(prompt: "Point the camera at the Sync Key QR code on your other device.") { scanned in
                joinKeyText = scanned
                handleJoinCloudSync()
            }
        }
    }

    private var rootWithDialogs: some View {
        rootWithSheets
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
        .confirmationDialog("Delete encrypted cloud data?", isPresented: $confirmWipeCloud, titleVisibility: .visible) {
            Button("Delete cloud data", role: .destructive) {
                revealSyncKey = false
                showSyncKeyQR = false
                Task { await app.disableCloudSync(wipeRemote: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your encrypted backup from the server and disconnects this device. Local workspaces stay intact.")
        }
        .confirmationDialog("Remove computer?", isPresented: Binding(
            get: { deletingSyncedComputer != nil },
            set: { if !$0 { deletingSyncedComputer = nil } }
        ), titleVisibility: .visible) {
            if let target = deletingSyncedComputer {
                Button("Delete from all synced devices", role: .destructive) {
                    deletingSyncedComputer = nil
                    app.delete(target)
                }
                Button("Remove from this device only") {
                    deletingSyncedComputer = nil
                    Task { await app.deleteLocallyAndDisconnectCloudSync(target) }
                }
            }
            Button("Cancel", role: .cancel) { deletingSyncedComputer = nil }
        } message: {
            Text("Cloud Sync is active. Deleting from all synced devices also removes this computer from your other synced phones and iPads.")
        }
        .confirmationDialog(
            "Close all terminals outside workspaces?",
            isPresented: Binding(
                get: { closingOtherTerminals != nil },
                set: { if !$0 { closingOtherTerminals = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = closingOtherTerminals {
                Button("Close all (\(target.ids.count))", role: .destructive) {
                    let s = target.session
                    let ids = target.ids
                    closingOtherTerminals = nil
                    Task { await s.destroyTerminals(ids) }
                }
            }
            Button("Cancel", role: .cancel) { closingOtherTerminals = nil }
        } message: {
            Text("Ends all terminal sessions not belonging to any workspace folder. Sessions inside workspace folders stay untouched.")
        }
    }

    var body: some View {
        rootWithDialogs
        .task {
            guard !didAutoActivate else { return }
            didAutoActivate = true
            app.preconnectPinnedProfiles()
            if app.isCloudSyncEnabled {
                await app.syncCloudNow(silent: true)
            }
        }
        .task(id: app.isCloudSyncEnabled) {
            guard app.isCloudSyncEnabled else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { break }
                if scenePhase == .active && app.isCloudSyncEnabled {
                    await app.syncCloudNow(silent: true)
                }
            }
        }
        .onChange(of: app.profiles.count) { oldCount, newCount in
            if oldCount == 0 && newCount > 0 && app.session == nil, let first = app.profiles.first, first.isPinned {
                app.activate(first, connect: true)
            }
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(theme.swiftUISurfaceElevated)
                    Text(verbatim: "9V")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.swiftUIForeground)
                }
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))

                Text(verbatim: "9vibe.cc")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)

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
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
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
                        if app.isCloudSyncEnabled { await app.syncCloudNow() }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Refresh")
                .accessibilityIdentifier("hub-refresh")
            }

            Button { adding = true } label: {
                Image(systemName: "key")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Add computer")
            .accessibilityIdentifier("add-computer")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(theme.swiftUISurface)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private var statusDotColor: Color {
        let all = Array(app.sessions.values)
        if all.contains(where: { $0.calmStatusTone == .connected }) {
            return CalmStatusColor.color(for: .connected, theme: theme)
        }
        if all.contains(where: { $0.calmStatusTone == .connecting }) {
            return CalmStatusColor.color(for: .connecting, theme: theme)
        }
        if all.contains(where: { $0.calmStatusTone == .offline }) {
            return CalmStatusColor.color(for: .offline, theme: theme)
        }
        if all.contains(where: { $0.calmStatusTone == .attention }) {
            return CalmStatusColor.color(for: .attention, theme: theme)
        }
        return CalmStatusColor.color(for: .idle, theme: theme)
    }

    private func sessionDotColor(_ hostSession: HostSession?) -> Color {
        CalmStatusColor.color(for: hostSession, theme: theme)
    }

    // MARK: tabs

    /// Keeps Sessions, Remote Desktop (once visited), and Settings mounted in a warm `ZStack` so switching between
    /// tabs never destroys views, resets scroll state, or tears down / reconnects the remote desktop stream.
    @ViewBuilder
    private func tabContent(isDesktopLandscape: Bool) -> some View {
        let onSessions = app.activeTab == .sessions
        let onDesktop = app.activeTab == .desktop
        let onSettings = app.activeTab == .settings

        ZStack {
            sessionsTab
                .opacity(onSessions ? 1 : 0)
                .allowsHitTesting(onSessions)
                .accessibilityHidden(!onSessions)

            if hasMountedDesktopTab || onDesktop {
                desktopTab(isLandscape: isDesktopLandscape, isActive: onDesktop && !app.showCanvas)
                    .opacity(onDesktop ? 1 : 0)
                    .allowsHitTesting(onDesktop)
                    .accessibilityHidden(!onDesktop)
            }

            settingsTab
                .opacity(onSettings ? 1 : 0)
                .allowsHitTesting(onSettings)
                .accessibilityHidden(!onSettings)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sessionsTab: some View {
        VStack(spacing: 0) {
            topBar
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
                        let live = Array(app.sessions.values)
                        if !live.isEmpty {
                            await withTaskGroup(of: Void.self) { group in
                                for s in live {
                                    group.addTask { @MainActor in
                                        if s.phase == .connected { await s.refreshTerminals() }
                                        else { await s.retry() }
                                    }
                                }
                            }
                        } else if let first = app.profiles.first {
                            app.activate(first, connect: true)
                        }
                        if app.isCloudSyncEnabled {
                            await app.syncCloudNow()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func computerSection(_ profile: HostProfile) -> some View {
        let activeSession = app.sessions[profile.id]
        let isLive = activeSession != nil
        let isExpanded = !collapsedComputers.contains(profile.id)

        HStack(spacing: 8) {
            Button {
                if isLive {
                    toggleComputer(profile.id)
                } else {
                    collapsedComputers.remove(profile.id)
                    if app.session == nil {
                        app.activate(profile, connect: true)
                    } else {
                        _ = app.session(for: profile.id, connect: true)
                    }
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
                            .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                        if let s = activeSession {
                            Circle()
                                .fill(sessionDotColor(s))
                                .frame(width: 7, height: 7)
                                .offset(x: 2, y: 2)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .lineLimit(1)
                        if activeSession?.phase != .connected {
                            Text(profile.serverURL.absoluteString)
                                .font(.caption2)
                                .foregroundStyle(theme.swiftUIMuted)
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
                Button { app.open(profile, connect: true) } label: { Label("Open canvas", systemImage: "rectangle.split.2x2") }
                Button {
                    app.selectDesktopComputer(profile, connect: true)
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
                    let ungroupedIDs = ungroupedTerminalIDs(for: session)
                    if !ungroupedIDs.isEmpty {
                        Button(role: .destructive) {
                            closingOtherTerminals = (session, ungroupedIDs)
                        } label: {
                            Label("Close all other terminals", systemImage: "xmark.circle")
                        }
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
                        Button { app.disconnect(profile) } label: { Label("Disconnect", systemImage: "bolt.slash") }
                    } else {
                        Button { Task { await session.retry() } } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    }
                } else {
                    Button {
                        if app.session == nil { app.activate(profile, connect: true) }
                        else { _ = app.session(for: profile.id, connect: true) }
                    } label: { Label("Connect", systemImage: "bolt.fill") }
                }
                Divider()
                Button(role: .destructive) { requestDeleteComputer(profile) } label: { Label("Delete", systemImage: "trash") }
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
        .swipeActions { Button("Delete", role: .destructive) { requestDeleteComputer(profile) } }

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
                    .foregroundStyle(theme.swiftUIAccent)
                    .padding(.leading, 32)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

        case .connecting:
            PatientLoadingView(kind: .computer(name: profile.name), compact: true)
                .padding(.leading, 24)
                .padding(.trailing, 8)
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if !session.cachedTerminals.isEmpty {
                let groups = groupedSessions(terminals: session.cachedTerminals, workspaces: session.cachedWorkspaces)
                ForEach(groups) { group in
                    workspaceGroupRows(group, profile: profile, session: session)
                        .opacity(0.65)
                        .disabled(true)
                }
            }

        case .awaitingApproval:
            VStack(alignment: .leading, spacing: 6) {
                Label("Waiting for approval", systemImage: "lock.shield")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                Text("On your computer, allow this device to connect.")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                HStack(spacing: 6) {
                    Text("Your computer shows this device as")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                    Text(verbatim: session.deviceCode)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .textSelection(.enabled)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
            .padding(.leading, 28)
            .padding(.trailing, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

        case .failed(let failure):
            let waiting = session.isReconnecting || session.isRetrying
            if waiting {
                HStack(alignment: .center, spacing: 8) {
                    PatientLoadingView(kind: .reconnecting, compact: true)
                    if !session.isRetrying {
                        Button { Task { await session.retry() } } label: {
                            Text("Reconnect now")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(theme.swiftUIAccent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("hub-retry-button")
                    }
                }
                .padding(.leading, 24)
                .padding(.trailing, 12)
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if !session.cachedTerminals.isEmpty {
                    let groups = groupedSessions(terminals: session.cachedTerminals, workspaces: session.cachedWorkspaces)
                    ForEach(groups) { group in
                        workspaceGroupRows(group, profile: profile, session: session)
                            .opacity(0.65)
                            .disabled(true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: failure == .hostOffline || failure == .unreachable || failure == .lost ? "desktopcomputer" : "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(CalmStatusColor.color(for: session, theme: theme))
                            .padding(.top, 1)
                        Text(SessionView.message(for: failure))
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        Button { Task { await session.retry() } } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                                Text("Reconnect")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(theme.swiftUIAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(theme.swiftUIAccent.opacity(0.14), in: Capsule())
                            .overlay(Capsule().strokeBorder(theme.swiftUIAccent.opacity(0.32), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("hub-retry-button")
                        Spacer()
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))
                .padding(.leading, 28)
                .padding(.trailing, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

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
        groupedSessions(terminals: session.terminals, workspaces: session.workspaces)
    }

    private func groupedSessions(terminals: [TerminalSession.Summary], workspaces: [TerminalSession.HostWorkspace]) -> [SessionGroup] {
        var result: [SessionGroup] = []
        var claimed = Set<String>()
        for ws in workspaces {
            let matching = terminals.filter { $0.workspaceId == ws.id }
            for s in matching { claimed.insert(s.id) }
            result.append(SessionGroup(id: ws.id, workspaceId: ws.id, title: ws.name, path: ws.path, sessions: matching))
        }
        let ungrouped = terminals.filter { !claimed.contains($0.id) }
        if !ungrouped.isEmpty || result.isEmpty {
            let fallbackTitle = result.isEmpty ? String(localized: "Workspace") : String(localized: "Other terminals")
            result.append(SessionGroup(id: "__other__", workspaceId: nil, title: fallbackTitle, path: nil, sessions: ungrouped))
        }
        return result
    }

    private func ungroupedTerminalIDs(for session: HostSession) -> [String] {
        let knownWorkspaceIDs = Set(session.workspaces.map(\.id))
        return session.terminals.filter { t in
            guard let wsId = t.workspaceId else { return true }
            return !knownWorkspaceIDs.contains(wsId)
        }.map(\.id)
    }

    @ViewBuilder
    private func workspaceGroupRows(_ group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let key = "\(profile.id.uuidString):\(group.id)"
        let expanded = !collapsedWorkspaces.contains(key)
        let discovered = discoveredHistory(for: group, session: session)
        let isHistoryVisible = visibleHistoryWorkspaces.contains(key)
        let canToggleHistory = session.phase == .connected && (group.workspaceId != nil || !discovered.isEmpty)
        let isOtherGroupWithSessions = session.phase == .connected && group.workspaceId == nil && !group.sessions.isEmpty

        // Folder workspace header
        HStack(spacing: 6) {
            Button { toggleWorkspace(key) } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Image(systemName: group.workspaceId == nil ? "terminal" : "folder")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                    Text(verbatim: group.title.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                        .lineLimit(1)
                    Text(verbatim: "\(group.sessions.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOtherGroupWithSessions {
                Button {
                    closingOtherTerminals = (session, group.sessions.map(\.id))
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Close all")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(theme.swiftUISurfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close all other terminals")
                .accessibilityIdentifier("hub-close-all-other-terminals")
            }

            if canToggleHistory {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if isHistoryVisible {
                            visibleHistoryWorkspaces.remove(key)
                            expandedHistoryWorkspaces.remove(key)
                        } else {
                            collapsedWorkspaces.remove(key)
                            visibleHistoryWorkspaces.insert(key)
                            Task { await session.refreshHistory(forWorkspaceKey: group.id, cwd: group.path) }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("History")
                            .font(.system(size: 10.5, weight: .semibold))
                        if !discovered.isEmpty {
                            Text(verbatim: "\(discovered.count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                    }
                    .fixedSize()
                    .foregroundStyle(isHistoryVisible ? theme.swiftUIAccent : theme.swiftUIMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(
                        isHistoryVisible ? theme.swiftUIAccent.opacity(0.14) : theme.swiftUISurfaceElevated,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            isHistoryVisible ? theme.swiftUIAccent.opacity(0.45) : theme.swiftUIBorder,
                            lineWidth: 0.7
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isHistoryVisible ? "Hide external & past sessions" : "Show external & past sessions")
                .accessibilityIdentifier("hub-toggle-history-\(group.id)")
            }

            Button {
                newTerminalTarget = TerminalTarget(
                    profile: profile, session: session,
                    workspaceId: group.workspaceId, workspaceName: group.title, cwd: group.path
                )
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 28)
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
                if canToggleHistory {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if isHistoryVisible {
                                visibleHistoryWorkspaces.remove(key)
                                expandedHistoryWorkspaces.remove(key)
                            } else {
                                collapsedWorkspaces.remove(key)
                                visibleHistoryWorkspaces.insert(key)
                                Task { await session.refreshHistory(forWorkspaceKey: group.id, cwd: group.path) }
                            }
                        }
                    } label: {
                        Label(
                            isHistoryVisible ? "Hide external & past sessions" : "Show external & past sessions",
                            systemImage: "clock.arrow.circlepath"
                        )
                    }
                }
                if isOtherGroupWithSessions {
                    Button(role: .destructive) {
                        closingOtherTerminals = (session, group.sessions.map(\.id))
                    } label: {
                        Label("Close all other terminals", systemImage: "xmark.circle")
                    }
                }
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
                    .frame(width: 26, height: 28)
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
                if isHistoryVisible {
                    workspaceHistoryRows(discovered, group: group, key: key, profile: profile, session: session)
                }
            } else {
                ForEach(group.sessions, id: \.id) { item in
                    sessionRow(item, group: group, profile: profile, session: session)
                }
                if isHistoryVisible {
                    workspaceHistoryRows(discovered, group: group, key: key, profile: profile, session: session)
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

    private func discoveredHistory(for group: SessionGroup, session: HostSession) -> [TerminalSession.AgentHistoryItem] {
        session.visibleHistory(forWorkspaceKey: group.id)
    }

    @ViewBuilder
    private func workspaceHistoryRows(
        _ items: [TerminalSession.AgentHistoryItem],
        group: SessionGroup,
        key: String,
        profile: HostProfile,
        session: HostSession
    ) -> some View {
        let showAll = expandedHistoryWorkspaces.contains(key)
        let visible = showAll ? items : Array(items.prefix(5))

        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                Text("External & past sessions")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                Text(verbatim: "(\(items.count))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(theme.swiftUIMuted.opacity(0.8))
            }
            Spacer()
            if items.count > 5 {
                Button(showAll ? "Less" : "Show all") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if showAll { expandedHistoryWorkspaces.remove(key) } else { expandedHistoryWorkspaces.insert(key) }
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.swiftUIAccent)
                .buttonStyle(.plain)
                .accessibilityIdentifier("hub-expand-history-\(group.id)")
            }
            Button("Hide") {
                withAnimation(.easeInOut(duration: 0.16)) {
                    visibleHistoryWorkspaces.remove(key)
                    expandedHistoryWorkspaces.remove(key)
                }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(theme.swiftUIMuted)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(theme.swiftUISurfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.6))
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-hide-history-\(group.id)")
        }
        .padding(.leading, viewMode == .grid ? 14 : 44)
        .padding(.trailing, 14)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 10))

        if items.isEmpty {
            Text("No external or past sessions in this folder yet")
                .font(.caption2)
                .foregroundStyle(theme.swiftUIMuted)
                .padding(.leading, viewMode == .grid ? 14 : 44)
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 4, trailing: 10))
        } else {
            ForEach(visible) { item in
                workspaceHistoryRow(item, group: group, profile: profile, session: session)
            }
        }
    }

    private func workspaceHistoryRow(
        _ item: TerminalSession.AgentHistoryItem,
        group: SessionGroup,
        profile: HostProfile,
        session: HostSession
    ) -> some View {
        let kind = AgentKind.from(agent: item.agent, title: item.title)
        let timeText = Self.relativeTime(from: item.updatedAt)
        let isBusy = resumingHistoryID == item.id
        let isTmux = item.agent == "tmux"

        return Button {
            guard !isBusy else { return }
            resumingHistoryID = item.id
            Task {
                defer { resumingHistoryID = nil }
                if let created = await session.resumeHistoryItem(item, workspaceId: group.workspaceId, cwd: group.path) {
                    app.openTerminal(created, on: profile, workspaceFolderID: group.workspaceId)
                }
            }
        } label: {
            HStack(spacing: 9) {
                if item.isLive {
                    Circle()
                        .fill(Color.cyan)
                        .frame(width: 7, height: 7)
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 7)
                }
                AgentIconView(kind: kind, size: 15)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.92))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(verbatim: isTmux ? "tmux" : item.agent)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(item.isLive ? Color.cyan : theme.swiftUIAccent)
                        if item.isLive {
                            Text("Live")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.cyan)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.cyan.opacity(0.14), in: Capsule())
                        }
                        if let timeText {
                            Text(verbatim: "· \(timeText)")
                                .font(.system(size: 10))
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                    }
                }
                Spacer(minLength: 4)
                if isBusy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(isTmux ? "Attach" : "Resume")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(theme.swiftUIAccent.opacity(0.12), in: Capsule())
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 10)
            .background(theme.swiftUISurfaceElevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder.opacity(0.75), lineWidth: 0.7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled((item.resume == nil && item.openSessionId == nil) || isBusy)
        .padding(.leading, viewMode == .grid ? 12 : 40)
        .padding(.trailing, 10)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 10))
        .accessibilityIdentifier("hub-workspace-history-row")
    }

    // MARK: grid view (2-column terminal preview cards)

    private func gridGroupContent(_ group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(group.sessions, id: \.id) { item in
                sessionGridCard(item, group: group, profile: profile, session: session)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
    }

    private func sessionGridCard(_ item: TerminalSession.Summary, group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let pane = session.panes.first { $0.terminalID == item.id }
        let label = HostSession.displayTitle(hostName: item.name, oscTitle: pane?.title, agent: item.agent)
        let kind = AgentKind.from(agent: item.agent, title: pane?.title ?? item.name)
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
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Menu {
                    Button { app.openTerminal(item.id, on: profile, workspaceFolderID: group.workspaceId) } label: { Label("Open in canvas", systemImage: "terminal") }
                    Button { app.addTerminalToCanvas(item.id, on: profile) } label: { Label("Add to canvas", systemImage: "plus.rectangle.on.rectangle") }
                    Button {
                        renameSessionText = label
                        renamingSession = (session, item.id)
                    } label: { Label("Rename session", systemImage: "pencil") }
                    Divider()
                    Button(role: .destructive) { Task { await session.destroyTerminal(item.id) } } label: {
                        Label("Close this terminal", systemImage: "xmark")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(theme.swiftUISurfaceElevated)

            // Card interior: live terminal lines or status + timestamp
            Button { app.openTerminal(item.id, on: profile, workspaceFolderID: group.workspaceId) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if !preview.isEmpty {
                        ForEach(Array(preview.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(theme.swiftUIForeground.opacity(0.82))
                                .lineLimit(1)
                        }
                    } else {
                        Text(verbatim: Self.shortPath(item.cwd ?? item.workspacePath) ?? "~")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                        Text(verbatim: Self.statusLine(for: kind, shell: item.shellLabel))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(kind == .claude ? ClaudePixelMascot.terracotta : theme.swiftUIAccent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text("Active")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(theme.swiftUIMuted)
                        Spacer()
                        if let timeText {
                            Text(verbatim: timeText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 98)
                .background(theme.swiftUIBackground)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-session-card")
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.swiftUIBorder, lineWidth: 1)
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
        case .antigravity: "$ agy"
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

    private func sessionRow(_ item: TerminalSession.Summary, group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let pane = session.panes.first { $0.terminalID == item.id }
        let label = HostSession.displayTitle(hostName: item.name, oscTitle: pane?.title, agent: item.agent)
        let kind = AgentKind.from(agent: item.agent, title: pane?.title ?? item.name)
        let inCanvas: Bool = {
            guard let ws = app.workspace else { return false }
            return ws.workspace.holder(of: item.id, on: ws.storedComputerID(for: profile.id)) != nil
        }()

        return HStack(spacing: 10) {
            Button { app.openTerminal(item.id, on: profile, workspaceFolderID: group.workspaceId) } label: {
                HStack(spacing: 9) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    AgentIconView(kind: kind, size: 17)
                    Text(verbatim: label)
                        .font(.body)
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if inCanvas {
                        Image(systemName: "rectangle.inset.filled")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.swiftUIAccent)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-session-row")

            Menu {
                Button { app.openTerminal(item.id, on: profile, workspaceFolderID: group.workspaceId) } label: { Label("Open in canvas", systemImage: "terminal") }
                Button { app.addTerminalToCanvas(item.id, on: profile) } label: { Label("Add to canvas", systemImage: "plus.rectangle.on.rectangle") }
                Button {
                    renameSessionText = label
                    renamingSession = (session, item.id)
                } label: { Label("Rename session", systemImage: "pencil") }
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
    private func desktopTab(isLandscape: Bool, isActive: Bool) -> some View {
        if let session = app.desktopSession {
            if session.phase == .connected || (session.tabDesktopModel.hasCachedFrame && (session.isReconnecting || session.isRetrying)) {
                RemoteDesktopView(
                    session: session,
                    model: session.tabDesktopModel,
                    embedded: true,
                    focused: isActive,
                    hidden: !isActive,
                    computers: app.profiles,
                    phaseForComputer: { app.sessions[$0]?.phase },
                    onSelectComputer: { app.selectDesktopComputer($0, connect: true) },
                    externalImmersive: $desktopImmersive
                )
                .id(session.profile.id)
                .padding(.leading, (isLandscape && !desktopImmersive) ? 58 : 0)
                .padding(.bottom, (isLandscape || desktopImmersive) ? 0 : 72)
            } else {
                VStack(spacing: 16) {
                    topBar
                    if app.profiles.count > 1 {
                        desktopComputerSwitchStrip(selected: session.profile)
                    }
                    Spacer()
                    if session.phase == .connecting || session.isReconnecting || session.isRetrying {
                        if isActive {
                            PatientLoadingView(kind: session.phase == .connecting ? .computer(name: session.profile.name) : .reconnecting)
                                .padding(.horizontal, 24)
                        }
                    } else if session.phase == .awaitingApproval {
                        Image(systemName: "lock.shield").font(.system(size: 40)).foregroundStyle(theme.swiftUIAccent)
                        Text("Waiting for approval").font(.headline)
                        Text(verbatim: session.deviceCode).font(.title3.monospaced())
                        if isActive {
                            CalmProgressTrack(height: 3.5, accent: theme.swiftUIAccent)
                                .frame(maxWidth: 200)
                        }
                    } else {
                        Image(systemName: "display").font(.system(size: 40)).foregroundStyle(theme.swiftUIMuted)
                        Text(verbatim: session.profile.name).font(.headline)
                        if case .failed(let failure) = session.phase {
                            Text(SessionView.message(for: failure))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        } else {
                            Text("Not connected").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Button { Task { await session.retry() } } label: {
                            Text("Reconnect")
                                .frame(minWidth: 104)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.swiftUIAccent)
                    }
                    Spacer()
                }
                .padding(.leading, isLandscape ? 62 : 0)
            }
        } else if let target = app.desktopProfile {
            VStack(spacing: 14) {
                topBar
                if app.profiles.count > 1 {
                    desktopComputerSwitchStrip(selected: target)
                }
                Spacer()
                Image(systemName: "display").font(.system(size: 42)).foregroundStyle(.secondary)
                Text("Connect to \(target.name) to view its screen.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Connect") { app.selectDesktopComputer(target, connect: true) }
                    .buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding(.leading, isLandscape ? 62 : 0)
            .onAppear { app.selectDesktopComputer(target, connect: true) }
        } else {
            emptyComputersView
        }
    }

    private func desktopComputerSwitchStrip(selected: HostProfile) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(app.profiles) { profile in
                    let active = profile.id == selected.id
                    Button {
                        app.selectDesktopComputer(profile, connect: true)
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(sessionDotColor(app.sessions[profile.id]))
                                .frame(width: 7, height: 7)
                            Text(verbatim: profile.name)
                                .font(.caption.weight(active ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? .white : theme.swiftUIForeground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(active ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: Capsule())
                        .overlay(Capsule().strokeBorder(active ? Color.clear : theme.swiftUIBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("desktop-computer-pill")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    // MARK: settings tab

    private var settingsTab: some View {
        VStack(spacing: 0) {
            topBar
            // Top functional tab bar — directly displays each setting category with live previews
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    settingsSectionPill(.themes, symbol: "paintpalette", title: "Themes")
                    settingsSectionPill(.font, symbol: "textformat.size", title: "Font size")
                    settingsSectionPill(.sync, symbol: "icloud.and.arrow.up", title: "Cloud Sync")
                    settingsSectionPill(.computers, symbol: "desktopcomputer", title: "Computers")
                    settingsSectionPill(.about, symbol: "info.circle", title: "About")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(theme.swiftUISurface)
            .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }

            Group {
                switch app.settingsSection {
                case .themes:
                    ThemeGalleryView(embedded: true)
                case .font:
                    fontSettingsPane
                case .sync:
                    cloudSyncSettingsPane
                case .computers:
                    computersSettingsPane
                case .about:
                    aboutSettingsPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func settingsSectionPill(_ section: SettingsSection, symbol: String, title: LocalizedStringKey) -> some View {
        let selected = app.settingsSection == section
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) { app.settingsSection = section }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? .white : theme.swiftUIForeground)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(selected ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : theme.swiftUIBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings-tab-\(section.rawValue)")
    }

    /// Dedicated Font Size settings panel with real-time simulated terminal preview rendered in the active terminal theme.
    private var fontSettingsPane: some View {
        let term = terminalSettings.activeTheme
        let keepCLI = terminalSettings.preserveNativeCLIColors
        let fg = term.effectiveSwiftUIForeground(preserveNativeCLIColors: keepCLI)
        let red = term.effectivePreviewColor(ansiIndex: 1, preserveNativeCLIColors: keepCLI)
        let green = term.effectivePreviewColor(ansiIndex: 2, preserveNativeCLIColors: keepCLI)
        let yellow = term.effectivePreviewColor(ansiIndex: 3, preserveNativeCLIColors: keepCLI)
        let blue = term.effectivePreviewColor(ansiIndex: 4, preserveNativeCLIColors: keepCLI)
        let magenta = term.effectivePreviewColor(ansiIndex: 5, preserveNativeCLIColors: keepCLI)
        let cyan = term.effectivePreviewColor(ansiIndex: 6, preserveNativeCLIColors: keepCLI)
        let size = CGFloat(terminalSettings.fontSize)
        let presets: [Double] = [11, 13, 14, 16, 18, 20]
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Live terminal preview box
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Circle().fill(red).frame(width: 9, height: 9)
                        Circle().fill(yellow).frame(width: 9, height: 9)
                        Circle().fill(green).frame(width: 9, height: 9)
                        Spacer()
                        Text(verbatim: "\(term.name) · \(Int(terminalSettings.fontSize)) pt")
                            .font(.caption2.monospaced())
                            .foregroundStyle(term.swiftUIMuted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(term.swiftUISurface)

                    VStack(alignment: .leading, spacing: 5) {
                        (Text(verbatim: "~/remotecoding ").foregroundStyle(cyan)
                         + Text(verbatim: "$ ").foregroundStyle(green)
                         + Text(verbatim: "git status -sb").foregroundStyle(fg))
                        (Text(verbatim: "## ").foregroundStyle(term.swiftUIMuted)
                         + Text(verbatim: "main...origin/main").foregroundStyle(blue))
                        (Text(verbatim: " M ").foregroundStyle(yellow)
                         + Text(verbatim: "TerminalHost.swift").foregroundStyle(fg))
                        (Text(verbatim: "func ").foregroundStyle(magenta)
                         + Text(verbatim: "render").foregroundStyle(blue)
                         + Text(verbatim: "(size: ").foregroundStyle(fg)
                         + Text(verbatim: "\(Int(terminalSettings.fontSize))").foregroundStyle(yellow)
                         + Text(verbatim: ")").foregroundStyle(fg))
                        (Text(verbatim: "✓ ").foregroundStyle(green)
                         + Text(verbatim: "中文与 English 等宽预览 123456").foregroundStyle(fg))
                    }
                    .font(.system(size: size, design: .monospaced))
                    .lineSpacing(3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
                    .background(term.swiftUIBackground)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                .accessibilityIdentifier("font-live-preview")

                // Slider & +/- stepper card
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Font size")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                        Spacer()
                        Text(verbatim: "\(Int(terminalSettings.fontSize)) pt")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(theme.swiftUIAccent)
                            .accessibilityIdentifier("font-size-value")
                    }

                    HStack(spacing: 12) {
                        Button { terminalSettings.fontSize -= 1 } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.title2)
                                .foregroundStyle(terminalSettings.fontSize > TerminalSettings.minFontSize ? theme.swiftUIForeground : theme.swiftUIMuted)
                        }
                        .buttonStyle(.plain)
                        .disabled(terminalSettings.fontSize <= TerminalSettings.minFontSize)
                        .accessibilityIdentifier("font-size-minus")

                        Slider(
                            value: Binding(get: { terminalSettings.fontSize }, set: { terminalSettings.fontSize = $0.rounded() }),
                            in: TerminalSettings.minFontSize...TerminalSettings.maxFontSize,
                            step: 1
                        )
                        .tint(theme.swiftUIAccent)

                        Button { terminalSettings.fontSize += 1 } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.title2)
                                .foregroundStyle(terminalSettings.fontSize < TerminalSettings.maxFontSize ? theme.swiftUIForeground : theme.swiftUIMuted)
                        }
                        .buttonStyle(.plain)
                        .disabled(terminalSettings.fontSize >= TerminalSettings.maxFontSize)
                        .accessibilityIdentifier("font-size-plus")
                    }

                    // Quick size presets
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { preset in
                            let active = Int(terminalSettings.fontSize) == Int(preset)
                            Button { terminalSettings.fontSize = preset } label: {
                                Text(verbatim: "\(Int(preset))")
                                    .font(.caption.weight(active ? .semibold : .medium).monospacedDigit())
                                    .foregroundStyle(active ? .white : theme.swiftUIForeground)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(active ? theme.swiftUIAccent : theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(active ? Color.clear : theme.swiftUIBorder, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("font-preset-\(Int(preset))")
                        }
                    }
                }
                .padding(14)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
            }
            .padding(16)
            .padding(.bottom, 84)
        }
    }

    // MARK: Stage 4b encrypted cloud sync settings pane

    private var cloudSyncSettingsPane: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let key = app.cloudSyncKey {
                        cloudSyncEnabledCards(key: key)
                    } else {
                        cloudSyncSetupCards
                    }
                    Color.clear
                        .frame(height: 96)
                        .id("cloud-sync-bottom-spacer")
                }
                .padding(16)
            }
            .onChange(of: showSyncKeyQR) { _, shown in
                guard shown else { return }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    withAnimation(.easeOut(duration: 0.25)) {
                        scrollProxy.scrollTo("cloud-sync-bottom-spacer", anchor: .bottom)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cloud-sync-pane")
    }

    @ViewBuilder
    private var cloudSyncSetupCards: some View {
        let hasComputers = !app.profiles.isEmpty

        if hasComputers {
            cloudSyncCreateVaultCard(hasComputers: true)
            cloudSyncJoinVaultCard(prominent: false)
        } else {
            // On an empty new device (0 computers), joining an existing device's vault is the primary action;
            // creating a brand-new empty vault is blocked until at least one computer is added.
            cloudSyncJoinVaultCard(prominent: true)
            cloudSyncCreateVaultCard(hasComputers: false)
        }
    }

    private func cloudSyncCreateVaultCard(hasComputers: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.swiftUIAccent.opacity(hasComputers ? 0.16 : 0.10))
                    Image(systemName: "lock.icloud.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(hasComputers ? theme.swiftUIAccent : theme.swiftUIMuted)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Encrypted Cloud Sync")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("End-to-end encrypted across phones & iPads")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 9) {
                cloudFeatureRow(symbol: "desktopcomputer", text: "Syncs saved computers, custom names, layouts & notes")
                cloudFeatureRow(symbol: "key.fill", text: "No account or email — only your device key")
                cloudFeatureRow(symbol: "lock.shield", text: "Server only sees AES-256-GCM ciphertext")
            }
            .padding(.top, 2)

            if hasComputers {
                Button {
                    cloudSyncError = nil
                    do {
                        _ = try app.enableNewCloudSync()
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    } catch AppModel.CloudSyncKeyError.noComputers {
                        cloudSyncError = String(localized: "Add at least one computer first before creating a new Cloud Sync vault.")
                    } catch {
                        cloudSyncError = String(localized: "Could not save the sync key to this device's Keychain.")
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Enable Cloud Sync")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(theme.swiftUIAccent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cloud-sync-enable")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                            .padding(.top, 1)
                        Text("Add at least one computer first before creating a new Cloud Sync vault.")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button { adding = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("Add computer")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(theme.swiftUIAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(theme.swiftUIAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIAccent.opacity(0.35), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud-sync-empty-add-computer")
                }
                .padding(12)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
            }
        }
        .padding(16)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private func cloudSyncJoinVaultCard(prominent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Already using Cloud Sync on another device?")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Paste or scan your 9VSYNC key to import computers, layouts, and notes.")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
            }

            HStack(spacing: 8) {
                TextField("9VSYNC-…", text: $joinKeyText)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                    .accessibilityIdentifier("cloud-sync-join-input")

                Button { scanningSyncKey = true } label: {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(prominent ? .white : theme.swiftUIForeground)
                        .frame(width: 40, height: 40)
                        .background(
                            prominent ? theme.swiftUIAccent : theme.swiftUIBackground,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(prominent ? Color.clear : theme.swiftUIBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scan QR")
                .accessibilityIdentifier("cloud-sync-scan-qr")
            }

            if let cloudSyncError {
                Text(verbatim: cloudSyncError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("cloud-sync-error")
            }

            let trimmed = joinKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
            Button { handleJoinCloudSync() } label: {
                Text("Join Sync Vault")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(
                        trimmed.isEmpty
                            ? theme.swiftUIMuted
                            : (prominent ? .white : theme.swiftUIAccent)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(
                        trimmed.isEmpty
                            ? theme.swiftUIBackground
                            : (prominent ? theme.swiftUIAccent : theme.swiftUIAccent.opacity(0.14)),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                trimmed.isEmpty
                                    ? theme.swiftUIBorder
                                    : (prominent ? Color.clear : theme.swiftUIAccent.opacity(0.45)),
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty)
            .accessibilityIdentifier("cloud-sync-join-button")
        }
        .padding(16)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    @ViewBuilder
    private func cloudSyncEnabledCards(key: SyncVaultKey) -> some View {
        let isSyncing = app.cloudSyncStatus == .syncing
        let vaultHasContent = !app.profiles.isEmpty || app.cloudSyncedComputerCount > 0
        let dotColor: Color = switch app.cloudSyncStatus {
        case .synced: vaultHasContent ? .green : .orange
        case .syncing: theme.swiftUIAccent
        case .error: .orange
        case .idle, .disabled: .gray
        }

        // Status & manual sync card (fixed subtitle height prevents vertical jump/flash during sync)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vaultHasContent ? cloudSyncHeadline : "Cloud vault is empty")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .accessibilityIdentifier("cloud-sync-status")
                    Group {
                        if isSyncing {
                            Text("Checking cloud vault…")
                        } else if case .synced(_, let date) = app.cloudSyncStatus, let date {
                            Text(date, style: .relative)
                        } else {
                            Text("Ready")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(height: 14, alignment: .leading)
                }
                Spacer()
                if isSyncing {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if case .error(let msg) = app.cloudSyncStatus {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(verbatim: msg)
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if !vaultHasContent {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No computers remain in this vault. Add a computer to resume syncing, or disconnect Cloud Sync on this device.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                    Button { adding = true } label: {
                        Label("Add computer", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud-sync-empty-vault-add")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if app.profiles.isEmpty && app.cloudSyncedWorkspaceCount > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIAccent)
                        Text("Your synced workspaces are ready. Add your computer with its 10-character pairing code to restore its canvas and notes on this device.")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                    }
                    Button { adding = true } label: {
                        Label("Add computer", systemImage: "desktopcomputer")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud-sync-add-computer")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.swiftUIAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(spacing: 8) {
                cloudMetaRow(label: "Vault ID", value: "#\(key.shortFingerprint)", id: "cloud-sync-fingerprint")
                theme.swiftUIBorder.frame(height: 0.5)
                cloudMetaRow(label: "Synced computers", value: "\(app.cloudSyncedComputerCount)")
                theme.swiftUIBorder.frame(height: 0.5)
                cloudMetaRow(label: "Synced workspaces", value: "\(app.cloudSyncedWorkspaceCount)")
                theme.swiftUIBorder.frame(height: 0.5)
                cloudMetaRow(label: "Encryption", value: "AES-256-GCM · Ed25519")
            }
            .padding(12)
            .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                syncFeedbackText = nil
                Task {
                    await app.syncCloudNow(silent: false)
                    switch app.cloudSyncStatus {
                    case .synced(let rev, _):
                        if app.cloudSyncedComputerCount == 0 && app.cloudSyncedWorkspaceCount == 0 {
                            syncFeedbackText = String(localized: "Vault is empty — add a computer to sync.")
                        } else {
                            syncFeedbackText = String(localized: "Up to date (rev #\(rev))")
                        }
                    case .error(let msg):
                        syncFeedbackText = msg
                    default:
                        break
                    }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    syncFeedbackText = nil
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(isSyncing ? "Syncing…" : "Sync now")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(isSyncing ? theme.swiftUIAccent.opacity(0.65) : theme.swiftUIAccent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isSyncing)
            .accessibilityIdentifier("cloud-sync-now")

            if let syncFeedbackText {
                Text(verbatim: syncFeedbackText)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIAccent)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("cloud-sync-feedback")
            }
        }
        .padding(16)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))

        // Sync Key & QR card (hidden when the vault is completely empty so users never share an empty 0-computer QR)
        if vaultHasContent {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sync Key")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Keep this key private. Anyone with it can decrypt your synced layouts and notes.")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
            }

            HStack(spacing: 8) {
                Text(verbatim: revealSyncKey ? key.formatted : "9VSYNC-•••••-•••••-•••••-…-\(key.shortFingerprint)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(revealSyncKey ? 3 : 1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("cloud-sync-key-text")

                Button { revealSyncKey.toggle() } label: {
                    Image(systemName: revealSyncKey ? "eye.slash" : "eye")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cloud-sync-reveal-key")
            }
            .padding(12)
            .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = key.formatted
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copiedSyncKey = true
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        copiedSyncKey = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copiedSyncKey ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 13, weight: .semibold))
                        Text(copiedSyncKey ? "Copied" : "Copy key")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(copiedSyncKey ? .green : theme.swiftUIForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cloud-sync-copy-key")

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showSyncKeyQR.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 13, weight: .semibold))
                        Text(showSyncKeyQR ? "Hide QR" : "Show QR")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(showSyncKeyQR ? theme.swiftUIAccent : theme.swiftUIForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(
                        showSyncKeyQR ? theme.swiftUIAccent.opacity(0.14) : theme.swiftUIBackground,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(showSyncKeyQR ? theme.swiftUIAccent.opacity(0.45) : theme.swiftUIBorder, lineWidth: 0.9)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cloud-sync-toggle-qr")
            }

            if showSyncKeyQR, let qr = Self.makeQRImage(from: key.formatted) {
                VStack(spacing: 8) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 176, height: 176)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityIdentifier("cloud-sync-qr-image")
                    Text("Scan on another iPhone or iPad to link")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .id("cloud-sync-qr-anchor")
            }
        }
        .padding(16)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
        }

        // Disconnect / Wipe card
        VStack(spacing: 0) {
            Button {
                revealSyncKey = false
                showSyncKeyQR = false
                Task { await app.disableCloudSync(wipeRemote: false) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.slash")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    Text("Disconnect this device")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-sync-disconnect")

            theme.swiftUIBorder.frame(height: 0.5)

            Button { confirmWipeCloud = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.red)
                    Text("Delete cloud data")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-sync-wipe")
        }
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private var cloudSyncHeadline: LocalizedStringKey {
        switch app.cloudSyncStatus {
        case .synced(let rev, _):
            return rev > 0 ? "Synced · rev #\(rev)" : "Cloud Sync active"
        case .syncing:
            return "Syncing encrypted vault…"
        case .error:
            return "Cloud sync error"
        case .idle:
            return "Cloud Sync ready"
        case .disabled:
            return "Cloud Sync"
        }
    }

    private func cloudFeatureRow(symbol: String, text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.swiftUIAccent)
                .frame(width: 20)
            Text(text)
                .font(.caption)
                .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
        }
    }

    private func cloudMetaRow(label: LocalizedStringKey, value: String, id: String? = nil) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
            Spacer()
            if let id {
                Text(verbatim: value)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(theme.swiftUIForeground)
                    .accessibilityIdentifier(id)
            } else {
                Text(verbatim: value)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(theme.swiftUIForeground)
            }
        }
    }

    private func handleJoinCloudSync() {
        cloudSyncError = nil
        do {
            _ = try app.joinCloudSync(keyText: joinKeyText)
            joinKeyText = ""
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch AppModel.CloudSyncKeyError.invalidKey {
            cloudSyncError = String(localized: "Invalid sync key. Check for typos or scan the QR code again.")
        } catch {
            cloudSyncError = String(localized: "Could not save the sync key to this device's Keychain.")
        }
    }

    private static let qrContext = CIContext()

    private static func makeQRImage(from text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = qrContext.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private var computersSettingsPane: some View {
        List {
            Section("Computers") {
                ForEach(app.profiles) { profile in
                    HStack(spacing: 12) {
                        Image(systemName: "desktopcomputer").foregroundStyle(theme.swiftUIAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name).font(.headline).foregroundStyle(theme.swiftUIForeground)
                            Text(profile.serverURL.absoluteString).font(.caption).foregroundStyle(theme.swiftUIMuted).lineLimit(1)
                        }
                        Spacer()
                        if app.sessions[profile.id]?.phase == .connected {
                            Text("Connected").font(.caption).foregroundStyle(.green)
                        }
                        Button {
                            renameComputerText = profile.name
                            renamingComputer = profile
                        } label: {
                            Image(systemName: "pencil").font(.footnote).foregroundStyle(theme.swiftUIMuted)
                        }
                        .buttonStyle(.plain)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        app.activate(profile, connect: true)
                        app.activeTab = .sessions
                    }
                    .swipeActions { Button("Delete", role: .destructive) { requestDeleteComputer(profile) } }
                }
                Button { adding = true } label: {
                    Label("Add computer", systemImage: "plus")
                }
            }
            .listRowBackground(theme.swiftUISurfaceElevated)

            Color.clear
                .frame(height: 84)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .scrollContentBackground(.hidden)
    }

    private var aboutSettingsPane: some View {
        List {
            Section("About") {
                HStack {
                    Text("Version").foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    Text(verbatim: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.26")
                        .foregroundStyle(theme.swiftUIMuted)
                }
                HStack {
                    Text("Terminal themes").foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    Text(verbatim: "\(terminalSettings.activeTheme.name) (\(TerminalTheme.catalog.count))")
                        .foregroundStyle(theme.swiftUIMuted)
                }
                HStack {
                    Text("Font size").foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    Text(verbatim: "\(Int(terminalSettings.fontSize)) pt")
                        .foregroundStyle(theme.swiftUIMuted)
                }
            }
            .listRowBackground(theme.swiftUISurfaceElevated)

            Color.clear
                .frame(height: 84)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: floating capsule switcher

    private func floatingTabBar(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            tabPill(tab: .sessions, symbol: "checklist", title: "Sessions", id: "tab-sessions", compact: vertical)
            canvasPill(compact: vertical)
            tabPill(tab: .desktop, symbol: "display", title: "Remote Desktop", id: "tab-desktop", compact: vertical)
            tabPill(tab: .settings, symbol: "gearshape", title: "Settings", id: "tab-settings", compact: vertical)
        }
        .padding(.horizontal, vertical ? 6 : 10)
        .padding(.vertical, vertical ? 10 : 8)
        .background(theme.swiftUISurfaceElevated.opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 1))
        .shadow(color: .black.opacity(theme.isLight ? 0.14 : 0.45), radius: 14, y: 5)
        .padding(.horizontal, vertical ? 0 : 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(vertical ? "floating-tab-rail-left" : "floating-tab-bar-bottom")
    }

    private func tabPill(tab: AppModel.HomeTab, symbol: String, title: LocalizedStringKey, id: String, compact: Bool) -> some View {
        let selected = app.activeTab == tab
        return Button {
            app.activeTab = tab
            if tab == .desktop, app.desktopSession == nil, let target = app.desktopProfile {
                app.selectDesktopComputer(target, connect: true)
            }
        } label: {
            Group {
                if compact {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: selected ? .semibold : .medium))
                        .frame(width: 38, height: 38)
                        .background(selected ? theme.swiftUIAccent.opacity(0.18) : Color.clear, in: Circle())
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: symbol)
                            .font(.system(size: 17, weight: .medium))
                        Text(title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(minWidth: 64)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
            }
            .foregroundStyle(selected ? theme.swiftUIAccent : theme.swiftUIMuted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func canvasPill(compact: Bool) -> some View {
        let hasComputer = !app.profiles.isEmpty
        return Button {
            if let profile = app.session?.profile ?? app.profiles.first {
                app.open(profile, connect: true)
            }
        } label: {
            Group {
                if compact {
                    Image(systemName: "rectangle.split.2x2")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 38, height: 38)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: "rectangle.split.2x2")
                            .font(.system(size: 17, weight: .medium))
                        Text("Canvas")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(minWidth: 64)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
            }
            .foregroundStyle(theme.swiftUIMuted.opacity(hasComputer ? 1 : 0.4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasComputer)
        .accessibilityLabel("Canvas")
        .accessibilityIdentifier("tab-canvas")
    }

    private var emptyComputersView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Hero onboarding card (consistent with Cloud Sync & Theme Gallery cards)
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(theme.swiftUIAccent.opacity(0.16))
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(theme.swiftUIAccent)
                        }
                        .frame(width: 52, height: 52)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("No computers yet")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(theme.swiftUIForeground)
                            Text("Add the computer you want to control.")
                                .font(.caption)
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        cloudFeatureRow(symbol: "apple.terminal", text: "Run terminals, Claude Code, Codex & Antigravity remotely")
                        cloudFeatureRow(symbol: "folder", text: "Browse project files and preview local dev ports")
                        cloudFeatureRow(symbol: "display", text: "View & control your Mac desktop over an encrypted link")
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))

                    Button { adding = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 15, weight: .semibold))
                            Text("Add computer")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(theme.swiftUIAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(18)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))

                // Secondary Cloud Sync import card for linking a second iPhone/iPad
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Have 9Vibe on another iPhone or iPad?")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.swiftUIForeground)
                            Text("Scan or enter your 9VSYNC key to import computers, layouts, and notes.")
                                .font(.caption)
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                        Spacer(minLength: 0)
                    }

                    Button {
                        app.openCloudSyncSettings()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "icloud.and.arrow.up")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(app.isCloudSyncEnabled ? "Cloud Sync" : "Join Cloud Sync")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(theme.swiftUIAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(theme.swiftUIAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIAccent.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("empty-join-cloud-sync")
                }
                .padding(16)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
            }
            .padding(16)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
    }

    private func requestDeleteComputer(_ profile: HostProfile) {
        if app.isCloudSyncEnabled {
            deletingSyncedComputer = profile
        } else {
            app.delete(profile)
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

/// New Terminal modal inspired by modern agent launchers:
/// - Top tabs: New terminal | History (resumes past Claude/Codex sessions from the host)
/// - 2-column engine grid (Terminal, Claude Code, Codex, OpenCode, Gemini CLI)
/// - Optional skip-permissions checkbox for Claude Code / Codex
/// - Custom terminal name + full-width Cancel / Create buttons.
private struct NewTerminalSheet: View {
    enum Tab { case create, history }
    enum Engine: String, CaseIterable, Identifiable {
        case terminal, claude, codex, opencode, antigravity, gemini
        var id: String { rawValue }
        var title: String {
            switch self {
            case .terminal: "Terminal"
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .opencode: "OpenCode"
            case .antigravity: "Antigravity"
            case .gemini: "Gemini CLI"
            }
        }
        var agentTag: String? { self == .terminal ? nil : rawValue }
        var skipFlag: String? {
            switch self {
            case .claude: "--dangerously-skip-permissions"
            case .codex: "--full-auto"
            case .antigravity: "--dangerously-skip-permissions"
            default: nil
            }
        }
        func launchCommand(skipPermissions: Bool) -> String? {
            switch self {
            case .terminal: return nil
            case .claude: return skipPermissions ? "claude --dangerously-skip-permissions" : "claude"
            case .codex: return skipPermissions ? "codex --full-auto" : "codex"
            case .opencode: return "opencode"
            case .antigravity: return skipPermissions ? "agy --dangerously-skip-permissions" : "agy"
            case .gemini: return "gemini"
            }
        }
    }

    let session: HostSession
    let workspaceName: String?
    let cwd: String?
    let nextNumber: Int
    let onCreate: (String?, String?, String?) async -> Void
    let onResumeHistory: (TerminalSession.AgentHistoryItem) async -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("newTerminalSkipPermissions") private var skipPermissions = false
    @State private var tab: Tab = .create
    @State private var engine: Engine = .claude
    @State private var name = ""
    @State private var creating = false
    @State private var history: [TerminalSession.AgentHistoryItem] = []
    @State private var loadingHistory = false

    private static let accent = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
    private static let sheetBg = Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255)

    private var placeholderName: String {
        switch engine {
        case .terminal: "Term \(nextNumber)"
        case .claude: "Claude \(nextNumber)"
        case .codex: "Codex \(nextNumber)"
        case .opencode: "OpenCode \(nextNumber)"
        case .antigravity: "Antigravity \(nextNumber)"
        case .gemini: "Gemini \(nextNumber)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top modal tab header
            HStack(spacing: 18) {
                modalTab(.create, symbol: "apple.terminal", title: "New terminal")
                modalTab(.history, symbol: "clock.arrow.circlepath", title: "History")
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .overlay(alignment: .bottom) { Color.white.opacity(0.08).frame(height: 0.5) }

            if tab == .create {
                createBody
            } else {
                historyBody
            }
        }
        .background(Self.sheetBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: tab) {
            guard tab == .history, history.isEmpty else { return }
            loadingHistory = true
            history = await session.listAgentSessions(cwd: cwd)
            loadingHistory = false
        }
    }

    private func modalTab(_ value: Tab, symbol: String, title: LocalizedStringKey) -> some View {
        let selected = tab == value
        return Button { tab = value } label: {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 13))
                    Text(title).font(.subheadline.weight(selected ? .semibold : .medium))
                }
                .foregroundStyle(selected ? .white : .secondary)
                (selected ? Self.accent : Color.clear).frame(height: 2)
            }
        }
        .buttonStyle(.plain)
    }

    private var createBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let workspaceName {
                        HStack(spacing: 8) {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: workspaceName).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                                if let cwd, !cwd.isEmpty {
                                    Text(verbatim: cwd).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    }

                    // 2-column engine grid
                    let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 10) {
                        ForEach(Engine.allCases) { item in
                            engineCell(item)
                        }
                    }

                    // Skip permissions toggle (for Claude Code / Codex)
                    if let flag = engine.skipFlag {
                        Button { skipPermissions.toggle() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: skipPermissions ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 18))
                                    .foregroundStyle(skipPermissions ? Self.accent : .secondary)
                                Text(verbatim: flag)
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.85))
                                Spacer()
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    // Optional name field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Name (optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(placeholderName, text: $name)
                            .font(.body)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            .accessibilityIdentifier("new-terminal-name")
                    }
                }
                .padding(18)
            }

            // Full-width Cancel / Create footer
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    creating = true
                    Task {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalName = trimmed.isEmpty ? placeholderName : trimmed
                        await onCreate(finalName, engine.agentTag, engine.launchCommand(skipPermissions: skipPermissions))
                        dismiss()
                    }
                } label: {
                    Group {
                        if creating { ProgressView().tint(.white) }
                        else { Text("Create").font(.subheadline.weight(.semibold)).foregroundStyle(.white) }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Self.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(creating)
                .accessibilityIdentifier("new-terminal-confirm")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color.black.opacity(0.2))
        }
    }

    private func engineCell(_ item: Engine) -> some View {
        let selected = engine == item
        return Button { engine = item } label: {
            HStack(spacing: 9) {
                engineIcon(item)
                Text(verbatim: item.title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .white : .white.opacity(0.75))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Self.accent)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(selected ? Self.accent.opacity(0.14) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Self.accent.opacity(0.8) : Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func engineIcon(_ item: Engine) -> some View {
        switch item {
        case .terminal: AgentIconView(kind: .terminal, size: 18)
        case .claude: AgentIconView(kind: .claude, size: 18)
        case .codex: AgentIconView(kind: .codex, size: 18)
        case .opencode:
            Image(systemName: "square.inset.filled").font(.system(size: 15)).foregroundStyle(.white.opacity(0.9)).frame(width: 18, height: 18)
        case .antigravity: AgentIconView(kind: .antigravity, size: 18)
        case .gemini:
            Image(systemName: "sparkles").font(.system(size: 15)).foregroundStyle(.blue).frame(width: 18, height: 18)
        }
    }

    private var historyBody: some View {
        let visibleHistory = history.filter { !session.isHistoryItemClaimed($0) }
        return Group {
            if loadingHistory {
                VStack { Spacer(); ProgressView(); Spacer() }
            } else if visibleHistory.isEmpty {
                ContentUnavailableView {
                    Label("No recent conversations", systemImage: "clock")
                } description: {
                    Text("Past Claude Code or Codex sessions in this folder appear here.")
                }
            } else {
                List(visibleHistory) { item in
                    let kind = AgentKind.from(agent: item.agent, title: item.title)
                    Button {
                        creating = true
                        Task {
                            await onResumeHistory(item)
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            AgentIconView(kind: kind, size: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let cwd = item.cwd {
                                    Text(verbatim: cwd).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                            Spacer()
                            Image(systemName: "arrow.uturn.forward")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .disabled((item.resume == nil && item.openSessionId == nil) || creating)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

/// Interactive folder picker for creating a host workspace: browses real directories on the computer via `RemoteFiles`
/// with breadcrumbs, search/jump bar, recent workspace shortcuts, and a bottom "Choose <folder>" CTA.
private struct DirectoryPickerSheet: View {
    let session: HostSession
    let onChoose: (String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentPath = ""
    @State private var parentPath: String?
    @State private var folders: [RemoteFiles.Entry] = []
    @State private var query = ""
    @State private var loading = false
    @State private var error: String?
    @State private var creating = false

    private static let accent = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
    private static let sheetBg = Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255)

    private var currentName: String {
        let base = URL(fileURLWithPath: currentPath).lastPathComponent
        return base.isEmpty || base == "/" ? currentPath : base
    }

    private var filteredFolders: [RemoteFiles.Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !q.hasPrefix("/"), !q.hasPrefix("~") else { return folders }
        return folders.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var breadcrumbs: [(label: String, path: String)] {
        guard !currentPath.isEmpty else { return [] }
        let parts = currentPath.split(separator: "/").map(String.init)
        var acc = ""
        var out: [(String, String)] = [("/", "/")]
        for part in parts {
            acc += "/" + part
            out.append((part, acc))
        }
        return out
    }

    private var recentPaths: [TerminalSession.HostWorkspace] {
        session.workspaces.filter { $0.path?.isEmpty == false }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("New workspace folder")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Color.white.opacity(0.08).frame(height: 0.5) }

            // Breadcrumb bar: Up, Home, clickable path segments
            HStack(spacing: 8) {
                Button {
                    if let parent = parentPath { Task { await load(parent) } }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(parentPath != nil ? .white.opacity(0.85) : .secondary.opacity(0.4))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(parentPath == nil)

                Button { Task { await load(nil) } } label: {
                    Image(systemName: "house")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            let isLast = idx == breadcrumbs.count - 1
                            Button { Task { await load(crumb.path) } } label: {
                                Text(verbatim: crumb.label)
                                    .font(.caption.weight(isLast ? .semibold : .regular))
                                    .foregroundStyle(isLast ? .white : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            // Search / jump bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.subheadline)
                TextField("Search folders, or enter path like /Users/me", text: $query)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .onSubmit {
                        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        if q.hasPrefix("/") || q.hasPrefix("~") {
                            Task { await load(q) }
                        }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            // Recent workspace shortcuts
            if !recentPaths.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECENT")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recentPaths) { ws in
                                if let path = ws.path {
                                    Button { Task { await load(path) } } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: "folder").font(.caption).foregroundStyle(.secondary)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(verbatim: ws.name).font(.caption.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                                                Text(verbatim: path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .frame(maxWidth: 170, alignment: .leading)
                                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
                .padding(.bottom, 8)
            }

            if let error {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Directory list
            Group {
                if loading && folders.isEmpty {
                    VStack { Spacer(); ProgressView(); Spacer() }
                } else if filteredFolders.isEmpty {
                    VStack(spacing: 6) {
                        Spacer()
                        Image(systemName: "folder").font(.title2).foregroundStyle(.secondary)
                        Text("No subfolders here").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                    }
                } else {
                    List(filteredFolders, id: \.path) { entry in
                        Button {
                            query = ""
                            Task { await load(entry.path) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: entry.name)
                                    .font(.body)
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom Choose CTA
            VStack(alignment: .leading, spacing: 8) {
                if !currentPath.isEmpty {
                    Text(verbatim: currentPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Button {
                    guard !currentPath.isEmpty else { return }
                    creating = true
                    error = nil
                    Task {
                        do {
                            try await onChoose(currentName, currentPath)
                            dismiss()
                        } catch {
                            self.error = String(describing: error)
                            creating = false
                        }
                    }
                } label: {
                    Group {
                        if creating { ProgressView().tint(.white) }
                        else { Text("Choose \"\(currentName)\"").font(.subheadline.weight(.semibold)).foregroundStyle(.white) }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(currentPath.isEmpty ? Self.accent.opacity(0.4) : Self.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(creating || currentPath.isEmpty)
                .accessibilityIdentifier("new-workspace-confirm")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.24))
            .overlay(alignment: .top) { Color.white.opacity(0.08).frame(height: 0.5) }
        }
        .background(Self.sheetBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await load(nil) }
    }

    private func load(_ path: String?) async {
        loading = true
        error = nil
        do {
            let listing = try await session.files.list(path, showHidden: false)
            currentPath = listing.path
            parentPath = listing.isTop ? nil : listing.parent
            folders = listing.entries.filter { $0.kind == RemoteFiles.Kind.folder }
        } catch {
            self.error = String(describing: error)
        }
        loading = false
    }
}
