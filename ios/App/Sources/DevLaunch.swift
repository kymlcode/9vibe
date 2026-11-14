#if DEBUG
import Foundation

/// Debug builds only (compiled out of Release): start the app already pointed at a host and, optionally, type one
/// command, so the whole path can be exercised without tapping through the forms.
///
///   VIBE_DEV_URL       http://127.0.0.1:2308
///   VIBE_DEV_KEY       the full key (sk-…-…-…)
///   VIBE_DEV_HOST_KEY  the host's X25519 public key (base64, 32 bytes); omit to send the tail unsealed
///   VIBE_DEV_COMMAND   typed into the first terminal once it is joined
///
/// Uses an in-memory secret store and a throw-away profile file: nothing it does outlives the process.
struct DevLaunch {
    let url: String, key: String, hostKey: String, command: String?

    init?(environment e: [String: String]) {
        guard let url = e["VIBE_DEV_URL"], let key = e["VIBE_DEV_KEY"] else { return nil }
        self.url = url
        self.key = key
        hostKey = e["VIBE_DEV_HOST_KEY"] ?? ""
        command = e["VIBE_DEV_COMMAND"]
    }

    @MainActor
    func makeModel() -> AppModel {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vibe-dev-\(UUID().uuidString).json")
        let model = AppModel(store: ProfileStore(url: file), secrets: InMemorySecretStore())
        guard let profile = try? model.add(HostDraft(name: "Dev host", address: url, key: key, hostKey: hostKey)) else { return model }
        model.open(profile)
        if let command, let session = model.session {
            session.afterFirstJoin = { [weak session] in session?.sendInput(Data((command + "\n").utf8)) }
        }
        return model
    }
}
#endif
