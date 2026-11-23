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
    /// The computer currently open (connecting, waiting, or showing its workspace).
    var session: HostSession?
    /// The open computer's blocks and their layout.
    private(set) var workspace: WorkspaceModel?
    /// Active tab on the Home Hub (defaults to the Sessions/Workspaces overview).
    var activeTab: HomeTab = .sessions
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
        if session?.profile.id == profile.id { closeSession() }
        do { try secrets.remove(profile.secretAccount) } catch { storageProblem = String(describing: error) }
        workspaces.remove(for: profile.id)
        profiles.removeAll { $0.id == profile.id }
        persist()
    }

    func rename(_ profile: HostProfile, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index].name = trimmed
        if session?.profile.id == profile.id { session?.renameProfile(to: trimmed) }
        persist()
    }

    // MARK: session

    /// Connects to a computer and opens its multi-block canvas immediately (also used by DevLaunch and tests).
    func open(_ profile: HostProfile) {
        activate(profile, connect: false)
        showCanvas = true
    }

    /// Makes a computer the active session without forcing navigation away from the Home Hub.
    func activate(_ profile: HostProfile, connect: Bool = false) {
        if session?.profile.id == profile.id {
            if connect, let existing = session {
                switch existing.phase {
                case .idle, .failed: Task { await existing.connect() }
                default: break
                }
            }
            return
        }
        session?.disconnect()
        let opened = HostSession(profile: profile, deviceId: deviceId, secrets: secrets, makeWire: makeWire,
                                 makeBackend: makeBackend, timing: timing)
        opened.onProfileChanged = { [weak self] updated in self?.replace(updated) }
        // Before the first connect, so the connect already gives each terminal block its terminal.
        workspace = WorkspaceModel(session: opened, store: workspaces)
        session = opened
        if connect { Task { await opened.connect() } }
    }

    func openTerminal(_ terminalID: String, on profile: HostProfile) {
        activate(profile, connect: true)
        workspace?.openTerminal(terminalID)
        showCanvas = true
    }

    func addTerminalToCanvas(_ terminalID: String, on profile: HostProfile) {
        activate(profile, connect: true)
        workspace?.addTerminal(terminalID)
        showCanvas = true
    }

    func openFiles(path: String?, on profile: HostProfile) {
        activate(profile, connect: true)
        workspace?.openFiles(path: path)
        showCanvas = true
    }

    func openBrowser(url: String? = nil, on profile: HostProfile) {
        activate(profile, connect: true)
        workspace?.openBrowser(url: url)
        showCanvas = true
    }

    /// Leaves the canvas screen back to the Home Hub while keeping the connection and terminals alive.
    func closeCanvas() {
        showCanvas = false
    }

    func closeSession() {
        session?.disconnect()
        session = nil
        workspace = nil
        showCanvas = false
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
