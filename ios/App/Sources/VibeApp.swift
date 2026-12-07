import SwiftUI
import UIKit

@main
struct VibeApp: App {
    @State private var model = AppModel.live()
    @State private var duoPosture = DuoPostureManager.shared
    @Environment(\.scenePhase) private var scenePhase

    init() { AppLanguage.handToPackages() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(duoPosture)
                .onOpenURL { url in
                    Task { await model.handleIncomingURL(url) }
                }
        }
        // Phones suspend network connections in the background: flush snapshots when leaving and catch up on return.
        .onChange(of: scenePhase) { _, phase in
            AgentNotificationManager.shared.isAppActive = (phase == .active)
            if phase == .active {
                Task {
                    await AgentNotificationManager.shared.refreshAuthorizationStatus()
                    await model.checkPendingOAuthOnForeground()
                    await model.resumeAllSessionsIfNeeded()
                }
            } else {
                model.flushAllSnapshots()
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(DuoPostureManager.self) private var duoPosture
    @Environment(\.colorScheme) private var systemColorScheme
    private var settings: TerminalSettings { TerminalSettings.shared }

    var body: some View {
        let appTheme = settings.appTheme
        let showingCanvas = app.showCanvas && app.session != nil && app.workspace != nil
        let activeSession = app.session
        let activeWorkspace = app.workspace
        let scheme: ColorScheme = appTheme.isLight ? .light : .dark

        ZStack {
            if app.shouldShowWelcomeAuth {
                IOSWelcomeAuthView(mode: .initialLanding)
                    .environment(app)
                    .environment(duoPosture)
                    .transition(.opacity)
            } else {
                WarmRootContainer(
                    showSecondary: showingCanvas,
                    secondaryKey: activeSession?.profile.id,
                    primary: HomeHubView()
                        .environment(app)
                        .environment(duoPosture)
                        .tint(appTheme.swiftUIAccent)
                        .environment(\.colorScheme, scheme)
                        .appLanguage(),
                    secondary: Group {
                        if let session = activeSession, let workspace = activeWorkspace {
                            SessionView(session: session, workspace: workspace, isCanvasVisible: showingCanvas)
                        } else {
                            Color.clear
                        }
                    }
                    .environment(app)
                    .environment(duoPosture)
                    .tint(appTheme.swiftUIAccent)
                    .environment(\.colorScheme, scheme)
                    .appLanguage()
                )
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.24), value: app.shouldShowWelcomeAuth)
        .background(KeyboardTapDismissInstaller().frame(width: 0, height: 0))
        .background(DuoHingeObserverView(posture: duoPosture).frame(width: 0, height: 0))
        .background(appTheme.swiftUIBackground.ignoresSafeArea())
        .tint(appTheme.swiftUIAccent)
        .environment(\.colorScheme, scheme)
        .appLanguage()
        .preferredColorScheme(settings.appearanceMode == .system ? nil : scheme)
        .onAppear {
            syncSystemAppearance(fallback: systemColorScheme)
            AgentNotificationManager.shared.installDelegate()
            app.bindNotificationRouter()
        }
        .onChange(of: systemColorScheme) { _, now in syncSystemAppearance(fallback: now) }
        .onChange(of: settings.appearanceMode) { _, _ in syncSystemAppearance(fallback: systemColorScheme) }
        .alert("Could not save", isPresented: Binding(get: { app.storageProblem != nil }, set: { if !$0 { app.storageProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.storageProblem ?? "")
        }
    }

    private func syncSystemAppearance(fallback scheme: ColorScheme) {
        if settings.appearanceMode == .system {
            let screenStyle = UIScreen.main.traitCollection.userInterfaceStyle
            if screenStyle != .unspecified {
                settings.systemIsLight = (screenStyle == .light)
            } else {
                settings.systemIsLight = (scheme == .light)
            }
        } else {
            let screenStyle = UIScreen.main.traitCollection.userInterfaceStyle
            if screenStyle != .unspecified {
                settings.systemIsLight = (screenStyle == .light)
            }
        }
    }
}

/// Hosts `HomeHubView` and `SessionView` as two independent, permanently warm child `UIHostingController`s switched
/// with native `UIView.isHidden` (same architecture as `UITabBarController`). Switching Workspaces <-> Canvas is
/// instantaneous (0ms, zero terminal re-join or reconnect flash) while keeping each screen's UIKit presentation
/// hierarchy (`Menu`, sheets, alerts, status bar, accessibility) cleanly isolated.
private struct WarmRootContainer<Primary: View, Secondary: View>: UIViewControllerRepresentable {
    let showSecondary: Bool
    let secondaryKey: UUID?
    let primary: Primary
    let secondary: Secondary

    func makeUIViewController(context: Context) -> WarmRootViewController<Primary, Secondary> {
        WarmRootViewController(primary: primary, secondary: secondary, secondaryKey: secondaryKey, showSecondary: showSecondary)
    }

    func updateUIViewController(_ vc: WarmRootViewController<Primary, Secondary>, context: Context) {
        vc.update(primary: primary, secondary: secondary, secondaryKey: secondaryKey, showSecondary: showSecondary)
    }
}

private final class WarmRootViewController<Primary: View, Secondary: View>: UIViewController {
    private let primaryHost: UIHostingController<Primary>
    private var secondaryHost: UIHostingController<Secondary>?
    private var mountedSecondaryKey: UUID?
    private var showingSecondary = false

    init(primary: Primary, secondary: Secondary, secondaryKey: UUID?, showSecondary: Bool) {
        self.primaryHost = UIHostingController(rootView: primary)
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = .clear
        attach(primaryHost)
        update(primary: primary, secondary: secondary, secondaryKey: secondaryKey, showSecondary: showSecondary)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private var activeChild: UIViewController {
        (showingSecondary ? secondaryHost : nil) ?? primaryHost
    }

    override var childForStatusBarHidden: UIViewController? { activeChild }
    override var childForStatusBarStyle: UIViewController? { activeChild }
    override var childForHomeIndicatorAutoHidden: UIViewController? { activeChild }
    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { activeChild }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if primaryHost.view.frame != view.bounds {
            primaryHost.view.frame = view.bounds
        }
        if let secView = secondaryHost?.view, secView.frame != view.bounds {
            secView.frame = view.bounds
        }
    }

    private func attach(_ child: UIViewController) {
        addChild(child)
        child.view.backgroundColor = .clear
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        if view.bounds.width > 0 && view.bounds.height > 0 {
            child.view.setNeedsLayout()
            child.view.layoutIfNeeded()
        }
    }

    private func detachSecondary() {
        guard let host = secondaryHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        secondaryHost = nil
        mountedSecondaryKey = nil
    }

    func update(primary: Primary, secondary: Secondary, secondaryKey: UUID?, showSecondary: Bool) {
        primaryHost.rootView = primary

        if let key = secondaryKey {
            if mountedSecondaryKey != key {
                detachSecondary()
                if showSecondary {
                    let host = UIHostingController(rootView: secondary)
                    secondaryHost = host
                    mountedSecondaryKey = key
                    attach(host)
                }
            } else if let host = secondaryHost {
                host.rootView = secondary
            } else if showSecondary {
                let host = UIHostingController(rootView: secondary)
                secondaryHost = host
                mountedSecondaryKey = key
                attach(host)
            }
        } else {
            detachSecondary()
        }

        let effectiveShowSecondary = showSecondary && secondaryHost != nil
        let changed = (effectiveShowSecondary != showingSecondary)
        showingSecondary = effectiveShowSecondary

        if primaryHost.view.isHidden != effectiveShowSecondary {
            primaryHost.view.isHidden = effectiveShowSecondary
            primaryHost.view.accessibilityElementsHidden = effectiveShowSecondary
        }
        if let secView = secondaryHost?.view {
            if secView.isHidden != !effectiveShowSecondary {
                secView.isHidden = !effectiveShowSecondary
                secView.accessibilityElementsHidden = !effectiveShowSecondary
            }
            if changed {
                view.bringSubviewToFront(effectiveShowSecondary ? secView : primaryHost.view)
            }
        }
        if changed {
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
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
        // Synchronously arm Cloud Connect loading on already-signed-in 2nd devices before the first frame renders.
        model.beginInitialCloudDiscoveryIfNeeded()
        // Kick off connection immediately at app launch only when already signed in.
        if model.canUseConnectedFeatures, let first = model.profiles.first, first.isPinned {
            model.activate(first, connect: true)
        }
        Task {
            await model.auth.bootstrap()
            model.finishInitialCloudDiscoveryIfSignedOut()
            await model.discoverAndAutoConnectCloudHosts()
        }
        return model
    }
}
