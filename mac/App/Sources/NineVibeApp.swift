import AppKit
import SwiftUI

@main
struct NineVibeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = HostModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.menuSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            HostModel.shared.begin()
            // A crowded menu bar can hide the icon (a notch Mac with many menu bar apps), so the same panel opens as a window too:
            // from the menu, from the Dock-less app being opened again, and with --window.
            if CommandLine.arguments.contains("--window") { MainWindow.show() }
        }
    }

    /// Opening the app again (double-click in Finder, `open`) while it runs shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in MainWindow.show() }
        return true
    }

    /// Quitting stops the host this app started (and only that one), then quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        HostModel.shared.shutdown()
        return .terminateNow
    }
}

@MainActor
enum MainWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: MenuContent(model: HostModel.shared)))
            w.title = "9Vibe"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
