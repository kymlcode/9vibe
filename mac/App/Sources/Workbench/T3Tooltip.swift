import AppKit
import SwiftUI

/// Preferred placement side matching T3 Code `TooltipPopup` (`apps/web/src/components/ui/tooltip.tsx`).
enum T3TooltipSide: Equatable {
    case top
    case bottom
    case left
    case right
}

/// Context-appropriate desktop cursor roles across the entire macOS app.
enum T3CursorKind: Equatable {
    case pointingHand
    case iBeam
    case resizeLeftRight
    case resizeUpDown
    case arrow

    var nsCursor: NSCursor {
        switch self {
        case .pointingHand: .pointingHand
        case .iBeam: .iBeam
        case .resizeLeftRight: .resizeLeftRight
        case .resizeUpDown: .resizeUpDown
        case .arrow: .arrow
        }
    }
}

/// 1:1 port of T3 Code's `SharedTooltipProvider` + `TooltipPopup` + `Button` (`cursor-pointer`) system
/// (`apps/web/src/components/ui/shared-tooltip.tsx`, `tooltip.tsx`, `button.tsx`).
///
/// Design invariants matching T3 Code verbatim:
/// - **Single shared tooltip popup** across the entire desktop app (never two overlapping tooltips).
/// - **Exact Base UI / T3 timing**: `OPEN_DELAY_MS = 600ms`, `REOPEN_WINDOW_MS = 400ms` (instant jump when moving
///   across adjacent buttons), `CLOSE_GRACE_MS = 100ms`, instant dismiss on pointer down / scroll / key press / unmount.
/// - **Non-activating floating `NSPanel`** (`ignoresMouseEvents = true`, `level = .popUpMenu`) so it never clips
///   inside `ScrollView` / `SplitView` / `Popover` and never steals key focus.
/// - **Native `NSCursor.pointingHand`** via `resetCursorRects()` + `.cursorUpdate` tracking area (zero `NSCursor.push/pop` leaks).
@MainActor
final class T3TooltipController {
    static let shared = T3TooltipController()

    // Exact constants from T3 Code `shared-tooltip.tsx:22-25` & comfortable pointer clearance
    private let openDelay: TimeInterval = 0.60
    private let reopenWindow: TimeInterval = 0.40
    private let closeGrace: TimeInterval = 0.10
    private let collisionPadding: CGFloat = 8
    private let sideOffset: CGFloat = 12
    private let bottomSideOffset: CGFloat = 15
    private let panelShadowPad: CGFloat = 14

    struct Entry {
        let label: LocalizedStringKey
        let verbatimText: String?
        let shortcut: String?
        let side: T3TooltipSide
        let contentKey: String
    }

    fileprivate final class PanelContentModel: ObservableObject {
        @Published var entry: Entry?
        @Published var visible: Bool = false
        @Published var instant: Bool = false
    }

    private let contentModel = PanelContentModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<T3TooltipBubbleHostView>?

    private weak var activeAnchor: NSView?
    private var activeEntry: Entry?
    private var isOpen = false
    private var lastClosedAt: TimeInterval = 0

    private weak var pendingAnchor: NSView?
    private var pendingEntry: Entry?
    private var openWorkItem: DispatchWorkItem?
    private var closeWorkItem: DispatchWorkItem?

    private struct HoveredCursorRecord {
        weak var view: NSView?
        let cursor: T3CursorKind
    }

    private var hoveredCursors: [HoveredCursorRecord] = []
    private var activeDragCursor: T3CursorKind?
    private var modalShieldCount = 0
    private var eventMonitor: Any?

    private init() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.dismissImmediately()
            }
            return event
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissImmediately()
            }
        }
    }

    // MARK: - Context-aware cursor tracking & modal I-beam suppression (zero push/pop leaks)

    private func pruneHoveredCursors() {
        hoveredCursors.removeAll { rec in
            guard let v = rec.view else { return true }
            return v.window == nil || v.isHiddenOrHasHiddenAncestor
        }
    }

    /// True whenever a modal dialog overlay is open, a splitter drag is in progress, OR the pointer is hovering
    /// a non-text interactive control (button, tab, menu, splitter, or disabled arrow target), telling underlying
    /// `NSTextView`s (`AutoSizingMessageNSTextView`, `ComposerNSTextView`) never to emit `.iBeam`.
    var shouldSuppressTextCursor: Bool {
        if modalShieldCount > 0 || activeDragCursor != nil {
            return true
        }
        pruneHoveredCursors()
        return hoveredCursors.contains { $0.cursor != .iBeam }
    }

    var isHoveringPointerTarget: Bool {
        pruneHoveredCursors()
        return hoveredCursors.contains { $0.cursor == .pointingHand }
    }

    func restoreExpectedCursor() {
        if let drag = activeDragCursor {
            drag.nsCursor.set()
            return
        }
        pruneHoveredCursors()
        if let top = hoveredCursors.last {
            top.cursor.nsCursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func beginSplitterDrag(_ cursor: T3CursorKind) {
        dismissImmediately()
        activeDragCursor = cursor
        cursor.nsCursor.set()
    }

    func endSplitterDrag() {
        guard activeDragCursor != nil else { return }
        activeDragCursor = nil
        restoreExpectedCursor()
    }

    func pushModalShield() {
        modalShieldCount += 1
        dismissImmediately()
        hoveredCursors.removeAll()
        NSCursor.arrow.set()
        for win in NSApp.windows where win.isVisible {
            win.discardCursorRects()
            if let cv = win.contentView {
                win.invalidateCursorRects(for: cv)
            }
        }
    }

    func popModalShield() {
        modalShieldCount = max(0, modalShieldCount - 1)
        restoreExpectedCursor()
        for win in NSApp.windows where win.isVisible {
            win.discardCursorRects()
            if let cv = win.contentView {
                win.invalidateCursorRects(for: cv)
            }
        }
    }

    func registerCursorEnter(_ view: NSView, cursor: T3CursorKind) {
        pruneHoveredCursors()
        hoveredCursors.removeAll { $0.view === view }
        hoveredCursors.append(HoveredCursorRecord(view: view, cursor: cursor))
        restoreExpectedCursor()
    }

    func registerPointerEnter(_ view: NSView) {
        registerCursorEnter(view, cursor: .pointingHand)
    }

    func registerPointerExit(_ view: NSView) {
        hoveredCursors.removeAll { $0.view === view || $0.view == nil }
        restoreExpectedCursor()
    }

    // MARK: - Shared tooltip lifecycle (exact 1:1 `shared-tooltip.tsx`)

    func hover(anchor: NSView, entry: Entry) {
        cancelTimers()

        let now = ProcessInfo.processInfo.systemUptime
        let withinReopenWindow = (now - lastClosedAt) < reopenWindow

        if isOpen || withinReopenWindow {
            showNow(anchor: anchor, entry: entry, instant: isOpen)
            return
        }

        pendingAnchor = anchor
        pendingEntry = entry
        let work = DispatchWorkItem { [weak self, weak anchor] in
            guard let self, let anchor, anchor.window != nil, self.pendingAnchor === anchor else { return }
            self.pendingAnchor = nil
            self.pendingEntry = nil
            self.showNow(anchor: anchor, entry: entry, instant: false)
        }
        openWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + openDelay, execute: work)
    }

    func refresh(anchor: NSView, entry: Entry) {
        if pendingAnchor === anchor {
            pendingEntry = entry
        }
        guard isOpen, activeAnchor === anchor else { return }
        if activeEntry?.contentKey == entry.contentKey && activeEntry?.side == entry.side {
            return
        }
        activeEntry = entry
        contentModel.entry = entry
        positionPanel(for: anchor, side: entry.side)
    }

    func leave(anchor: NSView) {
        if pendingAnchor === anchor {
            cancelTimers()
            return
        }
        guard activeAnchor === anchor, isOpen else { return }
        cancelTimers()
        let work = DispatchWorkItem { [weak self, weak anchor] in
            guard let self, self.activeAnchor === anchor, self.isOpen else { return }
            self.lastClosedAt = ProcessInfo.processInfo.systemUptime
            self.hideAnimated()
        }
        closeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + closeGrace, execute: work)
    }

    func release(anchor: NSView) {
        registerPointerExit(anchor)
        if pendingAnchor === anchor {
            cancelTimers()
        }
        if activeAnchor === anchor {
            cancelTimers()
            hideImmediately()
        }
    }

    func dismissImmediately() {
        cancelTimers()
        if isOpen {
            lastClosedAt = 0
            hideImmediately()
        }
    }

    // MARK: - Panel presentation

    private func cancelTimers() {
        openWorkItem?.cancel()
        openWorkItem = nil
        pendingAnchor = nil
        pendingEntry = nil
        closeWorkItem?.cancel()
        closeWorkItem = nil
    }

    private func ensurePanel() -> (NSPanel, NSHostingView<T3TooltipBubbleHostView>) {
        if let panel, let hostingView {
            return (panel, hostingView)
        }
        let host = NSHostingView(rootView: T3TooltipBubbleHostView(model: contentModel, pad: panelShadowPad))
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 36),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.level = .popUpMenu
        p.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        p.contentView = host
        self.panel = p
        self.hostingView = host
        return (p, host)
    }

    private func showNow(anchor: NSView, entry: Entry, instant: Bool) {
        guard let anchorWindow = anchor.window, anchorWindow.isVisible else { return }
        let (panel, _) = ensurePanel()
        panel.appearance = anchorWindow.effectiveAppearance

        activeAnchor = anchor
        activeEntry = entry
        isOpen = true

        contentModel.instant = instant
        contentModel.entry = entry
        contentModel.visible = false

        positionPanel(for: anchor, side: entry.side)
        if panel.parent !== anchorWindow {
            panel.parent?.removeChildWindow(panel)
            anchorWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)

        if instant {
            contentModel.visible = true
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                contentModel.visible = true
            }
        }
    }

    private func hideAnimated() {
        isOpen = false
        activeAnchor = nil
        activeEntry = nil
        withAnimation(.easeOut(duration: 0.09)) {
            contentModel.visible = false
        }
        let closingPanel = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
            guard let self, !self.isOpen else { return }
            closingPanel?.parent?.removeChildWindow(closingPanel!)
            closingPanel?.orderOut(nil)
        }
    }

    private func hideImmediately() {
        isOpen = false
        activeAnchor = nil
        activeEntry = nil
        contentModel.instant = true
        contentModel.visible = false
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }

    private func positionPanel(for anchor: NSView, side: T3TooltipSide) {
        guard let anchorWindow = anchor.window else { return }
        let (panel, host) = ensurePanel()
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let bubbleW = max(24, fitting.width - panelShadowPad * 2)
        let bubbleH = max(20, fitting.height - panelShadowPad * 2)

        let rectInWindow = anchor.convert(anchor.bounds, to: nil)
        let anchorScreen = anchorWindow.convertToScreen(rectInWindow)

        let screenBounds = (anchorWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Prefer staying inside the anchor window vertically when possible (matching T3 Code collision padding),
        // falling back to screen visible frame if the window is tiny (e.g. a compact popover).
        let clampBounds = anchorWindow.frame.width > 240 && anchorWindow.frame.height > 120
            ? anchorWindow.frame.intersection(screenBounds)
            : screenBounds
        let safe = clampBounds.insetBy(dx: collisionPadding, dy: collisionPadding)

        func origin(for candidate: T3TooltipSide) -> NSPoint {
            switch candidate {
            case .top:
                return NSPoint(
                    x: anchorScreen.midX - bubbleW / 2,
                    y: anchorScreen.maxY + sideOffset
                )
            case .bottom:
                return NSPoint(
                    x: anchorScreen.midX - bubbleW / 2,
                    y: anchorScreen.minY - bottomSideOffset - bubbleH
                )
            case .left:
                return NSPoint(
                    x: anchorScreen.minX - sideOffset - bubbleW,
                    y: anchorScreen.midY - bubbleH / 2
                )
            case .right:
                return NSPoint(
                    x: anchorScreen.maxX + sideOffset,
                    y: anchorScreen.midY - bubbleH / 2
                )
            }
        }

        // Auto-flip along primary axis when preferred side would clip outside bounds (exact Base UI flip).
        var chosen = side
        let primary = origin(for: side)
        switch side {
        case .top where primary.y + bubbleH > safe.maxY:
            chosen = .bottom
        case .bottom where primary.y < safe.minY:
            chosen = .top
        case .left where primary.x < safe.minX:
            chosen = .right
        case .right where primary.x + bubbleW > safe.maxX:
            chosen = .left
        default:
            break
        }

        var bubbleOrigin = origin(for: chosen)
        // Clamp cross-axis cleanly inside screen bounds so it never clips off-edge.
        let screenSafe = screenBounds.insetBy(dx: collisionPadding, dy: collisionPadding)
        bubbleOrigin.x = min(max(bubbleOrigin.x, screenSafe.minX), max(screenSafe.minX, screenSafe.maxX - bubbleW))
        bubbleOrigin.y = min(max(bubbleOrigin.y, screenSafe.minY), max(screenSafe.minY, screenSafe.maxY - bubbleH))

        let panelFrame = NSRect(
            x: round(bubbleOrigin.x - panelShadowPad),
            y: round(bubbleOrigin.y - panelShadowPad),
            width: ceil(bubbleW + panelShadowPad * 2),
            height: ceil(bubbleH + panelShadowPad * 2)
        )
        panel.setFrame(panelFrame, display: true)
    }
}

/// Exact 1:1 visual styling of T3 Code `TooltipPopup` (`rounded-md`, `px-2 py-1`, `text-xs`, `max-w-80`,
/// `border bg-popover text-popover-foreground shadow-md/5`, subtle `scale-98` + `opacity` entrance).
private struct T3TooltipBubbleHostView: View {
    @ObservedObject var model: T3TooltipController.PanelContentModel
    let pad: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let entry = model.entry {
                HStack(spacing: 6) {
                    if let verbatim = entry.verbatimText {
                        Text(verbatim)
                    } else {
                        Text(entry.label)
                    }
                    if let shortcut = entry.shortcut, !shortcut.isEmpty {
                        Text(shortcut)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(
                                Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.07),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                    }
                }
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(WorkbenchTheme.popoverSurface(for: colorScheme))
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.14),
                            radius: 8,
                            x: 0,
                            y: 3
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.11),
                            lineWidth: 0.75
                        )
                )
                .scaleEffect(model.visible ? 1.0 : 0.98)
                .opacity(model.visible ? 1.0 : 0.0)
                .animation(model.instant ? nil : .easeOut(duration: 0.12), value: model.visible)
            }
        }
        .padding(pad)
        .fixedSize()
        .appLanguage()
    }
}

// MARK: - AppKit Hover + Cursor Tracking Overlay (100% click-through)

private final class T3HoverTrackingNSView: NSView {
    var entry: T3TooltipController.Entry?
    var cursorKind: T3CursorKind = .pointingHand {
        didSet {
            guard oldValue != cursorKind else { return }
            window?.invalidateCursorRects(for: self)
            if isPointerInside && effectiveCursor != nil {
                T3TooltipController.shared.registerCursorEnter(self, cursor: effectiveCursor!)
            }
        }
    }
    var showArrowWhenDisabled: Bool = false {
        didSet {
            guard oldValue != showArrowWhenDisabled else { return }
            window?.invalidateCursorRects(for: self)
        }
    }
    var trackingEnabled: Bool = true {
        didSet {
            guard oldValue != trackingEnabled else { return }
            window?.invalidateCursorRects(for: self)
            if isPointerInside {
                if let cur = effectiveCursor {
                    T3TooltipController.shared.registerCursorEnter(self, cursor: cur)
                    if !trackingEnabled {
                        T3TooltipController.shared.leave(anchor: self)
                    }
                } else {
                    isPointerInside = false
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        T3TooltipController.shared.release(anchor: self)
                    }
                }
            }
        }
    }

    private var effectiveCursor: T3CursorKind? {
        if trackingEnabled { return cursorKind }
        if showArrowWhenDisabled { return .arrow }
        return nil
    }

    private var trackingAreaRef: NSTrackingArea?
    private var isPointerInside = false

    override var isOpaque: Bool { false }

    /// Fully click-through so SwiftUI `Button`, `Menu`, `.popover`, drag gestures, and context menus work untouched.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let cur = effectiveCursor {
            addCursorRect(bounds, cursor: cur.nsCursor)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        var opts: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .cursorUpdate,
            .activeInActiveApp,
            .inVisibleRect
        ]
        // Detect pointer already resting inside this view when it appears or lays out.
        if let win = window {
            let locInWindow = win.mouseLocationOutsideOfEventStream
            let locInSelf = convert(locInWindow, from: nil)
            if bounds.contains(locInSelf) && !isHiddenOrHasHiddenAncestor {
                opts.insert(.assumeInside)
                if let cur = effectiveCursor, !isPointerInside {
                    isPointerInside = true
                    T3TooltipController.shared.registerCursorEnter(self, cursor: cur)
                }
            }
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: opts,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if let cur = effectiveCursor {
            cur.nsCursor.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard let cur = effectiveCursor else { return }
        isPointerInside = true
        // Synchronous cursor switch eliminates Swift Concurrency frame lag.
        T3TooltipController.shared.registerCursorEnter(self, cursor: cur)
        if trackingEnabled, let currentEntry = entry {
            T3TooltipController.shared.hover(anchor: self, entry: currentEntry)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let cur = effectiveCursor else { return }
        if !isPointerInside {
            isPointerInside = true
            T3TooltipController.shared.registerCursorEnter(self, cursor: cur)
            if trackingEnabled, let currentEntry = entry {
                T3TooltipController.shared.hover(anchor: self, entry: currentEntry)
            }
        } else if NSCursor.current != cur.nsCursor {
            T3TooltipController.shared.restoreExpectedCursor()
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard isPointerInside else { return }
        isPointerInside = false
        T3TooltipController.shared.registerPointerExit(self)
        T3TooltipController.shared.leave(anchor: self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            T3TooltipController.shared.release(anchor: self)
        }
    }

    deinit {
        // Safety net if deallocated while hovered
        if isPointerInside {
            Task { @MainActor in
                T3TooltipController.shared.dismissImmediately()
            }
        }
    }
}

private struct T3HoverTrackingRepresentable: NSViewRepresentable {
    let entry: T3TooltipController.Entry?
    let cursorKind: T3CursorKind
    let enabled: Bool
    let showArrowWhenDisabled: Bool

    func makeNSView(context: Context) -> T3HoverTrackingNSView {
        let view = T3HoverTrackingNSView(frame: .zero)
        view.entry = entry
        view.cursorKind = cursorKind
        view.showArrowWhenDisabled = showArrowWhenDisabled
        view.trackingEnabled = enabled
        return view
    }

    func updateNSView(_ nsView: T3HoverTrackingNSView, context: Context) {
        nsView.entry = entry
        nsView.cursorKind = cursorKind
        nsView.showArrowWhenDisabled = showArrowWhenDisabled
        nsView.trackingEnabled = enabled
        if enabled, let entry {
            T3TooltipController.shared.refresh(anchor: nsView, entry: entry)
        }
    }
}

// MARK: - SwiftUI View Modifiers

private struct T3TooltipModifier: ViewModifier {
    let entry: T3TooltipController.Entry?
    let cursorKind: T3CursorKind
    let enabled: Bool
    @Environment(\.isEnabled) private var envEnabled

    func body(content: Content) -> some View {
        let active = enabled && envEnabled
        content.overlay {
            T3HoverTrackingRepresentable(
                entry: entry,
                cursorKind: cursorKind,
                enabled: active,
                showArrowWhenDisabled: enabled && !envEnabled
            )
            .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Attaches T3 Code's pointing-hand cursor AND shared floating hover tooltip (localized key).
    func t3Tooltip(
        _ text: LocalizedStringKey,
        shortcut: String? = nil,
        side: T3TooltipSide = .top,
        enabled: Bool = true
    ) -> some View {
        let key = "\(String(describing: text))|\(shortcut ?? "")"
        let entry = T3TooltipController.Entry(
            label: text,
            verbatimText: nil,
            shortcut: shortcut,
            side: side,
            contentKey: key
        )
        return modifier(T3TooltipModifier(entry: entry, cursorKind: .pointingHand, enabled: enabled))
    }

    /// Attaches T3 Code's pointing-hand cursor AND shared floating hover tooltip (dynamic runtime string).
    func t3Tooltip(
        verbatim text: String,
        shortcut: String? = nil,
        side: T3TooltipSide = .top,
        enabled: Bool = true
    ) -> some View {
        let entry = T3TooltipController.Entry(
            label: LocalizedStringKey(text),
            verbatimText: text,
            shortcut: shortcut,
            side: side,
            contentKey: "\(text)|\(shortcut ?? "")"
        )
        return modifier(T3TooltipModifier(entry: entry, cursorKind: .pointingHand, enabled: enabled && !text.isEmpty))
    }

    /// Attaches T3 Code's pointing-hand cursor only (for clickable cards/rows/controls that don't need a tooltip).
    func t3PointerCursor(enabled: Bool = true) -> some View {
        modifier(T3TooltipModifier(entry: nil, cursorKind: .pointingHand, enabled: enabled))
    }

    /// Attaches native I-beam text cursor to text inputs and selectable text containers.
    func t3IBeamCursor(enabled: Bool = true) -> some View {
        modifier(T3TooltipModifier(entry: nil, cursorKind: .iBeam, enabled: enabled))
    }

    /// Attaches any `T3CursorKind` (such as `.resizeLeftRight` / `.resizeUpDown`) via AppKit tracking rects with zero push/pop leaks.
    func t3Cursor(_ kind: T3CursorKind, enabled: Bool = true) -> some View {
        modifier(T3TooltipModifier(entry: nil, cursorKind: kind, enabled: enabled))
    }

    /// CSS `group-hover` for a whole row: reports whether the pointer is anywhere inside this view's frame
    /// (including gaps between children, empty space and children that are currently invisible).
    ///
    /// SwiftUI's `.onHover` follows hit-testing, so a `VStack` gap or an `opacity(0)` action row is "outside":
    /// moving from a message bubble down to its hover actions crossed the gap, the row faded out, became
    /// non-hit-testable and could never be reached (the "actions flash and vanish" bug). This tracker is a
    /// geometric AppKit `NSTrackingArea` on a click-through background view, so overlays (`NSTextView`,
    /// tooltip tracking views, the tooltip panel) can never produce exit/enter loops.
    func t3GroupHover(_ onChange: @escaping (Bool) -> Void) -> some View {
        background(T3GroupHoverRegion(onChange: onChange).allowsHitTesting(false))
    }
}

// MARK: - Group hover region (CSS `group` + `group-hover:`)

private struct T3GroupHoverRegion: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> T3GroupHoverNSView {
        let view = T3GroupHoverNSView(frame: .zero)
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: T3GroupHoverNSView, context: Context) {
        nsView.onChange = onChange
    }

    static func dismantleNSView(_ nsView: T3GroupHoverNSView, coordinator: ()) {
        nsView.onChange = nil
    }
}

final class T3GroupHoverNSView: NSView {
    var onChange: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?
    private(set) var isPointerInside = false

    override var isOpaque: Bool { false }

    /// Fully click-through: the region only observes the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let inside = pointerIsInside()
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
        if inside { opts.insert(.assumeInside) }
        let area = NSTrackingArea(rect: .zero, options: opts, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
        // Layout/scroll moved the frame under a resting pointer: resync without waiting for a mouse move.
        setInside(inside, deferred: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setInside(window == nil ? false : pointerIsInside(), deferred: true)
    }

    override func mouseEntered(with event: NSEvent) {
        setInside(true, deferred: false)
    }

    override func mouseExited(with event: NSEvent) {
        setInside(false, deferred: false)
    }

    private func pointerIsInside() -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor, NSApp.isActive else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return visibleRect.contains(point)
    }

    private func setInside(_ inside: Bool, deferred: Bool) {
        guard inside != isPointerInside else { return }
        isPointerInside = inside
        guard deferred else {
            onChange?(inside)
            return
        }
        // Never mutate SwiftUI state from inside a layout/update pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPointerInside == inside else { return }
            self.onChange?(inside)
        }
    }
}
