import SwiftTerm
import SwiftUI
import UIKit

/// SwiftTerm's view, plus grid-size layout callbacks and a clean accessory bar whose hide-keyboard button actually
/// dismisses the keyboard (SwiftTerm's built-in `TerminalAccessory` swaps in a second custom `KeyboardView` instead).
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

/// Compact dark keyboard accessory row for terminals: Esc, Ctrl (sticky via `TerminalView.controlModifier`), Tab, arrows,
/// common shell symbols, and a real Hide Keyboard button that dismisses every first responder.
final class TerminalAccessoryBar: UIInputView, UIInputViewAudioFeedback {
    weak var terminalView: TerminalView?
    private let ctrlButton = UIButton(type: .system)
    private var keyButtons: [UIButton] = []
    private var activeTheme: TerminalTheme = TerminalSettings.shared.activeTheme
    private var resetObserver: NSObjectProtocol?

    var enableInputClicksWhenVisible: Bool { true }

    init(terminalView: TerminalView, theme: TerminalTheme = TerminalSettings.shared.activeTheme) {
        self.terminalView = terminalView
        self.activeTheme = theme
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 42), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        buildUI()
        applyTheme(theme)
        resetObserver = NotificationCenter.default.addObserver(
            forName: .terminalViewControlModifierReset, object: terminalView, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncCtrlStyle() }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let resetObserver { NotificationCenter.default.removeObserver(resetObserver) }
    }

    private func buildUI() {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        configureKey(ctrlButton, title: "Ctrl")
        ctrlButton.addTarget(self, action: #selector(toggleCtrl), for: .touchUpInside)

        let items: [UIView] = [
            makeTextKey("Esc", action: #selector(sendEsc)),
            ctrlButton,
            makeTextKey("Tab", action: #selector(sendTab)),
            makeSymbolKey("arrow.left", label: "Left", action: #selector(sendLeft)),
            makeSymbolKey("arrow.up", label: "Up", action: #selector(sendUp)),
            makeSymbolKey("arrow.down", label: "Down", action: #selector(sendDown)),
            makeSymbolKey("arrow.right", label: "Right", action: #selector(sendRight)),
            makeTextKey("-", action: #selector(sendDash)),
            makeTextKey("/", action: #selector(sendSlash)),
            makeTextKey("|", action: #selector(sendPipe)),
            makeTextKey("~", action: #selector(sendTilde)),
        ]
        for item in items { stack.addArrangedSubview(item) }
        scroll.addSubview(stack)

        let hide = makeSymbolKey("keyboard.chevron.compact.down", label: "Hide keyboard", action: #selector(hideKeyboard))
        hide.accessibilityIdentifier = "terminal-hide-keyboard"
        hide.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scroll)
        addSubview(hide)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -6),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.frameLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.frameLayoutGuide.bottomAnchor),

            hide.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            hide.centerYAnchor.constraint(equalTo: centerYAnchor),
            hide.widthAnchor.constraint(equalToConstant: 42),
            hide.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    private func configureKey(_ button: UIButton, title: String? = nil, symbol: String? = nil) {
        keyButtons.append(button)
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        button.layer.cornerRadius = 6
        if let title { button.setTitle(title, for: .normal) }
        if let symbol {
            let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            button.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
        }
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    }

    func applyTheme(_ theme: TerminalTheme) {
        activeTheme = theme
        backgroundColor = TerminalTheme.uiColor(theme.surface)
        let keyBg = TerminalTheme.uiColor(theme.surfaceElevated)
        let keyFg = theme.foregroundColor
        for button in keyButtons {
            button.backgroundColor = keyBg
            button.tintColor = keyFg
            button.setTitleColor(keyFg, for: .normal)
        }
        syncCtrlStyle()
    }

    private func makeTextKey(_ title: String, action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        configureKey(b, title: title)
        b.addTarget(self, action: action, for: .touchUpInside)
        return b
    }

    private func makeSymbolKey(_ symbol: String, label: String, action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        configureKey(b, symbol: symbol)
        b.accessibilityLabel = label
        b.addTarget(self, action: action, for: .touchUpInside)
        return b
    }

    private func syncCtrlStyle() {
        let on = terminalView?.controlModifier ?? false
        ctrlButton.backgroundColor = on ? activeTheme.accentColor : TerminalTheme.uiColor(activeTheme.surfaceElevated)
        let fg: UIColor = on ? (activeTheme.isLight ? .white : .black) : activeTheme.foregroundColor
        ctrlButton.setTitleColor(fg, for: .normal)
        ctrlButton.tintColor = fg
    }

    private func click() { UIDevice.current.playInputClick() }

    @objc private func sendEsc() { click(); terminalView?.send([0x1b]) }
    @objc private func sendTab() { click(); terminalView?.send([0x09]) }
    @objc private func toggleCtrl() {
        click()
        terminalView?.controlModifier.toggle()
        syncCtrlStyle()
    }
    private func sendArrow(_ code: UInt8) {
        click()
        let appCursor = terminalView?.getTerminal().applicationCursor ?? false
        terminalView?.send([0x1b, appCursor ? 0x4f : 0x5b, code])
    }

    @objc private func sendUp() { sendArrow(0x41) }
    @objc private func sendDown() { sendArrow(0x42) }
    @objc private func sendRight() { sendArrow(0x43) }
    @objc private func sendLeft() { sendArrow(0x44) }
    @objc private func sendDash() { click(); terminalView?.send(txt: "-") }
    @objc private func sendSlash() { click(); terminalView?.send(txt: "/") }
    @objc private func sendPipe() { click(); terminalView?.send(txt: "|") }
    @objc private func sendTilde() { click(); terminalView?.send(txt: "~") }

    @objc private func hideKeyboard() {
        click()
        terminalView?.inputView = nil
        terminalView?.resignFirstResponder()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// The terminal on screen, with a clean custom accessory bar, live theme & font-size updates, and automatic resign when hidden.
struct TerminalHost: UIViewRepresentable {
    let pane: TerminalPane
    var isHidden: Bool = false
    var theme: TerminalTheme = TerminalSettings.shared.theme
    var fontSize: Double = TerminalSettings.shared.fontSize

    func makeCoordinator() -> Coordinator { Coordinator(pane: pane) }

    func makeUIView(context: Context) -> HostTerminalView {
        let view = HostTerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular))
        let coordinator = context.coordinator
        coordinator.view = view
        view.terminalDelegate = coordinator
        view.onLayout = { [weak coordinator] cols, rows in coordinator?.laidOut(cols: cols, rows: rows) }
        view.inputAccessoryView = TerminalAccessoryBar(terminalView: view, theme: theme)
        applyAppearance(to: view, context: context)
        view.accessibilityIdentifier = "terminal"
        #if DEBUG
        // Automated runs only (VIBE_DEV_EPHEMERAL, see DevLaunch): steady caret keeps XCUITest fast.
        if ProcessInfo.processInfo.environment["VIBE_DEV_EPHEMERAL"] == "1" {
            view.getTerminal().setCursorStyle(.steadyBlock)
        }
        #endif
        return view
    }

    func updateUIView(_ view: HostTerminalView, context: Context) {
        applyAppearance(to: view, context: context)
        if isHidden && view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    private func applyAppearance(to view: HostTerminalView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.appliedTheme != theme {
            coordinator.appliedTheme = theme
            view.installColors(theme.swiftTermPalette)
            view.nativeBackgroundColor = theme.backgroundColor
            view.nativeForegroundColor = theme.foregroundColor
            view.caretColor = theme.accentColor
            view.selectedTextBackgroundColor = theme.selectionColor
            view.keyboardAppearance = theme.isLight ? .light : .dark
            if let bar = view.inputAccessoryView as? TerminalAccessoryBar {
                bar.applyTheme(theme)
            }
        }
        if coordinator.appliedFontSize != fontSize {
            coordinator.appliedFontSize = fontSize
            view.font = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
            view.setNeedsLayout()
        }
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate, TerminalSink {
        let pane: TerminalPane
        weak var view: HostTerminalView?
        var appliedTheme: TerminalTheme?
        var appliedFontSize: Double?
        private var bound = false
        /// True only while replayed output is being fed. SwiftTerm answers queries synchronously inside `feed`, on this
        /// (main) thread, so nothing the person types can arrive in between.
        private var replaying = false

        init(pane: TerminalPane) { self.pane = pane }

        /// First call: join the terminal at this size. Later calls (rotation, keyboard): tell the host.
        func laidOut(cols: Int, rows: Int) {
            if bound {
                pane.resize(cols: cols, rows: rows)
            } else {
                bound = true
                Task { await pane.bind(sink: self, cols: cols, rows: rows) }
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
            pane.sendInput(Data(data))
        }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}      // reported by HostTerminalView.layoutSubviews
        func setTerminalTitle(source: TerminalView, title: String) { pane.title = title }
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

        /// A program in the terminal asking to WRITE the clipboard (OSC 52) is ignored.
        func clipboardCopy(source: TerminalView, content: Data) {}

        /// A program reading the clipboard (OSC 52) is never allowed.
        func clipboardRead(source: TerminalView) -> Data? { nil }
    }
}
