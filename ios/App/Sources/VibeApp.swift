import SwiftUI

@main
struct VibeApp: App {
    @State private var model = AppModel.live()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
        // Phones suspend network connections in the background: on return, check every live link and patch up missed output.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.resumeAllSessionsIfNeeded() } }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var systemColorScheme
    private var settings: TerminalSettings { TerminalSettings.shared }

    var body: some View {
        let appTheme = settings.appTheme
        NavigationStack {
            HomeHubView()
                .navigationDestination(isPresented: Binding(
                    get: { app.showCanvas && app.session != nil },
                    set: { if !$0 { app.closeCanvas() } }
                )) {
                    if let session = app.session, let workspace = app.workspace {
                        SessionView(session: session, workspace: workspace)
                            .id(session.profile.id)
                    }
                }
        }
        .tint(appTheme.swiftUIAccent)
        .environment(\.colorScheme, appTheme.isLight ? .light : .dark)
        .preferredColorScheme(settings.appearanceMode == .system ? nil : (appTheme.isLight ? .light : .dark))
        .onAppear { settings.systemIsLight = (systemColorScheme == .light) }
        .onChange(of: systemColorScheme) { _, now in settings.systemIsLight = (now == .light) }
        .alert("Could not save", isPresented: Binding(get: { app.storageProblem != nil }, set: { if !$0 { app.storageProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.storageProblem ?? "")
        }
    }
}

extension AppModel {
    /// The real app: profiles in Application Support, secrets in the Keychain. Debug builds can instead be started
    /// pointed at a host by environment variables (see DevLaunch.swift); that path is compiled out of release builds.
    static func live() -> AppModel {
        #if DEBUG
        if let dev = DevLaunch(environment: ProcessInfo.processInfo.environment) { return dev.makeModel() }
        #endif
        let model = AppModel(store: ProfileStore(url: ProfileStore.defaultURL), secrets: KeychainSecretStore())
        // Kick off connection immediately at app launch (before the first SwiftUI frame settles) for fastest cold start.
        if let first = model.profiles.first, first.isPinned {
            model.activate(first, connect: true)
        }
        return model
    }
}
