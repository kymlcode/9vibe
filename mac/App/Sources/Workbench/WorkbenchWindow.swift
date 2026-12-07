import AppKit
import MacCore
import SwiftUI
import WorkbenchCore

/// Subclass of `NSWindow` adding deterministic double-click titlebar maximize/restore (fill screen visibleFrame
/// ↔ restore previous windowed frame), matching standard macOS / T3 Code desktop titlebar behavior even with a
/// transparent hidden titlebar (`titleVisibility = .hidden`, `toolbar = nil`).
final class WorkbenchNSWindow: NSWindow {
    private var savedWindowedFrame: NSRect?

    private var isEffectivelyMaximized: Bool {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return false }
        return abs(frame.minX - visible.minX) <= 2
            && abs(frame.minY - visible.minY) <= 2
            && abs(frame.width - visible.width) <= 2
            && abs(frame.height - visible.height) <= 2
    }

    func toggleMaximize() {
        // If in native macOS full-screen Space, exit full-screen instead of manipulating frame.
        if styleMask.contains(.fullScreen) {
            toggleFullScreen(nil)
            return
        }
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }

        if isEffectivelyMaximized {
            let target: NSRect
            if let saved = savedWindowedFrame,
               saved.width >= minSize.width,
               saved.height >= minSize.height {
                target = saved
            } else {
                let w = min(1360, visible.width * 0.85)
                let h = min(860, visible.height * 0.85)
                target = NSRect(
                    x: round(visible.midX - w / 2),
                    y: round(visible.midY - h / 2),
                    width: round(w),
                    height: round(h)
                )
            }
            savedWindowedFrame = nil
            setFrame(target, display: true, animate: true)
        } else {
            savedWindowedFrame = frame
            setFrame(visible, display: true, animate: true)
        }
    }

    override func zoom(_ sender: Any?) {
        toggleMaximize()
    }
}

/// The workbench window: opened from the menu bar, by opening the app again, or with `--workbench`. While it is open the
/// app shows a Dock icon (badged with the sessions that need you) and a normal menu bar; closed, it goes back to being a
/// menu bar app.
@MainActor
enum WorkbenchWindow {
    private static var window: WorkbenchNSWindow?
    private static let delegate = WindowDelegate()

    static var isKey: Bool { (window?.isKeyWindow ?? false) && NSApp.isActive }
    static var isVisible: Bool { window?.isVisible ?? false }

    static func show() {
        WorkbenchModel.shared.start()
        if window == nil {
            let root = WorkbenchView(model: WorkbenchModel.shared, host: HostModel.shared).appLanguage()
            let controller = NSHostingController(rootView: root)
            let w = WorkbenchNSWindow(contentViewController: controller)
            // Configure full-size content mask BEFORE hiding the title so macOS 26 never re-creates a visible
            // titlebar text label ("TAO") overlapping the sidebar header or blocking the collapsed expand button.
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.title = ""
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.titlebarSeparatorStyle = .none
            w.toolbar = nil
            w.isMovableByWindowBackground = false
            w.setContentSize(NSSize(width: 1360, height: 860))
            w.minSize = NSSize(width: 980, height: 600)
            w.isReleasedWhenClosed = false
            w.delegate = delegate
            w.center()
            w.setFrameAutosaveName("9VibeWorkbench")
            window = w
        }
        AppMenu.ensureInstalled()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        WorkbenchModel.shared.updateDockBadge()
    }

    private final class WindowDelegate: NSObject, NSWindowDelegate {
        func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
            (window.screen ?? NSScreen.main)?.visibleFrame ?? newFrame
        }

        func windowWillClose(_ notification: Notification) {
            // Keep the Dock icon and menu bar active so clicking the TAO icon always reopens the desktop app.
        }

        func windowDidBecomeKey(_ notification: Notification) {
            Task { @MainActor in
                AppMenu.ensureInstalled()
                let model = WorkbenchModel.shared
                if let sel = model.selection {
                    model.session(for: sel.computerID)?.markSeen(sel.terminalID)
                    WorkbenchNotifications.shared.clearDelivered(computerID: sel.computerID, terminalID: sel.terminalID)
                }
                model.updateDockBadge()
            }
        }
    }
}

/// A real menu bar while the workbench is open: SwiftUI's MenuBarExtra app lifecycle can replace `NSApp.mainMenu`
/// after launch, so `ensureInstalled()` verifies the Edit menu is actually present before returning.
@MainActor
enum AppMenu {
    private static var menu: NSMenu?

    static func installIfNeeded() { ensureInstalled() }

    static func ensureInstalled() {
        installEditKeys()
        observeLanguage()
        if let existing = menu, NSApp.mainMenu === existing { return }
        let main = menu ?? buildMenu()
        menu = main
        NSApp.mainMenu = main
    }

    private static var editKeys: Any?
    private static var languageObserver: Any?

    /// The menu's titles are made once, so a language picked in the settings builds it again (and puts it back if it is up).
    private static func observeLanguage() {
        guard languageObserver == nil else { return }
        languageObserver = NotificationCenter.default.addObserver(forName: AppLanguage.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let wasUp = menu != nil && NSApp.mainMenu === menu
                menu = nil
                if wasUp { ensureInstalled() }
            }
        }
    }

    /// ⌘X ⌘C ⌘V ⌘A ⌘Z ⇧⌘Z for every focused text field and text view of the app. They are meant to come from the Edit menu,
    /// but SwiftUI's menu bar app can take that menu away again (above it is only put back when a window becomes key), and
    /// then a plain field such as the browser's address bar could type but not paste. Only a text view that has focus (a
    /// field's editor is one) gets them, and not while an input method is composing; the remote screen, the terminal and
    /// web pages keep their own keys.
    static func installEditKeys() {
        guard editKeys == nil else { return }
        editKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handleEditKey(event) ? nil : event }
        }
    }

    static func handleEditKey(_ event: NSEvent) -> Bool {
        guard let text = event.window?.firstResponder as? NSTextView, !text.hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (flags, editLetter(event)) {
        case (.command, "x"): return send(#selector(NSText.cut(_:)), to: text)
        case (.command, "c"): return send(#selector(NSText.copy(_:)), to: text)
        case (.command, "v"): return send(#selector(NSText.paste(_:)), to: text)
        case (.command, "a"): return send(#selector(NSText.selectAll(_:)), to: text)
        case (.command, "z"):
            guard let undo = text.undoManager, undo.canUndo else { return false }
            undo.undo()
            return true
        case ([.command, .shift], "z"):
            guard let undo = text.undoManager, undo.canRedo else { return false }
            undo.redo()
            return true
        default: return false
        }
    }

    /// Only what the Edit menu would allow: Copy and Cut with nothing selected would empty the clipboard, Cut and Paste in a
    /// read-only message would copy or do nothing. Otherwise the key goes on to the view's own handling.
    private static func send(_ action: Selector, to text: NSTextView) -> Bool {
        guard text.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")) else { return false }
        return text.tryToPerform(action, with: nil)
    }

    /// The letter of the key, read as on a Latin layout when the active one types other letters (Russian, Greek), as the
    /// menu does for its shortcuts.
    private static func editLetter(_ event: NSEvent) -> String? {
        if let typed = event.charactersIgnoringModifiers?.lowercased(), typed.count == 1, typed.unicodeScalars.allSatisfy(\.isASCII) {
            return typed
        }
        return [7: "x", 8: "c", 9: "v", 0: "a", 6: "z"][event.keyCode]
    }

    private static func buildMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem(title: "TAO", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "TAO")
        appMenu.addItem(withTitle: String(appLocalized: "About TAO"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let dashboard = NSMenuItem(title: String(appLocalized: "Host Dashboard…"), action: #selector(MenuTarget.openDashboard), keyEquivalent: ",")
        dashboard.target = MenuTarget.shared
        appMenu.addItem(dashboard)
        let appearance = NSMenuItem(title: String(appLocalized: "Appearance…"), action: #selector(MenuTarget.appearance), keyEquivalent: "a")
        appearance.target = MenuTarget.shared
        appearance.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(appearance)
        let cycle = NSMenuItem(title: String(appLocalized: "Change appearance"), action: #selector(MenuTarget.cycleAppearance), keyEquivalent: "a")
        cycle.target = MenuTarget.shared
        cycle.keyEquivalentModifierMask = [.command, .option, .shift]
        appMenu.addItem(cycle)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(appLocalized: "Hide TAO"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(appLocalized: "Quit TAO"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: String(appLocalized: "Edit"))
        edit.addItem(withTitle: String(appLocalized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: String(appLocalized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: String(appLocalized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(appLocalized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(appLocalized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(appLocalized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: String(appLocalized: "Window"))
        windowMenu.addItem(withTitle: String(appLocalized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: String(appLocalized: "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: String(appLocalized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        return main
    }

    @MainActor
    final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @objc func openDashboard() { MainWindow.show() }
        @objc func appearance() { MainWindow.show(section: .appearance) }
        @objc func cycleAppearance() {
            let settings = MacAppearance.shared
            switch settings.preferences.mode {
            case .system: settings.preferences.mode = .light
            case .light: settings.preferences.mode = .dark
            case .dark: settings.preferences.mode = .system
            }
            DesktopAppearancePanel.applyMode()
        }
    }
}
