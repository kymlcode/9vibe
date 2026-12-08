import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import UniformTypeIdentifiers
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

    private struct QuotaTarget: Identifiable {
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
    private var duoPosture: DuoPostureManager { DuoPostureManager.shared }
    @AppStorage("hubViewMode") private var viewModeRaw: String = ViewMode.list.rawValue
    @State private var collapsedComputers: Set<UUID> = []
    @State private var collapsedWorkspaces: Set<String> = []
    /// Workspace keys (`"<profileID>:<groupID>"`) whose "External & past sessions" section is currently visible (hidden by default).
    @State private var visibleHistoryWorkspaces: Set<String> = []
    @State private var expandedHistoryWorkspaces: Set<String> = []
    @State private var resumingHistoryID: String?
    @State private var draggingSessionID: String?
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
    @State private var workingFolders: WorkingFoldersTarget?
    @State private var newTerminalAfterFolders: TerminalTarget?
    @State private var closingWithFolder: ClosingWithFolder?
    @State private var folderError: String?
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
    /// Presents the Stage 7 global conversation & live terminal search sheet across connected computers.
    @State private var showingGlobalSearch = false
    /// Presents the Stage 8 AI Quota & Host Runtime sheet.
    @State private var quotaTarget: QuotaTarget?
    @State private var activeMenuSheet: VibeMenuSpec?
    @Namespace private var bottomTabNamespace

    private var terminalSettings: TerminalSettings { TerminalSettings.shared }
    private var theme: AppTheme { terminalSettings.appTheme }
    private var viewMode: ViewMode { ViewMode(rawValue: viewModeRaw) ?? .list }

    private func resolvedVerticalBarMetrics(
        in geo: GeometryProxy,
        fullSize: CGSize,
        duoLayout: DuoLayoutState
    ) -> DuoVerticalBarMetrics {
        let observed = duoPosture.verticalBarMetrics
        let liveInsets = UIEdgeInsets(
            top: geo.safeAreaInsets.top,
            left: geo.safeAreaInsets.leading,
            bottom: geo.safeAreaInsets.bottom,
            right: geo.safeAreaInsets.trailing
        )
        var occlusionRects: [CGRect] = []
        #if compiler(>=6.0)
        if #available(iOS 27.1, *) {
            occlusionRects = geo.reservedRegions(kind: .occlusion).map { region in
                // Convert safe-area-relative frame to window-origin coordinates so top/axis math matches `fullSize`.
                region.frame.offsetBy(dx: geo.safeAreaInsets.leading, dy: geo.safeAreaInsets.top)
            }
        }
        #endif
        if observed.isActive {
            // Keep stripWidth fresh with SwiftUI's live safeAreaInsets and enrich occlusion if UIKit didn't report it yet.
            let liveStrip = observed.edge == .trailing
                ? max(observed.stripWidth, geo.safeAreaInsets.trailing)
                : max(observed.stripWidth, geo.safeAreaInsets.leading)
            if observed.topOcclusionMaxY > 0 || occlusionRects.isEmpty {
                return DuoVerticalBarMetrics(
                    edge: observed.edge,
                    stripWidth: liveStrip,
                    topOcclusionMaxY: observed.topOcclusionMaxY,
                    axisOffsetFromOuterEdge: observed.axisOffsetFromOuterEdge
                )
            }
            return DuoLayoutPolicy.resolveVerticalBarMetrics(
                verticalBarEdge: observed.edge,
                windowSize: fullSize,
                safeAreaInsets: liveInsets,
                occlusionRects: occlusionRects,
                isDuoOuterFallback: duoLayout.displaySurface == .duoOuter
            )
        }
        return DuoLayoutPolicy.resolveVerticalBarMetrics(
            verticalBarEdge: .none,
            windowSize: fullSize,
            safeAreaInsets: liveInsets,
            occlusionRects: occlusionRects,
            isDuoOuterFallback: duoLayout.displaySurface == .duoOuter
        )
    }

    private func systemVerticalControlDock(
        metrics: DuoVerticalBarMetrics,
        fullSize: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> some View {
        let stripWidth = metrics.stripWidth
        let capsuleWidth: CGFloat = 54 // 44pt HIG targets + 5pt padding on each side
        let maxOuterMargin = max(4, stripWidth - capsuleWidth - 4)
        let desiredOuterMargin = min(max(4, metrics.resolvedAxisOffsetFromOuterEdge - capsuleWidth * 0.5), maxOuterMargin)
        let topClearance: CGFloat = {
            if fullSize.height >= 560 {
                return max(metrics.topOcclusionMaxY + 18, 168)
            }
            return max(metrics.topOcclusionMaxY + 12, safeAreaInsets.top + 12)
        }()
        let bottomClearance = max(safeAreaInsets.bottom + 12, 24)
        let placement: DuoNavBarPlacement = (metrics.edge == .leading) ? .leadingRail : .trailingRail

        return HStack(spacing: 0) {
            if metrics.edge == .trailing {
                Spacer(minLength: 0)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                floatingTabBar(placement: placement, inSystemVerticalRegion: true)
                Spacer(minLength: 0)
            }
            .padding(.top, topClearance)
            .padding(.bottom, bottomClearance)
            .padding(.leading, metrics.edge == .leading ? desiredOuterMargin : 0)
            .padding(.trailing, metrics.edge == .trailing ? desiredOuterMargin : 0)
            if metrics.edge == .leading {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var rootLayout: some View {
        GeometryReader { geo in
            let fullSize = CGSize(
                width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            )
            let duoLayout = duoPosture.layoutState(for: fullSize, activeTabIsDesktop: app.activeTab == .desktop)
            let liveVerticalBar = resolvedVerticalBarMetrics(in: geo, fullSize: fullSize, duoLayout: duoLayout)
            let dockInSystemVerticalRegion = liveVerticalBar.isActive && duoLayout.isNavVertical
            let isDesktopImmersive = app.activeTab == .desktop && desktopImmersive && app.desktopSession?.phase == .connected
            let inSettingsSubpage = app.activeTab == .settings && !app.settingsPath.isEmpty
            let showNavBar = !isDesktopImmersive && !inSettingsSubpage
            let zAlignment: Alignment = {
                switch duoLayout.navigationPlacement {
                case .leadingRail: .leading
                case .trailingRail: .trailing
                case .bottomBar: .bottom
                }
            }()
            ZStack(alignment: zAlignment) {
                theme.swiftUIBackground.ignoresSafeArea()

                tabContent(duoLayout: duoLayout)
                    .padding(.trailing, (!dockInSystemVerticalRegion && showNavBar && duoLayout.isNavTrailing) ? 58 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showNavBar && !dockInSystemVerticalRegion {
                    floatingTabBar(placement: duoLayout.navigationPlacement, inSystemVerticalRegion: false)
                        .padding(.leading, duoLayout.isNavLeading ? 6 : 0)
                        .padding(.trailing, duoLayout.isNavTrailing ? 6 : 0)
                        .padding(.bottom, duoLayout.isNavBottom ? 10 : 0)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                        .transition(.opacity)
                }

                if showNavBar && dockInSystemVerticalRegion {
                    systemVerticalControlDock(
                        metrics: liveVerticalBar,
                        fullSize: fullSize,
                        safeAreaInsets: geo.safeAreaInsets
                    )
                    .ignoresSafeArea()
                    .transition(.opacity)
                }
            }
            .onAppear { duoPosture.updateViewportSize(fullSize) }
            .onChange(of: fullSize) { _, newSize in duoPosture.updateViewportSize(newSize) }
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: duoLayout)
            .animation(.spring(response: 0.30, dampingFraction: 0.86), value: isDesktopImmersive)
            .animation(.easeInOut(duration: 0.2), value: inSettingsSubpage)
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
        .sheet(isPresented: Binding(get: { app.showingAddComputer }, set: { app.showingAddComputer = $0 })) { AddHostView() }
        .fullScreenCover(isPresented: Binding(get: { app.showingAuthSheet }, set: { if !$0 { app.dismissAuthSheet() } else { app.showingAuthSheet = true } })) {
            IOSWelcomeAuthView(mode: .modalGate(reason: app.authGatePrompt))
                .environment(app)
        }
        .sheet(item: $newTerminalTarget) { target in
            NewTerminalSheet(
                session: target.session,
                workspaceName: target.workspaceName,
                cwd: target.cwd,
                nextNumber: target.session.terminals.count + 1,
                onCreate: { name, agentTag, launchCmd, cwd in
                    let created = try await target.session.startTerminal(
                        name: name, workspaceId: target.workspaceId, cwd: cwd,
                        agent: agentTag, launchCommand: launchCmd
                    )
                    app.openTerminal(created, on: target.profile, workspaceFolderID: target.workspaceId)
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
        .sheet(isPresented: $showingGlobalSearch) {
            GlobalSessionSearchSheet()
        }
        .sheet(item: $quotaTarget) { target in
            QuotaDashboardSheet(initialSession: target.session)
        }
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
    }

    private var rootWithDialogs: some View {
        rootWithSheets
        .sheet(item: $workingFolders, onDismiss: {
            newTerminalTarget = newTerminalAfterFolders
            newTerminalAfterFolders = nil
        }) { target in
            WorkingFoldersSheet(target: target) { path in
                newTerminalAfterFolders = TerminalTarget(profile: target.session.profile, session: target.session, workspaceId: target.workspaceId,
                                                         workspaceName: target.title, cwd: path)
            }
        }
        .confirmationDialog("Close the session and delete its folder?", isPresented: Binding(
            get: { closingWithFolder != nil },
            set: { if !$0 { closingWithFolder = nil } }
        ), titleVisibility: .visible, presenting: closingWithFolder) { target in
            Button("Close Session and Delete Folder", role: .destructive) {
                Task {
                    do { try await target.session.destroyTerminal(target.item, deleting: target.folder, losses: target.losses) } catch {
                        folderError = GitModel.describe(error)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(verbatim: target.losses.text(branch: target.item.git?.branch, besides: target.item.id))
        }
        .alert("The working folder was not deleted", isPresented: Binding(
            get: { folderError != nil },
            set: { if !$0 { folderError = nil } }
        )) {
            Button("OK") { folderError = nil }
        } message: {
            Text(verbatim: folderError ?? "")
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
            if app.canUseConnectedFeatures && oldCount == 0 && newCount > 0 && app.session == nil, let first = app.profiles.first, first.isPinned {
                app.activate(first, connect: true)
            }
        }
    }

    // MARK: top bar

    private func topBar(showSessionActions: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(theme.isLight ? "TaoHorizontalLightBg" : "TaoHorizontalDarkBg")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 22)
                    .accessibilityLabel("TAO")

                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
            }

            Spacer()

            if showSessionActions, let firstConnected = app.profiles.compactMap({ app.sessions[$0.id] }).first(where: { $0.phase == .connected }) {
                Button {
                    quotaTarget = QuotaTarget(session: firstConnected)
                } label: {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Usage & Host")
                .accessibilityIdentifier("hub-quota-button")

                Button {
                    showingGlobalSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Search sessions")
                .accessibilityIdentifier("hub-global-search")
            }

            if showSessionActions && !app.profiles.isEmpty {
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

            Button { app.requestAddComputer() } label: {
                Image(systemName: "key")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Add computer")
            .accessibilityIdentifier("add-computer")

            Button {
                if app.auth.isSignedIn {
                    app.openSettings(.account)
                } else {
                    app.requireSignIn(reason: nil)
                }
            } label: {
                if let user = app.auth.user {
                    IOSUserAvatarView(user: user, size: 28)
                        .frame(width: 34, height: 34)
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                        .frame(width: 34, height: 34)
                }
            }
            .accessibilityLabel(app.auth.isSignedIn ? "Account" : "Sign In")
            .accessibilityIdentifier("hub-account-button")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(theme.swiftUISurface, ignoresSafeAreaEdges: .top)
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

    private func computerActivityChip(count: Int, symbol: String, tint: Color) -> some View {
        HStack(spacing: 2.5) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
            Text(verbatim: "\(count)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 2)
        .background(tint.opacity(0.14), in: Capsule())
    }

    // MARK: tabs

    /// Keeps Sessions, Remote Desktop (once visited), and Settings mounted in a warm `ZStack` so switching between
    /// tabs never destroys views, resets scroll state, or tears down / reconnects the remote desktop stream.
    @ViewBuilder
    private func tabContent(duoLayout: DuoLayoutState) -> some View {
        let onSessions = app.activeTab == .sessions
        let onDesktop = app.activeTab == .desktop
        let onSettings = app.activeTab == .settings

        ZStack {
            sessionsTab
                .opacity(onSessions ? 1 : 0)
                .allowsHitTesting(onSessions)
                .accessibilityHidden(!onSessions)

            if hasMountedDesktopTab || onDesktop {
                desktopTab(duoLayout: duoLayout, isActive: onDesktop && !app.showCanvas)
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
            topBar(showSessionActions: true)
            sessionsListBody
        }
    }

    private var sessionsListBody: some View {
        Group {
            if app.profiles.isEmpty {
                emptyComputersView
            } else {
                List {
                    if !app.canUseConnectedFeatures {
                        signInRequiredListBanner
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 6, trailing: 16))
                    }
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
                    guard app.canUseConnectedFeatures else {
                        app.requireSignIn(reason: String(appLocalized: "Sign in first to connect to your computers."))
                        return
                    }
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
                    if app.auth.isSignedIn {
                        await app.discoverAndAutoConnectCloudHosts()
                    }
                    if app.isCloudSyncEnabled {
                        await app.syncCloudNow()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    app.requireSignIn(reason: String(appLocalized: "Sign in first to connect to your computer.")) {
                        collapsedComputers.remove(profile.id)
                        if app.session == nil {
                            app.activate(profile, connect: true)
                        } else {
                            _ = app.session(for: profile.id, connect: true)
                        }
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
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.swiftUIForeground)
                                .lineLimit(1)
                            if let s = activeSession, s.phase == .connected {
                                let counts = s.agentActivityCounts
                                if counts.blocked > 0 {
                                    computerActivityChip(count: counts.blocked, symbol: "exclamationmark.bubble.fill", tint: .orange)
                                }
                                if counts.working > 0 {
                                    computerActivityChip(count: counts.working, symbol: "sparkles", tint: theme.swiftUIAccent)
                                }
                                if counts.done > 0 {
                                    computerActivityChip(count: counts.done, symbol: "checkmark.circle.fill", tint: .green)
                                }
                            }
                        }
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

            Button {
                var mainItems: [VibeMenuItem] = [
                    VibeMenuItem(title: String(appLocalized: "Open canvas"), symbol: "rectangle.split.2x2") {
                        app.requireSignIn(reason: String(appLocalized: "Sign in first to open your workspace canvas.")) {
                            app.open(profile, connect: true)
                        }
                    },
                    VibeMenuItem(title: String(appLocalized: "Remote desktop"), symbol: "display") {
                        app.requireSignIn(reason: String(appLocalized: "Sign in first to view your remote desktop.")) {
                            app.selectDesktopComputer(profile, connect: true)
                            app.activeTab = .desktop
                        }
                    }
                ]
                if let session = activeSession, session.phase == .connected {
                    mainItems.append(VibeMenuItem(
                        title: String(appLocalized: "New workspace folder"),
                        symbol: "folder.badge.plus",
                        deferAction: true
                    ) {
                        newWorkspaceTarget = WorkspaceTarget(session: session)
                    })
                    mainItems.append(VibeMenuItem(
                        title: String(appLocalized: "New terminal"),
                        symbol: "plus",
                        deferAction: true
                    ) {
                        newTerminalTarget = TerminalTarget(profile: profile, session: session, workspaceId: nil, workspaceName: nil, cwd: nil)
                    })
                    mainItems.append(VibeMenuItem(
                        title: String(appLocalized: "Usage & Host"),
                        symbol: "chart.xyaxis.line",
                        deferAction: true
                    ) {
                        quotaTarget = QuotaTarget(session: session)
                    })
                    let ungroupedIDs = ungroupedTerminalIDs(for: session)
                    if !ungroupedIDs.isEmpty {
                        mainItems.append(VibeMenuItem(
                            title: String(appLocalized: "Close all other terminals"),
                            symbol: "xmark.circle",
                            isDestructive: true,
                            deferAction: true
                        ) {
                            closingOtherTerminals = (session, ungroupedIDs)
                        })
                    }
                }

                var connectionItems: [VibeMenuItem] = [
                    VibeMenuItem(title: String(appLocalized: "Rename computer"), symbol: "pencil", deferAction: true) {
                        renameComputerText = profile.name
                        renamingComputer = profile
                    }
                ]
                if let session = activeSession {
                    if session.phase == .connected {
                        connectionItems.append(VibeMenuItem(title: String(appLocalized: "Refresh"), symbol: "arrow.clockwise") {
                            Task { await session.refreshTerminals() }
                        })
                        connectionItems.append(VibeMenuItem(title: String(appLocalized: "Disconnect"), symbol: "bolt.slash") {
                            app.disconnect(profile)
                        })
                    } else {
                        connectionItems.append(VibeMenuItem(title: String(appLocalized: "Reconnect"), symbol: "arrow.clockwise") {
                            Task { await session.retry() }
                        })
                    }
                } else {
                    connectionItems.append(VibeMenuItem(title: String(appLocalized: "Connect"), symbol: "bolt.fill") {
                        app.requireSignIn(reason: String(appLocalized: "Sign in first to connect to your computer.")) {
                            if app.session == nil { app.activate(profile, connect: true) }
                            else { _ = app.session(for: profile.id, connect: true) }
                        }
                    })
                }

                let dangerItems: [VibeMenuItem] = [
                    VibeMenuItem(title: String(appLocalized: "Delete"), symbol: "trash", isDestructive: true, deferAction: true) {
                        requestDeleteComputer(profile)
                    }
                ]

                activeMenuSheet = VibeMenuSpec(
                    title: profile.name,
                    symbol: "desktopcomputer",
                    accessibilityID: "hub-computer-menu-sheet",
                    sections: [
                        VibeMenuSection(items: mainItems),
                        VibeMenuSection(items: connectionItems),
                        VibeMenuSection(items: dangerItems)
                    ]
                )
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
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
            let fallbackTitle = result.isEmpty ? String(appLocalized: "Workspace") : String(appLocalized: "Other terminals")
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

            Button {
                var mainItems: [VibeMenuItem] = [
                    VibeMenuItem(title: String(appLocalized: "New terminal"), symbol: "plus", deferAction: true) {
                        newTerminalTarget = TerminalTarget(
                            profile: profile, session: session,
                            workspaceId: group.workspaceId, workspaceName: group.title, cwd: group.path
                        )
                    }
                ]
                if canToggleHistory {
                    mainItems.append(VibeMenuItem(
                        title: isHistoryVisible
                            ? String(appLocalized: "Hide external & past sessions")
                            : String(appLocalized: "Show external & past sessions"),
                        symbol: "clock.arrow.circlepath"
                    ) {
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
                    })
                }
                if isOtherGroupWithSessions {
                    mainItems.append(VibeMenuItem(
                        title: String(appLocalized: "Close all other terminals"),
                        symbol: "xmark.circle",
                        isDestructive: true,
                        deferAction: true
                    ) {
                        closingOtherTerminals = (session, group.sessions.map(\.id))
                    })
                }
                if let path = group.path {
                    mainItems.append(VibeMenuItem(title: String(appLocalized: "Open folder"), symbol: "folder") {
                        app.openFiles(path: path, on: profile)
                    })
                    mainItems.append(VibeMenuItem(title: String(appLocalized: "Working folders"), symbol: "arrow.triangle.branch", deferAction: true) {
                        workingFolders = WorkingFoldersTarget(session: session, project: path, title: group.title, workspaceId: group.workspaceId)
                    })
                }

                var sections: [VibeMenuSection] = [VibeMenuSection(items: mainItems)]
                if let wsId = group.workspaceId {
                    sections.append(VibeMenuSection(items: [
                        VibeMenuItem(title: String(appLocalized: "Rename folder"), symbol: "pencil", deferAction: true) {
                            renameWorkspaceText = group.title
                            renamingWorkspace = RenameWorkspaceTarget(id: wsId, session: session, currentName: group.title)
                        },
                        VibeMenuItem(title: String(appLocalized: "Delete folder"), symbol: "trash", isDestructive: true) {
                            Task { await session.deleteWorkspace(wsId) }
                        }
                    ]))
                }

                activeMenuSheet = VibeMenuSpec(
                    title: group.title,
                    subtitle: group.path,
                    symbol: "folder",
                    accessibilityID: "hub-workspace-menu-sheet",
                    sections: sections
                )
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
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
                    TaoGeometricLoader(size: .mini)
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
        let status = session.agentStatus(for: item.id)
        let label = HostSession.displayTitle(hostName: item.name, oscTitle: pane?.title, agent: item.agent ?? status?.tool)
        let kind = AgentKind.from(agent: item.agent ?? status?.tool, title: pane?.title ?? item.name)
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
                let cardKinds = AgentKind.resolveAll(agentsUsed: item.agentsUsed, agent: item.agent ?? status?.tool, title: pane?.title ?? item.name)
                StackedAgentIconsView(kinds: cardKinds.isEmpty ? [kind] : cardKinds, size: 12, maxVisible: 3)
                Text(verbatim: label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    activeMenuSheet = sessionMenuSpec(item: item, label: label, group: group, profile: profile, session: session)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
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
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(theme.swiftUIForeground.opacity(0.82))
                                .lineLimit(1)
                        }
                    } else {
                        Text(verbatim: Self.shortPath(item.cwd ?? item.workspacePath) ?? "~")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                        Text(verbatim: Self.statusLine(for: kind, shell: item.shellLabel))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(kind == .claude ? ClaudePixelMascot.terracotta : theme.swiftUIAccent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        AgentStatusDot(state: status?.state, size: 6)
                        Text(AgentStatusBadge.gridLabel(for: status?.state))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(status?.state == .blocked ? .orange : (status?.state == .working ? theme.swiftUIAccent : theme.swiftUIMuted))
                            .lineLimit(1)
                            .layoutPriority(1)
                        if let branch = item.ownBranch { BranchLabel(branch: branch).foregroundStyle(theme.swiftUIMuted) }
                        Spacer(minLength: 0)
                        if let timeText {
                            Text(verbatim: timeText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 116)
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
        .opacity(draggingSessionID == item.id ? 0.45 : 1)
        .onDrag {
            draggingSessionID = item.id
            return NSItemProvider(object: item.id as NSString)
        }
        .onDrop(of: [.plainText], delegate: HubSessionReorderDropDelegate(
            targetID: item.id,
            groupIDs: group.sessions.map(\.id),
            draggingID: $draggingSessionID,
            onReorder: { newOrder in
                Task { await session.reorderTerminals(newOrder) }
            }
        ))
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
        case .opencode: "$ opencode"
        case .omp: "$ omp"
        case .pi: "$ pi"
        case .devin: "$ devin"
        case .hermes: "$ hermes"
        case .cursor: "$ cursor"
        case .grok: "$ grok"
        case .gemini: "$ gemini"
        case .kimi: "$ kimi"
        case .terminal: "$ \(shell ?? "zsh")"
        }
    }

    private static func relativeTime(from epochMs: Double?) -> String? {
        guard let epochMs, epochMs > 0 else { return nil }
        let date = Date(timeIntervalSince1970: epochMs > 1e12 ? epochMs / 1000 : epochMs)
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return String(appLocalized: "Just now") }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd"
        return fmt.string(from: date)
    }

    // MARK: tree list row

    private func sessionRow(_ item: TerminalSession.Summary, group: SessionGroup, profile: HostProfile, session: HostSession) -> some View {
        let pane = session.panes.first { $0.terminalID == item.id }
        let status = session.agentStatus(for: item.id)
        let label = HostSession.displayTitle(hostName: item.name, oscTitle: pane?.title, agent: item.agent ?? status?.tool)
        let kind = AgentKind.from(agent: item.agent ?? status?.tool, title: pane?.title ?? item.name)
        let inCanvas: Bool = {
            guard let ws = app.workspace else { return false }
            return ws.workspace.holder(of: item.id, on: ws.storedComputerID(for: profile.id)) != nil
        }()

        return HStack(spacing: 10) {
            Button { app.openTerminal(item.id, on: profile, workspaceFolderID: group.workspaceId) } label: {
                HStack(spacing: 9) {
                    AgentStatusDot(state: status?.state, size: 7)
                    let rowKinds = AgentKind.resolveAll(agentsUsed: item.agentsUsed, agent: item.agent ?? status?.tool, title: pane?.title ?? item.name)
                    StackedAgentIconsView(kinds: rowKinds.isEmpty ? [kind] : rowKinds, size: 17, maxVisible: 3)
                    Text(verbatim: label)
                        .font(.body)
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if inCanvas {
                        Image(systemName: "rectangle.inset.filled")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.swiftUIAccent)
                    }
                    if let branch = item.ownBranch { BranchLabel(branch: branch).foregroundStyle(theme.swiftUIMuted) }
                    Spacer(minLength: 4)
                    AgentStatusBadge(state: status?.state, compact: true)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub-session-row")

            Button {
                activeMenuSheet = sessionMenuSpec(item: item, label: label, group: group, profile: profile, session: session)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 40)
        .opacity(draggingSessionID == item.id ? 0.45 : 1)
        .onDrag {
            draggingSessionID = item.id
            return NSItemProvider(object: item.id as NSString)
        }
        .onDrop(of: [.plainText], delegate: HubSessionReorderDropDelegate(
            targetID: item.id,
            groupIDs: group.sessions.map(\.id),
            draggingID: $draggingSessionID,
            onReorder: { newOrder in
                Task { await session.reorderTerminals(newOrder) }
            }
        ))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 10))
    }

    private func sessionMenuSpec(
        item: TerminalSession.Summary,
        label: String,
        group: SessionGroup,
        profile: HostProfile,
        session: HostSession
    ) -> VibeMenuSpec {
        var closeItems = [
            VibeMenuItem(title: String(appLocalized: "Close this terminal"), symbol: "xmark", isDestructive: true) {
                Task { await session.destroyTerminal(item.id) }
            }
        ]
        if let folder = item.taskFolder {
            closeItems.append(VibeMenuItem(title: String(appLocalized: "Close and delete its folder"), symbol: "trash", isDestructive: true, deferAction: true) {
                Task {
                    do {
                        let losses = try await session.git.losses(removing: folder.path, of: folder.main)
                        closingWithFolder = ClosingWithFolder(session: session, item: item, folder: folder, losses: losses)
                    } catch {
                        folderError = GitModel.describe(error)
                    }
                }
            })
        }
        return VibeMenuSpec(
            title: label,
            subtitle: item.git?.branch ?? Self.shortPath(item.cwd ?? item.workspacePath),
            symbol: "terminal",
            accessibilityID: "hub-session-menu-sheet",
            sections: [
                VibeMenuSection(items: [
                    VibeMenuItem(title: String(appLocalized: "Open in canvas"), symbol: "terminal") {
                        app.openTerminal(item.id, on: profile, workspaceFolderID: group.workspaceId)
                    },
                    VibeMenuItem(title: String(appLocalized: "Add to canvas"), symbol: "plus.rectangle.on.rectangle") {
                        app.addTerminalToCanvas(item.id, on: profile)
                    },
                    VibeMenuItem(title: String(appLocalized: "Rename session"), symbol: "pencil", deferAction: true) {
                        renameSessionText = label
                        renamingSession = (session, item.id)
                    }
                ]),
                VibeMenuSection(items: closeItems)
            ]
        )
    }

    // MARK: remote desktop tab

    @ViewBuilder
    private func desktopTab(duoLayout: DuoLayoutState, isActive: Bool) -> some View {
        let leadingPad: CGFloat = (duoLayout.isNavLeading && !desktopImmersive) ? 58 : 0
        let bottomPad: CGFloat = (duoLayout.isNavBottom && !desktopImmersive && !duoLayout.isFlexLaptopMode) ? 72 : 0
        let flexBottomClearance: CGFloat = (duoLayout.isNavBottom && !desktopImmersive) ? 74 : 0
        if !app.canUseConnectedFeatures {
            VStack(spacing: 0) {
                topBar(showSessionActions: false)
                desktopBrowseGateView
            }
            .padding(.leading, leadingPad)
        } else if let session = app.desktopSession {
            if session.phase == .connected || (session.tabDesktopModel.hasCachedFrame && (session.isReconnecting || session.isRetrying)) {
                RemoteDesktopView(
                    session: session,
                    model: session.tabDesktopModel,
                    embedded: true,
                    focused: isActive,
                    hidden: !isActive,
                    navigationRailOnTrailing: duoLayout.isNavTrailing,
                    duoFlexLaptopMode: duoLayout.isFlexLaptopMode,
                    bottomNavClearance: flexBottomClearance,
                    computers: app.profiles,
                    phaseForComputer: { app.sessions[$0]?.phase },
                    onSelectComputer: { app.selectDesktopComputer($0, connect: true) },
                    externalImmersive: $desktopImmersive
                ).keepsLeftToRight()
                .id(session.profile.id)
                .padding(.leading, leadingPad)
                .padding(.bottom, bottomPad)
            } else {
                VStack(spacing: 16) {
                    topBar(showSessionActions: false)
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
                .padding(.leading, leadingPad)
                .padding(.bottom, (duoLayout.isNavBottom && !desktopImmersive) ? 72 : 0)
            }
        } else if let target = app.desktopProfile {
            VStack(spacing: 14) {
                topBar(showSessionActions: false)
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
            .padding(.leading, leadingPad)
            .padding(.bottom, (duoLayout.isNavBottom && !desktopImmersive) ? 72 : 0)
            .onAppear { app.selectDesktopComputer(target, connect: true) }
        } else {
            VStack(spacing: 0) {
                topBar(showSessionActions: false)
                emptyComputersView
            }
        }
    }

    private var desktopBrowseGateView: some View {
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 26) {
                HostLinkIllustrationView(
                    foreground: theme.swiftUIForeground,
                    muted: theme.swiftUIMuted,
                    accent: theme.swiftUIAccent,
                    border: theme.swiftUIBorder,
                    isLight: theme.isLight
                )
                .frame(height: 112)
                .padding(.top, 20)
                .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text("Remote Desktop")
                        .font(.system(size: 24, weight: .semibold))
                        .tracking(-0.4)
                        .foregroundStyle(theme.swiftUIForeground)
                        .multilineTextAlignment(.center)
                    Text("Sign in and connect a computer to view and control its screen.")
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 290)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    app.requireSignIn(reason: String(appLocalized: "Sign in first to connect a computer and use Remote Desktop.")) {
                        if app.profiles.isEmpty {
                            app.showingAddComputer = true
                        } else if let target = app.desktopProfile {
                            app.selectDesktopComputer(target, connect: true)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("Sign In to Continue")
                            .font(.system(size: 16, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(theme.swiftUIForeground, in: Capsule())
                    .shadow(color: theme.isLight ? Color.black.opacity(0.08) : .clear, radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("desktop-gate-signin")

                VStack(spacing: 0) {
                    onboardingCapabilityRow(symbol: "display", text: "View & control your Mac desktop over an encrypted link")
                }
                .background(cardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
                .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 108)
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

    // MARK: settings tab (T3 Code Mobile grouped index + native push navigation)

    private var settingsTab: some View {
        T3SettingsRootView(
            onRenameComputer: { profile in
                renameComputerText = profile.name
                renamingComputer = profile
            },
            onDeleteComputer: { profile in
                requestDeleteComputer(profile)
            },
            cloudSyncContent: {
                cloudSyncSettingsPane
            }
        )
    }

    // MARK: Stage 4b encrypted cloud sync settings pane

    private var cloudSyncSettingsPane: some View {
        ScrollViewReader { scrollProxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if let key = app.cloudSyncKey {
                        cloudSyncEnabledCards(key: key)
                    } else {
                        cloudSyncSetupCards
                    }
                    Color.clear
                        .frame(height: 96)
                        .id("cloud-sync-bottom-spacer")
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .background(theme.swiftUIBackground.ignoresSafeArea())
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
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.swiftUIBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: 0.7)
                        )
                    Image(systemName: "lock.icloud")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(hasComputers ? theme.swiftUIForeground : theme.swiftUIForeground.opacity(0.62))
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Encrypted Cloud Sync")
                        .font(.system(size: 16.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("End-to-end encrypted across phones & iPads")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 10) {
                cloudFeatureRow(symbol: "laptopcomputer", text: "Syncs saved computers, custom names, layouts & notes")
                cloudFeatureRow(symbol: "key", text: "No account or email — only your device key")
                cloudFeatureRow(symbol: "lock.shield", text: "Server only sees AES-256-GCM ciphertext")
            }

            if hasComputers {
                Button {
                    app.requireSignIn(reason: String(appLocalized: "Sign in first to enable Cloud Sync.")) {
                        cloudSyncError = nil
                        do {
                            _ = try app.enableNewCloudSync()
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } catch AppModel.CloudSyncKeyError.noComputers {
                            cloudSyncError = String(appLocalized: "Add at least one computer first before creating a new Cloud Sync vault.")
                        } catch {
                            cloudSyncError = String(appLocalized: "Could not save the sync key to this device's Keychain.")
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("Enable Cloud Sync")
                            .font(.system(size: 15.5, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(theme.swiftUIForeground, in: Capsule())
                    .shadow(color: theme.isLight ? Color.black.opacity(0.08) : .clear, radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cloud-sync-enable")
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                            .padding(.top, 1.5)
                        Text("Add at least one computer first before creating a new Cloud Sync vault.")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        app.requestAddComputer()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 14, weight: .medium))
                            Text("Add computer")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(theme.swiftUIForeground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(cardFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud-sync-empty-add-computer")
                }
                .padding(14)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
            }
        }
        .padding(18)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
    }

    private func cloudSyncJoinVaultCard(prominent: Bool) -> some View {
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        let trimmed = joinKeyText.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Already using Cloud Sync on another device?")
                    .font(.system(size: 16, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Paste or scan your 9VSYNC key to import computers, layouts, and notes.")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineSpacing(2)
            }

            HStack(spacing: 9) {
                TextField("9VSYNC-…", text: $joinKeyText)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(theme.swiftUIBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.8))
                    .accessibilityIdentifier("cloud-sync-join-input")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    app.requireSignIn(reason: String(appLocalized: "Sign in first to join a Cloud Sync vault.")) {
                        scanningSyncKey = true
                    }
                } label: {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(prominent ? theme.swiftUIBackground : theme.swiftUIForeground)
                        .frame(width: 46, height: 46)
                        .background(
                            prominent ? theme.swiftUIForeground : theme.swiftUIBackground,
                            in: Circle()
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(prominent ? Color.clear : borderColor, lineWidth: 0.8)
                        )
                        .shadow(color: (prominent && theme.isLight) ? Color.black.opacity(0.08) : .clear, radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scan QR")
                .accessibilityIdentifier("cloud-sync-scan-qr")
            }

            if let cloudSyncError {
                Text(verbatim: cloudSyncError)
                    .font(.caption)
                    .foregroundStyle(theme.isLight ? Color(red: 193 / 255, green: 0, blue: 7 / 255) : Color(red: 1, green: 107 / 255, blue: 107 / 255))
                    .accessibilityIdentifier("cloud-sync-error")
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.requireSignIn(reason: String(appLocalized: "Sign in first to join a Cloud Sync vault.")) {
                    handleJoinCloudSync()
                }
            } label: {
                Text("Join Sync Vault")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(
                        trimmed.isEmpty
                            ? theme.swiftUIMuted
                            : (prominent ? theme.swiftUIBackground : theme.swiftUIForeground)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        trimmed.isEmpty
                            ? theme.swiftUIBackground
                            : (prominent ? theme.swiftUIForeground : theme.swiftUISurface),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                (trimmed.isEmpty || !prominent) ? borderColor : Color.clear,
                                lineWidth: 0.8
                            )
                    )
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty)
            .accessibilityIdentifier("cloud-sync-join-button")
        }
        .padding(18)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
    }

    @ViewBuilder
    private func cloudSyncEnabledCards(key: SyncVaultKey) -> some View {
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        let separatorColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.5 : 0.45)
        let taoViolet = theme.isLight
            ? Color(red: 139 / 255, green: 70 / 255, blue: 246 / 255)
            : Color(red: 161 / 255, green: 95 / 255, blue: 252 / 255)
        let dangerColor = theme.isLight
            ? Color(red: 193 / 255, green: 0, blue: 7 / 255)
            : Color(red: 1, green: 107 / 255, blue: 107 / 255)

        let isSyncing = app.cloudSyncStatus == .syncing
        let vaultHasContent = !app.profiles.isEmpty || app.cloudSyncedComputerCount > 0
        let dotColor: Color = switch app.cloudSyncStatus {
        case .synced: vaultHasContent ? (theme.isLight ? Color(red: 22 / 255, green: 163 / 255, blue: 74 / 255) : Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)) : .orange
        case .syncing: taoViolet
        case .error: .orange
        case .idle, .disabled: .gray
        }

        // Status & manual sync card (fixed subtitle height prevents vertical jump/flash during sync)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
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
                    TaoGeometricLoader(size: .small)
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
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.26), lineWidth: 0.7))
            }

            if !vaultHasContent {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No computers remain in this vault. Add a computer to resume syncing, or disconnect Cloud Sync on this device.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                    Button { app.requestAddComputer() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("Add computer")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(theme.swiftUIForeground)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(cardFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud-sync-empty-vault-add")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
            } else if app.profiles.isEmpty && app.cloudSyncedWorkspaceCount > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.seal")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(taoViolet)
                            .padding(.top, 1)
                        Text("Your synced workspaces are ready. Add your computer with its 10-character pairing code to restore its canvas and notes on this device.")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button { app.requestAddComputer() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "laptopcomputer")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("Add computer")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(theme.swiftUIForeground)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(cardFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud-sync-add-computer")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
            }

            VStack(spacing: 9) {
                cloudMetaRow(label: "Vault ID", value: "#\(key.shortFingerprint)", id: "cloud-sync-fingerprint")
                separatorColor.frame(height: 0.5)
                cloudMetaRow(label: "Synced computers", value: "\(app.cloudSyncedComputerCount)")
                separatorColor.frame(height: 0.5)
                cloudMetaRow(label: "Synced workspaces", value: "\(app.cloudSyncedWorkspaceCount)")
                separatorColor.frame(height: 0.5)
                cloudMetaRow(label: "Encryption", value: "AES-256-GCM · Ed25519")
            }
            .padding(14)
            .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                syncFeedbackText = nil
                Task {
                    await app.syncCloudNow(silent: false)
                    switch app.cloudSyncStatus {
                    case .synced(let rev, _):
                        if app.cloudSyncedComputerCount == 0 && app.cloudSyncedWorkspaceCount == 0 {
                            syncFeedbackText = String(appLocalized: "Vault is empty — add a computer to sync.")
                        } else {
                            syncFeedbackText = String(appLocalized: "Up to date (rev #\(rev))")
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
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(theme.swiftUIBackground)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    isSyncing ? theme.swiftUIForeground.opacity(0.6) : theme.swiftUIForeground,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(isSyncing)
            .accessibilityIdentifier("cloud-sync-now")

            if let syncFeedbackText {
                Text(verbatim: syncFeedbackText)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("cloud-sync-feedback")
            }
        }
        .padding(18)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)

        // Sync Key & QR card (hidden when the vault is completely empty so users never share an empty 0-computer QR)
        if vaultHasContent {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sync Key")
                        .font(.system(size: 16, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("Keep this key private. Anyone with it can decrypt your synced layouts and notes.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineSpacing(2)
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
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: 0.7))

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
                        .foregroundStyle(copiedSyncKey ? Color.green : theme.swiftUIForeground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(theme.swiftUIBackground, in: Capsule())
                        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.8))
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
                        .foregroundStyle(showSyncKeyQR ? theme.swiftUIBackground : theme.swiftUIForeground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(
                            showSyncKeyQR ? theme.swiftUIForeground : theme.swiftUIBackground,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(showSyncKeyQR ? Color.clear : borderColor, lineWidth: 0.8)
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
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .padding(18)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
            .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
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
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.8))
                    Text("Disconnect this device")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-sync-disconnect")

            separatorColor
                .frame(height: 0.5)
                .padding(.leading, 46)

            Button { confirmWipeCloud = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(dangerColor)
                    Text("Delete cloud data")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(dangerColor)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-sync-wipe")
        }
        .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 14, y: 4)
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
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.72))
                .frame(width: 20)
            Text(text)
                .font(.caption)
                .foregroundStyle(theme.swiftUIForeground.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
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
            cloudSyncError = String(appLocalized: "Invalid sync key. Check for typos or scan the QR code again.")
        } catch {
            cloudSyncError = String(appLocalized: "Could not save the sync key to this device's Keychain.")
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

    // MARK: floating capsule switcher (T3 Code Liquid Glass dock + monochrome high-contrast active pill)

    private var floatingDockTint: Color {
        // Neutral smoked / frosted architectural glass — zero saturated blue bleed so the dock stays calm and refined.
        theme.isLight
            ? Color(white: 0.955).opacity(0.76)
            : Color(white: 0.075).opacity(0.66)
    }

    private var floatingDockSwitchSpring: Animation {
        .spring(response: 0.34, dampingFraction: 0.68, blendDuration: 0.06)
    }

    private func dockSymbol(base: String, selected: Bool) -> String {
        guard selected else { return base }
        switch base {
        case "gearshape": return "gearshape.fill"
        default: return base
        }
    }

    private func floatingTabBar(placement: DuoNavBarPlacement, inSystemVerticalRegion: Bool = false) -> some View {
        let vertical = placement != .bottomBar
        let buttonSide: CGFloat = inSystemVerticalRegion ? 44 : 40
        let layout = vertical ? AnyLayout(VStackLayout(spacing: inSystemVerticalRegion ? 5 : 4)) : AnyLayout(HStackLayout(spacing: 4))
        let accessibilityID: String = {
            switch placement {
            case .bottomBar: "floating-tab-bar-bottom"
            case .leadingRail: "floating-tab-rail-left"
            case .trailingRail: "floating-tab-rail-right"
            }
        }()
        return layout {
            tabPill(tab: .sessions, symbol: "checklist", title: "Sessions", id: "tab-sessions", compact: vertical, compactSide: buttonSide)
            canvasPill(compact: vertical, compactSide: buttonSide)
            tabPill(tab: .desktop, symbol: "display", title: "Desktop", spokenTitle: "Remote Desktop", id: "tab-desktop", compact: vertical, compactSide: buttonSide)
            tabPill(tab: .settings, symbol: "gearshape", title: "Settings", id: "tab-settings", compact: vertical, compactSide: buttonSide)
        }
        .padding(vertical ? 5 : 5)
        .frame(maxWidth: vertical ? nil : 374)
        .background {
            ZStack {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                Capsule(style: .continuous)
                    .fill(floatingDockTint)
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(theme.isLight ? 0.56 : 0.09),
                                Color.white.opacity(theme.isLight ? 0.14 : 0.015),
                                Color.clear,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: theme.isLight
                            ? [
                                Color.white.opacity(0.96),
                                Color.black.opacity(0.06),
                                Color.black.opacity(0.09),
                                Color.white.opacity(0.72),
                            ]
                            : [
                                Color.white.opacity(0.22),
                                Color.white.opacity(0.07),
                                Color.white.opacity(0.04),
                                Color.white.opacity(0.12),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        }
        .shadow(color: .black.opacity(theme.isLight ? 0.09 : 0.44), radius: 22, y: 9)
        .shadow(color: .black.opacity(theme.isLight ? 0.04 : 0.22), radius: 3, y: 1.5)
        .padding(.horizontal, vertical ? 0 : 16)
        .padding(.bottom, vertical ? 0 : 2)
        .animation(floatingDockSwitchSpring, value: app.activeTab)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityID)
    }

    // `spokenTitle`: the full name for VoiceOver when the label under the icon is a short form.
    private func tabPill(tab: AppModel.HomeTab, symbol: String, title: LocalizedStringKey, spokenTitle: LocalizedStringKey? = nil, id: String, compact: Bool, compactSide: CGFloat = 40) -> some View {
        let selected = app.activeTab == tab
        let activeForeground = theme.swiftUIForeground
        let inactiveForeground = theme.swiftUIForeground.opacity(theme.isLight ? 0.46 : 0.48)
        return Button {
            if tab == .desktop && app.profiles.isEmpty {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.requestAddComputer()
                return
            }
            guard app.activeTab != tab else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(floatingDockSwitchSpring) {
                app.activeTab = tab
            }
            if tab == .desktop, app.canUseConnectedFeatures, app.desktopSession == nil, let target = app.desktopProfile {
                app.selectDesktopComputer(target, connect: true)
            }
        } label: {
            Group {
                if compact {
                    Image(systemName: dockSymbol(base: symbol, selected: selected))
                        .font(.system(size: compactSide >= 44 ? 17.5 : 16.5, weight: selected ? .semibold : .regular))
                        .symbolEffect(.bounce.up.byLayer, value: selected)
                        .scaleEffect(selected ? 1.05 : 1.0)
                        .frame(width: compactSide, height: compactSide)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: dockSymbol(base: symbol, selected: selected))
                            .font(.system(size: 16.5, weight: selected ? .semibold : .regular))
                            .symbolEffect(.bounce.up.byLayer, value: selected)
                            .scaleEffect(selected ? 1.04 : 1.0)
                            .offset(y: selected ? -0.5 : 0)
                            .frame(height: 19)
                        Text(title)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                            .tracking(-0.1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6.5)
                }
            }
            .foregroundStyle(selected ? activeForeground : inactiveForeground)
            .background {
                if selected {
                    ZStack {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: theme.isLight
                                        ? [
                                            Color.white,
                                            Color(white: 0.985),
                                        ]
                                        : [
                                            Color.white.opacity(0.155),
                                            Color.white.opacity(0.075),
                                        ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        Capsule(style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: theme.isLight
                                        ? [
                                            Color.white,
                                            Color.black.opacity(0.065),
                                        ]
                                        : [
                                            Color.white.opacity(0.28),
                                            Color.white.opacity(0.06),
                                        ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
                    .shadow(color: .black.opacity(theme.isLight ? 0.08 : 0.34), radius: 6, y: 2)
                    .matchedGeometryEffect(id: compact ? "t3-active-rail-pill" : "t3-active-tab-pill", in: bottomTabNamespace)
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(T3FloatingTabButtonStyle(theme: theme, isSelected: selected))
        .accessibilityLabel(spokenTitle ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func canvasPill(compact: Bool, compactSide: CGFloat = 40) -> some View {
        let ready = app.canUseConnectedFeatures && !app.profiles.isEmpty
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if !app.canUseConnectedFeatures {
                app.requireSignIn(reason: String(appLocalized: "Sign in and connect a computer to open the workspace canvas.")) {
                    if let profile = app.session?.profile ?? app.profiles.first {
                        app.open(profile, connect: true)
                    } else {
                        app.showingAddComputer = true
                    }
                }
            } else if let profile = app.session?.profile ?? app.profiles.first {
                app.open(profile, connect: true)
            } else {
                app.requestAddComputer()
            }
        } label: {
            Group {
                if compact {
                    Image(systemName: "rectangle.split.2x2")
                        .font(.system(size: compactSide >= 44 ? 17.5 : 16.5, weight: .regular))
                        .frame(width: compactSide, height: compactSide)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: "rectangle.split.2x2")
                            .font(.system(size: 16.5, weight: .regular))
                            .frame(height: 19)
                        Text("Canvas")
                            .font(.system(size: 10.5, weight: .medium))
                            .tracking(-0.1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6.5)
                }
            }
            .foregroundStyle(theme.swiftUIForeground.opacity(ready ? (theme.isLight ? 0.46 : 0.48) : 0.30))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(T3FloatingTabButtonStyle(theme: theme, isSelected: false))
        .accessibilityLabel("Canvas")
        .accessibilityIdentifier("tab-canvas")
    }

    private var signInRequiredListBanner: some View {
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.swiftUIAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign in required")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("Sign in to your TAO account to connect and control your computers.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.requireSignIn(reason: nil)
            } label: {
                Text("Sign In / Sign Up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(theme.swiftUIForeground, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workspace-banner-signin")
        }
        .padding(16)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 12, y: 3)
    }

    private var emptyComputersView: some View {
        let signedIn = app.canUseConnectedFeatures
        let cardFill = theme.swiftUISurfaceElevated
        let borderColor = theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.72)
        let connectableHosts = app.auth.isSignedIn ? app.cloudConnectableHosts : []

        return ZStack {
            OnboardingDotMatrixBackdrop(isLight: theme.isLight)
                .ignoresSafeArea(edges: .vertical)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    if app.isAutoConnectingCloudHosts {
                        cloudAutoConnectingCard(cardFill: cardFill, borderColor: borderColor)
                            .padding(.top, 12)
                    } else if !connectableHosts.isEmpty {
                        cloudConnectableHostsCard(hosts: connectableHosts, cardFill: cardFill, borderColor: borderColor)
                            .padding(.top, 8)
                    } else if app.isAccountPreviouslyPaired {
                        cloudPreviouslyPairedWaitingCard(cardFill: cardFill, borderColor: borderColor)
                            .padding(.top, 12)
                    } else {
                        // Minimalist pixel-art 2-step indicator floating cleanly above the install card
                        onboardingProgressStrip(signedIn: signedIn)
                            .padding(.top, 4)

                        // Direct Workspace start screen: Install TAO on your computer -> tap "I'm ready, let's TAO!" to scan & pair
                        InstallTAOGuideCard {
                            app.requestAddComputer()
                        }
                    }

                    // Quiet single-row secondary path for multi-device Cloud Sync import
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        app.openCloudSyncSettings()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "icloud.and.arrow.down")
                                .font(.system(size: 16.5, weight: .regular))
                                .foregroundStyle(theme.swiftUIForeground.opacity(0.76))
                                .frame(width: 24, height: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.isCloudSyncEnabled ? "Cloud Sync" : "Join Cloud Sync")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.swiftUIForeground)
                                Text("Have TAO on another iPhone or iPad?")
                                    .font(.caption)
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.swiftUIMuted.opacity(0.5))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
                        .shadow(color: theme.isLight ? Color.black.opacity(0.03) : .clear, radius: 10, y: 3)
                        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("empty-join-cloud-sync")
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 108)
            }
        }
    }

    private func cloudAutoConnectingCard(cardFill: Color, borderColor: Color) -> some View {
        VStack(spacing: 14) {
            TaoGeometricLoader(size: .regular, color: theme.swiftUIForeground)
            VStack(spacing: 5) {
                Text("Connecting to your computer…")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Your TAO account is already paired — securely connecting without scanning a QR code.")
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 22)
        .padding(.vertical, 28)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 12, y: 3)
        .accessibilityIdentifier("cloud-autoconnect-progress")
    }

    private func cloudPreviouslyPairedWaitingCard(cardFill: Color, borderColor: Color) -> some View {
        let primaryBg = theme.isLight ? Color(red: 0.08, green: 0.08, blue: 0.09) : Color.white
        let primaryFg = theme.isLight ? Color.white : Color(red: 0.07, green: 0.07, blue: 0.08)

        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("Waiting for your computer")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Your TAO account is already paired. Open TAO on your Mac to connect automatically — no QR code needed.")
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await app.discoverAndAutoConnectCloudHosts() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Check & Auto-Connect")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(primaryFg)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(primaryBg, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-retry-autoconnect")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.requestAddComputer()
            } label: {
                Text("Pair a new computer with QR")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-pair-new-qr")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 22)
        .padding(.vertical, 24)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 12, y: 3)
        .accessibilityIdentifier("cloud-paired-waiting-card")
    }

    private func cloudConnectableHostsCard(hosts: [AuthLinkedHost], cardFill: Color, borderColor: Color) -> some View {
        let primaryBg = theme.isLight ? Color(red: 0.08, green: 0.08, blue: 0.09) : Color.white
        let primaryFg = theme.isLight ? Color.white : Color(red: 0.07, green: 0.07, blue: 0.08)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your Linked Computers")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("Connect directly with your TAO account — no QR code needed.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await app.discoverAndAutoConnectCloudHosts() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.75))
                        .frame(width: 32, height: 32)
                        .background(theme.swiftUIForeground.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh computers")
            }

            VStack(spacing: 0) {
                ForEach(Array(hosts.enumerated()), id: \.element.id) { idx, host in
                    if idx > 0 {
                        Rectangle()
                            .fill(borderColor.opacity(0.65))
                            .frame(height: 0.5)
                            .padding(.leading, 42)
                    }
                    let isBusy = app.connectingCloudHostHead == host.apiKeyHead
                    HStack(spacing: 12) {
                        ZStack(alignment: .bottomTrailing) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(theme.swiftUIForeground.opacity(0.86))
                                .frame(width: 30, height: 30)
                                .background(theme.swiftUIForeground.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Circle()
                                .fill(host.isOnline ? Color.green : theme.swiftUIMuted.opacity(0.5))
                                .frame(width: 7, height: 7)
                                .offset(x: 2, y: 2)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: host.label ?? host.apiKeyHead)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.swiftUIForeground)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(host.isOnline ? "Online" : "Offline")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(host.isOnline ? Color.green : theme.swiftUIMuted)
                                Text(verbatim: "·")
                                    .font(.caption2)
                                    .foregroundStyle(theme.swiftUIMuted.opacity(0.5))
                                Text(verbatim: host.apiKeyHead)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 8)

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await app.connectCloudHost(host) }
                        } label: {
                            Group {
                                if isBusy {
                                    TaoGeometricLoader(size: .small, color: primaryFg)
                                } else {
                                    Text("Connect")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(primaryFg)
                                }
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(primaryBg, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                        .accessibilityIdentifier("cloud-host-connect-\(host.apiKeyHead)")
                    }
                    .padding(.vertical, 11)
                }
            }

            if let err = app.cloudConnectError, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                app.requestAddComputer()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 13, weight: .medium))
                    Text("Pair another computer with QR code")
                        .font(.footnote.weight(.medium))
                }
                .foregroundStyle(theme.swiftUIForeground.opacity(0.75))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(theme.swiftUIForeground.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(borderColor.opacity(0.7), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-pair-another-qr")
        }
        .padding(18)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(borderColor, lineWidth: 0.6))
        .shadow(color: theme.isLight ? Color.black.opacity(0.035) : .clear, radius: 12, y: 3)
        .accessibilityIdentifier("cloud-connectable-hosts-card")
    }

    private func onboardingCapabilityRow(symbol: String, text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.75))
                .frame(width: 22, height: 22)
            Text(text)
                .font(.footnote)
                .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func onboardingHairline(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(height: 0.5)
            .padding(.leading, 50)
    }

    private func onboardingProgressStrip(signedIn: Bool) -> some View {
        let dotColor = signedIn ? theme.swiftUIForeground.opacity(0.28) : theme.swiftUIBorder
        return HStack(spacing: 10) {
            onboardingStepBadge(
                step: 1,
                title: "Sign in",
                completed: signedIn,
                active: !signedIn
            )
            // Crisp 3-pixel dotted connector echoing TAO's pixel geometry
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle()
                        .fill(dotColor)
                        .frame(width: 2, height: 2)
                }
            }
            onboardingStepBadge(
                step: 2,
                title: "Connect computer",
                completed: !app.profiles.isEmpty,
                active: signedIn
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            theme.swiftUISurfaceElevated.opacity(theme.isLight ? 0.90 : 0.78),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(theme.swiftUIBorder.opacity(theme.isLight ? 0.55 : 0.68), lineWidth: 0.6)
        )
        .accessibilityIdentifier("workspace-onboarding-steps")
    }

    private func onboardingStepBadge(step: Int, title: LocalizedStringKey, completed: Bool, active: Bool) -> some View {
        let taoViolet = theme.isLight
            ? Color(red: 139 / 255, green: 70 / 255, blue: 246 / 255)
            : Color(red: 161 / 255, green: 95 / 255, blue: 252 / 255)

        return HStack(spacing: 7) {
            PixelOnboardingStepGlyph(
                step: step,
                completed: completed,
                active: active,
                foreground: theme.swiftUIForeground,
                muted: theme.swiftUIMuted,
                accent: taoViolet,
                border: theme.swiftUIBorder,
                isLight: theme.isLight
            )
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)

            Text(title)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? theme.swiftUIForeground : theme.swiftUIMuted)
                .lineLimit(1)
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
                    VStack { Spacer(); TaoGeometricLoader(size: .regular); Spacer() }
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
                        if creating { TaoGeometricLoader(size: .small, color: .white) }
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

private struct HubSessionReorderDropDelegate: DropDelegate {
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
        withAnimation(.easeInOut(duration: 0.16)) {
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

private struct T3FloatingTabButtonStyle: ButtonStyle {
    let theme: AppTheme
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed && !isSelected {
                    Capsule(style: .continuous)
                        .fill(
                            theme.isLight
                                ? Color.black.opacity(0.05)
                                : Color.white.opacity(0.08)
                        )
                }
            }
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .offset(y: configuration.isPressed ? 0.8 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.54), value: configuration.isPressed)
    }
}

/// Minimalist architectural precision-line illustration for the Connect Computer onboarding view:
/// a Mac host on the left and an iPhone on the right joined by an encrypted dashed link with a
/// subtle GPU-animated travelling signal pulse and TAO's 9-ray geometric spark node at center.
private struct HostLinkIllustrationView: View {
    let foreground: Color
    let muted: Color
    let accent: Color
    let border: Color
    let isLight: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseActive = false

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let cx = size.width / 2
                let cy = size.height / 2

                // 1. Whisper-soft architectural dot grid behind the link
                let spacing: CGFloat = 14
                let cols = 15
                let rows = 6
                let startX = cx - CGFloat(cols - 1) * spacing / 2
                let startY = cy - CGFloat(rows - 1) * spacing / 2
                for r in 0..<rows {
                    for c in 0..<cols {
                        let px = startX + CGFloat(c) * spacing
                        let py = startY + CGFloat(r) * spacing
                        let dx = (px - cx) / (size.width * 0.44)
                        let dy = (py - cy) / (size.height * 0.52)
                        let falloff = max(0, 1.0 - (dx * dx + dy * dy))
                        guard falloff > 0.08 else { continue }
                        let dotRect = CGRect(x: px - 0.9, y: py - 0.9, width: 1.8, height: 1.8)
                        ctx.fill(
                            Path(ellipseIn: dotRect),
                            with: .color(foreground.opacity((isLight ? 0.10 : 0.14) * falloff))
                        )
                    }
                }

                // Device anchor coordinates
                let macCenter = CGPoint(x: cx - 78, y: cy)
                let phoneCenter = CGPoint(x: cx + 78, y: cy)
                let linkStartX = macCenter.x + 36
                let linkEndX = phoneCenter.x - 20

                // 2. Dashed encrypted link track between Mac and iPhone
                var track = Path()
                track.move(to: CGPoint(x: linkStartX, y: cy))
                track.addLine(to: CGPoint(x: linkEndX, y: cy))
                ctx.stroke(
                    track,
                    with: .color(border.opacity(isLight ? 0.9 : 0.85)),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [3.5, 4.5])
                )

                // 3. Left: minimalist precision-line MacBook silhouette
                let screenW: CGFloat = 54
                let screenH: CGFloat = 36
                let screenRect = CGRect(
                    x: macCenter.x - screenW / 2,
                    y: macCenter.y - screenH / 2 - 2,
                    width: screenW,
                    height: screenH
                )
                let screenPath = Path(roundedRect: screenRect, cornerRadius: 6, style: .continuous)
                ctx.fill(
                    screenPath,
                    with: .color(isLight ? Color.white : foreground.opacity(0.05))
                )
                ctx.stroke(
                    screenPath,
                    with: .color(foreground.opacity(0.84)),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                )

                // MacBook slim base line
                var base = Path()
                base.move(to: CGPoint(x: macCenter.x - screenW / 2 - 6, y: screenRect.maxY + 4))
                base.addLine(to: CGPoint(x: macCenter.x + screenW / 2 + 6, y: screenRect.maxY + 4))
                ctx.stroke(
                    base,
                    with: .color(foreground.opacity(0.65)),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )

                // Terminal prompt chevron ">_" inside Mac screen
                var chevron = Path()
                let px = screenRect.minX + 11
                let py = screenRect.minY + 13
                chevron.move(to: CGPoint(x: px, y: py))
                chevron.addLine(to: CGPoint(x: px + 4.5, y: py + 3.8))
                chevron.addLine(to: CGPoint(x: px, y: py + 7.6))
                ctx.stroke(
                    chevron,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
                var cursor = Path()
                cursor.move(to: CGPoint(x: px + 8, y: py + 7.6))
                cursor.addLine(to: CGPoint(x: px + 14, y: py + 7.6))
                ctx.stroke(
                    cursor,
                    with: .color(foreground.opacity(0.5)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                var secondLine = Path()
                secondLine.move(to: CGPoint(x: px, y: py + 13.5))
                secondLine.addLine(to: CGPoint(x: px + 22, y: py + 13.5))
                ctx.stroke(
                    secondLine,
                    with: .color(muted.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                )

                // 4. Right: minimalist precision-line iPhone silhouette
                let phoneW: CGFloat = 28
                let phoneH: CGFloat = 46
                let phoneRect = CGRect(
                    x: phoneCenter.x - phoneW / 2,
                    y: phoneCenter.y - phoneH / 2,
                    width: phoneW,
                    height: phoneH
                )
                let phonePath = Path(roundedRect: phoneRect, cornerRadius: 7, style: .continuous)
                ctx.fill(
                    phonePath,
                    with: .color(isLight ? Color.white : foreground.opacity(0.05))
                )
                ctx.stroke(
                    phonePath,
                    with: .color(foreground.opacity(0.84)),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                )

                // Subtle Dynamic Island pill
                let island = CGRect(x: phoneCenter.x - 4.5, y: phoneRect.minY + 4.5, width: 9, height: 2.4)
                ctx.fill(Path(roundedRect: island, cornerRadius: 1.2), with: .color(foreground.opacity(0.45)))

                // Minimalist terminal lines inside iPhone screen
                for row in 0..<3 {
                    let y = phoneRect.minY + 15 + CGFloat(row) * 7
                    let w: CGFloat = row == 0 ? 11 : (row == 1 ? 15 : 9)
                    var line = Path()
                    line.move(to: CGPoint(x: phoneRect.minX + 6, y: y))
                    line.addLine(to: CGPoint(x: phoneRect.minX + 6 + w, y: y))
                    ctx.stroke(
                        line,
                        with: .color(row == 0 ? accent.opacity(0.9) : muted.opacity(0.45)),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                    )
                }
            }

            // GPU-composited travelling encrypted pulse dot (zero MainActor redraw cost)
            ZStack {
                Circle()
                    .fill(accent.opacity(0.20))
                    .frame(width: 14, height: 14)
                Circle()
                    .fill(accent)
                    .frame(width: 5.2, height: 5.2)
            }
            .offset(x: reduceMotion ? 26 : (pulseActive ? 54 : -38))
            .opacity(reduceMotion ? 0.9 : (pulseActive ? 0.92 : 0.35))
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 2.4).repeatForever(autoreverses: true),
                value: pulseActive
            )

            // Center TAO brand mark hub badge sitting cleanly above the encrypted link
            ZStack {
                Circle()
                    .fill(isLight ? Color.white : Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255))
                    .overlay(
                        Circle()
                            .strokeBorder(border.opacity(isLight ? 0.85 : 0.9), lineWidth: 1)
                    )
                Image(isLight ? "TaoMarkLightBg" : "TaoMarkDarkBg")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 17, height: 17)
            }
            .frame(width: 32, height: 32)
        }
        .onAppear {
            if !reduceMotion { pulseActive = true }
        }
    }
}

// MARK: - Minimalist Pixel-Art Onboarding Step Glyph

/// Crisp architectural 7×7 pixel-art micro-tile for the Workspace 2-step onboarding capsule,
/// harmonizing with TAO's stepped-pixel logo and monochrome + violet visual language.
private struct PixelOnboardingStepGlyph: View {
    let step: Int
    let completed: Bool
    let active: Bool
    let foreground: Color
    let muted: Color
    let accent: Color
    let border: Color
    let isLight: Bool

    var body: some View {
        let tileFill: Color = {
            if active {
                return isLight ? Color(red: 20 / 255, green: 21 / 255, blue: 27 / 255) : Color.white.opacity(0.10)
            }
            if completed {
                return foreground.opacity(isLight ? 0.06 : 0.08)
            }
            return Color.clear
        }()

        let tileBorder: Color = {
            if active {
                return accent.opacity(isLight ? 0.45 : 0.55)
            }
            return border.opacity(isLight ? 0.7 : 0.75)
        }()

        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(tileFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(tileBorder, lineWidth: 0.75)
                )

            Canvas { ctx, size in
                let px: CGFloat = 1.65
                let grid: CGFloat = 7
                let originX = (size.width - grid * px) / 2
                let originY = (size.height - grid * px) / 2

                func dot(_ col: Int, _ row: Int, _ color: Color) {
                    let rect = CGRect(
                        x: originX + CGFloat(col) * px,
                        y: originY + CGFloat(row) * px,
                        width: px,
                        height: px
                    )
                    ctx.fill(Path(rect), with: .color(color))
                }

                if completed {
                    // Minimalist crisp pixel checkmark
                    let checkColor = foreground.opacity(isLight ? 0.72 : 0.78)
                    let pts = [(1, 3), (2, 4), (3, 5), (4, 4), (5, 3), (6, 2)]
                    for (c, r) in pts { dot(c, r, checkColor) }
                } else if active {
                    // Active TAO stepped pixel link glyph + signature violet top-right pixel
                    let ink: Color = isLight ? .white : foreground
                    let arch = [(1, 5), (2, 4), (3, 3), (4, 3), (4, 4), (4, 5)]
                    for (c, r) in arch { dot(c, r, ink) }
                    dot(5, 1, accent)
                    dot(6, 1, accent)
                    dot(5, 2, accent)
                    dot(6, 2, accent)
                } else {
                    // Subtle inactive pixel numeral
                    let ink = muted.opacity(0.65)
                    if step == 1 {
                        for (c, r) in [(3, 1), (2, 2), (3, 2), (3, 3), (3, 4), (2, 5), (3, 5), (4, 5)] {
                            dot(c, r, ink)
                        }
                    } else {
                        for (c, r) in [(2, 1), (3, 1), (4, 1), (4, 2), (3, 3), (2, 4), (2, 5), (3, 5), (4, 5)] {
                            dot(c, r, ink)
                        }
                    }
                }
            }
        }
    }
}
