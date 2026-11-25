import Foundation
import Network
import Observation
import UIKit
import VibeTransport

/// What the remote desktop screen shows and does: starts and stops the stream with the app and the connection, owns the
/// picture, and turns gestures and keys into `RemoteDesktopSession` calls. The protocol lives in `RemoteDesktopSession` and
/// the rules (sticky modifiers, refused keys, text splitting, gesture classification) in `VibeTransport`; this decides what
/// the app does around them.
///
/// Everything that acts on the computer is refused here too unless the picture is showing; the session refuses as well.
@MainActor @Observable
final class RemoteDesktopModel {
    enum Mode: String { case touchpad, direct }

    /// What the overlay says. `.none` while frames flow.
    enum Notice: Equatable {
        case none
        case connecting
        /// Nothing yet after a while. NOT a failure: the computer may be slow, or may lack the permissions.
        case stillWaiting
        case reconnecting
        /// Nothing arrived for a minute: almost always a missing Screen Recording or Accessibility permission.
        case nothingArrived
        /// The computer said it cannot share its screen; the text is the computer's own and shown as plain text.
        case computerRefused(String?)
    }

    private static let modeKey = "remoteDesktopMode"
    private static let controlKey = "remoteDesktopControlShortcuts"
    private static let qualityKey = "remoteDesktopQualityMode"

    @ObservationIgnored let host: HostSession
    @ObservationIgnored private let desktop: RemoteDesktopSession
    @ObservationIgnored let renderer = DesktopRenderer()

    var mode: Mode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) } }
    /// Copy and Paste send Ctrl instead of Cmd (a Windows or Linux computer).
    var controlShortcuts: Bool { didSet { UserDefaults.standard.set(controlShortcuts, forKey: Self.controlKey) } }
    /// User-selected clarity mode (Auto defaults to Ultra HD on good networks and steps down only on congestion).
    private(set) var qualityMode: RemoteDesktopSession.QualityMode
    /// Concrete clarity tier currently active (reflects host's live `stream-quality` in Auto mode, or the chosen preset).
    private(set) var activeQualityTier: RemoteDesktopSession.QualityTier = .ultra
    /// Last smoothed frame-ack RTT reported by the host (ms), if available.
    private(set) var streamRttMs: Int?
    private(set) var screen: RemoteDesktopSession.ScreenInfo?
    private(set) var monitors: [RemoteDesktopSession.Monitor] = []
    private(set) var activeMonitor: Int?
    private(set) var desktopState: RemoteDesktopSession.State = .idle
    /// Where the pointer is, percent of the screen. In touchpad mode this is what the cursor mark shows.
    private(set) var cursor = CGPoint(x: 50, y: 50)
    /// What an input method is composing right now (pinyin before a character is chosen); "" when nothing. Never sent to the computer.
    var composing = ""
    var keyboardVisible = false {
        didSet { if !keyboardVisible { disarm(.keyboardHidden) } }          // an armed modifier must not wait behind a hidden keyboard
    }
    /// Modifiers waiting for the next key, in the order the computer receives them. Empty again after that key, after
    /// `ModifierLatch.defaultLifetime`, and whenever the keyboard is hidden, the app leaves, or the connection changes.
    private(set) var armed: [RemoteDesktopSession.Modifier] = []
    /// A notice shown for a moment: a key the phone refused to send, or input the computer refused (a full queue).
    private(set) var refusedKey: String?
    /// Bumped to make the view re-fit the picture to the window.
    private(set) var fitRequest = 0
    /// Bumped to scale the picture to fill 100% of the screen (immersive maximized mode).
    private(set) var fillRequest = 0

    @ObservationIgnored private var viewer: (width: Double, dpr: Double)?
    @ObservationIgnored private var relativeZoom = 1.0
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var obscured = false
    @ObservationIgnored private var foreground = true
    /// The rules for what may act on the computer and when armed modifiers clear (`DesktopControls`, unit tested).
    @ObservationIgnored private var controls = DesktopControls()
    @ObservationIgnored private var latchTimer: Task<Void, Never>?
    @ObservationIgnored private var refusalTimer: Task<Void, Never>?
    @ObservationIgnored private var lastResync = Date.distantPast
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var isNetworkConstrained = false
    @ObservationIgnored private var hostReportedQuality = false
    @ObservationIgnored private var graceStopTask: Task<Void, Never>?
    /// Keep the remote screen stream warm briefly when switching tabs (Workspaces <-> Canvas <-> Remote Desktop)
    /// so returning within 20 seconds is 0ms instant with zero capture restart; after 20s it pauses to save battery
    /// while keeping the last rendered screen cached in `renderer`!
    @ObservationIgnored var hiddenGraceSeconds: TimeInterval = 20.0
    /// True once at least one live frame has been painted into `renderer` for the current connection.
    private(set) var hasCachedFrame = false

    /// Observed by the view (controls is not): the same fact as `controls.allowsInput`, which the key rules use.
    var isStreaming: Bool { desktopState == .streaming }

    /// The app is the active scene (not inactive, not in the background). A held hardware key stops repeating otherwise.
    @ObservationIgnored private(set) var sceneActive = true

    /// Key repeat of a held hardware key may go on only while the picture is showing and the app is active.
    var mayRepeatKeys: Bool { isStreaming && sceneActive }

    func sceneChanged(active: Bool) { sceneActive = active }

    var notice: Notice {
        if host.phase != .connected {
            if hasCachedFrame && (host.isReconnecting || host.isRetrying) {
                return .none
            }
            return .reconnecting
        }
        switch desktopState {
        case .idle, .waitingForHost:
            // When we already hold a cached rendered desktop frame from this session, display it immediately
            // with zero "Connecting / Reconnecting" blocker while Frame 1 silently refreshes over it!
            return hasCachedFrame ? .none : .connecting
        case .stillWaiting: return hasCachedFrame ? .none : .stillWaiting
        case .streaming: return .none
        case .unavailable(.noFrames): return .nothingArrived
        case .unavailable(.hostUnavailable): return .computerRefused(nil)
        case .unavailable(.captureFailed(let text)): return .computerRefused(text)
        }
    }

    init(host: HostSession) {
        self.host = host
        desktop = host.remoteDesktop
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(Mode.init(rawValue:)) ?? .touchpad
        controlShortcuts = UserDefaults.standard.bool(forKey: Self.controlKey)
        let savedQuality = UserDefaults.standard.string(forKey: Self.qualityKey)
            .flatMap(RemoteDesktopSession.QualityMode.init(rawValue:)) ?? .auto
        qualityMode = savedQuality
        activeQualityTier = savedQuality.fixedTier ?? .ultra
    }

    // MARK: lifecycle

    /// The screen is on display. Streaming starts as soon as the view's size is known (unless hidden in the workspace).
    func appeared(hidden: Bool = false) {
        // Wired here, not in init: SwiftUI may build a view (and so a model) that is never shown, and it must not take over the session.
        desktop.begin(owner: self)
        desktop.onBatch = { [weak self] batch in self?.renderer.draw(batch) }
        desktop.onStateChange = { [weak self] state in
            guard let self else { return }
            self.desktopState = state
            if state == .streaming { self.hasCachedFrame = true }
            self.controls.streamingChanged(state)
            if !self.controls.allowsInput { self.armed = [] }
        }
        desktop.onInputRejected = { [weak self] in self?.showNotice(String(localized: "The computer is still busy typing. Some input was dropped.")) }
        desktop.onScreen = { [weak self] info in self?.screenChanged(info) }
        desktop.onReset = { [weak self] in
            guard let self, let screen = self.screen else { return }
            self.renderer.reset(width: screen.width, height: screen.height)
        }
        desktop.onMonitors = { [weak self] in
            guard let self else { return }
            self.monitors = self.desktop.monitors
            self.activeMonitor = self.desktop.activeMonitorIndex
        }
        desktop.onQualityChange = { [weak self] info in
            guard let self else { return }
            self.hostReportedQuality = true
            self.activeQualityTier = info.tier
            self.streamRttMs = info.rttMs
        }
        startNetworkMonitor()
        obscured = hidden
        visible = true
        UIApplication.shared.isIdleTimerDisabled = !obscured
        startIfPossible()
    }

    /// Hidden behind another tab, Canvas, or a maximised block: keep the stream warm for `hiddenGraceSeconds`
    /// so fast page switches are 0ms instant, then pause capture while keeping the cached desktop frame in `renderer`.
    func hiddenChanged(_ hidden: Bool) {
        guard obscured != hidden else { return }
        obscured = hidden
        if hidden { disarm(.screenClosed) }
        if hidden {
            UIApplication.shared.isIdleTimerDisabled = false
            graceStopTask?.cancel()
            let delay = hiddenGraceSeconds
            graceStopTask = Task { [weak self] in
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard !Task.isCancelled, let self, self.obscured, self.desktop.isOwner(self) else { return }
                self.desktop.stop()
            }
        } else {
            graceStopTask?.cancel()
            graceStopTask = nil
            // Reclaim session ownership if another view (e.g. a Canvas desktop block) temporarily took over.
            if !desktop.isOwner(self) {
                appeared(hidden: false)
                renderer.markDirtyForReattach()
                return
            }
            UIApplication.shared.isIdleTimerDisabled = true
            renderer.markDirtyForReattach()
            if desktopState == .idle {
                startIfPossible()
            } else if desktopState == .streaming {
                // Ask host for a fresh crisp frame right away when returning to Remote Desktop.
                try? desktop.boostStream()
            }
        }
    }

    /// Only the current owner stops the session: a screen that closes after a newer one opened leaves the newer one alone.
    func disappeared() {
        visible = false
        graceStopTask?.cancel()
        graceStopTask = nil
        stopNetworkMonitor()
        disarm(.screenClosed)
        // An older screen that closes after a newer one opened leaves the idle timer and the stream to the newer one.
        guard desktop.isOwner(self) else { return }
        UIApplication.shared.isIdleTimerDisabled = false
        desktop.end(owner: self)
    }

    /// Explicitly clears cached state when the underlying host disconnects cleanly.
    func resetCachedState() {
        graceStopTask?.cancel()
        graceStopTask = nil
        hasCachedFrame = false
        desktopState = .idle
    }

    /// Switches stream clarity mode (Auto / Ultra HD / HD / Standard / Smooth) immediately and persists the choice.
    func selectQuality(_ next: RemoteDesktopSession.QualityMode) {
        qualityMode = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.qualityKey)
        hostReportedQuality = false
        activeQualityTier = next.fixedTier ?? (isNetworkConstrained ? .standard : .ultra)
        guard desktop.isOwner(self) else { return }
        try? desktop.setQuality(effectiveWireQuality)
    }

    /// Effective quality sent on the wire: when on Auto + iOS Low Data Mode (constrained), hint `.standard` even to
    /// older hosts; on any normal/good network, `.auto` starts at Ultra HD (100%, q=92) and lets host RTT adapt smoothly.
    private var effectiveWireQuality: RemoteDesktopSession.QualityMode {
        if qualityMode == .auto && isNetworkConstrained { return .standard }
        return qualityMode
    }

    private func startNetworkMonitor() {
        stopNetworkMonitor()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let constrained = path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.isNetworkConstrained != constrained
                self.isNetworkConstrained = constrained
                if self.qualityMode == .auto && !self.hostReportedQuality {
                    self.activeQualityTier = constrained ? .standard : .ultra
                }
                if changed && self.qualityMode == .auto && self.desktop.isOwner(self) && self.desktopState != .idle {
                    try? self.desktop.setQuality(self.effectiveWireQuality)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "cc.9vibe.desktop.netpath", qos: .utility))
        pathMonitor = monitor
    }

    private func stopNetworkMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    /// The view knows its width (points) and the screen scale; the host picks how sharp to encode from them.
    func viewportChanged(width: Double, dpr: Double) {
        guard width > 0 else { return }
        let first = viewer == nil
        let widthChanged = viewer.map { abs($0.width - width) > 0.5 } ?? true
        viewer = (width, dpr)
        if first { startIfPossible() } else if widthChanged, desktop.isOwner(self) {
            // Rotation: the host picks its sharpness from the width, so it has to hear about the new one.
            try? desktop.setViewport(zoom: relativeZoom, viewerWidth: width, dpr: dpr, quality: effectiveWireQuality)
        }
    }

    func zoomChanged(relativeZoom zoom: Double) {
        relativeZoom = zoom
        guard let viewer, desktop.isOwner(self), desktopState != .idle else { return }
        try? desktop.setViewport(zoom: zoom, viewerWidth: viewer.width, dpr: viewer.dpr, quality: effectiveWireQuality)
    }

    /// Background: stop streaming (the host sends nothing and frees its buffers). Foreground: start again.
    func appPhaseChanged(background: Bool) {
        foreground = !background
        disarm(.appLeftForeground)
        guard desktop.isOwner(self) else { return }
        if background {
            graceStopTask?.cancel()
            graceStopTask = nil
            desktop.stop()
        } else if desktopState == .idle {
            startIfPossible()
        }
    }

    /// The connection came back (or went away): restart the stream on the new one, or let go of the old one.
    func connectionPhaseChanged() {
        disarm(.connectionChanged)
        guard desktop.isOwner(self) else { return }
        if host.phase == .connected { startIfPossible() } else { desktop.connectionLost() }
    }

    func retry() {
        guard desktop.isOwner(self) else { return }
        desktop.stop()
        startIfPossible()
    }

    private func startIfPossible() {
        guard visible, !obscured, foreground, host.phase == .connected, let viewer, desktop.isOwner(self) else { return }
        hostReportedQuality = false
        activeQualityTier = qualityMode.fixedTier ?? (isNetworkConstrained ? .standard : .ultra)
        // Fast-start delivers Frame 1 immediately at lightweight preview then upgrades automatically on Frame 1 ack.
        try? desktop.start(viewerWidth: viewer.width, dpr: viewer.dpr, quality: effectiveWireQuality, fastStart: true)
    }

    private func screenChanged(_ info: RemoteDesktopSession.ScreenInfo) {
        let same = screen.map { $0.width == info.width && $0.height == info.height } ?? false
        screen = info
        // The same size means the same screen: the full frame that follows a restart paints over it, with no black flash.
        if !same { renderer.reset(width: info.width, height: info.height) }
    }

    func selectMonitor(_ index: Int) {
        guard desktop.isOwner(self) else { return }
        disarm(.monitorPicked)
        try? desktop.selectMonitor(index)
    }

    func fit() { fitRequest += 1 }
    func fill() { fillRequest += 1 }

    /// A frame is on screen: let the host send the next one.
    func painted(_ timestamp: Double) { desktop.acknowledge(timestamp: timestamp) }

    /// Frames were dropped to keep up: ask for the whole screen again (at most every 2 seconds).
    func resyncNeeded() {
        guard desktop.isOwner(self), Date().timeIntervalSince(lastResync) > 2 else { return }
        lastResync = Date()
        try? desktop.requestFullFrame()
    }

    // MARK: pointer (percent of the screen)

    func moveCursor(byPercent dx: Double, _ dy: Double) {
        guard isStreaming else { return }
        setCursor(x: cursor.x + dx, y: cursor.y + dy)
    }

    func setCursor(x: Double, y: Double) {
        guard isStreaming else { return }
        cursor = CGPoint(x: min(max(x, 0), 100), y: min(max(y, 0), 100))
        try? desktop.moveMouse(x: cursor.x, y: cursor.y)
    }

    func click(button: RemoteDesktopSession.Button = .left, double: Bool = false, at point: CGPoint? = nil) {
        guard isStreaming else { return }
        if let point { cursor = clamped(point) }
        try? desktop.boostStream()
        try? desktop.click(x: cursor.x, y: cursor.y, button: button, double: double)
    }

    func beginDrag(at point: CGPoint? = nil) {
        guard isStreaming else { return }
        if let point { cursor = clamped(point) }
        try? desktop.press(x: cursor.x, y: cursor.y)
    }

    /// Always allowed: letting go of a button is never refused (the session releases it even when the link is gone).
    func endDrag(at point: CGPoint? = nil) {
        if let point { cursor = clamped(point) }
        try? desktop.release(x: cursor.x, y: cursor.y)
    }

    func scroll(_ direction: RemoteDesktopSession.ScrollDirection, amount: Int) {
        guard isStreaming else { return }
        try? desktop.scroll(direction, amount: amount)
    }

    /// A scroll acts where the pointer is: put it under the fingers (or where the cursor mark is) first, like the web client.
    func prepareScroll(at point: CGPoint? = nil) {
        guard isStreaming else { return }
        try? desktop.boostStream()
        setCursor(x: Double(point?.x ?? cursor.x), y: Double(point?.y ?? cursor.y))
    }

    private func clamped(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, 0), 100), y: min(max(p.y, 0), 100)) }

    // MARK: keyboard

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func toggleArmed(_ modifier: RemoteDesktopSession.Modifier) {
        controls.toggle(modifier, now: now)
        armed = controls.armed(now: now)
        scheduleExpiry()
    }

    /// Clears every armed modifier (keyboard hidden, app in the background, connection changed, screen closed).
    func disarm(_ event: DesktopControls.Event) {
        controls.handle(event)
        armed = []
        latchTimer?.cancel(); latchTimer = nil
    }

    private func scheduleExpiry() {
        latchTimer?.cancel()
        let lifetime = controls.latch.lifetime
        guard !controls.latch.isEmpty else { latchTimer = nil; return }
        latchTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.controls.expire(now: self.now)
            self.armed = self.controls.armed(now: self.now)
        }
    }

    private func showNotice(_ text: String) {
        refusedKey = text
        refusalTimer?.cancel()
        refusalTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.refusedKey = nil
        }
    }

    static func symbol(for modifier: RemoteDesktopSession.Modifier) -> String {
        switch modifier {
        case .control: "⌃"
        case .command: "⌘"
        case .alt: "⌥"
        case .shift: "⇧"
        }
    }

    /// Sends a key with the armed modifiers (and `extra`), which are then used up. A dangerous combination is refused.
    private func send(key: String, extra: [RemoteDesktopSession.Modifier] = []) {
        let resolution = controls.resolve(key: key, extra: extra, now: now)
        armed = []
        latchTimer?.cancel(); latchTimer = nil
        switch resolution {
        case .blocked: break
        case .send(let chord): try? desktop.press(key: chord.key, modifiers: chord.modifiers)
        case .refused(let label): showNotice(String(localized: "Not sent: \(label)"))
        }
    }

    /// A named key (`enter`, `escape`, `up`, ...) with whatever modifiers are armed; the armed ones are then used up.
    func pressKey(_ name: String) { send(key: name) }

    /// A shortcut with its own modifiers (Copy, Paste); armed modifiers are added.
    func shortcut(_ key: String, _ modifiers: [RemoteDesktopSession.Modifier]) { send(key: key, extra: modifiers) }

    /// Sends Select All followed by Copy in order on the remote computer (⌘A + ⌘C, or ⌃A + ⌃C when controlShortcuts is on).
    func selectAllAndCopy() {
        guard isStreaming else { return }
        let mod: RemoteDesktopSession.Modifier = controlShortcuts ? .control : .command
        shortcut("a", [mod])
        shortcut("c", [mod])
    }

    /// Sends a physical key event (`raw: true`) so the remote computer's active IME (Chinese, Japanese, Korean, etc.)
    /// receives keystrokes directly instead of bypassing IME via `typeString`.
    func rawKey(_ key: String, modifiers: [RemoteDesktopSession.Modifier] = []) {
        guard isStreaming, !key.isEmpty else { return }
        try? desktop.press(key: key, modifiers: modifiers, raw: true)
    }

    /// Text the keyboard committed (see `DesktopControls.steps`): line breaks and tabs become key presses, and with a
    /// modifier armed the first character is a shortcut.
    func type(_ text: String) {
        let steps = controls.steps(forText: text, now: now)
        armed = controls.armed(now: now)
        if armed.isEmpty { latchTimer?.cancel(); latchTimer = nil }
        for step in steps {
            switch step {
            case .text(let string): try? desktop.typeText(string)
            case .key(let name): try? desktop.press(key: name)
            case .chord(let chord): try? desktop.press(key: chord.key, modifiers: chord.modifiers)
            case .refused(let label): showNotice(String(localized: "Not sent: \(label)"))
            }
        }
    }

    /// Backspace from the system keyboard is plain Backspace: an armed Cmd must not turn it into Cmd+Backspace (move to Trash).
    func backspace() {
        let allowed = controls.plainBackspace()
        armed = []
        latchTimer?.cancel(); latchTimer = nil
        guard allowed else { return }
        try? desktop.press(key: "backspace")
    }

    /// A key from a hardware keyboard with its own modifiers (not filtered: the person types what they type).
    func hardwareKey(_ name: String, modifiers: [RemoteDesktopSession.Modifier]) {
        guard isStreaming else { return }
        try? desktop.press(key: name, modifiers: modifiers)
    }
}
