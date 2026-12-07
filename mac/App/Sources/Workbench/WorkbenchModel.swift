import AppKit
import MacCore
import Observation
import SwiftUI
import VibeProtocol
import VibeTransport
import WorkbenchCore

/// Which terminal the workbench shows.
struct SessionSelection: Hashable {
    let computerID: UUID
    let terminalID: String
}

/// Optional target pre-filled when opening `NewAgentSheet` from a specific workspace row.
struct NewAgentPreset: Equatable {
    let computerID: UUID
    let workspaceId: String?
    let workspaceName: String?
    let cwd: String?
}

/// Right-panel feature surfaces, modelled on T3 Code's `RightPanelTabs`:
/// open the right sidebar first, then choose which surface(s) to open as tabs (supports two simultaneous Files panels!).
enum InspectorTab: String, CaseIterable, Identifiable {
    case diff
    case files
    case files2
    case review
    case desktop
    case browser
    case quota

    var id: String { rawValue }

    var isFilesSurface: Bool {
        self == .files || self == .files2
    }

    static var primaryLauncherCases: [InspectorTab] {
        [.diff, .files, .review, .desktop, .browser, .quota]
    }

    var title: LocalizedStringKey {
        switch self {
        case .diff: "Code Diff"
        case .files: "Files"
        case .files2: "Files 2"
        case .review: "Git & Review"
        case .desktop: "Remote Desktop"
        case .browser: "Browser"
        case .quota: "Usage"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .diff: "View added code and unified file diffs"
        case .files: "Browse folders with breadcrumb navigation"
        case .files2: "Second independent file browser & preview"
        case .review: "Branches, staging, commit, push and agent review"
        case .desktop: "View and control the computer's screen"
        case .browser: "Open this Mac's pages and pick elements for the assistant"
        case .quota: "Model token usage and estimated API cost"
        }
    }

    var symbol: String {
        switch self {
        case .diff: "doc.badge.plus"
        case .files: "folder"
        case .files2: "folder.badge.plus"
        case .review: "arrow.triangle.branch"
        case .desktop: "display"
        case .browser: "globe"
        case .quota: "chart.xyaxis.line"
        }
    }

    var shortcutLetter: String {
        switch self {
        case .diff: "D"
        case .files: "F"
        case .files2: "⇧F"
        case .review: "G"
        case .desktop: "R"
        case .browser: "B"
        case .quota: "Q"
        }
    }
}

/// How the selected session is shown in the middle column.
enum CenterMode: String, CaseIterable, Identifiable {
    case conversation
    case terminal
    var id: String { rawValue }
}

/// The workbench window's state: the computers it talks to (this Mac plus any paired remote computers), the selected
/// session, the T3-style right panel surfaces, and the pairing of this Mac's own host. One instance for the app.
@MainActor
@Observable
final class WorkbenchModel {
    static let shared = WorkbenchModel()
    static let backendURL = URL(string: HostEnvironment.defaultWorkerURL)!

    private(set) var computers: [ComputerProfile] = []
    private(set) var sessions: [UUID: ComputerSession] = [:]
    var selection: SessionSelection? {
        didSet { selectionChanged(from: oldValue) }
    }
    var centerMode: CenterMode = .conversation {
        didSet {
            if oldValue != centerMode {
                centerModeChanged(to: centerMode)
            }
        }
    }
    /// Whether the left sidebar is visible.
    var showSidebar = true { didSet { saveLayout() } }
    /// Right sidebar (T3 Code interaction): closed by default; opening it lets the user choose which surface panel(s) to open.
    var showInspector = false { didSet { saveLayout() } }
    /// T3-style maximize toggle for the right panel.
    var inspectorMaximized = false { didSet { saveLayout() } }
    /// Open surface tabs inside the right panel; empty shows T3's "Open a surface" launcher.
    var openInspectorTabs: [InspectorTab] = [] { didSet { saveLayout() } }
    /// Active surface tab inside the right panel, or nil when showing the surface launcher.
    var activeInspectorTab: InspectorTab? = nil { didSet { saveLayout() } }
    var sidebarWidth = CGFloat(WorkbenchLayout().sidebarWidth) { didSet { saveLayout() } }
    var inspectorWidth = CGFloat(WorkbenchLayout().inspectorWidth) { didSet { saveLayout() } }
    /// Share of the right panel the first of two side-by-side Files panels takes.
    var dualSplitRatio = CGFloat(WorkbenchLayout().dualSplitRatio) { didSet { saveLayout() } }
    /// The sessions whose terminal under the conversation (a shell in the session's folder) is open, and its share of
    /// the column's height (one for all).
    var terminalOpenSessions: [String] = [] { didSet { saveLayout() } }
    /// Whether the selected session shows its terminal. Each session has its own, so switching to another session
    /// shows that session's state, not this one's.
    var terminalOpen: Bool {
        get { selection.map { terminalOpenSessions.contains($0.terminalID) } ?? false }
        set {
            guard let id = selection?.terminalID else { return }
            var ids = terminalOpenSessions.filter { $0 != id }
            if newValue { ids.append(id) }
            terminalOpenSessions = WorkbenchLayout.openTerminals(ids)
        }
    }
    var terminalShare = CGFloat(WorkbenchLayout().terminalShare) { didSet { saveLayout() } }
    @ObservationIgnored private var restoringLayout = false
    @ObservationIgnored private let layoutStore = WorkbenchLayoutStore()
    /// Legacy alias kept in sync for callers expecting a single tab value.
    var inspector: InspectorTab {
        get { activeInspectorTab ?? openInspectorTabs.first ?? .diff }
        set { openInspectorPanel(newValue) }
    }
    /// Optional path (folder or file) to reveal when switching to the primary Files panel.
    var filesTargetPath: String?
    /// Optional path (folder or file) to reveal in the secondary (`Files 2`) panel.
    var files2TargetPath: String?
    /// When true and both `.files` and `.files2` are open, displays both Files panels side-by-side simultaneously!
    var dualFilesSplit = false { didSet { saveLayout() } }
    /// Optional preset when clicking `+` on a specific workspace in the sidebar.
    var newAgentPreset: NewAgentPreset?

    var showingPalette = false
    var showingNewAgent = false
    var showingAddComputer = false
    var showingAuthSheet = false
    var showingAccountSheet = false
    var sidebarFilter = ""
    let auth: AuthManager

    /// Full-window welcome / sign-in / post-login QR pairing state (consistent with iOS `AppModel`):
    /// - Signed-out default landing page is `MacWelcomeAuthView` (full-window pixel-art animation + sign-in).
    /// - Clicking "Skip" enters browse mode (`hasSkippedAuthOnboarding = true`).
    /// - Clicking any gated feature button while signed out re-opens `MacWelcomeAuthView` in `.authGate(reason:)` mode.
    /// - Completing sign-in automatically transitions to `MacPostLoginPairingView` to generate a pairing QR code,
    ///   and enters the Workbench automatically once pairing succeeds (or when clicking "Pair later, open Workbench").
    var hasSkippedAuthOnboarding = false
    var showingWelcomeGate = false
    var authGatePrompt: String?
    var showingPostLoginPairing = false
    var isPreviewingWelcome = false
    var isPreviewingPostLoginPairing = false
    @ObservationIgnored private var pendingPostAuthAction: (() -> Void)?

    var shouldShowWelcomeAuth: Bool {
        if isPreviewingPostLoginPairing { return false }
        return isPreviewingWelcome || (!auth.isSignedIn && !hasSkippedAuthOnboarding) || showingWelcomeGate
    }

    var shouldShowPostLoginPairing: Bool {
        !shouldShowWelcomeAuth && (isPreviewingPostLoginPairing || showingPostLoginPairing)
    }

    private(set) var pairingThisMac = false
    var pairingError: String?
    /// Host-side Cloud Connect setting (mirrors T3 Code's `requireConnectDeviceApproval`, default `false`).
    var cloudRequireDeviceApproval = false
    private(set) var thisMacCloudKeyHead: String?
    @ObservationIgnored private var cloudSyncInFlight = false
    /// Review comments waiting to be sent, per session (the diff/review panels add, the composer sends).
    var reviewComments: [SessionSelection: [ReviewComment]] = [:]
    /// Quoted message citations + annotations waiting in the composer, per session (supports multiple annotations).
    var citations: [SessionSelection: [ChatCitation]] = [:]
    /// Text inserted into a composer from elsewhere (a review action, a file reference), consumed by the composer.
    var composerInsert: [SessionSelection: String] = [:]
    /// Elements picked in the browser, with the person's notes, waiting in the composer as chips per session.
    var elementNotes: [SessionSelection: [ElementNote]] = [:]

    let deviceId: String
    @ObservationIgnored private let store: ComputerStore
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let hostAPI = HostAPI()
    @ObservationIgnored private var conversations: [SessionSelection: ConversationModel] = [:]
    @ObservationIgnored private var cachedSkillsByRoot: [String: [SkillScanner.Skill]] = [:]
    @ObservationIgnored private var cachedLocalCatalogByAgent: [String: CLIModelDiscovery.Catalog] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var restoredSelection: SessionSelection?
    @ObservationIgnored private let sessionLists = SessionListCache()
    @ObservationIgnored private var approvingOwnDevice = false

    func skills(for workspaceRoot: String?, force: Bool = false) async -> [SkillScanner.Skill] {
        let key = workspaceRoot ?? "__global__"
        if !force, let cached = cachedSkillsByRoot[key] {
            return cached
        }
        let scanned = await Task.detached(priority: .userInitiated) {
            SkillScanner.scan(workspaceRoot: workspaceRoot)
        }.value
        cachedSkillsByRoot[key] = scanned
        return scanned
    }

    func localModelCatalog(for agent: AgentKind, force: Bool = false) async -> CLIModelDiscovery.Catalog {
        if !force, let cached = cachedLocalCatalogByAgent[agent.id] {
            return cached
        }
        let catalog = await Task.detached(priority: .userInitiated) {
            CLIModelDiscovery.discover(for: agent)
        }.value
        cachedLocalCatalogByAgent[agent.id] = catalog
        return catalog
    }

    private init(store: ComputerStore = ComputerStore(), secrets: SecretStore = KeychainSecretStore()) {
        self.store = store
        self.secrets = secrets
        let snapshot = store.load()
        deviceId = snapshot.deviceId
        computers = snapshot.computers
        let currentDeviceId = snapshot.deviceId
        self.auth = AuthManager(
            client: AuthClient(baseURL: Self.backendURL),
            storage: MacSecretStoreAuthAdapter(secrets: secrets),
            deviceId: { currentDeviceId },
            platform: "mac",
            deviceName: { Host.current().localizedName ?? "Mac" }
        )
        self.auth.onAccountChange = { [weak self] previousUserId, newUserId in
            guard let self else { return }
            if let newUserId, newUserId != previousUserId {
                self.completePostAuthTransition()
            } else if previousUserId != nil && newUserId == nil {
                self.handleSignedOut()
            }
        }
        if !FileManager.default.fileExists(atPath: store.url.path) { try? store.save(snapshot) }
    }

    /// Opens a connection to every computer (once per launch; the window may open and close many times).
    func start() {
        guard !started else { return }
        started = true
        let savedLayout = restoreLayout()
        for profile in computers { makeSession(for: profile) }
        for session in sessions.values where session.profile.kind == .remote { Task { await session.connect() } }
        if HostModel.shared.isRunning { connectThisMac() }              // else `onHostBecameHealthy` does it, the moment the host answers
        if selection == nil {
            selection = lastSelection ?? firstSelection
            restoredSelection = selection
        }
        Task {
            await auth.bootstrap()
            // The right panel is for signed-in use only, so it comes back open only once sign-in is known.
            if auth.isSignedIn && savedLayout.inspectorVisible && !showInspector {
                showInspector = true
                inspectorMaximized = savedLayout.inspectorMaximized
            }
            await syncThisMacHostWithAccount()
        }
    }

    // MARK: window layout, kept across launches

    private var currentLayout: WorkbenchLayout {
        var layout = WorkbenchLayout()
        layout.sidebarVisible = showSidebar
        layout.sidebarWidth = Double(sidebarWidth)
        layout.inspectorVisible = showInspector
        layout.inspectorWidth = Double(inspectorWidth)
        layout.inspectorMaximized = inspectorMaximized
        layout.inspectorTabs = openInspectorTabs.map(\.rawValue)
        layout.activeInspectorTab = activeInspectorTab?.rawValue
        layout.dualFilesSplit = dualFilesSplit
        layout.dualSplitRatio = Double(dualSplitRatio)
        layout.terminalOpenSessions = terminalOpenSessions
        layout.terminalShare = Double(terminalShare)
        return layout
    }

    private func saveLayout() {
        guard !restoringLayout, started else { return }
        layoutStore.save(currentLayout)
    }

    /// Puts the saved layout back, all but the right panel's visibility (see `start`), and returns it.
    private func restoreLayout() -> WorkbenchLayout {
        let layout = layoutStore.load(knownTabs: Set(InspectorTab.allCases.map(\.rawValue)))
        restoringLayout = true
        defer { restoringLayout = false }
        showSidebar = layout.sidebarVisible
        sidebarWidth = CGFloat(layout.sidebarWidth)
        inspectorWidth = CGFloat(layout.inspectorWidth)
        openInspectorTabs = layout.inspectorTabs.compactMap(InspectorTab.init(rawValue:))
        activeInspectorTab = layout.activeInspectorTab.flatMap(InspectorTab.init(rawValue:))
        dualFilesSplit = layout.dualFilesSplit
        dualSplitRatio = CGFloat(layout.dualSplitRatio)
        terminalOpenSessions = layout.terminalOpenSessions
        terminalShare = CGFloat(layout.terminalShare)
        return layout
    }

    // MARK: welcome sign-in, skip browsing, feature auth gating & post-login QR pairing

    func openWelcomeSignIn(reason: String? = nil) {
        authGatePrompt = reason
        showingWelcomeGate = true
        isPreviewingWelcome = false
        showingAuthSheet = false
        showingAccountSheet = false
        WorkbenchWindow.show()
    }

    func skipAuthOnboarding() {
        hasSkippedAuthOnboarding = true
        isPreviewingWelcome = false
        showingWelcomeGate = false
        authGatePrompt = nil
        pendingPostAuthAction = nil
    }

    func dismissWelcomeGate() {
        showingWelcomeGate = false
        isPreviewingWelcome = false
        authGatePrompt = nil
        pendingPostAuthAction = nil
        if !auth.isSignedIn {
            hasSkippedAuthOnboarding = true
        }
    }

    /// Runs `action` immediately when signed in; otherwise navigates back to the full-window TAO Login page
    /// with a contextual reason banner and queues `action` to run once sign-in + pairing finish.
    func requireSignIn(reason: String, then action: @escaping () -> Void) {
        if auth.isSignedIn {
            action()
            return
        }
        authGatePrompt = reason
        pendingPostAuthAction = action
        showingWelcomeGate = true
        isPreviewingWelcome = false
        showingAuthSheet = false
        showingAccountSheet = false
        WorkbenchWindow.show()
    }

    /// Whether this Mac already has at least one paired mobile/external client device (checks live host state first,
    /// falling back to `~/.9vibe/config/approvedDevices.json` if the host hasn't completed its first poll yet).
    var hasPairedExternalDevice: Bool {
        let host = HostModel.shared
        let hostPolled = host.state != nil
        let diskDevices: [ApprovedDevice] = hostPolled
            ? []
            : PostLoginPairingPolicy.loadApprovedDevicesFromDisk(
                at: PostLoginPairingPolicy.approvedDevicesFileURL()
            )
        return PostLoginPairingPolicy.hasPairedExternalDevice(
            liveDevices: host.approved,
            hostPolled: hostPolled,
            diskDevices: diskDevices,
            ownDeviceId: deviceId
        )
    }

    /// Triggered automatically by `AuthManager.onAccountChange` when the user signs in (`nil -> user` or account switch).
    /// If a phone/external device has already paired with this Mac, enters the Workbench directly; otherwise
    /// transitions smoothly to `MacPostLoginPairingView` so a pairing QR code is generated right away.
    func completePostAuthTransition() {
        showingAuthSheet = false
        showingWelcomeGate = false
        isPreviewingWelcome = false
        authGatePrompt = nil
        hasSkippedAuthOnboarding = false

        let alreadyPaired = hasPairedExternalDevice
            || auth.user?.firstMobilePairedAt != nil
            || auth.hosts.contains(where: \.isAutoConnectEnabled)
        showingPostLoginPairing = !alreadyPaired

        let queued = alreadyPaired ? pendingPostAuthAction : nil
        if alreadyPaired {
            pendingPostAuthAction = nil
        }

        Task {
            await syncThisMacHostWithAccount()
            if thisMac == nil && HostModel.shared.isRunning {
                await pairThisMac()
            }
            // If the host wasn't polled yet during sign-in, verify live approved devices and enter the Workbench
            // immediately if an external device is already paired (never overriding explicit `--show-pairing` preview).
            if self.showingPostLoginPairing && !self.isPreviewingPostLoginPairing {
                if let liveApproved = try? await self.hostAPI.approved(),
                   PostLoginPairingPolicy.hasPairedExternalDevice(
                       liveDevices: liveApproved,
                       hostPolled: true,
                       diskDevices: [],
                       ownDeviceId: self.deviceId
                   ) {
                    self.completePostLoginPairing()
                }
            }
        }
        queued?()
    }

    /// Exits `MacPostLoginPairingView` into the Workbench (either automatically after a phone pairs, or when the user
    /// chooses "Pair later, open Workbench") and runs any queued post-auth action.
    func completePostLoginPairing() {
        showingPostLoginPairing = false
        isPreviewingPostLoginPairing = false
        let queued = pendingPostAuthAction
        pendingPostAuthAction = nil
        if auth.isSignedIn && thisMac == nil && HostModel.shared.isRunning {
            Task { await pairThisMac() }
        }
        queued?()
    }

    private func handleSignedOut() {
        hasSkippedAuthOnboarding = false
        showingWelcomeGate = false
        showingPostLoginPairing = false
        isPreviewingWelcome = false
        isPreviewingPostLoginPairing = false
        showingAccountSheet = false
        showingAuthSheet = false
        authGatePrompt = nil
        pendingPostAuthAction = nil
        cloudRequireDeviceApproval = false
        thisMacCloudKeyHead = nil
        Task { try? await hostAPI.clearCloudLink() }
    }

    /// Called by `HostModel` as soon as the local host becomes reachable so Cloud Connect configures `cloudLink.json`
    /// even when the host starts slightly after launch or sign-in.
    func onHostBecameHealthy() {
        if started { connectThisMac() }
        guard auth.isSignedIn else { return }
        Task { await syncThisMacHostWithAccount() }
    }

    /// Called by `HostModel` whenever `approvedDevices` changes (e.g., first mobile QR pairing completes),
    /// pushing a host-signed ownership proof with `hasPairedPhone: true` so subsequent account devices auto-connect.
    func onHostApprovedDevicesChanged() {
        guard auth.isSignedIn else { return }
        Task { await syncThisMacHostWithAccount() }
    }

    /// The session picked from last time's list may have ended since: then show another one, not "has ended".
    private func checkRestoredSelection(_ session: ComputerSession) {
        guard let restored = restoredSelection, restored.computerID == session.profile.id else { return }
        restoredSelection = nil
        guard selection == restored, session.summary(for: restored.terminalID) == nil else { return }
        selection = session.rows.first.map { SessionSelection(computerID: $0.computerID, terminalID: $0.terminalID) } ?? firstSelection
    }

    private var firstSelection: SessionSelection? {
        allRows.first.map { SessionSelection(computerID: $0.computerID, terminalID: $0.terminalID) }
    }

    /// The session that was open when the app was last used, if it is (still) in a list.
    private var lastSelection: SessionSelection? {
        guard let saved = UserDefaults.standard.stringArray(forKey: Self.lastSelectionKey), saved.count == 2 else { return nil }
        return allRows.first { $0.computerID.uuidString == saved[0] && $0.terminalID == saved[1] }
            .map { SessionSelection(computerID: $0.computerID, terminalID: $0.terminalID) }
    }
    private static let lastSelectionKey = "workbench.lastSelection"

    /// The host on this Mac answers: connect to it, or (signed in, first time) add this Mac so its sessions appear right away.
    private func connectThisMac() {
        if let mac = thisMac, let session = sessions[mac.id] {
            Task { await session.hostIsUp() }
        } else if auth.isSignedIn {
            Task { await pairThisMac() }
        }
    }

    /// Configures `~/.9vibe/config/cloudLink.json` on the local host and registers this Mac's `apiKeyHead`
    /// (plus its Ed25519 ownership proof when a phone has paired) with the signed-in TAO account.
    /// The permanent host key `TAIL` never leaves this Mac.
    func syncThisMacHostWithAccount() async {
        guard auth.isSignedIn, let userId = auth.user?.id else { return }
        guard !cloudSyncInFlight else { return }
        cloudSyncInFlight = true
        defer { cloudSyncInFlight = false }

        if auth.effectiveCloudMintPublicKey == nil || auth.effectiveIssuer == nil {
            await auth.loadProviders()
        }
        let label = Host.current().localizedName ?? thisMac?.name ?? "Mac"
        let pairedPhone = hasPairedExternalDevice

        if let issuer = auth.effectiveIssuer,
           let relayMintPublicKey = auth.effectiveCloudMintPublicKey,
           let linkRes = try? await hostAPI.setCloudLink(
               userId: userId,
               issuer: issuer,
               relayMintPublicKey: relayMintPublicKey,
               ownDeviceId: deviceId,
               hasPairedPhone: pairedPhone
           ) {
            cloudRequireDeviceApproval = linkRes.cloudLink?.requireDeviceApproval ?? false
            if let head = linkRes.apiKeyHead, !head.isEmpty {
                thisMacCloudKeyHead = head
                let proof = linkRes.hostProof.map {
                    CloudHostOwnershipProof(ts: $0.ts, sig: $0.sig, hasPairedPhone: $0.hasPairedPhone)
                }
                await auth.linkHost(
                    apiKeyHead: head,
                    label: label,
                    hasPairedPhone: linkRes.hasPairedPhone ?? pairedPhone,
                    hostProof: proof
                )
                return
            }
        }

        // Fallback when the local host isn't running yet but this Mac was previously paired in the Workbench.
        if let mac = thisMac {
            thisMacCloudKeyHead = mac.apiKeyHead
            await auth.linkHost(apiKeyHead: mac.apiKeyHead, label: label)
        }
    }

    func setCloudRequireDeviceApproval(_ enabled: Bool) async throws {
        let updated = try await hostAPI.setRequireCloudDeviceApproval(enabled)
        cloudRequireDeviceApproval = updated.requireDeviceApproval
    }

    func unlinkAccountHost(apiKeyHead: String) async throws {
        try await auth.unlinkHost(apiKeyHead: apiKeyHead)
        if apiKeyHead == thisMacCloudKeyHead || apiKeyHead == thisMac?.apiKeyHead {
            try? await hostAPI.clearCloudLink()
            thisMacCloudKeyHead = nil
            cloudRequireDeviceApproval = false
        }
    }

    /// Handles `ninevibe://auth/callback?...` delivered via macOS LaunchServices when the browser returns to TAO.
    func handleIncomingAuthCallbackURL(_ url: URL) async {
        if MacAuthCoordinator.shared.deliverCallbackURL(url) {
            return
        }
        if (try? await auth.handleIncomingOAuthCallbackURL(url)) == true {
            await syncThisMacHostWithAccount()
            showingAuthSheet = false
        }
    }

    // MARK: right panel (T3 Code surface tabs)

    func toggleInspector() {
        if !showInspector && !auth.isSignedIn {
            requireSignIn(reason: String(appLocalized: "Sign in to open workspace tools and Remote Desktop.")) { [weak self] in
                self?.toggleInspector()
            }
            return
        }
        showInspector.toggle()
        if !showInspector { inspectorMaximized = false }
    }

    func openInspectorPanel(_ tab: InspectorTab, focusPath: String? = nil) {
        if !auth.isSignedIn {
            requireSignIn(reason: String(appLocalized: "Sign in to open workspace tools and Remote Desktop.")) { [weak self] in
                self?.openInspectorPanel(tab, focusPath: focusPath)
            }
            return
        }
        if let focusPath {
            if tab == .files2 {
                files2TargetPath = focusPath
            } else if tab == .files {
                filesTargetPath = focusPath
            }
        }
        if !openInspectorTabs.contains(tab) {
            if tab == .files2, let firstIdx = openInspectorTabs.firstIndex(of: .files) {
                openInspectorTabs.insert(.files2, at: firstIdx + 1)
            } else {
                openInspectorTabs.append(tab)
            }
        }
        activeInspectorTab = tab
        showInspector = true
    }

    /// Invoked from the right-sidebar `+` button: if `Files` is already open and the user clicks `Files` again,
    /// creates the second independent `Files 2` panel and enables side-by-side Dual Files split automatically!
    func addInspectorPanelFromMenu(_ tab: InspectorTab) {
        if tab == .files && openInspectorTabs.contains(.files) && !openInspectorTabs.contains(.files2) {
            openInspectorPanel(.files2)
            dualFilesSplit = true
            return
        }
        openInspectorPanel(tab)
    }

    /// Toggles having two simultaneous Files panels side-by-side in the right sidebar.
    func toggleDualFilesSplit() {
        if dualFilesSplit {
            dualFilesSplit = false
        } else {
            if !openInspectorTabs.contains(.files) {
                openInspectorTabs.append(.files)
            }
            if !openInspectorTabs.contains(.files2) {
                if let idx = openInspectorTabs.firstIndex(of: .files) {
                    openInspectorTabs.insert(.files2, at: idx + 1)
                } else {
                    openInspectorTabs.append(.files2)
                }
            }
            if activeInspectorTab?.isFilesSurface != true {
                activeInspectorTab = .files
            }
            dualFilesSplit = true
            showInspector = true
        }
    }

    func closeInspectorTab(_ tab: InspectorTab) {
        guard let idx = openInspectorTabs.firstIndex(of: tab) else { return }
        openInspectorTabs.remove(at: idx)
        if tab.isFilesSurface {
            dualFilesSplit = false
        }
        if activeInspectorTab == tab {
            if openInspectorTabs.isEmpty {
                activeInspectorTab = nil
            } else {
                activeInspectorTab = openInspectorTabs[min(idx, openInspectorTabs.count - 1)]
            }
        }
    }

    func showInspectorLauncher() {
        activeInspectorTab = nil
        showInspector = true
    }

    func presentNewAgent(preset: NewAgentPreset? = nil) {
        requireSignIn(reason: String(appLocalized: "Sign in to start an AI agent session.")) { [weak self] in
            guard let self else { return }
            self.newAgentPreset = preset
            self.showingNewAgent = true
        }
    }

    func toggleCommandPalette() {
        if !showingPalette && !auth.isSignedIn {
            requireSignIn(reason: String(appLocalized: "Sign in to use the Command Palette.")) { [weak self] in
                self?.showingPalette = true
            }
            return
        }
        showingPalette.toggle()
    }

    func requestAddComputer() {
        requireSignIn(reason: String(appLocalized: "Sign in to add or pair a computer.")) { [weak self] in
            self?.showingAddComputer = true
        }
    }

    func requestPairThisMac() {
        requireSignIn(reason: String(appLocalized: "Sign in to connect this Mac.")) { [weak self] in
            guard let self else { return }
            Task { await self.pairThisMac() }
        }
    }

    // MARK: computers

    var thisMac: ComputerProfile? { computers.first { $0.kind == .thisMac } }

    func session(for computerID: UUID?) -> ComputerSession? { computerID.flatMap { sessions[$0] } }

    var selectedSession: ComputerSession? { session(for: selection?.computerID) }

    @discardableResult
    private func makeSession(for profile: ComputerProfile) -> ComputerSession {
        if let existing = sessions[profile.id] { return existing }
        let session = ComputerSession(profile: profile, deviceId: deviceId, secrets: secrets, lists: sessionLists)
        if profile.kind == .thisMac { session.currentLocalKey = { [weak self] in try? await self?.localHostKey() } }
        session.onProfileChanged = { [weak self] updated in self?.replace(updated) }
        session.onConnected = { [weak self] s in self?.checkRestoredSelection(s) }
        session.onAwaitingApproval = { [weak self] s in self?.approveOwnDeviceIfThisMac(s) }
        session.onStatusTransition = { [weak self, weak session] tid, prev, next in
            guard let self, let session else { return }
            WorkbenchNotifications.shared.transition(session: session, terminalID: tid, previous: prev, next: next,
                                                     isViewing: self.isViewing(computerID: session.profile.id, terminalID: tid))
            self.updateDockBadge()
        }
        sessions[profile.id] = session
        return session
    }

    private func replace(_ profile: ComputerProfile) {
        if let i = computers.firstIndex(where: { $0.id == profile.id }) { computers[i] = profile } else { computers.append(profile) }
        persist()
    }

    private func persist() {
        try? store.save(.init(deviceId: deviceId, computers: computers))
    }

    /// What this Mac's host says its key is now. A host from before this route answers 404, which throws.
    private func localHostKey() async throws -> LocalHostKey {
        let key = try await hostAPI.localKey()
        guard let parsed = LocalHostKey(key: key.key, hostKeys: HostKeys(ed25519: key.hostPublicKey, x25519: key.hostX25519Key)) else {
            throw HostAPIError.badBody
        }
        return parsed
    }

    /// Adds this Mac: takes the key and the host's public keys from the loopback API (no internet, no one-time code), then dials
    /// loopback. The pending-device prompt that follows is answered here (and suppressed in the menu bar), because the person at
    /// the workbench is at this Mac.
    func pairThisMac() async {
        guard !pairingThisMac else { return }
        pairingThisMac = true
        pairingError = nil
        defer { pairingThisMac = false }
        do {
            let key = try await localHostKey()
            let profile = key.profile(name: Host.current().localizedName ?? String(appLocalized: "This Mac"))
            try secrets.set(key.tail, for: profile.secretAccount)
            if let old = thisMac { removeComputer(old) }
            computers.insert(profile, at: 0)
            persist()
            let session = makeSession(for: profile)
            await session.connect()
        } catch let e as HostAPIError {
            pairingError = switch e {
            case .unreachable: String(appLocalized: "The host on this Mac is not running. Start it from the menu bar first.")
            default: String(appLocalized: "The host on this Mac did not give its key. Restart it from the menu bar.")
            }
        } catch {
            pairingError = Self.describe(error)
        }
    }

    /// Opens a session running on this Mac's host (e.g., clicked from a connected phone section), pairing this Mac first if needed.
    func openLocalHostSession(_ terminalID: String, mode: CenterMode = .conversation) {
        centerMode = mode
        if let mac = thisMac {
            selection = SessionSelection(computerID: mac.id, terminalID: terminalID)
            if let s = sessions[mac.id], !s.isConnected {
                Task { await s.connect() }
            }
            return
        }
        Task {
            await pairThisMac()
            if let mac = thisMac {
                selection = SessionSelection(computerID: mac.id, terminalID: terminalID)
            }
        }
    }

    /// Adds another computer with the one-time code shown on it.
    func addRemote(code: String, name: String) async throws {
        let paired = try await PairingFlow.pair(code: code, backend: BackendClient(baseURL: Self.backendURL))
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = ComputerProfile.paired(paired, name: trimmed.isEmpty ? paired.tunnelURL.host ?? "Computer" : trimmed,
                                             kind: .remote, backendURL: Self.backendURL)
        try secrets.set(paired.codeTail, for: profile.secretAccount)
        computers.append(profile)
        persist()
        await makeSession(for: profile).connect()
    }

    func removeComputer(_ profile: ComputerProfile) {
        sessions[profile.id]?.disconnect()
        sessions[profile.id] = nil
        sessionLists.remove(for: profile.id)
        try? secrets.remove(profile.secretAccount)
        computers.removeAll { $0.id == profile.id }
        if selection?.computerID == profile.id { selection = nil }
        for key in conversations.keys where key.computerID == profile.id {
            conversations[key]?.stopLive()
            conversations[key] = nil
        }
        persist()
    }

    func renameComputer(_ profile: ComputerProfile, to name: String) {
        sessions[profile.id]?.rename(to: name)
    }

    /// This install's device id while the workbench waits for this Mac's host to admit it (nil otherwise). The menu bar's
    /// approval prompt skips exactly this device during exactly this window; any other pending device still asks.
    var ownDeviceAwaitingApproval: String? {
        if approvingOwnDevice { return deviceId }
        guard let mac = thisMac, let phase = sessions[mac.id]?.phase else { return nil }
        return phase == .connecting || phase == .awaitingApproval ? deviceId : nil
    }

    func isViewingThisMac(terminalID: String) -> Bool {
        guard let thisMac else { return false }
        return isViewing(computerID: thisMac.id, terminalID: terminalID)
    }

    private func approveOwnDeviceIfThisMac(_ session: ComputerSession) {
        guard session.profile.kind == .thisMac, !approvingOwnDevice else { return }
        approvingOwnDevice = true
        let myDevice = deviceId
        Task { [weak self] in
            defer { self?.approvingOwnDevice = false }
            guard let self else { return }
            for _ in 0..<20 {
                if let mine = try? await self.hostAPI.pending().first(where: { $0.deviceId == myDevice }) {
                    try? await self.hostAPI.approve(socketId: mine.socketId)
                    try? await self.hostAPI.setDeviceLabel(deviceId: myDevice, label: String(appLocalized: "TAO Workbench (this Mac)"))
                    return
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    // MARK: sessions & conversations

    var allRows: [SessionRow] {
        computers.flatMap { sessions[$0.id]?.rows ?? [] }
    }

    func rows(for computerID: UUID) -> [SessionRow] {
        SessionGrouping.filter(sessions[computerID]?.rows ?? [], query: sidebarFilter)
    }

    func conversation(for selection: SessionSelection) -> ConversationModel? {
        if let existing = conversations[selection] { return existing }
        guard let session = sessions[selection.computerID] else { return nil }
        let model = ConversationModel(session: session, terminalID: selection.terminalID)
        conversations[selection] = model
        return model
    }

    var selectedRow: SessionRow? {
        guard let selection else { return nil }
        return sessions[selection.computerID]?.rows.first { $0.terminalID == selection.terminalID }
    }

    private func selectionChanged(from old: SessionSelection?) {
        if let old, old != selection { conversations[old]?.stopLive() }
        guard let selection, let session = sessions[selection.computerID] else { return }
        UserDefaults.standard.set([selection.computerID.uuidString, selection.terminalID], forKey: Self.lastSelectionKey)
        session.markSeen(selection.terminalID)
        WorkbenchNotifications.shared.clearDelivered(computerID: selection.computerID, terminalID: selection.terminalID)
        updateDockBadge()
        if centerMode == .terminal {
            ensureTerminalAgentReady(for: selection)
        }
    }

    func isViewing(computerID: UUID, terminalID: String) -> Bool {
        guard let selection, selection.computerID == computerID, selection.terminalID == terminalID else { return false }
        return WorkbenchWindow.isKey
    }

    func updateDockBadge() {
        let count = SessionGrouping.attentionCount(allRows)
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    /// Ensures the selected AI agent session's PTY is actually running its CLI TUI when viewed in Terminal mode.
    /// Idempotent on the host: leaves an already-running CLI TUI untouched and resumes bare-shell PTYs in place.
    func ensureTerminalAgentReady(for target: SessionSelection) {
        guard let session = sessions[target.computerID],
              let summary = session.summary(for: target.terminalID) else { return }
        let agentName = summary.agent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isAgentSession = !agentName.isEmpty
            && agentName.lowercased() != "shell"
            && agentName.lowercased() != "terminal"
            && agentName.lowercased() != "tmux"
        guard isAgentSession || conversations[target]?.engineId != nil else { return }
        if agentName.lowercased().hasSuffix("-ui") || conversations[target]?.isStructuredAI == true {
            conversations[target]?.detachStructuredAIForTerminalMode()
        }
        Task {
            try? await session.setSessionMode(target.terminalID, mode: "terminal")
        }
    }

    private func centerModeChanged(to next: CenterMode) {
        guard let selection else { return }
        if next == .terminal {
            ensureTerminalAgentReady(for: selection)
        } else if next == .conversation {
            if let convo = conversations[selection] {
                Task {
                    await convo.syncOnReturnFromTerminal()
                }
            }
        }
    }

    enum AgentPlace {
        case folder(String?)
        /// A new working folder of the project, on a new branch from `base` (nil: what is checked out there).
        case taskFolder(of: String, base: String?)
    }

    func newAgent(on computerID: UUID, agent: AgentKind, in place: AgentPlace, workspaceId: String?, name: String) async throws {
        guard let session = sessions[computerID] else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? agent.displayName : trimmed
        func create(_ cwd: String?) async throws -> String {
            try await session.createTerminal(name: title, cwd: cwd, workspaceId: workspaceId, agent: agent, preferStructuredUI: true)
        }
        let id = switch place {
        case .folder(let folder): try await create(folder)
        case .taskFolder(let project, let base): try await session.git.withTaskFolder(of: project, name: title, base: base) { try await create($0.cwd) }
        }
        selection = SessionSelection(computerID: computerID, terminalID: id)
        centerMode = agent == .shell ? .terminal : .conversation
    }

    func resume(_ item: TerminalSession.AgentHistoryItem, on computerID: UUID, workspaceId: String? = nil, cwd: String? = nil) async throws {
        guard let session = sessions[computerID] else { return }
        let useStructured = item.agent != "tmux" && centerMode == .conversation
        let id = try await session.resume(item, workspaceId: workspaceId, cwd: cwd, preferStructuredUI: useStructured)
        selection = SessionSelection(computerID: computerID, terminalID: id)
        centerMode = item.agent == "tmux" ? .terminal : .conversation
    }

    /// Deletes the folder that was made for the session, and the session with it. When the host refuses, the session goes on.
    /// `losses` is what the person was shown.
    func closeTerminal(_ row: SessionRow, deleting folder: RemoteGit.Worktree, losses: RemoteGit.WorktreeLosses) async throws {
        guard let session = sessions[row.computerID] else { return }
        try await session.git.removeWorktree(folder.path, of: folder.main, branch: row.summary.git?.branch, agreedTo: losses)
        await closeTerminal(row)
        await session.refreshTerminals()
    }

    func closeTerminal(_ row: SessionRow) async {
        guard let session = sessions[row.computerID] else { return }
        try? await session.closeTerminal(row.terminalID)
        let key = SessionSelection(computerID: row.computerID, terminalID: row.terminalID)
        conversations[key]?.stopLive()
        conversations[key] = nil
        if selection == key { selection = allRows.first.map { SessionSelection(computerID: $0.computerID, terminalID: $0.terminalID) } }
    }

    /// Queues a review comment for the selected session (sent from the composer as one message).
    func addReviewComment(_ comment: ReviewComment) {
        guard let selection else { return }
        reviewComments[selection, default: []].append(comment)
    }

    /// Sends text straight to the selected session's agent (review quick actions).
    func sendToSelectedAgent(_ text: String) {
        guard let selection, let convo = conversation(for: selection) else { return }
        Task {
            try? await convo.sendPrompt(text)
        }
        centerMode = .conversation
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case let e as PairingError:
            switch e {
            case .notACode: return String(appLocalized: "That is not a TAO pairing code.")
            case .missingFingerprint: return String(appLocalized: "This code has no fingerprint, so the computer's keys cannot be checked. Update TAO on it and make a new code.")
            case .backend(let b): return describe(b)
            case .hostKeysMissing: return String(appLocalized: "The server returned no keys for that computer.")
            case .fingerprintMismatch: return String(appLocalized: "The computer's keys do not match the code. Nothing was sent.")
            case .wrongComputer: return String(appLocalized: "The server answered for a different computer.")
            }
        case let e as BackendError:
            switch e {
            case .invalidCode: return String(appLocalized: "The code is wrong or was already used.")
            case .expiredCode: return String(appLocalized: "The code expired. Make a new one.")
            case .noSession: return String(appLocalized: "The server does not know that computer.")
            case .notReady, .hostOffline: return String(appLocalized: "That computer is not online.")
            case .tooManyAttempts: return String(appLocalized: "Too many attempts. Wait a minute and try again.")
            case .unreachable: return String(appLocalized: "Could not reach the pairing server.")
            case .badReply(let text): return text
            }
        case ComputerSession.CompanionTerminalError.hostTooOld:
            return String(appLocalized: "TAO on that computer is too old for the terminal under the conversation. Update it, then open the terminal again.")
        case let e as RemoteGit.GitError:
            switch e {
            case .notConnected: return String(appLocalized: "That computer is not online.")
            case .notARepo: return String(appLocalized: "This folder is in no git repository.")
            case .accessDenied: return String(appLocalized: "The computer does not allow access to this folder.")
            case .emptyMessage: return String(appLocalized: "A name is missing.")
            case .folderHasChanges: return String(appLocalized: "The folder has changes you have not seen yet. Look at it again before deleting it.")
            case .ghMissing: return String(appLocalized: "The GitHub CLI (gh) is not installed on that computer. Install it (brew install gh), then sign in with gh auth login.")
            case .ghLoggedOut: return String(appLocalized: "The GitHub CLI on that computer is not signed in. Run gh auth login there once.")
            case .detached: return String(appLocalized: "The folder is on no branch. Switch to a branch first.")
            case .noRemote: return String(appLocalized: "There is no remote to push to: the repository has none, or several and none is called origin.")
            case .host(let text): return text
            }
        default:
            return String(describing: error)
        }
    }

    static func describe(_ failure: ComputerSession.Failure) -> String {
        switch failure {
        case .noKey: String(appLocalized: "No key is saved for this computer. Remove it and pair again.")
        case .codeRefused: String(appLocalized: "The computer refused the code. Pair again with a new code.")
        case .rejected: String(appLocalized: "The computer refused this Mac.")
        case .hostKeyChanged: String(appLocalized: "The computer's keys changed. Remove it and pair again.")
        case .hostOffline: String(appLocalized: "The computer is offline.")
        case .computerGone: String(appLocalized: "The server no longer knows this computer. Pair again.")
        case .unreachable: String(appLocalized: "Could not reach the computer.")
        case .timedOut: String(appLocalized: "Nobody allowed this Mac in time.")
        case .lost: String(appLocalized: "The connection was lost.")
        case .other(let text): text
        }
    }
}

private final class MacSecretStoreAuthAdapter: AuthSecretStorage {
    private let secrets: SecretStore
    init(secrets: SecretStore) { self.secrets = secrets }
    func get(_ account: String) throws -> String? { try secrets.get(account) }
    func set(_ value: String, for account: String) throws { try secrets.set(value, for: account) }
    func remove(_ account: String) throws { try secrets.remove(account) }
}
