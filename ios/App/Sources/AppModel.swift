import Foundation
import Observation
import VibeProtocol
import VibeTransport

/// App-wide state: the list of computers and the one open session.
@MainActor @Observable
final class AppModel {
    enum HomeTab: String, CaseIterable, Sendable {
        case sessions
        case desktop
        case settings
    }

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
    /// Computer currently selected in the Remote Desktop tab (`nil` follows `session` or the first saved computer).
    var desktopComputerID: UUID?
    /// True while the user is viewing the multi-block terminal/files/desktop canvas.
    var showCanvas = false
    /// Set when saving or reading local data failed; shown once.
    var storageProblem: String?

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let workspaces: WorkspaceStore
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored private let makeWire: (HostEndpoint) -> WireSocket?
    @ObservationIgnored private let timing: HostSession.Timing
    /// The backend that turns a one-time code into "where is the computer and which keys does it have".
    @ObservationIgnored let backendURL: URL
    @ObservationIgnored private let makeBackend: (URL) -> BackendClient

    static let defaultBackendURL = URL(string: "https://9vibe.cc")!

    init(store: ProfileStore, secrets: SecretStore, timing: HostSession.Timing = .init(),
         backendURL: URL = AppModel.defaultBackendURL,
         makeBackend: @escaping (URL) -> BackendClient = { BackendClient(baseURL: $0) },
         makeWire: @escaping (HostEndpoint) -> WireSocket? = { _ in nil }) {
        self.store = store
        workspaces = WorkspaceStore(beside: store)
        self.secrets = secrets
        self.makeWire = makeWire
        self.backendURL = backendURL
        self.makeBackend = makeBackend
        self.timing = timing
        let snapshot = store.load()
        profiles = snapshot.profiles
        deviceId = snapshot.deviceId
        // A new install writes its device id right away, so it stays the same even if the user adds nothing.
        if !FileManager.default.fileExists(atPath: store.url.path) { persist() }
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
        return profile
    }

    func delete(_ profile: HostProfile) {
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
        do { try secrets.remove(profile.secretAccount) } catch { storageProblem = String(describing: error) }
        workspaces.remove(for: profile.id)
        persist()
    }

    func rename(_ profile: HostProfile, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index].name = trimmed
        sessions[profile.id]?.renameProfile(to: trimmed)
        persist()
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
    func open(_ profile: HostProfile) {
        activate(profile, connect: false)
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
        workspace = WorkspaceModel(
            session: opened,
            store: workspaces,
            existingSessionForComputer: { [weak self] cid in self?.sessions[cid] },
            sessionForComputer: { [weak self] cid in self?.session(for: cid, connect: true) }
        )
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

    func openTerminal(_ terminalID: String, on profile: HostProfile) {
        if let workspace, workspace.usesComputer(profile.id) {
            _ = session(for: profile.id, connect: true)
            workspace.openTerminal(terminalID, on: profile.id)
            showCanvas = true
            return
        }
        activate(profile, connect: true)
        workspace?.openTerminal(terminalID, on: profile.id)
        showCanvas = true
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

    func openBrowser(url: String? = nil, on profile: HostProfile) {
        if let workspace, workspace.usesComputer(profile.id) {
            _ = session(for: profile.id, connect: true)
            workspace.openBrowser(url: url, on: profile.id)
            showCanvas = true
            return
        }
        activate(profile, connect: true)
        workspace?.openBrowser(url: url, on: profile.id)
        showCanvas = true
    }

    /// Leaves the canvas screen back to the Home Hub while keeping all connections and terminals alive.
    func closeCanvas() {
        showCanvas = false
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

    /// Probes & catches up every connected computer concurrently when returning from background.
    func resumeAllSessionsIfNeeded() async {
        let live = Array(sessions.values)
        await withTaskGroup(of: Void.self) { group in
            for s in live {
                group.addTask { @MainActor in
                    await s.resumeIfNeeded()
                }
            }
        }
    }

    /// A session changed its own profile (a first pairing completed).
    private func replace(_ profile: HostProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        persist()
    }

    private func persist() {
        do { try store.save(.init(deviceId: deviceId, profiles: profiles)) }
        catch { storageProblem = String(describing: error) }
    }
}

/// Saving a freshly paired computer failed on this device (not a problem with the code or the computer).
enum PairingStorageError: Error { case keychain }
