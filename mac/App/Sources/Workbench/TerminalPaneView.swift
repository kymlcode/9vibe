import AppKit
import MacCore
import SwiftTerm
import SwiftUI
import VibeTransport
import WorkbenchCore

/// Custom `SwiftTerm.TerminalView` subclass enabling reliable `⌘C` / `⌘V` / `⌘A` (independent of
/// `MenuBarExtra` main-menu swaps), smart `Ctrl+C` selection copy (copies selected text to clipboard when
/// a selection is active; sends `\x03` SIGINT to the PTY when nothing is selected), and right-click context menu.
final class WorkbenchTerminalView: TerminalView {
    private var keyMonitor: Any?

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installKeyMonitorIfNeeded()
        } else if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let win = self.window, event.window === win, win.firstResponder === self else {
                return event
            }
            if self.handleControlCopyPasteShortcut(event) {
                return nil
            }
            return event
        }
    }

    private func copySelectedTextIfAvailable() -> Bool {
        guard let selected = getSelection(), !selected.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected, forType: .string)
        return true
    }

    private func handleControlCopyPasteShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased()
        // Smart Ctrl+C: when text is selected inside the terminal, copy to clipboard instead of sending SIGINT!
        if flags == .control, chars == "c" {
            if copySelectedTextIfAvailable() {
                selectNone()
                return true
            }
        }
        if flags == [.control, .shift], chars == "c" {
            if !copySelectedTextIfAvailable() {
                copy(self)
            }
            return true
        }
        if flags == [.control, .shift], chars == "v" {
            paste(self)
            return true
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Only while the terminal has focus; key equivalents reach every view of the window.
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        if handleControlCopyPasteShortcut(event) {
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command || flags == [.command, .shift] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                if !copySelectedTextIfAvailable() {
                    copy(self)
                }
                return true
            case "v":
                paste(self)
                return true
            case "a":
                selectAll(self)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let copyItem = NSMenuItem(title: String(appLocalized: "Copy"), action: #selector(copySelectionFromMenu(_:)), keyEquivalent: "c")
        copyItem.target = self
        copyItem.isEnabled = (getSelection()?.isEmpty == false)
        m.addItem(copyItem)

        let pasteItem = NSMenuItem(title: String(appLocalized: "Paste"), action: #selector(paste(_:)), keyEquivalent: "v")
        pasteItem.target = self
        m.addItem(pasteItem)

        m.addItem(.separator())

        let selectAllItem = NSMenuItem(title: String(appLocalized: "Select All"), action: #selector(selectAll(_:)), keyEquivalent: "a")
        selectAllItem.target = self
        m.addItem(selectAllItem)
        return m
    }

    @objc private func copySelectionFromMenu(_ sender: Any?) {
        if !copySelectedTextIfAvailable() {
            copy(self)
        }
    }
}

/// Padded AppKit container so SwiftTerm text never hugs the pane's left/right/top/bottom edges.
final class TerminalPaddedContainerView: NSView {
    let terminalView: WorkbenchTerminalView
    var contentInsets: NSEdgeInsets
    /// Called once, after the first layout inside a window: the terminal's columns and rows are then the real ones.
    var onFirstLayout: (() -> Void)?

    init(terminalView: WorkbenchTerminalView, contentInsets: NSEdgeInsets, backgroundColor: NSColor) {
        self.terminalView = terminalView
        self.contentInsets = contentInsets
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        wantsLayer = true
        layer?.backgroundColor = backgroundColor.cgColor
        addSubview(terminalView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let insetRect = NSRect(
            x: contentInsets.left,
            y: contentInsets.bottom,
            width: max(40, bounds.width - contentInsets.left - contentInsets.right),
            height: max(40, bounds.height - contentInsets.top - contentInsets.bottom)
        )
        if terminalView.frame != insetRect {
            terminalView.frame = insetRect
        }
        if window != nil, bounds.width > 1, bounds.height > 1, let first = onFirstLayout {
            onFirstLayout = nil
            DispatchQueue.main.async(execute: first)
        }
    }
}

/// The raw terminal of a session (SwiftTerm, AppKit), joined live: replay on attach, output as it comes, keystrokes and
/// resizes back to the host. The same PTY the conversation view types into.
struct TerminalPaneView: NSViewRepresentable {
    static let background = NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
    static let foreground = NSColor(calibratedWhite: 0.9, alpha: 1)

    let session: ComputerSession
    let terminalID: String
    /// Read where the pane is created, so changing it in the settings updates a terminal that is already open.
    var font = DesktopAppearancePanel.terminalFont(MacAppearance.shared.preferences)

    func makeCoordinator() -> Coordinator { Coordinator(session: session, terminalID: terminalID) }

    func makeNSView(context: Context) -> TerminalPaddedContainerView {
        let view = WorkbenchTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500),
                                         font: font)
        view.terminalDelegate = context.coordinator
        view.optionAsMetaKey = true
        view.getTerminal().changeHistorySize(50_000)
        view.nativeBackgroundColor = Self.background
        view.nativeForegroundColor = Self.foreground
        context.coordinator.view = view
        let container = TerminalPaddedContainerView(
            terminalView: view,
            contentInsets: NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16),
            backgroundColor: Self.background
        )
        // Join at the pane's real size: joining at the placeholder size resized the shell twice (to it, then back), and
        // each resize makes a shell print its prompt again, one more line every time the pane was shown.
        let coordinator = context.coordinator
        container.onFirstLayout = { coordinator.bindIfReady() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { coordinator.bindIfReady() }   // a pane never laid out
        return container
    }

    func updateNSView(_ nsView: TerminalPaddedContainerView, context: Context) {
        if nsView.terminalView.font != font { nsView.terminalView.font = font }
    }

    static func dismantleNSView(_ nsView: TerminalPaddedContainerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate {
        let session: ComputerSession
        let terminalID: String
        weak var view: TerminalView?
        private var terminal: TerminalSession?
        private var joined = false
        private var replaying = false
        private var lastSize: (Int, Int)?

        init(session: ComputerSession, terminalID: String) {
            self.session = session
            self.terminalID = terminalID
        }

        func bindIfReady() {
            guard terminal == nil, let view, let t = session.makeTerminalSession(terminalID) else { return }
            terminal = t
            t.onReset = { [weak self] in
                self?.view?.feed(text: "\u{1b}c")
            }
            t.onData = { [weak self] data in
                self?.view?.feed(byteArray: ArraySlice([UInt8](data)))
            }
            t.onReplayData = { [weak self] data in
                guard let self else { return }
                self.replaying = true
                self.view?.feed(byteArray: ArraySlice([UInt8](Self.sanitize(data))))
                self.replaying = false
            }
            t.onHistoryReplay = { [weak self] data in
                guard let self else { return }
                self.replaying = true
                self.view?.feed(text: "\u{1b}c")
                self.view?.feed(byteArray: ArraySlice([UInt8](Self.sanitize(data))))
                self.replaying = false
            }
            let term = view.getTerminal()
            let cols = max(20, term.cols), rows = max(4, term.rows)
            lastSize = (cols, rows)
            Task { [weak self] in
                let info = try? await t.join(cols: cols, rows: rows)
                guard let self else { return }
                self.joined = true
                // Automatically hydrate the full earlier scrollback on Mac desktop whenever the PTY daemon
                // holds more than the initial 256 KB join tail (so Mac TUI never silently clips at 256 KB).
                if let info, info.total > info.replaySize, t.hasMoreHistory {
                    _ = try? await t.requestOlderHistory(loadAll: true)
                }
            }
        }

        func detach() {
            terminal?.detach()
            terminal = nil
            joined = false
        }

        /// Sanitizes replayed terminal scrollback via the shared T3-Code-modeled sanitizer: strips `ESC[3J`,
        /// terminal query sequences (`DSR`/`CPR`/`DA`/`DECRQM`/`XTVERSION`/Kitty `?u`/`DCS`/`OSC 10-12`),
        /// and closes unterminated DEC 2026 synchronized-output frames.
        static func sanitize(_ data: Data) -> Data {
            TerminalReplaySanitizer.sanitize(data)
        }

        // MARK: TerminalViewDelegate

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            guard newCols >= 10, newRows >= 2 else { return }
            if let last = lastSize, last == (newCols, newRows) { return }
            lastSize = (newCols, newRows)
            if joined { try? terminal?.resize(cols: newCols, rows: newRows) }
        }

        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            guard !replaying else { return }                 // answers to queries inside old output
            try? session.sendInput(String(decoding: Data(data), as: UTF8.self), to: terminalID)
        }

        func scrolled(source: TerminalView, position: Double) {}

        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            NSWorkspace.shared.open(url)
        }

        func bell(source: TerminalView) { NSSound.beep() }
        func clipboardCopy(source: TerminalView, content: Data) {
            guard let text = String(data: content, encoding: .utf8), !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

/// The terminal under the conversation: a plain shell in the session's folder that belongs to the session (made on first
/// open, hidden from session lists, closed with the session). Draggable height and a close button live in `WorkbenchView`.
struct CompanionTerminalDrawer: View {
    let session: ComputerSession
    let parentID: String
    let onClose: () -> Void

    @State private var error: String?

    private var terminalID: String? { session.companions[parentID] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Terminal")
                    .font(.system(size: 11.5, weight: .semibold))
                if let cwd = session.summary(for: parentID)?.cwd {
                    Text((cwd as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .t3Tooltip("Hide terminal", shortcut: "⌘J")
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color(nsColor: TerminalPaneView.background))
            .foregroundStyle(Color(nsColor: TerminalPaneView.foreground))

            if let terminalID {
                TerminalPaneView(session: session, terminalID: terminalID).keepsLeftToRight()
                    .id(terminalID)
            } else if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: TerminalPaneView.background))
            } else {
                Color(nsColor: TerminalPaneView.background)
                    .overlay { TaoGeometricLoader(size: .mini) }
            }
        }
        // Asks again whenever the session's companion is gone (first open, or its shell was ended), and when the computer
        // connects (a drawer restored at launch opens before that).
        .task(id: "\(parentID)|\(terminalID ?? "-")|\(session.isConnected)") {
            guard terminalID == nil, session.isConnected else { return }
            do {
                error = nil
                _ = try await session.companionTerminal(for: parentID)
            } catch {
                self.error = WorkbenchModel.describe(error)
            }
        }
    }
}
