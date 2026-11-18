import SwiftTerm
import SwiftUI
import UIKit

/// SwiftTerm's view, plus one thing it does not give us: a callback when the grid size is known or changes. The
/// size must be told to the host on join, and `layoutSubviews` is where SwiftTerm recomputes it (synchronously).
final class HostTerminalView: TerminalView {
    var onLayout: ((_ cols: Int, _ rows: Int) -> Void)?
    private var reported: (cols: Int, rows: Int)?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40, bounds.height > 40 else { return }      // not laid out yet
        let terminal = getTerminal()
        if let reported, reported.cols == terminal.cols, reported.rows == terminal.rows { return }
        reported = (terminal.cols, terminal.rows)
        onLayout?(terminal.cols, terminal.rows)
    }
}

/// The terminal on screen. SwiftTerm brings its own accessory row (Esc, Ctrl, Tab, arrows, F-keys) above the keyboard.
struct TerminalHost: UIViewRepresentable {
    let session: HostSession

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeUIView(context: Context) -> HostTerminalView {
        let view = HostTerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular))
        let coordinator = context.coordinator
        coordinator.view = view
        view.terminalDelegate = coordinator
        view.onLayout = { [weak coordinator] cols, rows in coordinator?.laidOut(cols: cols, rows: rows) }
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        view.keyboardAppearance = .dark
        view.accessibilityIdentifier = "terminal"
        #if DEBUG
        // Automated runs only (VIBE_DEV_EPHEMERAL, see DevLaunch): the blinking caret is a never-ending animation, and
        // XCUITest waits for the app to be idle after every key, so typing took 4.65 s per key (measured: 26 keys in
        // 120.8 s; 0.7 s with a steady caret). People are not affected, only the test harness, so the product keeps
        // the normal blinking caret and just the test runs get a steady one.
        if ProcessInfo.processInfo.environment["VIBE_DEV_EPHEMERAL"] == "1" {
            view.getTerminal().setCursorStyle(.steadyBlock)
        }
        #endif
        return view
    }

    func updateUIView(_ view: HostTerminalView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate, TerminalSink {
        let session: HostSession
        weak var view: HostTerminalView?
        private var bound = false
        /// True only while replayed output is being fed. SwiftTerm answers queries synchronously inside `feed`, on this
        /// (main) thread, so nothing the person types can arrive in between.
        private var replaying = false

        init(session: HostSession) { self.session = session }

        /// First call: join the terminal at this size. Later calls (rotation, keyboard): tell the host.
        func laidOut(cols: Int, rows: Int) {
            if bound {
                session.resizeTerminal(cols: cols, rows: rows)
            } else {
                bound = true
                Task { await session.bind(sink: self, cols: cols, rows: rows) }
            }
        }

        // MARK: TerminalSink

        func feed(_ data: Data) { view?.feed(byteArray: ArraySlice([UInt8](data))) }

        func feedReplay(_ data: Data) {
            replaying = true
            defer { replaying = false }
            feed(data)
        }

        func reset() { view?.feed(text: "\u{1B}c") }          // RIS: clear screen and scrollback before the replay

        // MARK: TerminalViewDelegate

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            if replaying { return }   // an answer to a query in old output (see feedReplay)
            session.sendInput(Data(data))
        }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}      // reported by HostTerminalView.layoutSubviews
        func setTerminalTitle(source: TerminalView, title: String) { session.terminalTitle = title }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func bell(source: TerminalView) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

        /// Text in the terminal is untrusted: only plain web links, and only when the user taps them.
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            UIApplication.shared.open(url)
        }

        /// A program in the terminal asking to WRITE the clipboard (OSC 52) is ignored: it could swap in a command the
        /// user then pastes. Copying text the user selected goes through the system menu, not through here.
        func clipboardCopy(source: TerminalView, content: Data) {}

        /// A program reading the clipboard (OSC 52) is never allowed.
        func clipboardRead(source: TerminalView) -> Data? { nil }
    }
}
