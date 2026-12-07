import AppKit
import MacCore
import SwiftUI

@main
struct NineVibeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = HostModel.shared

    init() {
        AppLanguage.handToPackages()
        Self.dropOnDiskWebCache()
    }

    /// Versions up to 2026-12-04 let the system keep the local host's answers, the connection key among them, in `Cache.db`.
    private static func dropOnDiskWebCache() {
        URLCache.shared = URLCache(memoryCapacity: 8 << 20, diskCapacity: 0)
        guard let bundleID = Bundle.main.bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let folder = caches.appendingPathComponent(bundleID, isDirectory: true)
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
                .appLanguage()
        } label: {
            menuBarLabel
        }
        .menuBarExtraStyle(.window)
    }

    @ViewBuilder
    private var menuBarLabel: some View {
        switch model.phase {
        case .running:
            if model.pending.isEmpty {
                Image("TaoMenuBarActive")
                    .renderingMode(.original)
            } else {
                Image(systemName: "exclamationmark.circle.fill")
            }
        case .starting, .checking, .stopped:
            Image("TaoMenuBarTemplate")
                .renderingMode(.template)
                .opacity(0.45)
        case .problem:
            Image(systemName: "exclamationmark.triangle")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isDuplicateInstance = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate menu bar instances if the crash-recovery watchdog and user open collide.
        if let bundleID = Bundle.main.bundleIdentifier {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != myPID }
            if let existing = others.first {
                isDuplicateInstance = true
                existing.activate()
                NSApp.terminate(nil)
                return
            }
        }
        // Prevent macOS Sudden/Automatic Termination from quietly closing our menu bar host supervisor.
        ProcessInfo.processInfo.disableAutomaticTermination("TAO keeps the local host permanently running")
        ProcessInfo.processInfo.disableSuddenTermination()
        Task { @MainActor in
            DesktopAppearancePanel.applyMode()
            HostModel.shared.begin()
            HostModel.shared.refreshShellEnvironmentCache()
            // Clicking the TAO app icon always opens the desktop Workbench window first.
            // Only explicit `--background` launches (from the LaunchAgent watchdog) stay menu-bar-only.
            let args = CommandLine.arguments
            if args.contains("--show-welcome") {
                WorkbenchModel.shared.isPreviewingWelcome = true
            }
            if args.contains("--show-pairing") {
                WorkbenchModel.shared.isPreviewingPostLoginPairing = true
            }
            if args.contains("--background") {
                NSApp.setActivationPolicy(.accessory)
            } else if args.contains("--window") {
                MainWindow.show()
            } else {
                WorkbenchWindow.show()
            }
        }
    }

    /// Opening the app again (double-click in Finder, `open`, Spotlight, the Dock icon) opens the workbench.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in WorkbenchWindow.show() }
        return true
    }

    /// Handles `ninevibe://auth/callback?...` and `ninevibe://auth/open` returned from browser OAuth tabs.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme?.lowercased() == "ninevibe" else { continue }
            Task { @MainActor in
                MacAuthCoordinator.bringAppToFront()
                if url.host?.lowercased() == "auth" && (url.path == "/callback" || url.path.isEmpty) {
                    await WorkbenchModel.shared.handleIncomingAuthCallbackURL(url)
                }
            }
        }
    }

    /// Quitting stops the host this app started (and only that one), then quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !isDuplicateInstance {
            HostModel.shared.shutdown()
        }
        return .terminateNow
    }
}

@MainActor
@Observable
final class DashboardNavigation {
    static let shared = DashboardNavigation()
    var selectedSection: DashboardSection = .overview
}

@MainActor
enum MainWindow {
    private static var window: NSWindow?

    static var isVisible: Bool { window?.isVisible ?? false }

    static func show(section: DashboardSection? = nil) {
        if let section {
            DashboardNavigation.shared.selectedSection = section
        }
        if window == nil {
            let root = DashboardWindowView(model: HostModel.shared, nav: DashboardNavigation.shared).appLanguage()
            let controller = NSHostingController(rootView: root)
            let w = NSWindow(contentViewController: controller)
            w.title = "TAO"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 860, height: 600))
            w.minSize = NSSize(width: 720, height: 500)
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
