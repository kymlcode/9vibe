#if DEBUG
import Foundation

/// Debug builds only (compiled out of Release). Lets automated runs start the app in a known state.
///
///   VIBE_DEV_EPHEMERAL  1: start with NO computers, an in-memory secret store and a throw-away profile file.
///                       Used by the UI tests so every test begins clean and nothing touches the real Keychain.
///   VIBE_DEV_URL        http://127.0.0.1:2308        } with these two the app also adds that computer and opens it
///   VIBE_DEV_KEY        the full key (sk-…-…-…)      }
///   VIBE_DEV_HOST_KEY   the host's X25519 public key (base64, 32 bytes); omit to send the tail unsealed
///   VIBE_DEV_COMMAND    typed into the first terminal once it is joined
///   VIBE_DEV_BACKEND    the pairing backend to use instead of the production one (a stand-in on this machine, in tests)
///   VIBE_DEV_LAYOUT     desktop: also open a focused Remote desktop block (cold-start checks of the Canvas desktop)
///   VIBE_DEV_PERSIST    1: keep the computer list (and so its saved layout and caches) across launches, for real cold starts
///
/// Nothing it does outlives the process.
struct DevLaunch {
    let url: String?, key: String?, hostKey: String, command: String?, backend: URL?, layout: String?, persist: Bool, showWelcome: Bool

    init?(environment e: [String: String], arguments args: [String] = ProcessInfo.processInfo.arguments) {
        let ephemeral = e["VIBE_DEV_EPHEMERAL"] == "1"
        let welcome = e["VIBE_DEV_SHOW_WELCOME"] == "1" || args.contains("--show-welcome")
        guard ephemeral || welcome || (e["VIBE_DEV_URL"] != nil && e["VIBE_DEV_KEY"] != nil) else { return nil }
        url = e["VIBE_DEV_URL"]
        key = e["VIBE_DEV_KEY"]
        hostKey = e["VIBE_DEV_HOST_KEY"] ?? ""
        command = e["VIBE_DEV_COMMAND"]
        backend = e["VIBE_DEV_BACKEND"].flatMap { URL(string: $0) }
        layout = e["VIBE_DEV_LAYOUT"]
        persist = e["VIBE_DEV_PERSIST"] == "1"
        showWelcome = welcome
    }

    @MainActor
    func makeModel() -> AppModel {
        let name = persist ? "vibe-dev-persist.json" : "vibe-dev-\(UUID().uuidString).json"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let model = AppModel(store: ProfileStore(url: file), secrets: InMemorySecretStore(), backendURL: backend ?? AppModel.defaultBackendURL)
        model.isDevBypassAuth = !showWelcome
        guard let url, let key,
              let profile = try? model.add(HostDraft(name: "Dev host", address: url, key: key, hostKey: hostKey)) else { return model }
        model.open(profile)
        if layout == "desktop", let workspace = model.workspace, workspace.add(.desktop),
           let id = workspace.workspace.blocks.first(where: { $0.kind.isDesktop })?.id {
            workspace.update { $0.focus(id) }
        }
        if let command, let session = model.session {
            session.afterFirstJoin = { pane in pane.sendInput(Data((command + "\n").utf8)) }
        }
        return model
    }
}
#endif
