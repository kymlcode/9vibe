import Foundation
import Observation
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

    enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
        case themes, font, sync, computers, about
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
    /// Active subsection inside the Settings tab (so QR auto-routing or empty-state shortcuts can jump straight to Cloud Sync).
    var settingsSection: SettingsSection = .themes
    /// Computer currently selected in the Remote Desktop tab (`nil` follows `session` or the first saved computer).
    var desktopComputerID: UUID?
    /// True while the user is viewing the multi-block terminal/files/desktop canvas.
    var showCanvas = false
    /// Set when saving or reading local data failed; shown once.
    var storageProblem: String?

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
            name: !trimmed.isEmpty ? trimmed : (reuse?.name ?? String(localized: "My computer")),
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

    private func applyFolderScopeIfNeeded(
        on workspace: WorkspaceModel,
        session hostSession: HostSession,
        terminalID: String,
        explicitFolderID: String??
    ) {
        if let explicit = explicitFolderID {
            if !hostSession.workspaces.isEmpty || explicit != nil {
                workspace.setFolderScope(.folder(id: explicit), preservingFocusOn: terminalID)
            }
            return
        }
        if !hostSession.workspaces.isEmpty {
            let inferred = hostSession.summary(for: terminalID)?.workspaceId
            workspace.setFolderScope(.folder(id: inferred), preservingFocusOn: terminalID)
        }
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
        let pinned = profiles.filter(\.isPinned)
        guard let first = pinned.first else { return }
        if session == nil {
            activate(first, connect: true)
        }
        for profile in pinned {
            _ = session(for: profile.id, connect: true)
        }
    }

    /// Probes & catches up every connected computer concurrently when returning from background.
    func resumeAllSessionsIfNeeded() async {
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
        showCanvas = false
        activeTab = .settings
        settingsSection = .sync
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
        case .unauthorized: return String(localized: "Sync key rejected by server")
        case .payloadTooLarge: return String(localized: "Workspace data exceeds sync limit")
        case .rateLimited: return String(localized: "Too many sync requests, retrying shortly")
        case .decryptFailed: return String(localized: "Could not decrypt cloud data with this key")
        case .unreachable: return String(localized: "Cloud sync server unreachable")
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
}

/// Saving a freshly paired computer failed on this device (not a problem with the code or the computer).
enum PairingStorageError: Error { case keychain }
