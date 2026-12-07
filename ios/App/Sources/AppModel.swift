import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif
import VibeProtocol
import VibeTransport
import VibeWorkspace

/// App-wide state: the list of computers and the one open session.
@MainActor @Observable
final class AppModel {
    enum HomeTab: String, CaseIterable, Sendable {
        case sessions
        case desktop
        case settings
    }

    enum SettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
        case account, themes, language, font, alerts, sync, computers, about
        var id: String { rawValue }
    }

    enum CloudSyncStatus: Equatable {
        case disabled
        case idle
        case syncing
        case synced(revision: Int, at: Date?)
        case error(String)
    }

    enum CloudSyncKeyError: Error, Equatable {
        case invalidKey
        case keychainFailed
        case noComputers
    }

    static let cloudVaultSecretAccount = "cloud-sync.vault-key"

    private(set) var profiles: [HostProfile]
    private(set) var deviceId: String
    /// Live sessions keyed by computer id so multiple computers can stay connected in one workspace simultaneously.
    private(set) var sessions: [UUID: HostSession] = [:]
    /// The primary computer currently open (connecting, waiting, or showing its workspace).
    var session: HostSession?
    /// The open workspace's blocks and their layout (may contain blocks from several computers).
    private(set) var workspace: WorkspaceModel?
    /// Active tab on the Home Hub (defaults to the Sessions/Workspaces overview).
    var activeTab: HomeTab = .sessions
    /// Active subsection inside the Settings tab (kept for compatibility alongside `settingsPath`).
    var settingsSection: SettingsSection = .themes
    /// Push navigation path inside the T3 Code-style grouped Settings tab.
    var settingsPath: [SettingsSection] = []
    /// Computer currently selected in the Remote Desktop tab (`nil` follows `session` or the first saved computer).
    var desktopComputerID: UUID?
    /// True while the user is viewing the multi-block terminal/files/desktop canvas.
    var showCanvas = false
    /// Presents the modal Sign In / Register screen when a browsing user invokes a gated action or taps Sign In.
    var showingAuthSheet = false
    /// Contextual hint shown on the modal Sign In screen when triggered by a gated action (e.g. Add computer).
    var authGatePrompt: String?
    /// Presents the `AddHostView` computer pairing sheet from Workspace, Settings, or a post-auth chain.
    var showingAddComputer = false
    /// True after the user taps "Skip" on the initial Welcome/Sign-In page to browse the app without signing in.
    var hasSkippedAuthOnboarding = false
    /// Enabled only by `#if DEBUG` `DevLaunch` so automated host/terminal UI tests skip the initial welcome screen by default.
    var isDevBypassAuth = false
    /// Set when saving or reading local data failed; shown once.
    var storageProblem: String?
    /// Phase 1 self-hosted user authentication & subscription entitlement coordinator.
    let auth: AuthManager

    // MARK: TAO Cloud Connect (T3-Code-style trusted-broker auto-connect after 1st QR pairing)
    private(set) var isAutoConnectingCloudHosts = false
    private(set) var connectingCloudHostHead: String?
    private(set) var cloudConnectError: String?
    @ObservationIgnored private var cloudConnectDiscoveryInFlight = false

    /// Account-linked computers that have already passed the mandatory 1st-phone QR gate and can auto-connect.
    var cloudConnectableHosts: [AuthLinkedHost] {
        auth.hosts.filter(\.isAutoConnectEnabled)
    }

    /// Account-linked auto-connectable computers that are not yet locally paired on this iOS device.
    var unpairedCloudConnectableHosts: [AuthLinkedHost] {
        let localHeads = Set(profiles.map(\.apiKeyHead))
        return cloudConnectableHosts.filter { !localHeads.contains($0.apiKeyHead) }
    }

    /// True once signed in (or in Debug DevLaunch) so the user can pair/connect hosts and use live sessions.
    var canUseConnectedFeatures: Bool { auth.isSignedIn || isDevBypassAuth }
    /// True when the full-screen initial Welcome/Sign-In screen should be shown as the default launch screen.
    var shouldShowWelcomeAuth: Bool { !auth.isSignedIn && !hasSkippedAuthOnboarding && !isDevBypassAuth }

    @ObservationIgnored private var pendingPostAuthAction: (() -> Void)?
    @ObservationIgnored private var pendingAddComputerAfterAuth = false

    // MARK: Stage 4b end-to-end encrypted cloud sync state
    private(set) var cloudSyncKey: SyncVaultKey?
    private(set) var cloudSyncStatus: CloudSyncStatus = .disabled
    private(set) var cloudSyncedWorkspaceCount: Int = 0
    private(set) var cloudSyncedComputerCount: Int = 0

    var isCloudSyncEnabled: Bool { cloudSyncKey != nil }
    var cloudVaultFingerprint: String? { cloudSyncKey?.shortFingerprint }

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let workspaces: WorkspaceStore
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored private let makeWire: (HostEndpoint) -> WireSocket?
    @ObservationIgnored private let timing: HostSession.Timing
    /// The backend that turns a one-time code into "where is the computer and which keys does it have".
    @ObservationIgnored let backendURL: URL
    @ObservationIgnored private let makeBackend: (URL) -> BackendClient
    @ObservationIgnored private let makeVaultClient: (URL) -> VaultSyncClient
    @ObservationIgnored private var cloudPushTask: Task<Void, Never>?
    @ObservationIgnored private var cloudSyncInFlight: Task<Void, Never>?
    @ObservationIgnored private var cloudSyncNeedsReplay = false
    @ObservationIgnored private var cloudSyncReplaySilent = true
    @ObservationIgnored var cloudSyncDebounceNanoseconds: UInt64 = 750_000_000
    @ObservationIgnored var cloudNowMs: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }

    static let defaultBackendURL = URL(string: "https://9vibe.cc")!

    init(store: ProfileStore, secrets: SecretStore, timing: HostSession.Timing = .init(),
         backendURL: URL = AppModel.defaultBackendURL,
         makeBackend: @escaping (URL) -> BackendClient = { BackendClient(baseURL: $0) },
         makeVaultClient: @escaping (URL) -> VaultSyncClient = { VaultSyncClient(baseURL: $0) },
         makeWire: @escaping (HostEndpoint) -> WireSocket? = { _ in nil }) {
        self.store = store
        workspaces = WorkspaceStore(beside: store)
        self.secrets = secrets
        self.makeWire = makeWire
        self.backendURL = backendURL
        self.makeBackend = makeBackend
        self.makeVaultClient = makeVaultClient
        self.timing = timing
        let snapshot = store.load()
        profiles = snapshot.profiles
        deviceId = snapshot.deviceId
        let authClient = AuthClient(baseURL: backendURL)
        let authStorage = SecretStoreAuthAdapter(secrets: secrets)
        let currentDeviceId = snapshot.deviceId
        self.auth = AuthManager(
            client: authClient,
            storage: authStorage,
            deviceId: { currentDeviceId },
            platform: "ios",
            deviceName: { Self.currentIOSDeviceName() }
        )
        self.auth.onAccountChange = { [weak self] previousUserId, newUserId in
            guard let self else { return }
            if newUserId != nil {
                self.completePostAuthTransition()
            } else if previousUserId != nil {
                self.disconnectAllSessionsForSignOut()
            }
        }
        // A new install writes its device id right away, so it stays the same even if the user adds nothing.
        if !FileManager.default.fileExists(atPath: store.url.path) { persist() }
        // Load Stage 4b cloud sync vault key from Keychain if previously enabled.
        if let raw = try? secrets.get(Self.cloudVaultSecretAccount), let key = SyncVaultKey.parse(raw) {
            cloudSyncKey = key
            let meta = workspaces.loadCloudMetadata()
            cloudSyncedWorkspaceCount = meta.bundle.entries.count
            cloudSyncedComputerCount = meta.bundle.computers.count
            cloudSyncStatus = meta.revision > 0 ? .synced(revision: meta.revision, at: meta.lastSyncedAt) : .idle
        }
    }

    // MARK: computers

    /// Validates the form, stores the secret first (so a Keychain failure leaves no half-added computer), then the profile.
    /// Adding the same key and address again updates that entry instead of creating a duplicate.
    @discardableResult
    func add(_ draft: HostDraft) throws -> HostProfile {
        let existing = try? draft.validated().profile
        let reuse = profiles.first { $0.apiKeyHead == existing?.apiKeyHead && $0.serverURL == existing?.serverURL }
        let (profile, tail) = try draft.validated(id: reuse?.id ?? UUID(), now: reuse?.addedAt ?? Date())
        try secrets.set(tail, for: profile.secretAccount)
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile } else { profiles.append(profile) }
        persist()
        if isCloudSyncEnabled {
            applyCloudBundleLocally(workspaces.loadCloudMetadata().bundle)
            scheduleCloudPush()
        }
        return profile
    }

    /// Pairs with a one-time code: asks the backend where the computer is, REFUSES unless the keys it returns match the
    /// fingerprint in the code, then saves the computer with those keys pinned. Nothing is sent to the computer yet:
    /// the first connection (which redeems the code) happens when the computer is opened.
    /// Throws `PairingError`; a refusal leaves no trace on this device.
    @discardableResult
    func pair(code: String, name: String = "") async throws -> HostProfile {
        let paired = try await PairingFlow.pair(code: code, backend: makeBackend(backendURL))
        let reuse = profiles.first { $0.apiKeyHead == paired.apiKeyHead }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = HostProfile(
            id: reuse?.id ?? UUID(),
            name: !trimmed.isEmpty ? trimmed : (reuse?.name ?? String(appLocalized: "My computer")),
            serverURL: paired.tunnelURL, apiKeyHead: paired.apiKeyHead, hostX25519: paired.hostKeys.x25519,
            addedAt: reuse?.addedAt ?? Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
            backendURL: backendURL, hostEd25519: paired.hostKeys.ed25519, pendingTempKey: paired.tempKey)
        // The secret first (a Keychain failure must not leave a half-added computer). Until the computer hands over the
        // real key, what is stored is the code's 2-character tail.
        do { try secrets.set(paired.codeTail, for: profile.secretAccount) } catch { throw PairingStorageError.keychain }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile } else { profiles.append(profile) }
        persist()
        if isCloudSyncEnabled {
            applyCloudBundleLocally(workspaces.loadCloudMetadata().bundle)
            scheduleCloudPush()
        }
        return profile
    }

    /// Removes a computer ONLY from this device and turns off Cloud Sync locally without wiping the cloud vault or
    /// other devices (useful when a user wants to drop a computer locally without deleting it everywhere).
    func deleteLocallyAndDisconnectCloudSync(_ profile: HostProfile) async {
        await disableCloudSync(wipeRemote: false)
        deleteLocally(profile)
    }

    func delete(_ profile: HostProfile) {
        let localTouch = Int64((profile.nameUpdatedAt ?? profile.addedAt).timeIntervalSince1970.rounded(.down)) * 1000
        deleteLocally(profile)
        if isCloudSyncEnabled {
            var meta = workspaces.loadCloudMetadata()
            meta.bundle.computers.removeValue(forKey: profile.apiKeyHead)
            meta.bundle.entries.removeValue(forKey: profile.apiKeyHead)
            meta.bundle.computerTombstones[profile.apiKeyHead] = max(cloudNowMs(), localTouch + 1000)
            try? workspaces.saveCloudMetadata(meta)
            cloudSyncedComputerCount = meta.bundle.computers.count
            cloudSyncedWorkspaceCount = meta.bundle.entries.count
            scheduleCloudPush()
        }
    }

    private func deleteLocally(_ profile: HostProfile) {
        // Remove from `profiles` first so no session resolver can resurrect a deleted computer during teardown.
        profiles.removeAll { $0.id == profile.id }
        if desktopComputerID == profile.id {
            desktopComputerID = profiles.first?.id
        }
        if session?.profile.id == profile.id {
            workspace?.tearDownPanes()
            session = nil
            workspace = nil
            showCanvas = false
        } else {
            workspace?.removeBlocks(on: profile.id)
        }
        if let removed = sessions.removeValue(forKey: profile.id) { removed.disconnect() }
        TerminalSnapshotCache.removeAll(computerID: profile.id)
        do { try secrets.remove(profile.secretAccount) } catch { storageProblem = String(describing: error) }
        workspaces.remove(for: profile.id)
        persist()
    }

    func rename(_ profile: HostProfile, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        let prevSec = Int64((profiles[index].nameUpdatedAt ?? profiles[index].addedAt).timeIntervalSince1970.rounded(.down))
        let nowSec = Int64(Double(cloudNowMs()) / 1000.0)
        let nextSec = max(nowSec, prevSec + 1)
        profiles[index].name = trimmed
        profiles[index].nameUpdatedAt = Date(timeIntervalSince1970: TimeInterval(nextSec))
        sessions[profile.id]?.renameProfile(to: trimmed)
        persist()
        scheduleCloudPush()
    }

    // MARK: session

    /// Returns (and optionally creates & connects) the live `HostSession` for any saved computer without disconnecting others.
    @discardableResult
    func session(for computerID: UUID, connect: Bool = false) -> HostSession? {
        if let existing = sessions[computerID] {
            if connect {
                switch existing.phase {
                case .idle, .failed: Task { await existing.connect() }
                default: break
                }
            }
            return existing
        }
        guard let profile = profiles.first(where: { $0.id == computerID }) else { return nil }
        let opened = HostSession(profile: profile, deviceId: deviceId, secrets: secrets, makeWire: makeWire,
                                 makeBackend: makeBackend, timing: timing)
        opened.onProfileChanged = { [weak self] updated in self?.replace(updated) }
        opened.onQRPairingCompleted = { [weak self] pairedProfile in
            guard let self else { return }
            Task { await self.auth.confirmQRPair(apiKeyHead: pairedProfile.apiKeyHead, label: pairedProfile.name) }
        }
        if profile.backendURL != nil {
            let head = profile.apiKeyHead
            opened.requestCloudBootstrap = { [weak self] in
                guard let self, self.auth.isSignedIn else {
                    throw AuthError.unauthorized(String(appLocalized: "Not signed in"))
                }
                let (mint, bootstrap) = try await self.auth.connectCloudHost(apiKeyHead: head)
                return (URL(string: mint.tunnelUrl), bootstrap)
            }
        }
        opened.onAgentStatusTransition = { [weak self, weak opened] terminalID, previous, next in
            guard let self, let opened else { return }
            let summary = opened.summary(for: terminalID)
            let pane = opened.panes.first { $0.terminalID == terminalID }
            let title = HostSession.displayTitle(hostName: summary?.name, oscTitle: pane?.title, agent: summary?.agent ?? next.tool)
            AgentNotificationManager.shared.handleTransition(
                computerID: opened.profile.id,
                computerName: opened.profile.name,
                terminalID: terminalID,
                terminalTitle: title,
                agent: summary?.agent ?? next.tool,
                previous: previous,
                next: next,
                isViewingSameTerminal: self.isActivelyViewingTerminal(computerID: opened.profile.id, terminalID: terminalID)
            )
        }
        sessions[computerID] = opened
        if connect { Task { await opened.connect() } }
        return opened
    }

    /// Connects to a computer and opens its multi-block canvas immediately (also used by DevLaunch and tests).
    func open(_ profile: HostProfile, connect: Bool = false) {
        activate(profile, connect: connect)
        if let workspace, let hostSession = sessions[profile.id], workspace.folderScope == .all {
            let wsList = hostSession.workspaces.isEmpty ? hostSession.cachedWorkspaces : hostSession.workspaces
            if !wsList.isEmpty {
                // Keep Canvas scoped to a single workspace folder instead of dumping every folder's sessions together.
                let focusedSid = workspace.workspace.activeTabID.flatMap { workspace.workspace.block($0)?.kind.terminalSessionID }
                let targetFolderID = hostSession.summary(for: focusedSid)?.workspaceId ?? wsList.first?.id
                workspace.setFolderScope(.folder(id: targetFolderID), preservingFocusOn: focusedSid)
            }
        }
        showCanvas = true
    }

    /// Makes a computer the active primary session while keeping other connected computers alive for multi-computer workspaces.
    func activate(_ profile: HostProfile, connect: Bool = false) {
        guard let opened = session(for: profile.id, connect: connect) else { return }
        if desktopComputerID == nil { desktopComputerID = profile.id }
        if session?.profile.id == profile.id, workspace != nil {
            return
        }
        // Release panes owned by the previous workspace across ALL computers before replacing it, so dead panes
        // never stay claimed in `HostSession.panes` and trigger unwanted new terminal creations later.
        workspace?.tearDownPanes()
        // Before the first connect, so the connect already gives each terminal block its terminal.
        let model = WorkspaceModel(
            session: opened,
            store: workspaces,
            existingSessionForComputer: { [weak self] cid in self?.sessions[cid] },
            sessionForComputer: { [weak self] cid in self?.session(for: cid, connect: true) }
        )
        model.onLocalWorkspaceChanged = { [weak self] in
            self?.scheduleCloudPush()
        }
        workspace = model
        session = opened
    }

    /// Selects which computer is shown in the Remote Desktop tab and ensures its session is connected.
    func selectDesktopComputer(_ profile: HostProfile, connect: Bool = true) {
        desktopComputerID = profile.id
        _ = session(for: profile.id, connect: connect)
    }

    /// From a session to its window on the computer: the Remote Desktop tab of that computer, showing the window of its project.
    func showOnComputer(_ hostSession: HostSession, terminalID: String) {
        let summary = hostSession.summary(for: terminalID)
        // The most exact folder first: where the agent works, its checkout, the project it belongs to.
        var folders: [String] = []
        for folder in [summary?.cwd, summary?.git?.worktree?.path, summary?.git?.worktree?.main, summary?.workspacePath] {
            if let folder, !folder.isEmpty, !folders.contains(folder) { folders.append(folder) }
        }
        selectDesktopComputer(hostSession.profile, connect: true)
        showCanvas = false
        activeTab = .desktop
        hostSession.tabDesktopModel.goToWindow(of: folders)
    }

    /// The live `HostSession` currently targeted by the Remote Desktop tab.
    var desktopSession: HostSession? {
        if let id = desktopComputerID, let s = sessions[id] { return s }
        if let session { return session }
        if let first = profiles.first { return sessions[first.id] }
        return nil
    }

    /// The `HostProfile` currently targeted by the Remote Desktop tab.
    var desktopProfile: HostProfile? {
        if let id = desktopComputerID, let p = profiles.first(where: { $0.id == id }) { return p }
        if let id = session?.profile.id, let p = profiles.first(where: { $0.id == id }) { return p }
        return profiles.first
    }

    func openTerminal(_ terminalID: String, on profile: HostProfile, workspaceFolderID: String?? = nil) {
        let hostSession = session(for: profile.id, connect: true)
        if let workspace, workspace.usesComputer(profile.id) {
            if workspace.computer == profile.id, let hostSession {
                applyFolderScopeIfNeeded(on: workspace, session: hostSession, terminalID: terminalID, explicitFolderID: workspaceFolderID)
            }
            workspace.openTerminal(terminalID, on: profile.id)
            showCanvas = true
            return
        }
        activate(profile, connect: true)
        if let workspace, let hostSession = sessions[profile.id] {
            applyFolderScopeIfNeeded(on: workspace, session: hostSession, terminalID: terminalID, explicitFolderID: workspaceFolderID)
        }
        workspace?.openTerminal(terminalID, on: profile.id)
        showCanvas = true
    }

    /// True when the app is foregrounded, Canvas is visible, and the focused block is this exact terminal.
    func isActivelyViewingTerminal(computerID: UUID, terminalID: String) -> Bool {
        guard AgentNotificationManager.shared.isAppActive, showCanvas, let workspace else { return false }
        guard let activeID = workspace.workspace.activeTabID ?? workspace.workspace.blocks.first?.id,
              let activeBlock = workspace.workspace.block(activeID),
              case .terminal = activeBlock.kind else { return false }
        let blockComputer = workspace.effectiveComputerID(for: activeBlock)
        guard blockComputer == computerID else { return false }
        let activeTerminalID = workspace.pane(for: activeBlock.id)?.terminalID ?? activeBlock.kind.terminalSessionID
        return activeTerminalID == terminalID
    }

    /// Wires local notification tap routing so tapping an agent alert opens that exact terminal in Canvas.
    func bindNotificationRouter() {
        AgentNotificationManager.shared.onOpenTerminal = { [weak self] computerID, terminalID in
            guard let self, let profile = self.profiles.first(where: { $0.id == computerID }) else { return }
            self.openTerminal(terminalID, on: profile)
            self.sessions[computerID]?.clearDoneStatus(for: terminalID)
        }
    }

    private func applyFolderScopeIfNeeded(
        on workspace: WorkspaceModel,
        session hostSession: HostSession,
        terminalID: String,
        explicitFolderID: String??
    ) {
        let knownFolders = hostSession.workspaces.isEmpty ? hostSession.cachedWorkspaces : hostSession.workspaces
        if let explicit = explicitFolderID {
            if !knownFolders.isEmpty || explicit != nil {
                workspace.setFolderScope(.folder(id: explicit), preservingFocusOn: terminalID)
            }
            return
        }
        guard !knownFolders.isEmpty else { return }
        let summary = hostSession.summary(for: terminalID)
            ?? hostSession.cachedTerminals.first(where: { $0.id == terminalID })
        // Never switch into ungrouped "Other terminals" (.folder(id: nil)) just because a newly opened/resumed
        // session's summary hasn't arrived yet — that would temporarily hide every folder's session tabs!
        guard let summary else { return }
        if let wsId = summary.workspaceId, !wsId.isEmpty {
            workspace.setFolderScope(.folder(id: wsId), preservingFocusOn: terminalID)
            return
        }
        if let path = summary.workspacePath ?? summary.cwd,
           let matched = knownFolders.first(where: { folder in
               guard let folderPath = folder.path, !folderPath.isEmpty else { return false }
               return folderPath == path || path.hasPrefix(folderPath + "/")
           }) {
            workspace.setFolderScope(.folder(id: matched.id), preservingFocusOn: terminalID)
            return
        }
        workspace.setFolderScope(.folder(id: nil), preservingFocusOn: terminalID)
    }

    /// Adds a terminal from any computer right into the currently open workspace (creating a multi-computer canvas
    /// when adding from a second computer), or opens that computer's workspace if none is open yet.
    func addTerminalToCanvas(_ terminalID: String, on profile: HostProfile) {
        if let workspace {
            _ = session(for: profile.id, connect: true)
            workspace.openTerminal(terminalID, on: profile.id)
            showCanvas = true
            return
        }
        activate(profile, connect: true)
        workspace?.openTerminal(terminalID, on: profile.id)
        showCanvas = true
    }

    func openFiles(path: String?, on profile: HostProfile) {
        if let workspace, workspace.usesComputer(profile.id) {
            _ = session(for: profile.id, connect: true)
            workspace.openFiles(path: path, on: profile.id)
            showCanvas = true
            return
        }
        activate(profile, connect: true)
        workspace?.openFiles(path: path, on: profile.id)
        showCanvas = true
    }

    /// Leaves the canvas screen back to the Home Hub while keeping all connections and terminals alive.
    func closeCanvas() {
        workspace?.flushTerminalSnapshots()
        showCanvas = false
    }

    /// Flushes cached terminal snapshots for all active sessions (called when the app moves to background).
    func flushAllSnapshots() {
        workspace?.flushTerminalSnapshots()
        for hostSession in sessions.values {
            for pane in hostSession.panes {
                pane.flushSnapshotNow()
            }
        }
    }

    /// Disconnects a specific computer without tearing down other connected computers.
    func disconnect(_ profile: HostProfile) {
        if session?.profile.id == profile.id {
            workspace?.tearDownPanes()
            session = nil
            workspace = nil
            showCanvas = false
        }
        if let removed = sessions.removeValue(forKey: profile.id) { removed.disconnect() }
    }

    func closeSession() {
        workspace?.tearDownPanes()
        if let current = session {
            sessions.removeValue(forKey: current.profile.id)?.disconnect()
        }
        session = nil
        workspace = nil
        showCanvas = false
    }

    /// Pre-connects all pinned computers concurrently on launch so switching computers or opening Remote Desktop is instant.
    func preconnectPinnedProfiles() {
        guard canUseConnectedFeatures else { return }
        let pinned = profiles.filter(\.isPinned)
        guard let first = pinned.first else { return }
        if session == nil {
            activate(first, connect: true)
        }
        for profile in pinned {
            _ = session(for: profile.id, connect: true)
        }
    }

    // MARK: Onboarding & auth gating

    /// Allows the user to skip the initial Welcome/Sign-In page and browse the entire app freely.
    /// Actually connecting or using host features still requires completing sign-in + computer pairing.
    func skipAuthOnboarding() {
        hasSkippedAuthOnboarding = true
        activeTab = .sessions
        showCanvas = false
    }

    /// Runs `action` immediately when signed in; otherwise presents the Sign-In gate and chains `action` on completion.
    func requireSignIn(reason: String? = nil, then action: (() -> Void)? = nil) {
        if canUseConnectedFeatures {
            action?()
            return
        }
        authGatePrompt = reason
        pendingPostAuthAction = action
        showingAuthSheet = true
    }

    /// True once this TAO account has completed first-time mobile QR pairing (either reported on the user profile
    /// or via at least one auto-connectable linked computer), so 2nd+ devices never flash the first-time QR onboarding.
    var isAccountPreviouslyPaired: Bool {
        guard auth.isSignedIn else { return false }
        if auth.user?.firstMobilePairedAt != nil { return true }
        return !cloudConnectableHosts.isEmpty
    }

    /// Synchronously arms the calm auto-connect state before `auth.bootstrap()` runs on cold launch
    /// when a signed-in 2nd device has no local profiles yet, preventing any 1-frame QR onboarding flash.
    func beginInitialCloudDiscoveryIfNeeded() {
        guard auth.isSignedIn, profiles.isEmpty else { return }
        isAutoConnectingCloudHosts = true
    }

    /// Ensures the initial cloud-discovery loading flag is cleared if `auth.bootstrap()` invalidated the session.
    func finishInitialCloudDiscoveryIfSignedOut() {
        if !auth.isSignedIn {
            isAutoConnectingCloudHosts = false
        }
    }

    /// Dismisses the modal Sign-In gate without running any deferred action.
    func dismissAuthSheet() {
        showingAuthSheet = false
        authGatePrompt = nil
        pendingPostAuthAction = nil
        pendingAddComputerAfterAuth = false
    }

    /// Opens the Add Computer flow if signed in; otherwise prompts Sign In first and seamlessly opens Add Computer after login.
    func requestAddComputer() {
        if canUseConnectedFeatures {
            showingAddComputer = true
            return
        }
        pendingAddComputerAfterAuth = true
        requireSignIn(reason: String(appLocalized: "Sign in first to pair and connect your computer.")) { [weak self] in
            self?.showingAddComputer = true
        }
    }

    /// Transitions smoothly into the Workspace (or runs a deferred gated action) right after sign-in succeeds.
    func completePostAuthTransition() {
        showingAuthSheet = false
        authGatePrompt = nil
        hasSkippedAuthOnboarding = false

        let wasAddComputer = pendingAddComputerAfterAuth
        pendingAddComputerAfterAuth = false
        let accountAlreadyPaired = isAccountPreviouslyPaired

        // Synchronously arm `isAutoConnectingCloudHosts` BEFORE returning so SwiftUI never renders a
        // 1-frame flash of `InstallTAOGuideCard` while waiting for the async discovery Task to start.
        if auth.isSignedIn && profiles.isEmpty {
            isAutoConnectingCloudHosts = true
        }

        if let deferred = pendingPostAuthAction {
            pendingPostAuthAction = nil
            if wasAddComputer && accountAlreadyPaired {
                // Account already completed first-time QR pairing on another device: skip QR sheet and auto-connect.
                activeTab = .sessions
                showCanvas = false
            } else {
                deferred()
            }
        } else {
            activeTab = .sessions
            showCanvas = false
            if !profiles.isEmpty {
                preconnectPinnedProfiles()
            }
        }
        Task { await discoverAndAutoConnectCloudHosts() }
    }

    /// Discovers computers linked to the signed-in TAO account and automatically connects any computer
    /// that has already completed the mandatory first-time QR pairing (`canAutoConnect == true`).
    /// Brand-new users with no QR-paired phone remain on the first-time QR onboarding flow.
    func discoverAndAutoConnectCloudHosts(forceRefresh: Bool = true) async {
        guard auth.isSignedIn else {
            isAutoConnectingCloudHosts = false
            return
        }
        guard !cloudConnectDiscoveryInFlight else { return }
        cloudConnectDiscoveryInFlight = true
        let hasLocalProfiles = !profiles.isEmpty
        if !hasLocalProfiles {
            isAutoConnectingCloudHosts = true
        }
        cloudConnectError = nil
        defer {
            cloudConnectDiscoveryInFlight = false
            isAutoConnectingCloudHosts = false
        }

        let linkedHosts: [AuthLinkedHost]
        if forceRefresh {
            if let refreshed = try? await auth.refreshHosts() {
                linkedHosts = refreshed
            } else if auth.hosts.isEmpty {
                // Retry once after a brief pause in case the app just resumed from browser OAuth/Apple Sign-In.
                try? await Task.sleep(nanoseconds: 600_000_000)
                linkedHosts = (try? await auth.refreshHosts()) ?? auth.hosts
            } else {
                linkedHosts = auth.hosts
            }
        } else {
            linkedHosts = auth.hosts
        }

        let eligible = linkedHosts.filter(\.isAutoConnectEnabled)
        guard !eligible.isEmpty else { return }

        // If the user has eligible computers and no local profiles yet, keep the calm loading state visible
        // while we mint & establish the first connection so the QR guide never flashes on a 2nd device.
        if !hasLocalProfiles {
            isAutoConnectingCloudHosts = true
        }

        // Prefer online computers first so the first auto-activated workspace connects immediately.
        let ordered = eligible.sorted { lhs, rhs in
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline && !rhs.isOnline }
            return lhs.lastSeenAt > rhs.lastSeenAt
        }

        for host in ordered {
            if let existing = profiles.first(where: { $0.apiKeyHead == host.apiKeyHead }),
               let storedTail = try? secrets.get(existing.secretAccount),
               !storedTail.isEmpty {
                continue
            }
            _ = await connectCloudHost(host, activateIfFirst: true)
        }
    }

    /// Connects a specific account-linked computer via TAO Cloud Connect (single-use DPoP-bound bootstrap token,
    /// followed by direct `device:keyIssued` permanent TAIL storage in Keychain — no QR scan needed).
    @discardableResult
    func connectCloudHost(_ host: AuthLinkedHost, activateIfFirst: Bool = true) async -> Bool {
        guard auth.isSignedIn, host.isAutoConnectEnabled else { return false }
        connectingCloudHostHead = host.apiKeyHead
        cloudConnectError = nil
        defer {
            if connectingCloudHostHead == host.apiKeyHead {
                connectingCloudHostHead = nil
            }
        }

        do {
            let (mint, bootstrap) = try await auth.connectCloudHost(apiKeyHead: host.apiKeyHead)
            guard let tunnelURL = URL(string: mint.tunnelUrl) else {
                cloudConnectError = String(appLocalized: "Computer returned an invalid tunnel address.")
                return false
            }

            let reuse = profiles.first { $0.apiKeyHead == mint.apiKeyHead }
            let trimmedLabel = (mint.label ?? host.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = !trimmedLabel.isEmpty ? trimmedLabel : (reuse?.name ?? String(appLocalized: "My computer"))
            let roundedNow = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
            let profile = HostProfile(
                id: reuse?.id ?? UUID(),
                name: resolvedName,
                serverURL: tunnelURL,
                apiKeyHead: mint.apiKeyHead,
                hostX25519: mint.hostKeys.x,
                addedAt: reuse?.addedAt ?? roundedNow,
                backendURL: backendURL,
                hostEd25519: mint.hostKeys.ed,
                pendingTempKey: nil,
                nameUpdatedAt: reuse?.nameUpdatedAt
            )

            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[index] = profile
            } else {
                profiles.append(profile)
            }
            persist()

            guard let hostSession = session(for: profile.id, connect: false) else { return false }
            hostSession.pendingCloudBootstrap = bootstrap
            if activateIfFirst && session == nil {
                activate(profile, connect: true)
            } else {
                Task { await hostSession.connect() }
            }
            return true
        } catch AuthError.serviceUnavailable {
            cloudConnectError = String(appLocalized: "Computer is currently offline. Make sure TAO is running on your Mac and try again.")
            return false
        } catch AuthError.forbidden(let message, let code) {
            if code != "first_qr_pairing_required" {
                cloudConnectError = message
            }
            return false
        } catch {
            cloudConnectError = error.localizedDescription
            return false
        }
    }

    /// Signs out of 9Vibe, disconnects active host sessions, and returns cleanly to the initial Sign-In screen.
    func signOutAndResetSession() async {
        disconnectAllSessionsForSignOut()
        settingsPath = []
        activeTab = .sessions
        hasSkippedAuthOnboarding = false
        await auth.logout()
    }

    /// Permanently deletes the user's 9Vibe account, disconnects active host sessions, and returns to the initial Sign-In screen.
    func deleteAccountAndResetSession() async throws {
        try await auth.deleteAccount()
        disconnectAllSessionsForSignOut()
        settingsPath = []
        activeTab = .sessions
        hasSkippedAuthOnboarding = false
    }

    private func disconnectAllSessionsForSignOut() {
        workspace?.tearDownPanes()
        for (_, hostSession) in sessions {
            hostSession.disconnect()
        }
        sessions.removeAll()
        session = nil
        workspace = nil
        showCanvas = false
        cloudConnectError = nil
        connectingCloudHostHead = nil
    }

    /// Navigates directly to a pushed Settings sub-page from anywhere in the app.
    func openSettings(_ section: SettingsSection) {
        showCanvas = false
        activeTab = .settings
        settingsSection = section
        settingsPath = [section]
    }

    /// Handles incoming `ninevibe://auth/callback?...` URLs delivered via `.onOpenURL` (e.g. external Safari / 2FA bounce).
    func handleIncomingURL(_ url: URL) async {
        guard url.scheme?.lowercased() == "ninevibe",
              url.host?.lowercased() == "auth" else { return }
        if IOSAuthCoordinator.shared.deliverCallbackURL(url) {
            return
        }
        if (try? await auth.handleIncomingOAuthCallbackURL(url)) == true {
            showingAuthSheet = false
        }
    }

    /// Checks whether a pending OAuth session finished in Safari/browser while the app was backgrounded (e.g. during 2FA).
    func checkPendingOAuthOnForeground() async {
        guard auth.pendingOAuth != nil else { return }
        if (try? await auth.pollPendingOAuthOnce()) == true {
            IOSAuthCoordinator.shared.cancelActiveWebOAuth()
            showingAuthSheet = false
        }
    }

    /// Probes & catches up every connected computer concurrently when returning from background.
    func resumeAllSessionsIfNeeded() async {
        guard canUseConnectedFeatures else { return }
        for profile in profiles where profile.isPinned && sessions[profile.id] == nil {
            _ = session(for: profile.id, connect: false)
        }
        let live = Array(sessions.values)
        await withTaskGroup(of: Void.self) { group in
            for s in live {
                group.addTask { @MainActor in
                    await s.resumeIfNeeded()
                }
            }
        }
        if isCloudSyncEnabled {
            await syncCloudNow(silent: true)
        }
    }

    // MARK: Stage 4b end-to-end encrypted cloud sync

    /// Jumps straight to Hub -> Settings -> Cloud Sync (e.g. after scanning a 9VSYNC QR code in Add computer).
    func openCloudSyncSettings() {
        openSettings(.sync)
    }

    /// Generates a new 256-bit Sync Vault key, saves it in the device Keychain, and triggers an initial sync.
    /// Refuses when no computers exist yet (creating an empty vault for other devices to scan has no data to sync).
    @discardableResult
    func enableNewCloudSync() throws -> SyncVaultKey {
        guard !profiles.isEmpty else { throw CloudSyncKeyError.noComputers }
        let key = SyncVaultKey.generate()
        do {
            try secrets.set(key.formatted, for: Self.cloudVaultSecretAccount)
        } catch {
            throw CloudSyncKeyError.keychainFailed
        }
        cloudSyncKey = key
        cloudSyncStatus = .idle
        workspaces.removeCloudMetadata()
        Task { await self.syncCloudNow() }
        return key
    }

    /// Joins an existing Sync Vault by validating and storing the user's `9VSYNC-...` key (typed, pasted, or scanned).
    @discardableResult
    func joinCloudSync(keyText: String) throws -> SyncVaultKey {
        guard let key = SyncVaultKey.parse(keyText) else { throw CloudSyncKeyError.invalidKey }
        do {
            try secrets.set(key.formatted, for: Self.cloudVaultSecretAccount)
        } catch {
            throw CloudSyncKeyError.keychainFailed
        }
        cloudSyncKey = key
        cloudSyncStatus = .idle
        workspaces.removeCloudMetadata()
        Task { await self.syncCloudNow() }
        return key
    }

    /// Turns off cloud sync on this device; optionally deletes the encrypted ciphertext stored on the backend.
    func disableCloudSync(wipeRemote: Bool = false) async {
        cloudPushTask?.cancel()
        cloudPushTask = nil
        cloudSyncNeedsReplay = false
        if let running = cloudSyncInFlight {
            await running.value
        }
        if wipeRemote, let key = cloudSyncKey {
            let client = makeVaultClient(backendURL)
            _ = try? await client.delete(using: key)
        }
        try? secrets.remove(Self.cloudVaultSecretAccount)
        workspaces.removeCloudMetadata()
        cloudSyncKey = nil
        cloudSyncedWorkspaceCount = 0
        cloudSyncedComputerCount = 0
        cloudSyncStatus = .disabled
    }

    /// Schedules a debounced encrypted push after local workspace or note edits.
    func scheduleCloudPush() {
        guard isCloudSyncEnabled else { return }
        cloudPushTask?.cancel()
        let delay = cloudSyncDebounceNanoseconds
        cloudPushTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.syncCloudNow(silent: true)
        }
    }

    /// Pulls, decrypts, LWW-merges across all paired computers (including multi-computer blocks and notes), and
    /// pushes any local updates back to the backend's encrypted sync vault with automatic CAS conflict resolution.
    /// When `silent` is `true` (background poll / debounced push), keeps `cloudSyncStatus` calm so the UI never flashes.
    func syncCloudNow(silent: Bool = false) async {
        guard isCloudSyncEnabled else {
            cloudSyncStatus = .disabled
            return
        }
        if let running = cloudSyncInFlight {
            cloudSyncNeedsReplay = true
            cloudSyncReplaySilent = cloudSyncReplaySilent && silent
            await running.value
            return
        }
        let task = Task { @MainActor in
            var passSilent = silent
            repeat {
                cloudSyncNeedsReplay = false
                cloudSyncReplaySilent = true
                await performCloudSyncPass(silent: passSilent)
                passSilent = cloudSyncReplaySilent
            } while cloudSyncNeedsReplay && isCloudSyncEnabled
        }
        cloudSyncInFlight = task
        await task.value
        cloudSyncInFlight = nil
    }

    private func performCloudSyncPass(silent: Bool) async {
        guard let key = cloudSyncKey else {
            cloudSyncStatus = .disabled
            return
        }
        cloudPushTask?.cancel()
        cloudPushTask = nil
        if !silent {
            cloudSyncStatus = .syncing
        }

        let client = makeVaultClient(backendURL)
        let now = cloudNowMs()
        let meta = workspaces.loadCloudMetadata()
        let localBundle = buildLocalCloudBundle(base: meta.bundle, now: now)

        do {
            let fetched = try await client.fetch(using: key)
            var remoteRev = fetched.revision
            var mergedBundle = localBundle
            var shouldPush = !fetched.exists && (!localBundle.entries.isEmpty || !localBundle.computers.isEmpty)
            var changedData = false

            if fetched.exists, let plain = fetched.plaintext,
               let remoteBundle = try? JSONDecoder().decode(CloudWorkspaceBundle.self, from: plain) {
                let merged = CloudWorkspaceSync.merge(local: localBundle, remote: remoteBundle, now: now)
                mergedBundle = merged.bundle
                if merged.changedLocally {
                    applyCloudBundleLocally(merged.bundle)
                    changedData = true
                }
                shouldPush = merged.needsPush
            }

            if shouldPush {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                var attempt = 0
                while attempt < 3 {
                    attempt += 1
                    mergedBundle.updatedAt = cloudNowMs()
                    mergedBundle.updatedBy = deviceId
                    let data = try encoder.encode(mergedBundle)
                    let outcome = try await client.push(plaintext: data, baseRevision: remoteRev, using: key)
                    switch outcome {
                    case .saved(let nextRev, _):
                        remoteRev = nextRev
                        changedData = true
                        attempt = 3
                    case .conflict(let serverRev, let serverPlain, _):
                        remoteRev = serverRev
                        if let serverPlain,
                           let serverBundle = try? JSONDecoder().decode(CloudWorkspaceBundle.self, from: serverPlain) {
                            let resolved = CloudWorkspaceSync.merge(local: mergedBundle, remote: serverBundle, now: cloudNowMs())
                            mergedBundle = resolved.bundle
                            if resolved.changedLocally {
                                applyCloudBundleLocally(mergedBundle)
                                changedData = true
                            }
                            if !resolved.needsPush {
                                attempt = 3
                            }
                        }
                    }
                }
            }

            let redacted = mergedBundle.redactingSecrets()
            let countsChanged = cloudSyncedWorkspaceCount != mergedBundle.entries.count
                || cloudSyncedComputerCount != mergedBundle.computers.count
            let revChanged = remoteRev != meta.revision

            if !silent || changedData || revChanged || countsChanged || cloudSyncStatus == .idle {
                let syncedAt = Date()
                let nextMeta = WorkspaceStore.CloudVaultMetadata(
                    revision: remoteRev,
                    lastSyncedAt: syncedAt,
                    bundle: redacted
                )
                try? workspaces.saveCloudMetadata(nextMeta)
                cloudSyncedWorkspaceCount = mergedBundle.entries.count
                cloudSyncedComputerCount = mergedBundle.computers.count
                cloudSyncStatus = .synced(revision: remoteRev, at: syncedAt)
            }
        } catch let err as VaultSyncClient.VaultError {
            if !silent || cloudSyncStatus == .idle {
                cloudSyncStatus = .error(Self.cloudErrorMessage(err))
            }
        } catch {
            if !silent || cloudSyncStatus == .idle {
                cloudSyncStatus = .error(String(describing: error))
            }
        }
    }

    private func buildLocalCloudBundle(base: CloudWorkspaceBundle, now: Int64) -> CloudWorkspaceBundle {
        let localIDToKey = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0.apiKeyHead) })
        var entries = base.entries
        var computers = base.computers
        var computerTombstones = base.computerTombstones

        for profile in profiles {
            // Export computer profile (only once paired/redeemed so temporary 2-char one-time tails are never uploaded).
            if profile.pendingTempKey == nil {
                let tail = (try? secrets.get(profile.secretAccount)).flatMap { $0.isEmpty ? nil : $0 }
                let addedSec = Int64(profile.addedAt.timeIntervalSince1970.rounded(.down))
                let nameSec = Int64((profile.nameUpdatedAt ?? profile.addedAt).timeIntervalSince1970.rounded(.down))
                let addedMs = addedSec * 1000
                let nameMs = nameSec * 1000
                let baseUpdated = computers[profile.apiKeyHead]?.updatedAt ?? 0
                let updatedMs = max(baseUpdated, max(addedMs, nameMs))
                if let delTs = computerTombstones[profile.apiKeyHead], updatedMs > delTs {
                    computerTombstones.removeValue(forKey: profile.apiKeyHead)
                }
                computers[profile.apiKeyHead] = CloudComputerRecord(
                    apiKeyHead: profile.apiKeyHead,
                    name: profile.name,
                    nameUpdatedAt: nameMs,
                    serverURL: profile.serverURL.absoluteString,
                    hostX25519: profile.hostX25519,
                    hostEd25519: profile.hostEd25519,
                    backendURL: profile.backendURL?.absoluteString,
                    apiKeyTail: tail,
                    updatedAt: updatedMs
                )
            }

            let liveModel = (workspace?.computer == profile.id) ? workspace : nil
            let ws: Workspace
            let state: WorkspaceSyncState
            if let liveModel {
                ws = liveModel.workspace
                state = liveModel.syncState
            } else if let saved = workspaces.load(for: profile.id) {
                ws = saved
                state = workspaces.loadSyncState(for: profile.id)
            } else {
                continue
            }
            let entry = CloudWorkspaceSync.exportEntry(
                workspace: ws,
                state: state,
                localIDToComputerKey: localIDToKey,
                now: now
            )
            // Preserve any unmapped secondary blocks already in `base` for computers not paired on this device.
            if let prev = entries[profile.apiKeyHead] {
                let pairedKeys = Set(profiles.map(\.apiKeyHead))
                let unmappedPrevBlocks = prev.workspace.blocks.filter { block in
                    guard block.computerID != nil else { return false }
                    let keyStr = block.id.uuidString.lowercased()
                    guard let ckey = prev.secondaryComputerKeys[keyStr] else { return false }
                    return !pairedKeys.contains(ckey) && entry.tombstones[keyStr] == nil
                }
                if !unmappedPrevBlocks.isEmpty {
                    var combined = entry
                    for b in unmappedPrevBlocks {
                        let kStr = b.id.uuidString.lowercased()
                        var w = combined.workspace
                        _ = w.add(b.kind, on: b.computerID, id: b.id)
                        combined.workspace = w
                        if let sec = prev.secondaryComputerKeys[kStr] { combined.secondaryComputerKeys[kStr] = sec }
                        if let ts = prev.blockTimestamps[kStr] { combined.blockTimestamps[kStr] = ts }
                    }
                    entries[profile.apiKeyHead] = combined
                } else {
                    entries[profile.apiKeyHead] = entry
                }
            } else {
                entries[profile.apiKeyHead] = entry
            }
        }
        return CloudWorkspaceBundle(
            schemaVersion: CloudWorkspaceBundle.currentSchemaVersion,
            updatedAt: now,
            updatedBy: deviceId,
            entries: entries,
            computers: computers,
            computerTombstones: computerTombstones
        )
    }

    private func applyCloudBundleLocally(_ bundle: CloudWorkspaceBundle) {
        // 1. Reconcile synced computers (imports new computers with Keychain tail, applies newer renames, honors deletions).
        var profilesChanged = false
        for existing in Array(profiles) {
            if let delTs = bundle.computerTombstones[existing.apiKeyHead] {
                let localTouch = Int64((existing.nameUpdatedAt ?? existing.addedAt).timeIntervalSince1970 * 1000)
                if delTs >= localTouch {
                    deleteLocally(existing)
                    profilesChanged = true
                }
            }
        }

        let sortedRemote = bundle.computers.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
            return lhs.apiKeyHead < rhs.apiKeyHead
        }
        for rec in sortedRemote {
            if let idx = profiles.firstIndex(where: { $0.apiKeyHead == rec.apiKeyHead }) {
                let localNameMs = Int64((profiles[idx].nameUpdatedAt ?? profiles[idx].addedAt).timeIntervalSince1970.rounded(.down)) * 1000
                if rec.nameUpdatedAt > localNameMs && !rec.name.isEmpty && profiles[idx].name != rec.name {
                    profiles[idx].name = rec.name
                    profiles[idx].nameUpdatedAt = Date(timeIntervalSince1970: TimeInterval(rec.nameUpdatedAt / 1000))
                    sessions[profiles[idx].id]?.renameProfile(to: rec.name)
                    profilesChanged = true
                }
            } else if let serverURL = URL(string: rec.serverURL),
                      let tail = rec.apiKeyTail, !tail.isEmpty {
                let added = Date(timeIntervalSince1970: TimeInterval(rec.updatedAt / 1000))
                let namedAt = Date(timeIntervalSince1970: TimeInterval(rec.nameUpdatedAt / 1000))
                let imported = HostProfile(
                    id: UUID(),
                    name: rec.name.isEmpty ? (serverURL.host ?? rec.apiKeyHead) : rec.name,
                    serverURL: serverURL,
                    apiKeyHead: rec.apiKeyHead,
                    hostX25519: rec.hostX25519,
                    addedAt: added,
                    backendURL: rec.backendURL.flatMap(URL.init(string:)),
                    hostEd25519: rec.hostEd25519,
                    pendingTempKey: nil,
                    nameUpdatedAt: namedAt
                )
                if (try? secrets.set(tail, for: imported.secretAccount)) != nil {
                    profiles.append(imported)
                    profilesChanged = true
                }
            }
        }
        if profilesChanged {
            persist()
        }

        // 2. Project workspace entries onto all local profiles (including freshly imported computers).
        let keyToLocalID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.apiKeyHead, $0.id) })
        for profile in profiles {
            guard let entry = bundle.entries[profile.apiKeyHead] else { continue }
            let imported = CloudWorkspaceSync.importEntry(entry, computerKeyToLocalID: keyToLocalID)
            if let liveModel = workspace, liveModel.computer == profile.id {
                liveModel.applyCloudWorkspace(imported.workspace, state: imported.state)
            } else {
                let existingState = workspaces.loadSyncState(for: profile.id)
                var nextState = imported.state
                nextState.revision = existingState.revision
                try? workspaces.save(imported.workspace, for: profile.id)
                try? workspaces.saveSyncState(nextState, for: profile.id)
            }
        }
    }

    private static func cloudErrorMessage(_ error: VaultSyncClient.VaultError) -> String {
        switch error {
        case .unauthorized: return String(appLocalized: "Sync key rejected by server")
        case .payloadTooLarge: return String(appLocalized: "Workspace data exceeds sync limit")
        case .rateLimited: return String(appLocalized: "Too many sync requests, retrying shortly")
        case .decryptFailed: return String(appLocalized: "Could not decrypt cloud data with this key")
        case .unreachable: return String(appLocalized: "Cloud sync server unreachable")
        case .badReply(let detail): return detail
        }
    }

    /// A session changed its own profile (a first pairing completed).
    private func replace(_ profile: HostProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        persist()
        scheduleCloudPush()
    }

    private func persist() {
        do { try store.save(.init(deviceId: deviceId, profiles: profiles)) }
        catch { storageProblem = String(describing: error) }
    }

    private static func currentIOSDeviceName() -> String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return "iPhone"
        #endif
    }
}

private final class SecretStoreAuthAdapter: AuthSecretStorage {
    private let secrets: SecretStore
    init(secrets: SecretStore) { self.secrets = secrets }
    func get(_ account: String) throws -> String? { try secrets.get(account) }
    func set(_ value: String, for account: String) throws { try secrets.set(value, for: account) }
    func remove(_ account: String) throws { try secrets.remove(account) }
}

/// Saving a freshly paired computer failed on this device (not a problem with the code or the computer).
enum PairingStorageError: Error { case keychain }
