import SwiftTerm
import SwiftUI
import UIKit

extension Notification.Name {
    /// Posted when any Hide Keyboard button is tapped so `HostTerminalView` directly resigns first responder on iOS.
    static let vibeDismissTerminalKeyboard = Notification.Name("cc.9vibe.dismissTerminalKeyboard")
    /// Posted when the user swipes horizontally across a terminal in Tabs mode (`object`: NSNumber +1 next / -1 previous).
    static let vibeWorkspaceSwipeTab = Notification.Name("cc.9vibe.workspaceSwipeTab")
    /// Posted when the user swipes right from the left screen edge to exit the Canvas back to the Hub.
    static let vibeWorkspaceEdgeBack = Notification.Name("cc.9vibe.workspaceEdgeBack")
}

/// Padded container around `HostTerminalView` so terminal text keeps comfortable breathing room from the screen edges
/// while the terminal background fills edge-to-edge seamlessly, plus a floating "Jump to bottom" pill whenever the
/// user scrolls up to inspect earlier output.
final class TerminalContainerView: UIView {
    static let horizontalInset: CGFloat = 12
    static let topInset: CGFloat = 6
    static let bottomInset: CGFloat = 4

    let terminalView: HostTerminalView
    let scrollToBottomButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        config.imagePadding = 5
        let sym = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        config.image = UIImage(systemName: "arrow.down.to.line", withConfiguration: sym)
        var titleAttr = AttributedString(String(localized: "Jump to bottom"))
        titleAttr.font = .systemFont(ofSize: 12.5, weight: .semibold)
        config.attributedTitle = titleAttr
        let b = UIButton(configuration: config)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.accessibilityLabel = String(localized: "Jump to bottom")
        b.accessibilityIdentifier = "terminal-scroll-to-bottom"
        b.alpha = 0
        b.isHidden = true
        b.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOpacity = 0.22
        b.layer.shadowRadius = 8
        b.layer.shadowOffset = CGSize(width: 0, height: 3)
        return b
    }()
    private var showingJumpButton = false

    init(terminalView: HostTerminalView) {
        self.terminalView = terminalView
        super.init(frame: .zero)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminalView)
        addSubview(scrollToBottomButton)
        NSLayoutConstraint.activate([
            terminalView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            terminalView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            terminalView.topAnchor.constraint(equalTo: topAnchor, constant: Self.topInset),
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.bottomInset),

            scrollToBottomButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            scrollToBottomButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
        scrollToBottomButton.addTarget(self, action: #selector(handleScrollToBottomTap), for: .touchUpInside)
        terminalView.onScrolledFromBottomChanged = { [weak self] away in
            self?.setJumpButtonVisible(away)
        }
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeBack(_:)))
        edge.edges = .left
        addGestureRecognizer(edge)
    }

    func applyAppTheme(_ appTheme: AppTheme) {
        var config = scrollToBottomButton.configuration ?? .filled()
        config.baseBackgroundColor = appTheme.surfaceElevatedUIColor.withAlphaComponent(0.95)
        config.baseForegroundColor = appTheme.accentUIColor
        config.background.strokeColor = TerminalTheme.uiColor(appTheme.border)
        config.background.strokeWidth = 0.9
        scrollToBottomButton.configuration = config
    }

    func setJumpButtonVisible(_ visible: Bool) {
        guard visible != showingJumpButton else { return }
        showingJumpButton = visible
        if visible {
            scrollToBottomButton.isHidden = false
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.scrollToBottomButton.alpha = 1
                self.scrollToBottomButton.transform = .identity
            }
        } else {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.scrollToBottomButton.alpha = 0
                self.scrollToBottomButton.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            } completion: { _ in
                if !self.showingJumpButton {
                    self.scrollToBottomButton.isHidden = true
                }
            }
        }
    }

    @objc private func handleScrollToBottomTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        terminalView.scrollToBottom(animated: true)
    }

    @objc private func handleEdgeBack(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        if recognizer.state == .ended {
            let dx = recognizer.translation(in: self).x
            let vx = recognizer.velocity(in: self).x
            if dx > 48 || vx > 340 {
                NotificationCenter.default.post(name: .vibeWorkspaceEdgeBack, object: nil)
            }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Forward taps in the outer horizontal/vertical padding directly to the terminal so touching near an edge still focuses it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? terminalView : hit
    }
}

/// SwiftTerm's view, configured for full 10,000-line scrollback, uninterrupted 1-finger scrolling (mouse reporting
/// disabled so TUIs never hijack native `UIScrollView` pan), plus automatic wheel/arrow translation when an app is in
/// the alternate screen buffer (such as `tmux` or `less`).
final class HostTerminalView: TerminalView, UIGestureRecognizerDelegate {
    static let scrollbackLines = 10_000

    var onLayout: ((_ cols: Int, _ rows: Int) -> Void)?
    var onScrolledFromBottomChanged: ((Bool) -> Void)?
    /// True whenever the viewport is scrolled up above the latest bottom line (triggers the floating "Jump to bottom" button).
    private(set) var isScrolledFromBottom: Bool = false
    /// When true (tiled scrollable canvases), vertical pans at the top/bottom scroll boundary — or when there is no
    /// scrollback overflow yet — yield cleanly to the enclosing canvas `ScrollView` so inner terminal scroll and outer
    /// page scroll work harmoniously without locking.
    var allowOuterScrollHandoff: Bool = false {
        didSet {
            guard oldValue != allowOuterScrollHandoff else { return }
            alwaysBounceVertical = !allowOuterScrollHandoff
        }
    }
    private var reported: (cols: Int, rows: Int)?
    private var altScrollPan: UIPanGestureRecognizer?
    private var tabSwipeLeft: UISwipeGestureRecognizer?
    private var tabSwipeRight: UISwipeGestureRecognizer?
    private var edgeBackPan: UIScreenEdgePanGestureRecognizer?
    private var altScrollRemainder: CGFloat = 0
    private var altScrolledUpSteps: Int = 0
    private var hasInitialBottomSnap = false
    private var isViewReady = false
    private(set) var isSnappingToBottom = false
    private var snapCompletionWork: DispatchWorkItem?
    private var dismissKeyboardObserver: NSObjectProtocol?

    override var contentOffset: CGPoint {
        didSet {
            guard isViewReady else { return }
            if isTracking && isSnappingToBottom {
                snapCompletionWork?.cancel()
                snapCompletionWork = nil
                isSnappingToBottom = false
            }
            updateScrolledFromBottomState()
        }
    }

    var maxScrollOffsetY: CGFloat {
        max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    func updateScrolledFromBottomState() {
        guard isViewReady else { return }
        let terminal = getTerminal()
        let away: Bool
        if terminal.isCurrentBufferAlternate {
            away = altScrolledUpSteps > 0
        } else {
            if altScrolledUpSteps != 0 { altScrolledUpSteps = 0 }
            if isSnappingToBottom && !isTracking {
                away = false
            } else {
                let maxY = maxScrollOffsetY
                away = maxY > 24 && (maxY - contentOffset.y) > 28
            }
        }
        if away != isScrolledFromBottom {
            isScrolledFromBottom = away
            onScrolledFromBottomChanged?(away)
        }
    }

    /// Scrolls smoothly (or instantly on initial entry / replay) to the very bottom of the session and re-engages
    /// SwiftTerm's live auto-follow mode.
    func scrollToBottom(animated: Bool) {
        guard isViewReady else { return }
        snapCompletionWork?.cancel()
        snapCompletionWork = nil
        let terminal = getTerminal()
        if terminal.isCurrentBufferAlternate {
            isSnappingToBottom = false
            altScrolledUpSteps = 0
            if terminal.mouseMode != .off {
                let col = max(1, terminal.cols / 2)
                let row = max(1, terminal.rows / 2)
                send(txt: String(repeating: "\u{1B}[<65;\(col);\(row)M", count: 24))
            } else {
                send(txt: "\u{1B}[6~\u{1B}[6~\u{1B}[6~\u{1B}[F")
            }
            updateScrolledFromBottomState()
            return
        }
        altScrolledUpSteps = 0
        let targetY = maxScrollOffsetY
        if animated && abs(contentOffset.y - targetY) > 1 {
            isSnappingToBottom = true
            if isScrolledFromBottom {
                isScrolledFromBottom = false
                onScrolledFromBottomChanged?(false)
            }
            setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.isSnappingToBottom = false
                if !self.isTracking {
                    let finalY = self.maxScrollOffsetY
                    if abs(self.contentOffset.y - finalY) > 0.5 {
                        self.setContentOffset(CGPoint(x: 0, y: finalY), animated: false)
                    }
                }
                self.updateScrolledFromBottomState()
            }
            snapCompletionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: work)
            return
        }
        isSnappingToBottom = false
        if abs(contentOffset.y - targetY) > 0.5 {
            setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
        }
        updateScrolledFromBottomState()
    }

    override init(frame: CGRect, font: UIFont? = nil) {
        super.init(frame: frame, font: font)
        isViewReady = true
        // Always prioritize natural iOS touch scrolling over xterm mouse-drag reporting.
        allowMouseReporting = false
        showsVerticalScrollIndicator = true
        alwaysBounceVertical = true
        isScrollEnabled = true
        isDirectionalLockEnabled = true
        delaysContentTouches = false
        contentInsetAdjustmentBehavior = .never
        changeScrollback(Self.scrollbackLines)
        setupAlternateBufferScroll()
        setupCanvasNavigationGestures()
        dismissKeyboardObserver = NotificationCenter.default.addObserver(
            forName: .vibeDismissTerminalKeyboard, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.inputView = nil
                if self.isFirstResponder {
                    _ = self.resignFirstResponder()
                }
            }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        snapCompletionWork?.cancel()
        if let dismissKeyboardObserver { NotificationCenter.default.removeObserver(dismissKeyboardObserver) }
    }

    /// Prevent TUIs enabling xterm mouse mode from attaching SwiftTerm's `panMouseGesture` which blocks vertical scrollback.
    override func mouseModeChanged(source: Terminal) {
        // Intentionally do NOT attach `panMouseGesture`; keep UIScrollView scrolling uninterrupted.
    }

    private func setupAlternateBufferScroll() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleAlternateBufferScroll(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        altScrollPan = pan
    }

    private func setupCanvasNavigationGestures() {
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleLeftEdgeBack(_:)))
        edge.edges = .left
        edge.delegate = self
        addGestureRecognizer(edge)
        edgeBackPan = edge

        let left = UISwipeGestureRecognizer(target: self, action: #selector(handleHorizontalTabSwipe(_:)))
        left.direction = .left
        left.delegate = self
        addGestureRecognizer(left)
        tabSwipeLeft = left

        let right = UISwipeGestureRecognizer(target: self, action: #selector(handleHorizontalTabSwipe(_:)))
        right.direction = .right
        right.delegate = self
        right.require(toFail: edge)
        addGestureRecognizer(right)
        tabSwipeRight = right
    }

    @objc private func handleLeftEdgeBack(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        if recognizer.state == .ended {
            let dx = recognizer.translation(in: self).x
            let vx = recognizer.velocity(in: self).x
            if dx > 52 || vx > 380 {
                NotificationCenter.default.post(name: .vibeWorkspaceEdgeBack, object: nil)
            }
        }
    }

    @objc private func handleHorizontalTabSwipe(_ recognizer: UISwipeGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let startX = recognizer.location(in: self).x
        // Swiping right from near the leading screen edge exits the canvas instead of stepping tabs.
        if recognizer.direction == .right, startX < 24 {
            NotificationCenter.default.post(name: .vibeWorkspaceEdgeBack, object: nil)
            return
        }
        let delta = recognizer.direction == .left ? 1 : -1
        NotificationCenter.default.post(name: .vibeWorkspaceSwipeTab, object: NSNumber(value: delta))
    }

    /// Activate alternate-screen swipe-to-scroll ONLY when the remote app is in the alternate screen buffer (no scrollback),
    /// and in scrollable tiled canvases yield `panGestureRecognizer` to the enclosing canvas `ScrollView` when there is
    /// no scrollback room in the drag direction.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === altScrollPan {
            guard getTerminal().isCurrentBufferAlternate else { return false }
            let v = altScrollPan?.velocity(in: self) ?? .zero
            return abs(v.y) > abs(v.x)
        }
        if allowOuterScrollHandoff && gestureRecognizer === panGestureRecognizer {
            let v = panGestureRecognizer.velocity(in: self)
            guard abs(v.y) > abs(v.x) else { return false }
            let minOffsetY = -adjustedContentInset.top
            let maxOffsetY = max(minOffsetY, contentSize.height - bounds.height + adjustedContentInset.bottom)
            if maxOffsetY - minOffsetY <= 2 { return false }
            // Finger dragging up (v.y < 0) moves down toward newer lines; if already at bottom, scroll outer canvas.
            if v.y < 0 && contentOffset.y >= maxOffsetY - 2 { return false }
            // Finger dragging down (v.y > 0) reveals older scrollback; if already at top, scroll outer canvas.
            if v.y > 0 && contentOffset.y <= minOffsetY + 2 { return false }
        }
        if gestureRecognizer === tabSwipeRight {
            return gestureRecognizer.location(in: self).x > 20
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === tabSwipeLeft || gestureRecognizer === tabSwipeRight || gestureRecognizer === edgeBackPan {
            return otherGestureRecognizer === panGestureRecognizer
        }
        return false
    }

    @objc private func handleAlternateBufferScroll(_ pan: UIPanGestureRecognizer) {
        let terminal = getTerminal()
        guard terminal.isCurrentBufferAlternate else { return }
        switch pan.state {
        case .began:
            altScrollRemainder = 0
        case .changed:
            let dy = pan.translation(in: self).y
            pan.setTranslation(.zero, in: self)
            altScrollRemainder += dy
            let step: CGFloat = 22
            while abs(altScrollRemainder) >= step {
                let scrollUp = altScrollRemainder > 0    // finger swiping down reveals earlier history
                altScrollRemainder += scrollUp ? -step : step
                if scrollUp {
                    altScrolledUpSteps = min(altScrolledUpSteps + 1, 200)
                } else {
                    altScrolledUpSteps = max(altScrolledUpSteps - 1, 0)
                }
                if terminal.mouseMode != .off {
                    // Send standard SGR wheel up (64) / down (65) at viewport center.
                    let col = max(1, terminal.cols / 2)
                    let row = max(1, terminal.rows / 2)
                    let code = scrollUp ? 64 : 65
                    send(txt: "\u{1B}[<\(code);\(col);\(row)M")
                } else {
                    let appCursor = terminal.applicationCursor
                    send([0x1b, appCursor ? 0x4f : 0x5b, scrollUp ? 0x41 : 0x42])
                }
            }
            updateScrolledFromBottomState()
        default:
            altScrollRemainder = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40, bounds.height > 40 else { return }      // not laid out yet
        if !hasInitialBottomSnap {
            hasInitialBottomSnap = true
            scrollToBottom(animated: false)
        } else if !isTracking && !isScrolledFromBottom && !getTerminal().isCurrentBufferAlternate {
            scrollToBottom(animated: false)
        }
        updateScrolledFromBottomState()
        let terminal = getTerminal()
        if let reported, reported.cols == terminal.cols, reported.rows == terminal.rows { return }
        reported = (terminal.cols, terminal.rows)
        onLayout?(terminal.cols, terminal.rows)
    }
}

/// Compact keyboard accessory row for terminals: Esc, Ctrl (sticky via `TerminalView.controlModifier`), Tab, arrows,
/// common shell symbols, and a pinned Hide Keyboard button that appears immediately on frame 0 and dismisses every first responder.
final class TerminalAccessoryBar: UIInputView, UIInputViewAudioFeedback {
    static let barHeight: CGFloat = 44

    weak var terminalView: TerminalView?
    private let ctrlButton = UIButton(type: .system)
    private let hideButton = UIButton(type: .system)
    private var keyButtons: [UIButton] = []
    private var activeAppTheme: AppTheme = TerminalSettings.shared.appTheme
    private var resetObserver: NSObjectProtocol?

    var enableInputClicksWhenVisible: Bool { true }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.barHeight)
    }

    init(terminalView: TerminalView, appTheme: AppTheme = TerminalSettings.shared.appTheme) {
        self.terminalView = terminalView
        self.activeAppTheme = appTheme
        let initialWidth = max(UIScreen.main.bounds.width, 320)
        super.init(frame: CGRect(x: 0, y: 0, width: initialWidth, height: Self.barHeight), inputViewStyle: .keyboard)
        // Explicit fixed height + flexibleWidth ensures UIKit mounts the bar on frame 0 without self-sizing delay.
        allowsSelfSizing = false
        autoresizingMask = [.flexibleWidth]
        buildUI()
        applyAppTheme(appTheme)
        layoutIfNeeded()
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

        configureKey(hideButton, symbol: "keyboard.chevron.compact.down")
        hideButton.accessibilityLabel = "Hide keyboard"
        hideButton.accessibilityIdentifier = "terminal-hide-keyboard"
        hideButton.addTarget(self, action: #selector(hideKeyboard), for: .touchUpInside)

        addSubview(scroll)
        addSubview(hideButton)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: hideButton.leadingAnchor, constant: -6),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.frameLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.frameLayoutGuide.bottomAnchor),

            hideButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            hideButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            hideButton.widthAnchor.constraint(equalToConstant: 44),
            hideButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    private func configureKey(_ button: UIButton, title: String? = nil, symbol: String? = nil) {
        keyButtons.append(button)
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        button.layer.cornerRadius = 6
        if let title { button.setTitle(title, for: .normal) }
        if let symbol {
            let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            button.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
        }
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    }

    func applyAppTheme(_ appTheme: AppTheme) {
        activeAppTheme = appTheme
        backgroundColor = appTheme.surfaceUIColor
        let keyBg = appTheme.surfaceElevatedUIColor
        let keyFg = appTheme.foregroundUIColor
        for button in keyButtons {
            button.backgroundColor = keyBg
            button.tintColor = keyFg
            button.setTitleColor(keyFg, for: .normal)
        }
        hideButton.tintColor = appTheme.accentUIColor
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
        ctrlButton.backgroundColor = on ? activeAppTheme.accentUIColor : activeAppTheme.surfaceElevatedUIColor
        let fg: UIColor = on ? .white : activeAppTheme.foregroundUIColor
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

/// The terminal on screen, with comfortable horizontal margins, a clean custom accessory bar, live theme & font-size updates,
/// and automatic resign when hidden.
struct TerminalHost: UIViewRepresentable {
    let pane: TerminalPane
    var isHidden: Bool = false
    /// Set to `false` when `TerminalCommandBar` is already docked below the terminal so only ONE hide-keyboard bar appears.
    var showAccessoryBar: Bool = true
    /// Set to `true` inside scrollable tiled canvases (Stacked, Grid, Main & Stack) so boundary vertical drags hand off to the outer ScrollView.
    var allowOuterScrollHandoff: Bool = false
    var theme: TerminalTheme = TerminalSettings.shared.theme
    var appTheme: AppTheme = TerminalSettings.shared.appTheme
    var fontSize: Double = TerminalSettings.shared.fontSize

    func makeCoordinator() -> Coordinator { Coordinator(pane: pane) }

    func makeUIView(context: Context) -> TerminalContainerView {
        let view = HostTerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular))
        view.allowOuterScrollHandoff = allowOuterScrollHandoff
        let container = TerminalContainerView(terminalView: view)
        let coordinator = context.coordinator
        coordinator.view = view
        view.terminalDelegate = coordinator
        view.onLayout = { [weak coordinator] cols, rows in coordinator?.laidOut(cols: cols, rows: rows) }
        #if !os(visionOS)
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        #endif
        view.inputAccessoryView = showAccessoryBar ? TerminalAccessoryBar(terminalView: view, appTheme: appTheme) : nil
        coordinator.appliedShowAccessoryBar = showAccessoryBar
        applyAppearance(to: container, context: context)
        view.accessibilityIdentifier = "terminal"
        #if DEBUG
        // Automated runs only (VIBE_DEV_EPHEMERAL, see DevLaunch): steady caret keeps XCUITest fast.
        if ProcessInfo.processInfo.environment["VIBE_DEV_EPHEMERAL"] == "1" {
            view.getTerminal().setCursorStyle(.steadyBlock)
        }
        #endif
        return container
    }

    func updateUIView(_ container: TerminalContainerView, context: Context) {
        let coordinator = context.coordinator
        container.terminalView.allowOuterScrollHandoff = allowOuterScrollHandoff
        if coordinator.appliedShowAccessoryBar != showAccessoryBar {
            coordinator.appliedShowAccessoryBar = showAccessoryBar
            container.terminalView.inputAccessoryView = showAccessoryBar
                ? TerminalAccessoryBar(terminalView: container.terminalView, appTheme: appTheme)
                : nil
            if container.terminalView.isFirstResponder {
                container.terminalView.reloadInputViews()
            }
        }
        applyAppearance(to: container, context: context)
        if isHidden && container.terminalView.isFirstResponder {
            container.terminalView.resignFirstResponder()
        }
        if coordinator.wasHidden && !isHidden {
            Task { await pane.catchUp() }
            DispatchQueue.main.async { [weak view = container.terminalView] in
                view?.scrollToBottom(animated: false)
            }
        }
        coordinator.wasHidden = isHidden
    }

    private func applyAppearance(to container: TerminalContainerView, context: Context) {
        let view = container.terminalView
        let coordinator = context.coordinator
        if coordinator.appliedTheme != theme {
            coordinator.appliedTheme = theme
            container.backgroundColor = theme.backgroundColor
            view.installColors(theme.swiftTermPalette)
            view.nativeBackgroundColor = theme.backgroundColor
            view.nativeForegroundColor = theme.foregroundColor
            view.caretColor = theme.accentColor
            view.selectedTextBackgroundColor = theme.selectionColor
            view.indicatorStyle = theme.isLight ? .black : .white
        }
        if coordinator.appliedAppTheme != appTheme {
            coordinator.appliedAppTheme = appTheme
            container.applyAppTheme(appTheme)
            view.keyboardAppearance = appTheme.isLight ? .light : .dark
            if let bar = view.inputAccessoryView as? TerminalAccessoryBar {
                bar.applyAppTheme(appTheme)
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
        var appliedAppTheme: AppTheme?
        var appliedFontSize: Double?
        var appliedShowAccessoryBar: Bool?
        var wasHidden: Bool = false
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

        func feed(_ data: Data) {
            let wasSnapping = view?.isSnappingToBottom ?? false
            let shouldFollow = wasSnapping || (!(view?.isScrolledFromBottom ?? false) && !(view?.isTracking ?? false))
            if wasSnapping {
                // Disengage SwiftTerm's `userScrolling` before feeding live bytes so `updateScroller()` stays pinned to bottom.
                view?.scrollToBottom(animated: false)
            }
            view?.feed(byteArray: ArraySlice([UInt8](data)))
            if shouldFollow {
                view?.scrollToBottom(animated: false)
            } else {
                view?.updateScrolledFromBottomState()
            }
        }

        func feedReplay(_ data: Data) {
            replaying = true
            defer { replaying = false }
            view?.feed(byteArray: ArraySlice([UInt8](data)))
            // Always land at the very bottom after replaying scrollback so the latest output is immediately in view.
            view?.scrollToBottom(animated: false)
            DispatchQueue.main.async { [weak view = self.view] in
                view?.scrollToBottom(animated: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak view = self.view] in
                guard let view, !view.isTracking, !view.isScrolledFromBottom else { return }
                view.scrollToBottom(animated: false)
            }
        }

        func reset() { view?.feed(text: "\u{1B}c") }          // RIS: clear screen and scrollback before the replay

        // MARK: TerminalViewDelegate

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            if replaying { return }   // an answer to a query in old output (see feedReplay)
            if data.contains(0x0D) || data.contains(0x0A) {
                view?.scrollToBottom(animated: false)
            }
            pane.sendInput(Data(data))
        }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}      // reported by HostTerminalView.layoutSubviews
        func setTerminalTitle(source: TerminalView, title: String) { pane.title = title }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) { view?.updateScrolledFromBottomState() }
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
