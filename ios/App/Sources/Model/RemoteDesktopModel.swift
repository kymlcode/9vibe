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
    private static let statsKey = "remoteDesktopStats"
    private static let autoZoomKey = "remoteDesktopAutoZoom"
    private static func monitorKey(for profileID: UUID) -> String { "remoteDesktopMonitor.\(profileID.uuidString)" }

    @ObservationIgnored let host: HostSession
    @ObservationIgnored let desktop: RemoteDesktopSession
    /// The picture when the computer sends image tiles, and its size in both cases.
    @ObservationIgnored let renderer = DesktopRenderer()
    /// The picture when the computer sends hardware video.
    @ObservationIgnored let video = DesktopVideoPlayer()

    var mode: Mode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) } }
    /// Copy and Paste send Ctrl instead of Cmd (a Windows or Linux computer).
    var controlShortcuts: Bool { didSet { UserDefaults.standard.set(controlShortcuts, forKey: Self.controlKey) } }
    /// User-selected clarity mode (Auto defaults to Ultra HD on good networks and steps down only on congestion).
    private(set) var qualityMode: RemoteDesktopSession.QualityMode
    /// Concrete clarity tier currently active (reflects host's live `stream-quality` in Auto mode, or the chosen preset).
    private(set) var activeQualityTier: RemoteDesktopSession.QualityTier = .ultra
    /// Last smoothed frame-ack RTT reported by the host (ms), if available.
    private(set) var streamRttMs: Int?
    /// The video layer covers the tile picture.
    private(set) var showsVideo = false
    /// The computer sends image tiles because its video stopped (`RemoteDesktopSession.videoPause`): a hint on the picture.
    private(set) var videoPause: RemoteDesktopSession.VideoPause?
    /// Where the video picture goes on the canvas: the part of the computer's display the shown picture is of, nil for all of it
    /// (roadmap 1.7).
    private(set) var videoRegion: DesktopVideoPacket.Region?
    /// A picture of another part is on its way: the video waits for it and the backdrop shows meanwhile.
    private(set) var videoAwaitsRegion = false
    /// The whole screen as it was before a part of it was enlarged, under that part.
    private(set) var videoBackdrop: CGImage?
    /// The part the last picture handed to the player is of; `.none` once video stopped, so that whatever comes next is new.
    @ObservationIgnored private var playedRegion: DesktopVideoPacket.Region?? = .none
    /// The player's last picture is a whole one shown since video last (re)started, so it may go underneath a part.
    @ObservationIgnored private var hasWholePicture = false
    /// What this model's own view says shows, kept also while another model owns the session, which it gets back with it.
    @ObservationIgnored private var viewRegion: DesktopVideoPacket.Region?
    /// The readout of frame rate, delay and data rate on the picture.
    var showsStats: Bool { didSet { UserDefaults.standard.set(showsStats, forKey: Self.statsKey) } }
    /// Enlarge the picture where something is too small to hit, and where somebody types.
    var autoZoom: Bool {
        didSet {
            UserDefaults.standard.set(autoZoom, forKey: Self.autoZoomKey)
            if !autoZoom { zoom(to: .typingEnded) }
            followTyping()
        }
    }
    /// What the view was last asked to show larger, and why.
    var zoomRequest: ZoomRequest?
    /// The picture shows a part of the screen: the button that brings back the whole one is there.
    var isZoomedIn = false
    /// The computer's windows, while the list of them is open.
    var windowList: WindowList?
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

    // The state of RemoteDesktopAssist.swift.
    @ObservationIgnored var isTyping = false
    @ObservationIgnored var typingPlace: RemoteDesktopSession.TypingPlace?
    /// Where the last click went, for a computer that does not say where somebody types.
    @ObservationIgnored var lastClick: CGPoint?
    @ObservationIgnored var typingFallback: Task<Void, Never>?
    @ObservationIgnored var windowTask: Task<Void, Never>?
    /// A window on another display: shown when that display's picture is there.
    @ObservationIgnored var awaitedWindow: (monitor: Int, rect: DesktopRect)?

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
    @ObservationIgnored private var networkRoute: String?
    @ObservationIgnored private var hostReportedQuality = false
    @ObservationIgnored private var graceStopTask: Task<Void, Never>?
    @ObservationIgnored private var startWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var liveHealthTask: Task<Void, Never>?
    @ObservationIgnored private var lastPaintedAt: Date = .distantPast
    /// Active view mount tokens sharing this model (e.g. `canvasDesktopModel` across Canvas remounts).
    /// Prevents a retiring view's delayed `onDisappear` from tearing down a newly mounted view's active stream.
    @ObservationIgnored private var mountTokens: Set<UUID> = []
    /// Keep the remote screen stream warm briefly when switching tabs (Workspaces <-> Canvas <-> Remote Desktop)
    /// so returning within 20 seconds is 0ms instant with zero capture restart; after 20s it pauses to save battery
    /// while keeping the last rendered screen cached in `renderer`!
    @ObservationIgnored var hiddenGraceSeconds: TimeInterval = 20.0
    /// True once at least one live frame has been painted into `renderer` for the current connection.
    private(set) var hasCachedFrame = false

    /// Observed by the view (controls is not): the same fact as `controls.allowsInput`, which the key rules use.
    var isStreaming: Bool { desktopState == .streaming }

    /// True when frames are streaming from a macOS host whose Accessibility permission is currently off (blocking mouse/keyboard).
    var isMacInputBlockedByAccessibility: Bool {
        isStreaming && screen?.inputControlAllowed == false
    }

    /// The app is the active scene (not inactive, not in the background). A held hardware key stops repeating otherwise.
    @ObservationIgnored private(set) var sceneActive = true

    /// Key repeat of a held hardware key may go on only while the picture is showing and the app is active.
    var mayRepeatKeys: Bool { isStreaming && sceneActive }

    func sceneChanged(active: Bool) { sceneActive = active }

    var notice: Notice {
        if host.phase != .connected, !host.isDesktopAdmitted {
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
        case .unavailable(.stoppedAtComputer): return .computerRefused(String(appLocalized: "Screen sharing was stopped on the computer."))
        }
    }

    init(host: HostSession) {
        self.host = host
        desktop = host.remoteDesktop
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(Mode.init(rawValue:)) ?? .touchpad
        controlShortcuts = UserDefaults.standard.bool(forKey: Self.controlKey)
        showsStats = UserDefaults.standard.bool(forKey: Self.statsKey)
        autoZoom = UserDefaults.standard.object(forKey: Self.autoZoomKey) as? Bool ?? true
        let savedQuality = UserDefaults.standard.string(forKey: Self.qualityKey)
            .flatMap(RemoteDesktopSession.QualityMode.init(rawValue:)) ?? .auto
        qualityMode = savedQuality
        activeQualityTier = savedQuality.fixedTier ?? .ultra

        let key = Self.monitorKey(for: host.profile.id)
        if let saved = UserDefaults.standard.object(forKey: key) as? Int, saved >= 0 {
            if desktop.preferredMonitorIndex == nil {
                desktop.preferredMonitorIndex = saved
            }
        }
        monitors = desktop.monitors
        activeMonitor = desktop.activeMonitorIndex ?? desktop.preferredMonitorIndex
        video.onShown = { [weak self] shown in DispatchQueue.main.async { MainActor.assumeIsolated { self?.videoShown(shown) } } }
        video.onFailed = { [weak self] sequence in DispatchQueue.main.async { MainActor.assumeIsolated { self?.videoFailed(sequence) } } }
    }

    // MARK: lifecycle

    /// The screen is on display. Streaming starts as soon as the view's size is known (unless hidden in the workspace).
    func appeared(token: UUID = UUID(), hidden: Bool = false) {
        mountTokens.insert(token)
        graceStopTask?.cancel()
        graceStopTask = nil
        startNetworkMonitor()
        obscured = hidden
        visible = true
        UIApplication.shared.isIdleTimerDisabled = !obscured
        if !obscured {
            host.setDirectWanted(true, by: self)
            ensureLiveStream()
            startLiveHealthLoop()
        } else if desktop.isOwner(self) || desktop.state == .idle {
            wireDesktopCallbacks()
        }
    }

    private func wireDesktopCallbacks() {
        desktop.begin(owner: self)
        desktop.onBatch = { [weak self] batch in self?.renderer.draw(batch) }
        desktop.videoCodecs = DesktopVideoPlayer.codecs
        desktop.videoRegion = desktop.videoCodecs.isEmpty ? nil : viewRegion
        desktop.onVideo = { [weak self] packet in self?.playVideo(packet) }
        desktop.onVideoStopped = { [weak self] in
            self?.videoPause = self?.desktop.videoPause
            self?.videoStopped()
        }
        videoPause = desktop.videoPause
        desktop.onStateChange = { [weak self] state in
            guard let self else { return }
            self.desktopState = state
            self.videoPause = self.desktop.videoPause
            if state == .streaming { self.hasCachedFrame = true; self.showAwaitedWindow() }
            self.controls.streamingChanged(state)
            if !self.controls.allowsInput { self.armed = [] }
        }
        desktop.onClickWithheld = { [weak self] click in self?.clickWithheld(click) }
        desktop.onTypingPlace = { [weak self] place in self?.typingPlaceChanged(place) }
        desktop.watchesTyping = isTyping && autoZoom
        desktop.onInputRejected = { [weak self] in self?.showNotice(String(appLocalized: "The computer is still busy typing. Some input was dropped.")) }
        desktop.onScreen = { [weak self] info in self?.screenChanged(info) }
        desktop.onReset = { [weak self] in
            guard let self, let screen = self.screen else { return }
            self.renderer.reset(width: screen.width, height: screen.height)
            self.video.reset()
            self.forgetRegionPicture()
        }
        desktop.onMonitors = { [weak self] in
            guard let self else { return }
            self.monitors = self.desktop.monitors
            self.activeMonitor = self.desktop.activeMonitorIndex ?? self.desktop.preferredMonitorIndex
            if let preferred = self.desktop.preferredMonitorIndex {
                UserDefaults.standard.set(preferred, forKey: Self.monitorKey(for: self.host.profile.id))
            }
        }
        // Immediately mirror current session state, screen info, and monitors onto this model so switching between
        // the standalone Remote Desktop tab and a Canvas desktop block never leaves `desktopState` out of sync.
        self.desktopState = desktop.state
        if desktop.state == .streaming { self.hasCachedFrame = true }
        self.controls.streamingChanged(desktop.state)
        if !self.controls.allowsInput { self.armed = [] }
        if let info = desktop.screen { self.screenChanged(info) }
        self.monitors = desktop.monitors
        self.activeMonitor = desktop.activeMonitorIndex ?? desktop.preferredMonitorIndex
        desktop.onQualityChange = { [weak self] info in
            guard let self else { return }
            self.hostReportedQuality = true
            self.activeQualityTier = info.tier
            self.streamRttMs = info.rttMs
        }
    }

    /// Ensures the visible Remote Desktop view owns `desktop`, is bound to the current admitted `HostConnection`,
    /// and is actively receiving live frames into its own `renderer`.
    private func ensureLiveStream() {
        guard visible, !obscured, foreground else { return }
        let tookOwnership = !desktop.isOwner(self)
        if tookOwnership {
            wireDesktopCallbacks()
        }
        guard host.isDesktopAdmitted else { return }
        // Asked for on this connection already: starting over only makes the first picture later. The watchdog repeats a lost request.
        if !tookOwnership, desktop.isBoundToCurrentConnection, desktop.state == .waitingForHost || desktop.state == .stillWaiting {
            if startWatchdogTask == nil { scheduleStartWatchdog() }     // it ended when the view was hidden
            return
        }
        // A better connection is there. Not in the middle of a drag or of typing; the health loop asks again.
        if !tookOwnership, desktop.isBusy, desktop.state == .streaming, desktop.isOnLiveConnection { return }
        if !desktop.isBoundToCurrentConnection || desktop.state != .streaming {
            if desktop.state != .idle || !desktop.isBoundToCurrentConnection {
                desktop.stop()
            }
            desktopState = desktop.state
            controls.streamingChanged(desktop.state)
            startIfPossible()
            scheduleStartWatchdog()
        } else {
            desktopState = .streaming
            controls.streamingChanged(.streaming)
            renderer.markDirtyForReattach()
            try? desktop.boostStream()
            // Request a full tile frame whenever ownership moved from another desktop view or no recent paint arrived,
            // because this model owns a separate `DesktopRenderer` instance from the other tab.
            if tookOwnership || Date().timeIntervalSince(lastPaintedAt) > 0.8 {
                try? desktop.requestFullFrame()
            }
        }
    }

    private func startLiveHealthLoop() {
        liveHealthTask?.cancel()
        guard visible, !obscured, foreground else { return }
        liveHealthTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self, self.visible, !self.obscured, self.foreground else { return }
                guard self.host.isDesktopAdmitted else { continue }
                if !self.desktop.isOwner(self) || !self.desktop.isBoundToCurrentConnection || self.desktop.state == .idle {
                    self.ensureLiveStream()
                }
            }
        }
    }

    private func stopLiveHealthLoop() {
        liveHealthTask?.cancel()
        liveHealthTask = nil
    }

    /// Hidden behind another tab, Canvas, or a maximised block: keep the stream warm for `hiddenGraceSeconds`
    /// so fast page switches are 0ms instant, then pause capture while keeping the cached desktop frame in `renderer`.
    func hiddenChanged(_ hidden: Bool) {
        guard obscured != hidden else { return }
        obscured = hidden
        if hidden { disarm(.screenClosed) }
        // Looking for a window is for the screen in front of somebody.
        if hidden { windowTask?.cancel(); windowTask = nil }
        if hidden {
            UIApplication.shared.isIdleTimerDisabled = false
            startWatchdogTask?.cancel()
            startWatchdogTask = nil
            stopLiveHealthLoop()
            graceStopTask?.cancel()
            let delay = hiddenGraceSeconds
            graceStopTask = Task { [weak self] in
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard !Task.isCancelled, let self, self.obscured else { return }
                if self.desktop.isOwner(self) { self.desktop.stop() }
                self.host.setDirectWanted(false, by: self)
            }
        } else {
            graceStopTask?.cancel()
            graceStopTask = nil
            UIApplication.shared.isIdleTimerDisabled = true
            host.setDirectWanted(true, by: self)
            ensureLiveStream()
            startLiveHealthLoop()
        }
    }

    /// Only the last mounted view instance and current owner stops the session: when SwiftUI remounts `RemoteDesktopView`
    /// over a shared `canvasDesktopModel` during cold-start workspace sync, the retiring view's delayed `onDisappear`
    /// leaves the newly mounted view's stream intact.
    func disappeared(token: UUID? = nil) {
        if let token {
            mountTokens.remove(token)
            if !mountTokens.isEmpty {
                return
            }
        } else {
            mountTokens.removeAll()
        }
        visible = false
        startWatchdogTask?.cancel()
        startWatchdogTask = nil
        stopLiveHealthLoop()
        graceStopTask?.cancel()
        graceStopTask = nil
        stopNetworkMonitor()
        disarm(.screenClosed)
        // An older screen that closes after a newer one opened leaves the idle timer and the stream to the newer one.
        guard desktop.isOwner(self) else {
            desktopState = .idle
            controls.streamingChanged(.idle)
            host.setDirectWanted(false, by: self)
            return
        }
        UIApplication.shared.isIdleTimerDisabled = false
        desktop.end(owner: self)
        host.setDirectWanted(false, by: self)                       // after the goodbye that went over it
        desktopState = .idle
        controls.streamingChanged(.idle)
    }

    /// Explicitly clears cached state when the underlying host disconnects cleanly.
    func resetCachedState() {
        startWatchdogTask?.cancel()
        startWatchdogTask = nil
        stopLiveHealthLoop()
        graceStopTask?.cancel()
        graceStopTask = nil
        hasCachedFrame = false
        desktopState = .idle
        controls.streamingChanged(.idle)
    }

    /// Asks the remote Mac to open System Settings -> Accessibility and trigger the permission prompt.
    func requestMacAccessibility() {
        if visible && !obscured && !desktop.isOwner(self) {
            wireDesktopCallbacks()
        }
        try? desktop.requestHostAccessibilityPrompt()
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
            // The way out of the phone: Wi-Fi to 5G, or one Wi-Fi to another.
            let route = "\(path.status) \(path.availableInterfaces.first?.name ?? "") \(path.gateways)"
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let before = self.networkRoute, before != route { self.host.direct.networkChanged() }
                self.networkRoute = route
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
        if desktopState == .idle {
            startIfPossible()
        } else if (first || widthChanged), desktop.isOwner(self) {
            // Initial fallback-started stream or rotation: inform the host of the exact measured viewport width.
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
        if background {
            graceStopTask?.cancel()
            graceStopTask = nil
            startWatchdogTask?.cancel()
            startWatchdogTask = nil
            stopLiveHealthLoop()
            if desktop.isOwner(self) {
                desktop.stop()
            }
            desktopState = .idle
            controls.streamingChanged(.idle)
            host.setDirectWanted(false, by: self)                   // iOS takes its sockets away; a new one is made on return
        } else if visible && !obscured {
            host.setDirectWanted(true, by: self)
            ensureLiveStream()
            startLiveHealthLoop()
        }
    }

    /// The connection came back (or went away): restart the stream on the new one, or let go of the old one.
    func connectionPhaseChanged() {
        disarm(.connectionChanged)
        if host.isDesktopAdmitted {
            if visible && !obscured {
                ensureLiveStream()
                startLiveHealthLoop()
            }
        } else {
            if desktop.isOwner(self) {
                desktop.connectionLost()
            }
            desktopState = .idle
            controls.streamingChanged(.idle)
        }
    }

    func retry() {
        if visible && !obscured && !desktop.isOwner(self) {
            wireDesktopCallbacks()
        }
        guard desktop.isOwner(self) else { return }
        desktop.stop()
        desktopState = .idle
        controls.streamingChanged(.idle)
        startIfPossible()
        scheduleStartWatchdog()
    }

    /// The connection finished warming up (its terminals joined): ensure any still-idle or unbound stream is active.
    func warmUpEnded() {
        guard visible, !obscured else { return }
        ensureLiveStream()
    }

    private func scheduleStartWatchdog() {
        startWatchdogTask?.cancel()
        guard visible, !obscured else { return }
        startWatchdogTask = Task { @MainActor [weak self] in
            for delayNs: UInt64 in [220_000_000, 650_000_000, 1_300_000_000, 2_200_000_000] {
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self, self.visible, !self.obscured, self.foreground else { return }
                guard self.host.isDesktopAdmitted else { continue }
                if !self.desktop.isOwner(self) {
                    self.wireDesktopCallbacks()
                }
                switch self.desktopState {
                case .idle:
                    self.startIfPossible()
                case .waitingForHost, .stillWaiting:
                    // A host that answered is making the first picture; starting over on a slow link would never get one.
                    if delayNs >= 1_300_000_000, !self.desktop.isAnswered {
                        // Re-kick start-stream if the initial fastStart request raced cold-start admission.
                        self.desktop.stop()
                        self.startIfPossible()
                    }
                case .streaming:
                    // Ensure renderer wakes its CADisplayLink and requests a fresh live frame if no ack occurred recently.
                    if Date().timeIntervalSince(self.lastPaintedAt) > 1.4 {
                        self.renderer.markDirtyForReattach()
                        try? self.desktop.boostStream()
                        try? self.desktop.requestFullFrame()
                    } else {
                        return
                    }
                case .unavailable:
                    return
                }
            }
        }
    }

    private func startIfPossible() {
        // Start immediately with `fastStart: true` (lightweight Frame 1 preview) whenever the Remote Desktop view is
        // visible and connected — never block an on-screen desktop window behind terminal warm-up replay or an unmeasured
        // initial SwiftUI layout pass on cold start.
        guard visible, !obscured, foreground, host.isDesktopAdmitted, desktop.isOwner(self) else { return }
        guard desktopState == .idle else { return }
        let effectiveViewer = viewer ?? (
            width: Double(max(UIScreen.main.bounds.width, 320)),
            dpr: Double(max(UIScreen.main.scale, 2))
        )
        hostReportedQuality = false
        activeQualityTier = qualityMode.fixedTier ?? (isNetworkConstrained ? .standard : .ultra)
        // Fast-start delivers Frame 1 immediately at lightweight preview then upgrades automatically on Frame 1 ack.
        try? desktop.start(viewerWidth: effectiveViewer.width, dpr: effectiveViewer.dpr, quality: effectiveWireQuality, fastStart: true)
    }

    private func screenChanged(_ info: RemoteDesktopSession.ScreenInfo) {
        let same = screen.map { $0.width == info.width && $0.height == info.height } ?? false
        screen = info
        // The same size means the same screen: the full frame that follows a restart paints over it, with no black flash.
        if !same {
            renderer.reset(width: info.width, height: info.height)
            video.reset()
        }
    }

    func selectMonitor(_ index: Int) {
        guard desktop.isOwner(self) else { return }
        disarm(.monitorPicked)
        activeMonitor = index
        lastClick = nil
        typingPlace = nil
        UserDefaults.standard.set(index, forKey: Self.monitorKey(for: host.profile.id))
        try? desktop.selectMonitor(index)
    }

    func fit() { fitRequest += 1 }
    func fill() { fillRequest += 1 }

    /// A frame is on screen: let the host send the next one.
    func painted(_ timestamp: Double) {
        lastPaintedAt = Date()
        // Only now: until the first tiles are there, the last video picture is better than an empty canvas.
        if showsVideo && !desktop.isVideo {
            showsVideo = false
            videoRegion = nil
            videoBackdrop = nil
        }
        desktop.acknowledge(timestamp: timestamp)
    }

    /// A picture of another part than the one before waits until it is decoded; the whole screen before it goes underneath.
    private func playVideo(_ packet: DesktopVideoPacket) {
        let before = playedRegion
        if before != .some(packet.region) {
            switch (before, packet.region) {
            case (.some(nil), .some) where hasWholePicture:
                // Runs on the player's queue before this packet is decoded, so it gets the last whole picture.
                video.still { [weak self] image in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.playedRegion.flatMap({ $0 }) != nil else { return }
                            self.videoBackdrop = image
                        }
                    }
                }
            case (.some(.some), .some):
                break                                         // from one part to another: the same whole picture underneath
            case (_, .some):
                videoBackdrop = nil                           // no whole picture of now: the tile canvas shows around the part
            default:
                break                                         // the whole screen again: the backdrop goes once it shows
            }
            playedRegion = .some(packet.region)
            videoAwaitsRegion = true
        }
        video.play(packet)
    }

    /// The last picture stays where it is until the tiles are painted (`painted`); what comes next is new.
    private func videoStopped() {
        playedRegion = .none
        videoAwaitsRegion = false
        hasWholePicture = false
    }

    private func forgetRegionPicture() {
        videoStopped()
        videoRegion = nil
        videoBackdrop = nil
    }

    /// The part of the computer's display that shows, settled after a move (nil: about all of it). The computer then sends only
    /// that part, sharper.
    func shownRegionChanged(_ region: DesktopVideoPacket.Region?) {
        viewRegion = region
        guard desktop.isOwner(self) else { return }
        desktop.videoRegion = desktop.videoCodecs.isEmpty ? nil : region
    }

    private func videoShown(_ shown: DesktopVideoPlayer.Shown) {
        guard desktop.isOwner(self) else { return }
        if videoAwaitsRegion, .some(shown.region) == playedRegion {
            videoRegion = shown.region
            videoAwaitsRegion = false
            if shown.region == nil { videoBackdrop = nil }
        }
        if shown.region == nil, playedRegion == .some(nil) { hasWholePicture = true }
        desktop.videoShown(shown.sequence, decodeMs: shown.decodeMs)
        lastPaintedAt = Date()
        if !showsVideo && desktop.isVideo { showsVideo = true }
        if videoPause != nil { videoPause = desktop.videoPause }
    }

    private func videoFailed(_ sequence: UInt32) {
        guard desktop.isOwner(self) else { return }
        desktop.videoFailed(sequence)
    }

    /// For the readout, which asks once a second.
    func stats() -> StreamStats? {
        guard desktop.isOwner(self), var stats = desktop.stats() else { return nil }
        stats.direct = desktop.isBoundToCurrentConnection ? host.direct.path : nil
        return stats
    }

    /// Frames were dropped to keep up: ask for the whole screen again (at most every 2 seconds).
    func resyncNeeded() {
        guard desktop.isOwner(self), Date().timeIntervalSince(lastResync) > 2 else { return }
        lastResync = Date()
        try? desktop.requestFullFrame()
    }

    // MARK: pointer (percent of the screen)

    private func recoverOwnershipIfNeededForInput() {
        guard visible, !obscured, foreground, host.isDesktopAdmitted else { return }
        if !desktop.isOwner(self) || !desktop.isBoundToCurrentConnection {
            ensureLiveStream()
        }
    }

    func moveCursor(byPercent dx: Double, _ dy: Double) {
        recoverOwnershipIfNeededForInput()
        guard isStreaming else { return }
        setCursor(x: cursor.x + dx, y: cursor.y + dy)
    }

    func setCursor(x: Double, y: Double) {
        recoverOwnershipIfNeededForInput()
        guard isStreaming else { return }
        cursor = CGPoint(x: min(max(x, 0), 100), y: min(max(y, 0), 100))
        try? desktop.moveMouse(x: cursor.x, y: cursor.y)
    }

    /// - Parameter smallest: what is smaller than this is not clicked but shown larger (percent of the screen).
    func click(button: RemoteDesktopSession.Button = .left, double: Bool = false, at point: CGPoint? = nil, smallest: DesktopZoom.Size? = nil) {
        recoverOwnershipIfNeededForInput()
        guard isStreaming else { return }
        if let point { cursor = clamped(point) }
        lastClick = cursor
        try? desktop.boostStream()
        try? desktop.click(x: cursor.x, y: cursor.y, button: button, double: double, smallest: smallest)
    }

    func beginDrag(at point: CGPoint? = nil) {
        recoverOwnershipIfNeededForInput()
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

    func scrollTrackpad(deltaX: Int, deltaY: Int,
                        phase: RemoteDesktopSession.ScrollPhase = .changed,
                        momentumPhase: RemoteDesktopSession.MomentumPhase = .none) {
        guard isStreaming else { return }
        try? desktop.scrollTrackpad(deltaX: deltaX, deltaY: deltaY, phase: phase, momentumPhase: momentumPhase)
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

    func showNotice(_ text: String) {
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
        case .refused(let label): showNotice(String(appLocalized: "Not sent: \(label)"))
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
            case .refused(let label): showNotice(String(appLocalized: "Not sent: \(label)"))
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
