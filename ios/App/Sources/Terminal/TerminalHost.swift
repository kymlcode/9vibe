import SwiftTerm
import SwiftUI
import UIKit
import VibeTransport

extension Notification.Name {
    /// Posted when any Hide Keyboard button is tapped so `HostTerminalView` directly resigns first responder on iOS.
    static let vibeDismissTerminalKeyboard = Notification.Name("cc.9vibe.dismissTerminalKeyboard")
    /// Posted when the Show Keyboard button is tapped so the active `HostTerminalView` becomes first responder.
    static let vibeFocusTerminalKeyboard = Notification.Name("cc.9vibe.focusTerminalKeyboard")
    /// Posted when Select All / Copy / Paste is tapped on `TerminalCommandBar` (`object`: pane UUID, `userInfo["action"]`: String).
    static let vibeTerminalEditAction = Notification.Name("cc.9vibe.terminalEditAction")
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
    static let jumpButtonSize: CGFloat = 34
    static let jumpButtonVisibleAlpha: CGFloat = 0.58

    let terminalView: HostTerminalView
    let scrollToBottomButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        let sym = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        config.image = UIImage(systemName: "arrow.down.to.line", withConfiguration: sym)
        let b = UIButton(configuration: config)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.accessibilityLabel = String(appLocalized: "Jump to bottom")
        b.accessibilityIdentifier = "terminal-scroll-to-bottom"
        b.alpha = 0
        b.isHidden = true
        b.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOpacity = 0.08
        b.layer.shadowRadius = 4
        b.layer.shadowOffset = CGSize(width: 0, height: 1)
        return b
    }()
    private var showingJumpButton = false
    private var showingLoadEarlierButton = false
    private var hasMoreHistory = false
    private var isLoadingEarlier = false
    private var isNearTop = false
    var onRequestOlderHistory: (() -> Void)?
    private var jumpButtonBottomConstraint: NSLayoutConstraint!
    let loadEarlierButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
        config.imagePadding = 5
        let sym = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        config.image = UIImage(systemName: "clock.arrow.circlepath", withConfiguration: sym)
        config.title = String(appLocalized: "Load earlier output")
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        let b = UIButton(configuration: config)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.accessibilityIdentifier = "terminal-load-earlier"
        b.alpha = 0
        b.isHidden = true
        return b
    }()
    private var commandBarHeight: CGFloat = 0
    private var lastKeyboardEndFrame: CGRect?
    private var isKeyboardVisible = false
    private var keyboardObservers: [NSObjectProtocol] = []

    init(terminalView: HostTerminalView) {
        self.terminalView = terminalView
        super.init(frame: .zero)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminalView)
        addSubview(scrollToBottomButton)
        addSubview(loadEarlierButton)
        let jumpBottom = scrollToBottomButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        jumpButtonBottomConstraint = jumpBottom
        NSLayoutConstraint.activate([
            terminalView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            terminalView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            terminalView.topAnchor.constraint(equalTo: topAnchor, constant: Self.topInset),
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.bottomInset),

            scrollToBottomButton.widthAnchor.constraint(equalToConstant: Self.jumpButtonSize),
            scrollToBottomButton.heightAnchor.constraint(equalToConstant: Self.jumpButtonSize),
            scrollToBottomButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            jumpBottom,

            loadEarlierButton.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            loadEarlierButton.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        scrollToBottomButton.addTarget(self, action: #selector(handleScrollToBottomTap), for: .touchUpInside)
        loadEarlierButton.addTarget(self, action: #selector(handleLoadEarlierTap), for: .touchUpInside)
        terminalView.onScrolledFromBottomChanged = { [weak self] away in
            self?.setJumpButtonVisible(away)
        }
        terminalView.onNearTopChanged = { [weak self] nearTop in
            guard let self else { return }
            self.isNearTop = nearTop
            self.updateLoadEarlierVisibility()
        }
        terminalView.onPullToLoadOlderHistory = { [weak self] in
            self?.handlePullToLoad()
        }
        terminalView.onPullDownProgressChanged = { [weak self] progress in
            self?.updatePullDownVisual(progress: progress)
        }
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeBack(_:)))
        edge.edges = .left
        addGestureRecognizer(edge)
        installKeyboardObservers()
    }

    deinit {
        for obs in keyboardObservers { NotificationCenter.default.removeObserver(obs) }
    }

    func setCommandBarHeight(_ height: CGFloat) {
        let clamped = max(0, height)
        guard abs(commandBarHeight - clamped) > 0.5 else { return }
        commandBarHeight = clamped
        if isKeyboardVisible, let frame = lastKeyboardEndFrame {
            applyKeyboardOverlap(for: frame, visible: true, duration: 0, curveRaw: 0)
        }
    }

    private func installKeyboardObservers() {
        let willChange = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleKeyboardNotification(note, hiding: false)
            }
        }
        let willHide = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleKeyboardNotification(note, hiding: true)
            }
        }
        // The two buttons' texts are set once; a language picked in the app sets them again.
        let language = NotificationCenter.default.addObserver(forName: AppLanguage.didChange, object: nil, queue: .main) { _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                scrollToBottomButton.accessibilityLabel = String(appLocalized: "Jump to bottom")
                setHasMoreHistory(hasMoreHistory, loading: isLoadingEarlier)
            }
        }
        keyboardObservers = [willChange, willHide, language]
    }

    private func handleKeyboardNotification(_ note: Notification, hiding: Bool) {
        let info = note.userInfo ?? [:]
        let endFrame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
        let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        let visible: Bool
        if hiding || endFrame.isEmpty {
            visible = false
        } else if let win = window {
            let kbInWin = win.convert(endFrame, from: nil)
            visible = kbInWin.minY < win.bounds.height - 2
        } else {
            visible = false
        }
        isKeyboardVisible = visible
        lastKeyboardEndFrame = visible ? endFrame : nil
        applyKeyboardOverlap(for: endFrame, visible: visible, duration: duration, curveRaw: curveRaw)
    }

    private func applyKeyboardOverlap(for keyboardEndFrame: CGRect, visible: Bool, duration: TimeInterval, curveRaw: UInt) {
        let overlap: CGFloat
        if visible, let win = window, bounds.height > 0 {
            let kbInWin = win.convert(keyboardEndFrame, from: nil)
            let myInWin = convert(bounds, to: win)
            let obstructionTopY = kbInWin.minY - commandBarHeight
            let raw = max(0, myInWin.maxY - obstructionTopY)
            overlap = min(raw, max(0, bounds.height - 64))
        } else {
            overlap = 0
        }
        guard abs(terminalView.keyboardOverlap - overlap) > 0.5 else { return }
        jumpButtonBottomConstraint.constant = -10 - overlap
        let options = UIView.AnimationOptions(rawValue: (curveRaw << 16) | UIView.AnimationOptions.beginFromCurrentState.rawValue)
        terminalView.setKeyboardOverlap(overlap, duration: duration, animationOptions: options)
        if duration > 0 && window != nil {
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                self.layoutIfNeeded()
            }
        } else {
            layoutIfNeeded()
        }
    }

    func applyAppTheme(_ appTheme: AppTheme) {
        var config = scrollToBottomButton.configuration ?? .filled()
        config.baseBackgroundColor = appTheme.surfaceElevatedUIColor.withAlphaComponent(0.45)
        config.baseForegroundColor = appTheme.accentUIColor
        config.background.strokeColor = TerminalTheme.uiColor(appTheme.border, alpha: 0.45)
        config.background.strokeWidth = 0.8
        scrollToBottomButton.configuration = config

        var earlierCfg = loadEarlierButton.configuration ?? .filled()
        earlierCfg.baseBackgroundColor = appTheme.surfaceElevatedUIColor.withAlphaComponent(0.92)
        earlierCfg.baseForegroundColor = appTheme.accentUIColor
        earlierCfg.background.strokeColor = TerminalTheme.uiColor(appTheme.border, alpha: 0.75)
        earlierCfg.background.strokeWidth = 0.8
        loadEarlierButton.configuration = earlierCfg
    }

    func setHasMoreHistory(_ more: Bool, loading: Bool) {
        hasMoreHistory = more
        isLoadingEarlier = loading
        terminalView.canPullToLoadOlderHistory = more && !loading
        var cfg = loadEarlierButton.configuration ?? .filled()
        cfg.showsActivityIndicator = loading
        cfg.title = loading ? String(appLocalized: "Loading earlier…") : String(appLocalized: "Load earlier output")
        loadEarlierButton.configuration = cfg
        loadEarlierButton.isEnabled = !loading
        if loading || !more {
            UIView.animate(withDuration: 0.16) {
                self.loadEarlierButton.transform = .identity
            }
        }
        updateLoadEarlierVisibility()
    }

    private func updateLoadEarlierVisibility() {
        let shouldShow = (hasMoreHistory || isLoadingEarlier) && (isNearTop || isLoadingEarlier)
        guard shouldShow != showingLoadEarlierButton else { return }
        showingLoadEarlierButton = shouldShow
        if shouldShow {
            loadEarlierButton.isHidden = false
            UIView.animate(withDuration: 0.2) { self.loadEarlierButton.alpha = 0.96 }
        } else {
            UIView.animate(withDuration: 0.16) {
                self.loadEarlierButton.alpha = 0
                self.loadEarlierButton.transform = .identity
            } completion: { _ in
                if !self.showingLoadEarlierButton { self.loadEarlierButton.isHidden = true }
            }
        }
    }

    private func updatePullDownVisual(progress: CGFloat) {
        guard hasMoreHistory, !isLoadingEarlier else {
            if loadEarlierButton.transform != .identity {
                UIView.animate(withDuration: 0.16) { self.loadEarlierButton.transform = .identity }
            }
            return
        }
        let clamped = max(0, min(1, progress))
        if clamped > 0.02 {
            if !isNearTop {
                isNearTop = true
                updateLoadEarlierVisibility()
            }
            loadEarlierButton.transform = CGAffineTransform(translationX: 0, y: clamped * 14)
        } else if loadEarlierButton.transform != .identity {
            UIView.animate(withDuration: 0.18) { self.loadEarlierButton.transform = .identity }
        }
    }

    private func handlePullToLoad() {
        guard hasMoreHistory, !isLoadingEarlier else { return }
        onRequestOlderHistory?()
    }

    @objc private func handleLoadEarlierTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onRequestOlderHistory?()
    }

    func setJumpButtonVisible(_ visible: Bool) {
        guard visible != showingJumpButton else { return }
        showingJumpButton = visible
        if visible {
            scrollToBottomButton.isHidden = false
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.scrollToBottomButton.alpha = Self.jumpButtonVisibleAlpha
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

/// SwiftTerm's view, configured for deep 50,000-line scrollback, uninterrupted 1-finger scrolling (mouse reporting
/// disabled so TUIs never hijack native `UIScrollView` pan), pull-down older history loading at the top boundary,
/// plus automatic wheel/arrow translation when an app is in the alternate screen buffer (such as `tmux` or `less`).
final class HostTerminalView: TerminalView, UIGestureRecognizerDelegate {
    static let scrollbackLines = 50_000
    /// Overscroll offset (pt past top) that immediately triggers loading all earlier output while dragging down.
    static let pullToLoadTriggerOffset: CGFloat = -44
    /// Minimum overscroll offset (pt past top) that triggers loading on drag release or top-bounce deceleration.
    static let pullToLoadReleaseOffset: CGFloat = -28

    var paneID: UUID?
    var onLayout: ((_ cols: Int, _ rows: Int) -> Void)?
    var onScrolledFromBottomChanged: ((Bool) -> Void)?
    var onNearTopChanged: ((Bool) -> Void)?
    var onPullToLoadOlderHistory: (() -> Void)?
    var onPullDownProgressChanged: ((CGFloat) -> Void)?
    var canPullToLoadOlderHistory: Bool = false {
        didSet {
            guard oldValue != canPullToLoadOlderHistory else { return }
            updateAlwaysBounceVertical()
        }
    }
    private(set) var isNearTop: Bool = false
    /// True whenever the viewport is scrolled up above the latest bottom line (triggers the floating "Jump to bottom" button).
    private(set) var isScrolledFromBottom: Bool = false
    /// When true (tiled scrollable canvases), vertical pans at the top/bottom scroll boundary — or when there is no
    /// scrollback overflow yet — yield cleanly to the enclosing canvas `ScrollView` so inner terminal scroll and outer
    /// page scroll work harmoniously without locking.
    var allowOuterScrollHandoff: Bool = false {
        didSet {
            guard oldValue != allowOuterScrollHandoff else { return }
            updateAlwaysBounceVertical()
        }
    }

    private func updateAlwaysBounceVertical() {
        alwaysBounceVertical = !getTerminal().isCurrentBufferAlternate && (!allowOuterScrollHandoff || canPullToLoadOlderHistory)
    }

    /// Sanitizes replayed terminal scrollback so cold-start replays keep full upward scrollback, never echo stale
    /// query replies into the PTY, and never freeze SwiftTerm rendering (delegates to shared `TerminalReplaySanitizer`).
    nonisolated static func sanitizeReplayForScrollback(_ data: Data) -> Data {
        TerminalReplaySanitizer.sanitize(data)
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
    private(set) var keyboardOverlap: CGFloat = 0
    private var anchoredOffsetY: CGFloat?
    private var anchoredTrimmedLines: Int = 0
    private var isApplyingManagedScroll = false
    private var isApplyingExternalOffset = false
    private var inSwiftTermInternalScroll = false
    private var snapCompletionWork: DispatchWorkItem?
    private var dismissKeyboardObserver: NSObjectProtocol?
    private var pullLoadTriggeredInCurrentDrag = false
    private var maxPullDownDistanceInCurrentDrag: CGFloat = 0

    private struct AppliedTerminalColors {
        let background: UIColor
        let foreground: UIColor
        let palette: [SwiftTerm.Color]
        let caret: UIColor
        let selectionBackground: UIColor
        let isLight: Bool
    }
    private var appliedColors: AppliedTerminalColors?

    /// Atomically applies background (including `layer.backgroundColor`, which SwiftTerm leaves black on iOS),
    /// foreground, 16-color ANSI palette, caret and selection colors, then forces a full-screen repaint.
    func applyTerminalColors(
        background: UIColor,
        foreground: UIColor,
        palette: [SwiftTerm.Color],
        caret: UIColor,
        selectionBackground: UIColor,
        isLight: Bool
    ) {
        appliedColors = AppliedTerminalColors(
            background: background,
            foreground: foreground,
            palette: palette,
            caret: caret,
            selectionBackground: selectionBackground,
            isLight: isLight
        )
        backgroundColor = background
        layer.backgroundColor = background.cgColor
        installColors(palette)
        nativeBackgroundColor = background
        nativeForegroundColor = foreground
        caretColor = caret
        selectedTextBackgroundColor = selectionBackground
        selectedTextForegroundColor = foreground
        indicatorStyle = isLight ? .black : .white
        getTerminal().updateFullScreen()
        setNeedsDisplay(bounds)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.setNeedsDisplay(self.bounds)
        }
    }

    func reapplyTerminalColorsIfNeeded() {
        guard let c = appliedColors else { return }
        applyTerminalColors(
            background: c.background,
            foreground: c.foreground,
            palette: c.palette,
            caret: c.caret,
            selectionBackground: c.selectionBackground,
            isLight: c.isLight
        )
    }

    func refreshDisplayAfterReveal() {
        reapplyTerminalColorsIfNeeded()
        getTerminal().updateFullScreen()
        setNeedsDisplay(bounds)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            refreshDisplayAfterReveal()
        }
    }

    /// Estimated monospace row height in points (uses actual rendered caret cell height when available).
    var estimatedCellHeight: CGFloat {
        if caretFrame.height > 4 && caretFrame.height < 200 {
            return caretFrame.height
        }
        return max(12, ceil(font.lineHeight))
    }

    var baseMaxScrollOffsetY: CGFloat {
        max(0, contentSize.height - bounds.height)
    }

    var maxScrollOffsetY: CGFloat {
        max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    /// Reference bottom offset for follow mode and away-from-bottom detection.
    /// - When keyboard is hidden (`keyboardOverlap == 0`), this is `baseMaxScrollOffsetY`.
    /// - When keyboard is open (`keyboardOverlap > 0`), short single-screen sessions whose active prompt already sits
    ///   above the keyboard stay at `0` (zero movement!), while taller/scrolled sessions reveal the latest active rows
    ///   directly above `TerminalCommandBar` without scrolling into empty trailing rows or jittering on TUI repaints.
    private func followReferenceOffsetY() -> CGFloat {
        let baseMax = baseMaxScrollOffsetY
        guard keyboardOverlap > 0.5 else { return baseMax }
        let fullMax = maxScrollOffsetY
        if baseMax > 1 {
            return fullMax
        }
        let cellH = estimatedCellHeight
        let visibleHeight = max(cellH, bounds.height - keyboardOverlap)
        let activeBottomY: CGFloat
        if caretFrame.height > 0 && caretFrame.maxY > 0 {
            activeBottomY = min(contentSize.height, caretFrame.maxY + cellH * 2)
        } else {
            activeBottomY = 0
        }
        let neededY = max(0, activeBottomY - visibleHeight)
        return min(fullMax, neededY)
    }

    private func desiredFollowOffsetY(allowDecreasing: Bool) -> CGFloat {
        let target = followReferenceOffsetY()
        if allowDecreasing || keyboardOverlap <= 0.5 {
            return target
        }
        // While keyboard is open in live-follow mode, avoid up/down jitter if a TUI briefly erases and redraws lines.
        let current = min(maxScrollOffsetY, max(0, super.contentOffset.y))
        return max(current, target)
    }

    private func clampedAnchoredOffsetY() -> CGFloat {
        let currentTrimmed = getTerminal().buffer.totalLinesTrimmed
        let trimmedDelta = max(0, currentTrimmed - anchoredTrimmedLines)
        if trimmedDelta > 0 {
            anchoredTrimmedLines = currentTrimmed
            if let base = anchoredOffsetY {
                anchoredOffsetY = max(0, base - CGFloat(trimmedDelta) * estimatedCellHeight)
            }
        }
        let raw = anchoredOffsetY ?? super.contentOffset.y
        return max(0, min(maxScrollOffsetY, raw))
    }

    private func applyManagedOffsetY(_ y: CGFloat, animated: Bool = false) {
        let clampedY = max(0, min(maxScrollOffsetY, y))
        if !animated && abs(super.contentOffset.y - clampedY) <= 0.5 && super.contentOffset.x == 0 {
            return
        }
        isApplyingManagedScroll = true
        if animated {
            super.setContentOffset(CGPoint(x: 0, y: clampedY), animated: true)
        } else {
            super.contentOffset = CGPoint(x: 0, y: clampedY)
        }
        isApplyingManagedScroll = false
    }

    private func setScrolledFromBottom(_ away: Bool) {
        if away != isScrolledFromBottom {
            isScrolledFromBottom = away
            onScrolledFromBottomChanged?(away)
        }
    }

    private func recordUserScrollPosition(_ offsetY: CGFloat, forceEvaluate: Bool) {
        guard isViewReady else { return }
        let terminal = getTerminal()
        if terminal.isCurrentBufferAlternate {
            updateScrolledFromBottomState()
            return
        }
        let clampedY = max(0, min(maxScrollOffsetY, offsetY))
        let refBottom = followReferenceOffsetY()
        let distanceFromBottom = refBottom - clampedY
        let awayThreshold: CGFloat = isScrolledFromBottom ? 6 : 14
        let away = refBottom > 12 && distanceFromBottom > awayThreshold
        if away {
            anchoredOffsetY = clampedY
            anchoredTrimmedLines = terminal.buffer.totalLinesTrimmed
            setScrolledFromBottom(true)
        } else if forceEvaluate || isScrolledFromBottom {
            anchoredOffsetY = nil
            setScrolledFromBottom(false)
        }
    }

    /// Adjusts bottom scroll inset cleanly when the soft keyboard shows/hides WITHOUT resizing `bounds` or firing PTY
    /// `SIGWINCH`: a scrolled-up user stays 100% locked at their exact reading position, while a bottom-following user
    /// shifts smoothly ONCE only if the latest line would be covered by the keyboard.
    func setKeyboardOverlap(_ overlap: CGFloat, duration: TimeInterval, animationOptions: UIView.AnimationOptions) {
        let nextOverlap = max(0, overlap)
        guard abs(nextOverlap - keyboardOverlap) > 0.5 else { return }
        let wasPinned = isScrolledFromBottom
        let savedY = super.contentOffset.y
        keyboardOverlap = nextOverlap

        let applyInsetAndOffset = {
            var inset = self.contentInset
            inset.bottom = nextOverlap
            self.contentInset = inset
            var ind = self.verticalScrollIndicatorInsets
            ind.bottom = nextOverlap
            self.verticalScrollIndicatorInsets = ind

            if wasPinned {
                // Keep exact reading position fixed (only clamp if hiding keyboard shrank maxScrollOffsetY below savedY).
                let lockedY = max(0, min(self.maxScrollOffsetY, savedY))
                self.anchoredOffsetY = lockedY
                self.applyManagedOffsetY(lockedY, animated: false)
            } else if !self.getTerminal().isCurrentBufferAlternate {
                let targetY = self.desiredFollowOffsetY(allowDecreasing: nextOverlap == 0)
                self.applyManagedOffsetY(targetY, animated: false)
            }
            self.updateScrolledFromBottomState()
        }

        if duration > 0 && window != nil {
            UIView.animate(withDuration: duration, delay: 0, options: animationOptions, animations: applyInsetAndOffset)
        } else {
            applyInsetAndOffset()
        }
    }

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        let clamped = CGPoint(x: 0, y: contentOffset.y)
        if isApplyingManagedScroll {
            super.setContentOffset(clamped, animated: animated)
            return
        }
        isApplyingExternalOffset = true
        super.setContentOffset(clamped, animated: animated)
        isApplyingExternalOffset = false
        if !animated {
            recordUserScrollPosition(clamped.y, forceEvaluate: true)
        }
    }

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set {
            guard isViewReady else {
                super.contentOffset = newValue
                return
            }
            let sanitized = CGPoint(x: 0, y: newValue.y)

            if isApplyingManagedScroll || isApplyingExternalOffset {
                super.contentOffset = sanitized
                return
            }

            if isTracking || isDragging || isDecelerating {
                if isTracking && isSnappingToBottom {
                    snapCompletionWork?.cancel()
                    snapCompletionWork = nil
                    isSnappingToBottom = false
                }
                super.contentOffset = sanitized
                recordUserScrollPosition(sanitized.y, forceEvaluate: false)
                handlePullToLoadOffset(sanitized.y, activeDrag: isTracking || isDragging)
                return
            }

            if isSnappingToBottom {
                super.contentOffset = sanitized
                return
            }

            // Intercept SwiftTerm's internal `updateScroller()` / `ensureCaretIsVisible()` / `resetManualScrollTracking()`
            // so momentum deceleration never snaps back to lift-off, scrolled-up users NEVER jump on output or input,
            // and keyboard inset never ping-pongs with `yDisp * cellHeight`.
            if isScrolledFromBottom {
                let lockedY = clampedAnchoredOffsetY()
                applyManagedOffsetY(lockedY, animated: false)
                return
            }
            if inSwiftTermInternalScroll {
                let followY = desiredFollowOffsetY(allowDecreasing: false)
                applyManagedOffsetY(followY, animated: false)
                return
            }
            // Direct external programmatic `contentOffset = ...` while at bottom (e.g. accessibility / tests): honor it.
            super.contentOffset = sanitized
            recordUserScrollPosition(sanitized.y, forceEvaluate: true)
        }
    }

    override func scrolled(source terminal: Terminal, yDisp: Int) {
        let savedY = super.contentOffset.y
        inSwiftTermInternalScroll = true
        super.scrolled(source: terminal, yDisp: yDisp)
        inSwiftTermInternalScroll = false
        if isTracking || isDragging || isDecelerating {
            return
        }
        if isScrolledFromBottom {
            let lockedY = clampedAnchoredOffsetY()
            applyManagedOffsetY(lockedY, animated: false)
            updateScrolledFromBottomState()
        } else if !terminal.isCurrentBufferAlternate {
            let targetY = desiredFollowOffsetY(allowDecreasing: false)
            applyManagedOffsetY(max(savedY, targetY), animated: false)
            updateScrolledFromBottomState()
        }
    }

    override func bufferActivated(source: Terminal) {
        let wasPinned = isScrolledFromBottom
        updateAlwaysBounceVertical()
        inSwiftTermInternalScroll = true
        super.bufferActivated(source: source)
        inSwiftTermInternalScroll = false
        if wasPinned && !source.isCurrentBufferAlternate {
            applyManagedOffsetY(clampedAnchoredOffsetY(), animated: false)
        }
        updateScrolledFromBottomState()
    }

    override func sizeChanged(source: Terminal) {
        inSwiftTermInternalScroll = true
        super.sizeChanged(source: source)
        inSwiftTermInternalScroll = false
    }

    private func finalizeUserScrollRest() {
        guard isViewReady else { return }
        let clampedY = max(0, min(maxScrollOffsetY, super.contentOffset.y))
        recordUserScrollPosition(clampedY, forceEvaluate: true)
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate else { return }
        // Synchronize SwiftTerm's internal `yDisp` & `userScrolling` with the exact final momentum-coasted offset so
        // SwiftTerm's selection coordinates and subsequent updates match where the user landed (fixing SwiftTerm's
        // `guard isTracking` momentum bug!).
        let cellH = estimatedCellHeight
        let totalRows = max(terminal.rows, Int(round(contentSize.height / cellH)))
        let maxRow = max(0, totalRows - terminal.rows)
        let targetRow = isScrolledFromBottom
            ? max(0, min(maxRow, Int(floor((clampedY + 0.5) / cellH))))
            : maxRow
        isApplyingManagedScroll = true
        scrollTo(row: targetRow, notifyAccessibility: false)
        super.contentOffset = CGPoint(x: 0, y: isScrolledFromBottom ? clampedY : desiredFollowOffsetY(allowDecreasing: true))
        isApplyingManagedScroll = false
        if isScrolledFromBottom {
            anchoredOffsetY = clampedY
            anchoredTrimmedLines = terminal.buffer.totalLinesTrimmed
        }
    }

    private func triggerPullToLoad() {
        guard canPullToLoadOlderHistory, !pullLoadTriggeredInCurrentDrag else { return }
        pullLoadTriggeredInCurrentDrag = true
        onPullDownProgressChanged?(0)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onPullToLoadOlderHistory?()
    }

    func handlePullToLoadOffset(_ rawOffsetY: CGFloat, activeDrag: Bool) {
        guard canPullToLoadOlderHistory, !getTerminal().isCurrentBufferAlternate else {
            onPullDownProgressChanged?(0)
            return
        }
        let pullDistance = max(0, -rawOffsetY)
        if activeDrag {
            if pullDistance > maxPullDownDistanceInCurrentDrag {
                maxPullDownDistanceInCurrentDrag = pullDistance
            }
            let progress = min(1, pullDistance / abs(Self.pullToLoadTriggerOffset))
            onPullDownProgressChanged?(pullLoadTriggeredInCurrentDrag ? 0 : progress)
            if !pullLoadTriggeredInCurrentDrag && rawOffsetY <= Self.pullToLoadTriggerOffset {
                triggerPullToLoad()
            }
        } else {
            onPullDownProgressChanged?(0)
            if !pullLoadTriggeredInCurrentDrag && rawOffsetY <= Self.pullToLoadReleaseOffset {
                triggerPullToLoad()
            }
        }
    }

    func handlePullToLoadDragEnded(currentOffsetY: CGFloat, willDecelerate: Bool) {
        if canPullToLoadOlderHistory,
           !pullLoadTriggeredInCurrentDrag,
           !getTerminal().isCurrentBufferAlternate,
           (currentOffsetY <= Self.pullToLoadReleaseOffset || maxPullDownDistanceInCurrentDrag >= abs(Self.pullToLoadReleaseOffset)) {
            triggerPullToLoad()
        }
        onPullDownProgressChanged?(0)
        if !willDecelerate {
            pullLoadTriggeredInCurrentDrag = false
            maxPullDownDistanceInCurrentDrag = 0
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pullLoadTriggeredInCurrentDrag = false
        maxPullDownDistanceInCurrentDrag = 0
        if isSnappingToBottom {
            snapCompletionWork?.cancel()
            snapCompletionWork = nil
            isSnappingToBottom = false
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        handlePullToLoadDragEnded(currentOffsetY: super.contentOffset.y, willDecelerate: decelerate)
        if !decelerate {
            finalizeUserScrollRest()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        pullLoadTriggeredInCurrentDrag = false
        maxPullDownDistanceInCurrentDrag = 0
        onPullDownProgressChanged?(0)
        finalizeUserScrollRest()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if isSnappingToBottom {
            snapCompletionWork?.cancel()
            snapCompletionWork = nil
            isSnappingToBottom = false
            if !isTracking && !isDragging {
                applyManagedOffsetY(desiredFollowOffsetY(allowDecreasing: true), animated: false)
            }
            updateScrolledFromBottomState()
        }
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
                let refBottom = followReferenceOffsetY()
                let threshold: CGFloat = isScrolledFromBottom ? 6 : 14
                away = refBottom > 12 && (refBottom - super.contentOffset.y) > threshold
            }
        }
        setScrolledFromBottom(away)
        let nearTop = !terminal.isCurrentBufferAlternate && super.contentOffset.y <= 36
        if nearTop != isNearTop {
            isNearTop = nearTop
            onNearTopChanged?(nearTop)
        }
    }

    private func syncSwiftTermViewport(toOffsetY y: CGFloat, pinned: Bool) {
        let clampedY = max(0, min(maxScrollOffsetY, y))
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate else {
            applyManagedOffsetY(clampedY, animated: false)
            return
        }
        let cellH = estimatedCellHeight
        let totalRows = max(terminal.rows, Int(round(contentSize.height / cellH)))
        let maxRow = max(0, totalRows - terminal.rows)
        let targetRow = pinned
            ? max(0, min(maxRow, Int(floor((clampedY + 0.5) / cellH))))
            : maxRow
        isApplyingManagedScroll = true
        scrollTo(row: targetRow, notifyAccessibility: false)
        super.contentOffset = CGPoint(x: 0, y: clampedY)
        isApplyingManagedScroll = false
    }

    /// Replaces the terminal buffer with prepended older history while keeping the user's visible reading line anchored.
    func replaceBufferPreservingReadingPosition(_ fullData: Data) {
        let oldHeight = contentSize.height
        let oldOffsetY = max(0, super.contentOffset.y)
        let wasPinned = isScrolledFromBottom
        inSwiftTermInternalScroll = true
        feed(text: "\u{1B}c")
        reapplyTerminalColorsIfNeeded()
        feed(byteArray: ArraySlice([UInt8](fullData)))
        inSwiftTermInternalScroll = false
        let terminal = getTerminal()
        if !terminal.isCurrentBufferAlternate {
            inSwiftTermInternalScroll = true
            isApplyingManagedScroll = true
            scroll(toPosition: 1.0)
            isApplyingManagedScroll = false
            inSwiftTermInternalScroll = false
        }
        layoutIfNeeded()
        let addedHeight = max(0, contentSize.height - oldHeight)
        if wasPinned {
            let targetY = max(0, min(maxScrollOffsetY, oldOffsetY + addedHeight))
            anchoredOffsetY = targetY
            anchoredTrimmedLines = terminal.buffer.totalLinesTrimmed
            syncSwiftTermViewport(toOffsetY: targetY, pinned: true)
        } else {
            let targetY = desiredFollowOffsetY(allowDecreasing: false)
            syncSwiftTermViewport(toOffsetY: targetY, pinned: false)
        }
        setNeedsDisplay(bounds)
        updateScrolledFromBottomState()
    }

    /// Scrolls smoothly (or instantly on initial entry / replay) to the very bottom of the session and re-engages
    /// live auto-follow mode.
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
        anchoredOffsetY = nil
        setScrolledFromBottom(false)
        let targetY = desiredFollowOffsetY(allowDecreasing: true)
        if animated && abs(super.contentOffset.y - targetY) > 1 {
            isSnappingToBottom = true
            applyManagedOffsetY(targetY, animated: true)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.isSnappingToBottom = false
                if !self.isTracking && !self.isDragging {
                    self.applyManagedOffsetY(self.desiredFollowOffsetY(allowDecreasing: true), animated: false)
                }
                self.updateScrolledFromBottomState()
            }
            snapCompletionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: work)
            return
        }
        isSnappingToBottom = false
        applyManagedOffsetY(targetY, animated: false)
        updateScrolledFromBottomState()
    }

    /// Resets scroll-anchor state before a fresh replay (join / rejoin) so the replay lands cleanly at the latest output.
    func resetScrollAnchorForReplay() {
        snapCompletionWork?.cancel()
        snapCompletionWork = nil
        isSnappingToBottom = false
        anchoredOffsetY = nil
        anchoredTrimmedLines = 0
        setScrolledFromBottom(false)
    }

    /// Synchronizes SwiftTerm's scrollback `contentSize` & `yDisp` right after a full replay so the viewport lands
    /// at the latest line and upward scrollback is immediately reachable on the very first drag.
    func finishReplayAndScrollToBottom() {
        guard isViewReady else { return }
        let terminal = getTerminal()
        if !terminal.isCurrentBufferAlternate {
            inSwiftTermInternalScroll = true
            isApplyingManagedScroll = true
            scroll(toPosition: 1.0)
            isApplyingManagedScroll = false
            inSwiftTermInternalScroll = false
        }
        scrollToBottom(animated: false)
        setNeedsDisplay(bounds)
    }

    /// Feeds raw bytes while guarding against SwiftTerm's internal `updateScroller()` / `synchronizedOutputChanged`
    /// fighting keyboard bottom insets or yanking a user who scrolled up.
    func feedWithScrollGuard(byteArray: ArraySlice<UInt8>) {
        inSwiftTermInternalScroll = true
        feed(byteArray: byteArray)
        inSwiftTermInternalScroll = false
        settleScrollAfterLiveFeed()
    }

    func feedWithScrollGuard(text: String) {
        inSwiftTermInternalScroll = true
        feed(text: text)
        inSwiftTermInternalScroll = false
        settleScrollAfterLiveFeed()
    }

    /// Ensures the viewport reflects the latest state after feeding live output without ever disturbing a user who
    /// is dragging, decelerating, or reading earlier scrollback.
    func settleScrollAfterLiveFeed() {
        guard isViewReady else { return }
        if isTracking || isDragging || isDecelerating { return }
        if isScrolledFromBottom {
            applyManagedOffsetY(clampedAnchoredOffsetY(), animated: false)
            updateScrolledFromBottomState()
        } else if !getTerminal().isCurrentBufferAlternate {
            applyManagedOffsetY(desiredFollowOffsetY(allowDecreasing: false), animated: false)
            updateScrolledFromBottomState()
        }
    }

    override init(frame: CGRect, font: UIFont? = nil) {
        super.init(frame: frame, font: font)
        isViewReady = true
        // Always prioritize natural iOS touch scrolling over xterm mouse-drag reporting.
        allowMouseReporting = false
        delegate = self
        showsVerticalScrollIndicator = true
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = true
        alwaysBounceHorizontal = false
        isScrollEnabled = true
        isDirectionalLockEnabled = true
        delaysContentTouches = false
        contentInsetAdjustmentBehavior = .never
        changeScrollback(Self.scrollbackLines)
        setupAlternateBufferScroll()
        setupCanvasNavigationGestures()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDismissKeyboardNotification(_:)),
            name: .vibeDismissTerminalKeyboard,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFocusKeyboardNotification(_:)),
            name: .vibeFocusTerminalKeyboard,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEditActionNotification(_:)),
            name: .vibeTerminalEditAction,
            object: nil
        )
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        snapCompletionWork?.cancel()
        NotificationCenter.default.removeObserver(self)
        if let dismissKeyboardObserver { NotificationCenter.default.removeObserver(dismissKeyboardObserver) }
    }

    @objc private func handleDismissKeyboardNotification(_ note: Notification) {
        inputView = nil
        if isFirstResponder {
            _ = resignFirstResponder()
        }
    }

    @objc private func handleFocusKeyboardNotification(_ note: Notification) {
        if let targetID = note.object as? UUID, targetID != paneID { return }
        guard window != nil, !isHidden else { return }
        _ = becomeFirstResponder()
    }

    @objc private func handleEditActionNotification(_ note: Notification) {
        if let targetID = note.object as? UUID, targetID != paneID { return }
        guard window != nil, !isHidden else { return }
        guard let action = note.userInfo?["action"] as? String else { return }
        switch action {
        case "selectAll":
            selectAll(nil)
            setNeedsDisplay(bounds)
        case "copy":
            if selection.active {
                let selected = selection.getSelectedText()
                if !selected.isEmpty {
                    UIPasteboard.general.string = selected
                    selection.selectNone()
                    setNeedsDisplay(bounds)
                    return
                }
            }
            let raw = String(data: getTerminal().getBufferAsData(kind: .active, encoding: .utf8), encoding: .utf8) ?? ""
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                UIPasteboard.general.string = trimmed
            }
        case "paste":
            paste(nil)
        default:
            break
        }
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
        // In alternate-screen TUIs (Antigravity, Codex, tmux, less, vim), yield vertical drags to `altScrollPan`
        // instead of letting UIScrollView's empty bounce steal the gesture and lock upward scrolling.
        if gestureRecognizer === panGestureRecognizer && getTerminal().isCurrentBufferAlternate {
            return false
        }
        if allowOuterScrollHandoff && gestureRecognizer === panGestureRecognizer {
            let v = panGestureRecognizer.velocity(in: self)
            guard abs(v.y) > abs(v.x) else { return false }
            let minOffsetY = -adjustedContentInset.top
            let maxOffsetY = max(minOffsetY, contentSize.height - bounds.height + adjustedContentInset.bottom)
            if maxOffsetY - minOffsetY <= 2 && !canPullToLoadOlderHistory { return false }
            // Finger dragging up (v.y < 0) moves down toward newer lines; if already at bottom, scroll outer canvas.
            if v.y < 0 && contentOffset.y >= maxOffsetY - 2 { return false }
            // Finger dragging down (v.y > 0) reveals older scrollback; if already at top, allow pull-to-load when more history exists, else scroll outer canvas.
            if v.y > 0 && contentOffset.y <= minOffsetY + 2 && !canPullToLoadOlderHistory { return false }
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
        let wasPinned = isScrolledFromBottom
        let savedY = super.contentOffset.y
        inSwiftTermInternalScroll = true
        super.layoutSubviews()
        inSwiftTermInternalScroll = false
        guard bounds.width > 40, bounds.height > 40 else { return }      // not laid out yet
        if !hasInitialBottomSnap {
            hasInitialBottomSnap = true
            scrollToBottom(animated: false)
        } else if isTracking || isDragging || isDecelerating {
            // Never disturb an active touch or momentum coast.
        } else if wasPinned {
            // Preserve the user's exact reading position across any layout/rotation/divider pass.
            let lockedY = max(0, min(maxScrollOffsetY, anchoredOffsetY ?? savedY))
            anchoredOffsetY = lockedY
            applyManagedOffsetY(lockedY, animated: false)
        } else if !getTerminal().isCurrentBufferAlternate {
            applyManagedOffsetY(desiredFollowOffsetY(allowDecreasing: false), animated: false)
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
            makeSymbolKey("arrow.up", label: String(appLocalized: "Up"), action: #selector(sendUp)),
            makeSymbolKey("arrow.down", label: String(appLocalized: "Down"), action: #selector(sendDown)),
            makeSymbolKey("arrow.left", label: String(appLocalized: "Left"), action: #selector(sendLeft)),
            makeSymbolKey("arrow.right", label: String(appLocalized: "Right"), action: #selector(sendRight)),
            makeTextKey(String(appLocalized: "Select All"), action: #selector(selectAllText)),
            makeTextKey(String(appLocalized: "Copy"), action: #selector(copyText)),
            makeTextKey(String(appLocalized: "Paste"), action: #selector(pasteText)),
            makeTextKey("^C", action: #selector(sendCtrlC)),
            ctrlButton,
            makeTextKey("Tab", action: #selector(sendTab)),
            makeTextKey("Home", action: #selector(sendHome)),
            makeTextKey("End", action: #selector(sendEnd)),
            makeTextKey("PgUp", action: #selector(sendPgUp)),
            makeTextKey("PgDn", action: #selector(sendPgDn)),
            makeTextKey("/", action: #selector(sendSlash)),
            makeTextKey("-", action: #selector(sendDash)),
            makeTextKey("|", action: #selector(sendPipe)),
            makeTextKey("~", action: #selector(sendTilde)),
            makeTextKey("^D", action: #selector(sendCtrlD)),
            makeTextKey("^Z", action: #selector(sendCtrlZ)),
            makeTextKey("^L", action: #selector(sendCtrlL)),
        ]
        for item in items { stack.addArrangedSubview(item) }
        scroll.addSubview(stack)

        configureKey(hideButton, symbol: "keyboard.chevron.compact.down")
        hideButton.accessibilityLabel = String(appLocalized: "Hide keyboard")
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
    @objc private func sendCtrlC() { click(); terminalView?.send([0x03]) }
    @objc private func sendCtrlD() { click(); terminalView?.send([0x04]) }
    @objc private func sendCtrlZ() { click(); terminalView?.send([0x1a]) }
    @objc private func sendCtrlL() { click(); terminalView?.send([0x0c]) }
    @objc private func sendHome() { click(); terminalView?.send([0x1b, 0x5b, 0x48]) }
    @objc private func sendEnd() { click(); terminalView?.send([0x1b, 0x5b, 0x46]) }
    @objc private func sendPgUp() { click(); terminalView?.send([0x1b, 0x5b, 0x35, 0x7e]) }
    @objc private func sendPgDn() { click(); terminalView?.send([0x1b, 0x5b, 0x36, 0x7e]) }
    @objc private func selectAllText() {
        click()
        terminalView?.selectAll(nil)
    }
    @objc private func copyText() {
        click()
        guard let tv = terminalView else { return }
        if tv.selection.active {
            let selected = tv.selection.getSelectedText()
            if !selected.isEmpty {
                UIPasteboard.general.string = selected
                tv.selection.selectNone()
                tv.setNeedsDisplay(tv.bounds)
                return
            }
        }
        let raw = String(data: tv.getTerminal().getBufferAsData(kind: .active, encoding: .utf8), encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { UIPasteboard.general.string = trimmed }
    }
    @objc private func pasteText() {
        click()
        terminalView?.paste(nil)
    }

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
    /// Resting height of `TerminalCommandBar` when docked below the canvas (used to compute exact keyboard inset).
    var commandBarHeight: CGFloat = 0
    /// Set to `true` inside scrollable tiled canvases (Stacked, Grid, Main & Stack) so boundary vertical drags hand off to the outer ScrollView.
    var allowOuterScrollHandoff: Bool = false
    var hasMoreHistory: Bool = false
    var isLoadingOlderHistory: Bool = false
    var theme: TerminalTheme = TerminalSettings.shared.theme
    var preserveNativeCLIColors: Bool = TerminalSettings.shared.preserveNativeCLIColors
    var appTheme: AppTheme = TerminalSettings.shared.appTheme
    var fontSize: Double = TerminalSettings.shared.fontSize

    func makeCoordinator() -> Coordinator { Coordinator(pane: pane) }

    func makeUIView(context: Context) -> TerminalContainerView {
        let view = HostTerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular))
        view.paneID = pane.id
        view.allowOuterScrollHandoff = allowOuterScrollHandoff
        let container = TerminalContainerView(terminalView: view)
        container.setCommandBarHeight(showAccessoryBar ? 0 : commandBarHeight)
        container.onRequestOlderHistory = { [pane] in
            Task { await pane.loadOlderHistory() }
        }
        container.setHasMoreHistory(hasMoreHistory || pane.hasMoreHistory, loading: isLoadingOlderHistory || pane.isLoadingOlderHistory)
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.isCurrentlyHidden = isHidden
        coordinator.wasHidden = isHidden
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
        // Cold-start cached snapshot is intentionally fed on the FIRST real `laidOut(cols:rows:)` (not here at
        // `frame = .zero` / 80x24) so it renders at the actual iPhone viewport width without a costly reflow pass.
        return container
    }

    func updateUIView(_ container: TerminalContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isCurrentlyHidden = isHidden
        container.terminalView.paneID = pane.id
        container.terminalView.allowOuterScrollHandoff = allowOuterScrollHandoff
        container.setCommandBarHeight(showAccessoryBar ? 0 : commandBarHeight)
        container.setHasMoreHistory(hasMoreHistory || pane.hasMoreHistory, loading: isLoadingOlderHistory || pane.isLoadingOlderHistory)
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
            container.terminalView.refreshDisplayAfterReveal()
            if !coordinator.isBound {
                // Lazy background tab just became visible: join immediately at its current viewport size!
                coordinator.bindNowIfReady()
            } else {
                coordinator.flushPendingResizeIfNeeded()
                Task { await pane.catchUp() }
            }
        }
        coordinator.wasHidden = isHidden
    }

    private func applyAppearance(to container: TerminalContainerView, context: Context) {
        let view = container.terminalView
        let coordinator = context.coordinator
        if coordinator.appliedTheme != theme || coordinator.appliedPreserveNativeCLIColors != preserveNativeCLIColors {
            coordinator.appliedTheme = theme
            coordinator.appliedPreserveNativeCLIColors = preserveNativeCLIColors
            let fgColor = theme.effectiveForegroundColor(preserveNativeCLIColors: preserveNativeCLIColors)
            let palette = theme.effectiveSwiftTermPalette(preserveNativeCLIColors: preserveNativeCLIColors)
            container.backgroundColor = theme.backgroundColor
            view.applyTerminalColors(
                background: theme.backgroundColor,
                foreground: fgColor,
                palette: palette,
                caret: theme.accentColor,
                selectionBackground: theme.selectionColor,
                isLight: theme.isLight
            )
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
        var appliedPreserveNativeCLIColors: Bool?
        var appliedAppTheme: AppTheme?
        var appliedFontSize: Double?
        var appliedShowAccessoryBar: Bool?
        var wasHidden: Bool = false
        var isCurrentlyHidden: Bool = false
        private(set) var isBound = false
        private var latestLayoutSize: (cols: Int, rows: Int)?
        private var lastSentResize: (cols: Int, rows: Int)?
        private var resizeDebounceTask: Task<Void, Never>?
        /// True only while replayed or cached output is being fed. SwiftTerm answers queries synchronously inside
        /// `feed`, on this (main) thread, so nothing the person types can arrive in between.
        private var replaying = false
        /// True once any live reset/replay/output has arrived for this view (prevents feeding stale cache over live data).
        private var hasReceivedLiveOutput = false
        private var didFeedCachedSnapshot = false

        init(pane: TerminalPane) { self.pane = pane }

        deinit {
            resizeDebounceTask?.cancel()
        }

        /// Feeds the disk-cached terminal snapshot ONCE at real viewport dimensions while still connecting on cold start.
        func feedCachedSnapshotIfNeeded() {
            guard !didFeedCachedSnapshot, !hasReceivedLiveOutput, !pane.isHostConnected,
                  let cached = pane.cachedSnapshot(), !cached.isEmpty else { return }
            didFeedCachedSnapshot = true
            let clean = HostTerminalView.sanitizeReplayForScrollback(cached)
            replaying = true
            defer { replaying = false }
            view?.resetScrollAnchorForReplay()
            view?.feedWithScrollGuard(byteArray: ArraySlice([UInt8](clean)))
            view?.finishReplayAndScrollToBottom()
        }

        /// First visible layout: join the terminal at this size immediately. Hidden background tabs defer binding until
        /// revealed so they never flood the cold-start WebSocket with competing 256KB replays. Later real size changes
        /// (rotation, divider drag) are debounced so transient animations never spam host SIGWINCH redraws.
        func laidOut(cols: Int, rows: Int) {
            latestLayoutSize = (cols, rows)
            if isBound {
                guard !isCurrentlyHidden else { return }
                scheduleDebouncedResize(cols: cols, rows: rows)
            } else if !isCurrentlyHidden {
                feedCachedSnapshotIfNeeded()
                isBound = true
                lastSentResize = (cols, rows)
                Task { await pane.bind(sink: self, cols: cols, rows: rows) }
            }
        }

        func bindNowIfReady() {
            guard !isBound else { return }
            let size: (cols: Int, rows: Int)
            if let latestLayoutSize {
                size = latestLayoutSize
            } else if let view {
                let t = view.getTerminal()
                guard t.cols >= 10, t.rows >= 2 else { return }
                size = (t.cols, t.rows)
            } else {
                return
            }
            feedCachedSnapshotIfNeeded()
            isBound = true
            lastSentResize = size
            Task { await pane.bind(sink: self, cols: size.cols, rows: size.rows) }
        }

        func flushPendingResizeIfNeeded() {
            guard isBound, let size = latestLayoutSize else { return }
            if let last = lastSentResize, last.cols == size.cols, last.rows == size.rows { return }
            scheduleDebouncedResize(cols: size.cols, rows: size.rows)
        }

        private func scheduleDebouncedResize(cols: Int, rows: Int) {
            if let last = lastSentResize, last.cols == cols, last.rows == rows { return }
            resizeDebounceTask?.cancel()
            resizeDebounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled, let self, !self.isCurrentlyHidden else { return }
                self.lastSentResize = (cols, rows)
                self.pane.resize(cols: cols, rows: rows)
            }
        }

        // MARK: TerminalSink

        func feed(_ data: Data) {
            hasReceivedLiveOutput = true
            let wasSnapping = view?.isSnappingToBottom ?? false
            if wasSnapping {
                view?.scrollToBottom(animated: false)
            }
            view?.feedWithScrollGuard(byteArray: ArraySlice([UInt8](data)))
        }

        func feedReplay(_ data: Data) {
            hasReceivedLiveOutput = true
            let clean = HostTerminalView.sanitizeReplayForScrollback(data)
            replaying = true
            defer { replaying = false }
            let userPinned = view?.isScrolledFromBottom ?? false
            view?.feedWithScrollGuard(byteArray: ArraySlice([UInt8](clean)))
            guard !userPinned else { return }
            // Synchronize scrollback contentSize & yDisp and land cleanly at the bottom so upward scrolling works immediately.
            view?.finishReplayAndScrollToBottom()
            DispatchQueue.main.async { [weak view = self.view] in
                guard let view, !view.isTracking, !view.isDragging, !view.isDecelerating, !view.isScrolledFromBottom else { return }
                view.finishReplayAndScrollToBottom()
            }
        }

        func feedHistoryPrepended(_ fullData: Data) {
            hasReceivedLiveOutput = true
            let clean = HostTerminalView.sanitizeReplayForScrollback(fullData)
            replaying = true
            defer { replaying = false }
            view?.replaceBufferPreservingReadingPosition(clean)
        }

        func reset() {
            hasReceivedLiveOutput = true
            view?.resetScrollAnchorForReplay()
            view?.feedWithScrollGuard(text: "\u{1B}c")          // RIS: clear screen and scrollback before the replay
            view?.reapplyTerminalColorsIfNeeded()
        }

        // MARK: TerminalViewDelegate

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            if replaying { return }   // an answer to a query in old output (see feedReplay)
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
