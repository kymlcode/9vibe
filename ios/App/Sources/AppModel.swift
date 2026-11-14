import Foundation
import Observation
import VibeProtocol
import VibeTransport

/// App-wide state: the list of computers and the one open session.
@MainActor @Observable
final class AppModel {
    private(set) var profiles: [HostProfile]
    private(set) var deviceId: String
    /// The computer currently open (connecting, waiting, or showing a terminal).
    var session: HostSession?
    /// Set when saving or reading local data failed; shown once.
    var storageProblem: String?

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored private let makeWire: (HostEndpoint) -> WireSocket?
    @ObservationIgnored private let timing: HostSession.Timing

    init(store: ProfileStore, secrets: SecretStore, timing: HostSession.Timing = .init(),
         makeWire: @escaping (HostEndpoint) -> WireSocket? = { _ in nil }) {
        self.store = store
        self.secrets = secrets
        self.makeWire = makeWire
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

    func delete(_ profile: HostProfile) {
        if session?.profile.id == profile.id { closeSession() }
        do { try secrets.remove(profile.secretAccount) } catch { storageProblem = String(describing: error) }
        profiles.removeAll { $0.id == profile.id }
        persist()
    }

    // MARK: session

    func open(_ profile: HostProfile) {
        session?.disconnect()
        session = HostSession(profile: profile, deviceId: deviceId, secrets: secrets, makeWire: makeWire, timing: timing)
    }

    func closeSession() {
        session?.disconnect()
        session = nil
    }

    private func persist() {
        do { try store.save(.init(deviceId: deviceId, profiles: profiles)) }
        catch { storageProblem = String(describing: error) }
    }
}
