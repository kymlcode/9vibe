import Foundation

/// The computer's screen and its mouse and keyboard (shared/protocol.md section 11a): the host sends changed image
/// tiles, this decodes the frame layout (`TileBatch`) and hands them over; the view draws them and calls `acknowledge`.
///
/// Like `RemoteFiles` it holds a way to FIND the connection, because the app replaces its `HostConnection` on every
/// reconnect. `start` binds to whichever connection is current and drops the binding to an older one, so after a
/// reconnect the owner calls `start` again.
///
/// Every input method sends one event with the exact payload the host reads; coordinates are PERCENT (0 to 100) of the
/// screen, not pixels. Nothing here has an ack: the host answers with separate events, and a host that cannot capture
/// the screen (no Screen Recording / Accessibility permission, headless) often says nothing at all, which is why a
/// stream that shows no tile in time becomes `.unavailable(.noFrames)`.
///
/// ORDER: text, key presses and every pointer action except a plain move (click, press, release, drag select, scroll) go
/// through ONE ordered queue, paced so a long paste is not one burst. A click sent right after a paste therefore waits for
/// the rest of the paste (the host keeps the same order per client). A move sent while something waits is queued behind it
/// (the newest waiting move replaces an older one), so it never overtakes a click; with nothing waiting it goes out at
/// once, at most once per `moveInterval`.
///
/// INPUT IS REFUSED, silently and with nothing sent, unless the screen is showing (`state == .streaming`, a first tile
/// has arrived): a tap on a picture that is not there would click wherever the coordinates happen to point. The one
/// exception is letting go of a mouse button this session pressed, which is always allowed and, when the link is gone,
/// is owed to the next connection (`start` sends it first).
@MainActor
public final class RemoteDesktopSession {
    public enum State: Equatable, Sendable {
        case idle
        /// Asked to stream; nothing has been drawn yet.
        case waitingForHost
        /// Still nothing after `Timing.slowHint`. NOT a failure: the computer may be slow, or may lack the permission.
        case stillWaiting
        case streaming
        case unavailable(Reason)
    }

    public enum Reason: Equatable, Sendable {
        /// Nothing arrived in time. By far the most likely cause: the host app lacks Screen Recording or Accessibility permission.
        case noFrames
        /// The host sent `remote:unavailable` (it has no payload, and the host does not always send it).
        case hostUnavailable
        /// The host reported a capture error before any frame.
        case captureFailed(String)
        /// Somebody at the computer chose "Stop Sharing".
        case stoppedAtComputer
    }

    /// The capture size and tiling the host announces (`screen-dimensions`).
    public struct ScreenInfo: Equatable, Sendable {
        /// The canvas: tiles are positioned in this space.
        public var width: Int
        public var height: Int
        public var tileWidth: Int
        public var tileHeight: Int
        public var tileCount: Int
        public var scaleFactor: Double
        public var originalWidth: Int
        public var originalHeight: Int
        /// True when the host's screen capture backend already composites the OS hardware cursor into the frame pixels.
        public var cursorCaptured: Bool
        /// True when the host OS currently allows injected mouse/keyboard input (false when macOS Accessibility TCC is off).
        public var inputControlAllowed: Bool
        /// The host's system takes a double click as a click and a second one, so a click need not wait for a possible second tap.
        public var clickAtOnce: Bool
        /// The screen in the computer's own points, from a host that can say what is where on it: `smallest` on a click, where
        /// somebody types, its windows. Nil when it cannot.
        public var assist: DesktopZoom.Size?

        public init(width: Int, height: Int, tileWidth: Int, tileHeight: Int, tileCount: Int,
                    scaleFactor: Double, originalWidth: Int, originalHeight: Int,
                    cursorCaptured: Bool = false, inputControlAllowed: Bool = true,
                    clickAtOnce: Bool = false, assist: DesktopZoom.Size? = nil) {
            self.width = width
            self.height = height
            self.tileWidth = tileWidth
            self.tileHeight = tileHeight
            self.tileCount = tileCount
            self.scaleFactor = scaleFactor
            self.originalWidth = originalWidth
            self.originalHeight = originalHeight
            self.cursorCaptured = cursorCaptured
            self.inputControlAllowed = inputControlAllowed
            self.clickAtOnce = clickAtOnce
            self.assist = assist
        }
    }

    public struct Monitor: Equatable, Sendable, Identifiable {
        public var index: Int
        public var name: String
        public var width: Int
        public var height: Int
        public var x: Int
        public var y: Int
        public var scale: Double
        public var primary: Bool
        public var id: Int { index }
    }

    /// A click the computer did not make, because what is there is smaller than the click asked for (`click(smallest:)`).
    public struct WithheldClick: Equatable, Sendable {
        /// Where the click was meant to go, percent.
        public var x: Double
        public var y: Double
        /// What is there; nil when the app does not say.
        public var target: DesktopRect?
    }

    /// Where somebody types on the computer.
    public struct TypingPlace: Equatable, Sendable {
        /// Another number is another text field.
        public var field: Int
        /// The caret, or the whole field when its app does not say where the caret is. Percent.
        public var rect: DesktopRect
        public var isCaret: Bool

        public init(field: Int, rect: DesktopRect, isCaret: Bool) { (self.field, self.rect, self.isCaret) = (field, rect, isCaret) }
    }

    public enum Button: String, Sendable { case left, right, middle }
    public enum ScrollDirection: String, Sendable { case up, down, left, right }
    /// Trackpad scroll gesture lifecycle phase (matches macOS CoreGraphics CGScrollPhase).
    public enum ScrollPhase: String, Sendable { case none, began, changed, ended, cancelled }
    /// Trackpad momentum/inertia lifecycle phase (matches macOS CoreGraphics CGMomentumScrollPhase).
    public enum MomentumPhase: String, Sendable { case none, begin, `continue`, end }
    /// Names the host's robotjs takes.
    public enum Modifier: String, Sendable { case control, command, alt, shift }

    /// User-selected clarity mode for remote desktop streaming.
    public enum QualityMode: String, CaseIterable, Identifiable, Sendable {
        /// Automatic network adaptation (starts at Ultra HD on good links, steps down smoothly on congestion).
        case auto
        /// Fixed Ultra HD (100% scale, quality 92).
        case ultra
        /// Fixed HD (80% scale, quality 78).
        case high
        /// Fixed Standard (60% scale, quality 60).
        case standard
        /// Fixed Smooth (42% scale, quality 45 — lowest bandwidth).
        case smooth

        public var id: String { rawValue }

        /// Concrete tier when fixed (`nil` for `.auto`).
        public var fixedTier: QualityTier? {
            switch self {
            case .auto: nil
            case .ultra: .ultra
            case .high: .high
            case .standard: .standard
            case .smooth: .smooth
            }
        }
    }

    /// Concrete clarity tier currently active on the stream.
    public enum QualityTier: String, CaseIterable, Equatable, Sendable {
        case ultra
        case high
        case standard
        case smooth

        public var targetScale: Double {
            switch self {
            case .ultra: 1.0
            case .high: 0.80
            case .standard: 0.60
            case .smooth: 0.42
            }
        }

        public var targetQuality: Int {
            switch self {
            case .ultra: 92
            case .high: 78
            case .standard: 60
            case .smooth: 45
            }
        }
    }

    /// Live stream quality reported by the host (`stream-quality`).
    public struct StreamQuality: Equatable, Sendable {
        public var mode: QualityMode
        public var tier: QualityTier
        public var outputScale: Double
        public var jpegQuality: Int
        public var rttMs: Int?
        /// Only for hardware video: the codec and what the host currently allows itself (bits per second, pictures per second).
        public var codec: DesktopVideoPacket.Codec?
        public var bitrate: Int?
        public var fps: Int?

        public init(mode: QualityMode, tier: QualityTier, outputScale: Double, jpegQuality: Int, rttMs: Int? = nil,
                    codec: DesktopVideoPacket.Codec? = nil, bitrate: Int? = nil, fps: Int? = nil) {
            self.mode = mode
            self.tier = tier
            self.outputScale = outputScale
            self.jpegQuality = jpegQuality
            self.rttMs = rttMs
            self.codec = codec
            self.bitrate = bitrate
            self.fps = fps
        }
    }

    public struct Timing: Sendable {
        /// Minimum gap between two `mouse-move` events (the host drops moves within 8 ms of each other).
        public var moveInterval: TimeInterval = 1.0 / 60
        /// Minimum gap after a `type-text`. Not needed for correctness: the host queues text and key presses per client
        /// and types them in order, never dropping one. It only keeps a long paste from arriving as one burst.
        public var typeTextInterval: TimeInterval = 0.15
        /// Minimum gap after a `key-press` (the host drops the same key within 10 ms).
        public var keyInterval: TimeInterval = 0.03
        /// Acks within this window are merged into one carrying the newest timestamp. 0 sends each at once.
        public var ackCoalesce: TimeInterval = 1.0 / 60
        /// With no tile yet after this long, ask for a full frame once.
        public var noFrameRetry: TimeInterval = 2.5
        /// With no tile yet after this long, tell the person we are still waiting (`.stillWaiting`; not a failure).
        public var slowHint: TimeInterval = 10
        /// With no tile yet after this long, report `.unavailable(.noFrames)`. A tile that arrives later still works.
        public var noFrameTimeout: TimeInterval = 60
        /// Minimum gap between two requests for a key frame.
        public var videoKeyInterval: TimeInterval = 0.4
        public init() {}
    }

    /// The host truncates `type-text` at 1000 UTF-16 units; stay well under it.
    public nonisolated static let textChunkLimit = 500

    /// Sleeps for the given seconds. Replaceable so tests drive time by hand.
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void
    public nonisolated static let realSleep: Sleeper = { seconds in
        try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }

    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public private(set) var screen: ScreenInfo?
    public private(set) var monitors: [Monitor] = []
    public private(set) var activeMonitorIndex: Int?
    /// Monitor index the user last picked for this computer. Re-applied automatically on `start` / reconnect so
    /// switching pages or pausing the stream never resets back to Monitor #1.
    public var preferredMonitorIndex: Int? {
        didSet {
            if let v = preferredMonitorIndex, !(0...Self.maxMonitorIndex).contains(v) {
                preferredMonitorIndex = nil
            }
        }
    }

    public var onStateChange: ((State) -> Void)?
    /// Decoded frame layout, in arrival order. Draw every tile, then call `acknowledge(timestamp:)`.
    public var onBatch: ((TileBatch) -> Void)?
    /// The capture size is known or changed (start, monitor switch).
    public var onScreen: ((ScreenInfo) -> Void)?
    /// The monitor list or the active monitor changed.
    public var onMonitors: (() -> Void)?
    /// Throw away the canvas: the host switched monitors and full tiles of the new one follow.
    public var onReset: (() -> Void)?
    /// Frames that could not be parsed at all (too short, bad timestamp): for diagnostics, never shown.
    public private(set) var malformedFrames = 0
    /// The host refused input because too much was waiting (`input:rejected`): it refuses everything from this device until
    /// its queue has drained, and what the phone still had queued has been dropped. Tell the person; nothing was lost silently.
    public var onInputRejected: (() -> Void)?
    /// The host announced the active encoding clarity tier (`stream-quality`).
    public var onQualityChange: ((StreamQuality) -> Void)?

    /// The computer left out a click and waits for a better one.
    public var onClickWithheld: ((WithheldClick) -> Void)?
    /// Where somebody types now, nil for nowhere (or nowhere the computer knows). Only while `watchesTyping`.
    public var onTypingPlace: ((TypingPlace?) -> Void)?
    /// Asks the computer to say where somebody types. Kept over reconnects until set to false.
    public var watchesTyping = false {
        didSet { if watchesTyping != oldValue { sendTypingWatch() } }
    }

    /// What this device can play (`DesktopVideoPlayer.codecs`), offered to the host when the stream starts. A host that can
    /// encode answers with video packets (`onVideo`), any other with image tiles (`onBatch`). Empty: tiles only.
    public var videoCodecs: [DesktopVideoPacket.Codec] = []
    /// The next picture, in order and decodable after the ones before it. Report it with `videoShown` or `videoFailed`.
    public var onVideo: ((DesktopVideoPacket) -> Void)?
    /// The host gave up on video: image tiles follow.
    public var onVideoStopped: (() -> Void)?
    /// The picture that shows now came as video.
    public private(set) var isVideo = false
    /// The part of the computer's display this device enlarged, nil for all of it (roadmap 1.7). Only for a device that draws
    /// pictures of a part where `DesktopVideoPacket.region` says. Kept over restarts and reconnects.
    public var videoRegion: DesktopVideoPacket.Region? {
        didSet { if videoRegion != oldValue { sendVideoRegion() } }
    }
    /// Why the host sends image tiles although this device asked for video, nil while it does not (or never had video to give).
    public private(set) var videoPause: VideoPause?

    /// The host stopped the video of this stream (`video-stopped`, shared/protocol.md 11a-2).
    public struct VideoPause: Equatable, Sendable {
        /// The host's short code, not text for people.
        public let reason: String
        /// When the host tries video again by itself; nil when it does not.
        public let retryIn: TimeInterval?
    }
    /// The host has announced the screen since the last `start`: it works on the first picture, and asking again only delays that.
    public var isAnswered: Bool { started && !awaitingScreen }

    private let connection: @MainActor () -> HostConnection?
    private let timing: Timing
    private let clock: () -> TimeInterval
    private let sleep: Sleeper
    private var bound: HostConnection?
    private var subscriptions: [HostConnection.Subscription] = []
    private var started = false
    private var sawFrame = false
    /// Tiles that arrive before the host has announced the screen they belong to are from a previous stream or monitor.
    private var awaitingScreen = false
    private var noFrameTask: Task<Void, Never>?
    private var focus: (zoom: Double, viewerWidth: Double, dpr: Double, quality: QualityMode?) = (1, 0, 1, nil)
    private var fastStartEnabled = false
    public private(set) weak var owner: AnyObject?

    private var pendingAck: Double?
    private var ackTask: Task<Void, Never>?

    private var lastMoveSent: TimeInterval = -.infinity
    private var pendingMove: (x: Double, y: Double)?
    private var moveTask: Task<Void, Never>?
    /// A button this session pressed and the host may still think is down. It survives a lost connection: the next
    /// `start` releases it before anything else.
    private var held: (button: Button, x: Double, y: Double)?
    /// The last release that was sent: where, with what button, when, and on which connection (weak: a replaced connection
    /// must not be kept alive). `send` only checks that the connection is `.admitted`, so a release can "succeed" into a link
    /// that is already dead; the host then keeps the button down until it reaps that connection (about 42 s). On the next
    /// admitted connection a recent release is sent once more, a no-op for a host that has already let go.
    private var lastRelease: (x: Double, y: Double, button: Button, at: TimeInterval)?
    private weak var lastReleaseConnection: HostConnection?
    /// A button the host was told about by an actual `mouse-press` (not one still queued behind text): only then is there
    /// anything to release.
    private var pressSent = false
    /// How long after a release a new connection still gets the one repeat. The host reaps a dead connection (and lets go of
    /// its button) after ping interval 12 s + ping timeout 30 s, so a later repeat could not change anything.
    public nonisolated static let releaseRecheckWindow: TimeInterval = 60

    private enum KeyAction { case text(String), key(String, [Modifier], Bool), pointer(String, [String: Any]), move(Double, Double) }
    private var keyQueue: [KeyAction] = []
    private var keyTask: Task<Void, Never>?
    private var lastKeySent: TimeInterval = -.infinity
    private var lastKeyGap: TimeInterval = 0

    /// The newest video picture passed on; the next one builds on it.
    private var lastVideo: UInt32?
    private var needsVideoKey = true
    /// The first picture of this screen; one shown from before it proves nothing.
    private var firstVideo: UInt32?
    /// Key frames (and unreadable packets) since a picture last showed.
    private var unshownKeys = 0
    private var lastVideoKeyRequest: TimeInterval = -.infinity
    private var videoKeyTask: Task<Void, Never>?
    private var meter = StreamMeter()
    private var lastTileTimestamp: Double?
    private var quality: StreamQuality?
    private var videoSize: (width: Int, height: Int)?

    public init(connection: @escaping @MainActor () -> HostConnection?, timing: Timing = Timing(),
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                sleep: @escaping Sleeper = RemoteDesktopSession.realSleep) {
        self.connection = connection
        self.timing = timing
        self.clock = clock
        self.sleep = sleep
    }

    // MARK: ownership

    /// True while this session is actively started and bound to the host's current `HostConnection`.
    public var isBoundToCurrentConnection: Bool {
        started && bound != nil && bound === connection()
    }

    /// A screen takes the session over. Only the current owner may end it, so an older screen that closes late cannot
    /// stop the stream or clear the callbacks of a newer one. If a different owner previously held the session, notify its
    /// `onStateChange` before replacing so its local model never remains stuck in a stale `.streaming` state.
    public func begin(owner: AnyObject) {
        if let prev = self.owner, prev !== owner {
            onStateChange?(.idle)
        }
        self.owner = owner
    }

    public func isOwner(_ candidate: AnyObject) -> Bool { owner === candidate }

    /// Stops and clears the callbacks, but only for the current owner; anyone else is ignored.
    public func end(owner candidate: AnyObject) {
        guard owner === candidate else { return }
        stop()
        owner = nil
        onBatch = nil; onStateChange = nil; onScreen = nil; onReset = nil; onMonitors = nil; onInputRejected = nil; onQualityChange = nil
        onVideo = nil; onVideoStopped = nil; onClickWithheld = nil; onTypingPlace = nil
        watchesTyping = false
    }

    // MARK: lifecycle

    /// Ask the host to stream. `viewerWidth` is the view's width in points and `dpr` the screen scale: the host picks
    /// how sharp to encode from them (`set-focus`). Safe to call again (after a reconnect, or coming back to the
    /// foreground): the host restarts with a full frame. A mouse button still owed a release goes first.
    public func start(viewerWidth: Double, dpr: Double, quality requestedQuality: QualityMode? = nil, fastStart: Bool = false) throws {
        guard let conn = connection(), conn.state == .admitted else { throw HostError.notAdmitted }
        if started, let old = bound, old !== conn, old.state == .admitted { stop() }
        bind(to: conn)
        started = true
        sawFrame = false
        awaitingScreen = true
        needsVideoKey = true
        firstVideo = nil
        videoPause = nil
        unshownKeys = 0
        quality = nil
        meter.clear()
        fastStartEnabled = fastStart
        focus = (1, viewerWidth, dpr, requestedQuality)
        state = .waitingForHost
        releaseOwed()
        // Order matters: the size first (the host also re-sends the monitor list with it), then the quality profile, then frames.
        if let preferred = preferredMonitorIndex {
            try conn.send("get-screen-dimensions", ["monitorIndex": preferred])
        } else {
            try conn.send("get-screen-dimensions")
        }
        try conn.send("set-focus", Self.focusPayload(zoom: 1, viewerWidth: viewerWidth, dpr: dpr, quality: requestedQuality, fastStart: fastStart))
        try conn.send("start-streaming", streamPayload())
        // The host forgets it with each start.
        if videoRegion != nil { sendVideoRegion() }
        armNoFrameTimer()
    }

    private func sendVideoRegion() {
        guard started else { return }
        let payload: [String: Any] = videoRegion.map { ["x": $0.x, "y": $0.y, "w": $0.w, "h": $0.h] } ?? [:]
        try? send("video-region", payload)
    }

    private func streamPayload() -> [String: Any]? {
        var payload: [String: Any] = [:]
        if fastStartEnabled { payload["fastStart"] = true }
        if let preferred = preferredMonitorIndex { payload["monitorIndex"] = preferred }
        if !videoCodecs.isEmpty { payload["video"] = ["codecs": videoCodecs.map(\.name), "maxFps": 60] as [String: Any] }
        return payload.isEmpty ? nil : payload
    }

    /// The view is zoomed or resized: the host re-picks the encoding sharpness (it only changes when the tier does).
    public func setViewport(zoom: Double, viewerWidth: Double, dpr: Double, quality: QualityMode? = nil) throws {
        guard started else { return }
        let q = quality ?? focus.quality
        focus = (zoom, viewerWidth, dpr, q)
        try current().send("set-focus", Self.focusPayload(zoom: zoom, viewerWidth: viewerWidth, dpr: dpr, quality: q))
    }

    /// Explicitly updates the clarity mode (Auto / Ultra HD / HD / Standard / Smooth) on the active stream.
    public func setQuality(_ quality: QualityMode) throws {
        focus.quality = quality
        guard started else { return }
        try current().send("set-focus", Self.focusPayload(zoom: focus.zoom, viewerWidth: focus.viewerWidth, dpr: focus.dpr, quality: quality))
    }

    /// Ask for a whole frame again (an empty hash list means "I have nothing").
    public func requestFullFrame() throws {
        if isVideo { return try send("video-key") }
        try current().send("request-screen-with-hashes", ["tileHashes": [Any]()])
    }

    /// Tell the host the person is interacting, so it leaves its slow idle frame rate (the web client sends it before input).
    public func boostStream() throws { try current().send("boost-stream") }

    public func selectMonitor(_ index: Int) throws {
        guard (0...Self.maxMonitorIndex).contains(index) else { return }
        preferredMonitorIndex = index
        activeMonitorIndex = index
        releaseHeld()
        try current().send("select_monitor", ["index": index])
        sawFrame = false
        firstVideo = nil
        if started { awaitingScreen = true; state = .waitingForHost; armNoFrameTimer() }
    }

    /// Stop streaming and let go of the connection. A button still held on the computer is released first (or owed, when
    /// the link is already gone).
    public func stop() {
        if started {
            releaseHeld()
            // Best effort: the link may already be gone, and the host stops streaming when the socket closes anyway.
            try? send("stop-streaming")
        }
        halt()
        state = .idle
    }

    /// The link went away (the app reconnects with a new connection and calls `start` again). Nothing can be sent now;
    /// a button that was down stays owed.
    public func connectionLost() {
        guard started else { return }
        halt()
        state = .idle
    }

    private func halt() {
        started = false
        awaitingScreen = false
        noFrameTask?.cancel(); noFrameTask = nil
        ackTask?.cancel(); ackTask = nil
        pendingAck = nil
        videoKeyTask?.cancel(); videoKeyTask = nil
        moveTask?.cancel(); moveTask = nil
        pendingMove = nil
        keyTask?.cancel(); keyTask = nil
        keyQueue = []
        unbind()
    }

    // MARK: acknowledging

    /// The tiles of the frame with this timestamp are on screen: let the host send the next one (it keeps at most two
    /// frames in flight, and falls back to one frame per 1.5 s without acks). Calls close together are merged into one
    /// ack for the newest timestamp.
    public func acknowledge(timestamp: Double) {
        guard started, timestamp.isFinite else { return }
        pendingAck = max(pendingAck ?? timestamp, timestamp)
        guard timing.ackCoalesce > 0 else { flushAck(); return }
        guard ackTask == nil else { return }
        let (wait, sleep) = (timing.ackCoalesce, self.sleep)
        ackTask = Task { [weak self] in
            try? await sleep(wait)
            guard !Task.isCancelled else { return }
            self?.ackTask = nil
            self?.flushAck()
        }
    }

    private func flushAck() {
        guard started, let ts = pendingAck else { return }
        pendingAck = nil
        // The exact f64 the host sent: it releases every in-flight frame with a timestamp up to it.
        try? send("tile-ack", ["ts": ts])
    }

    // MARK: video

    /// The picture is on screen. Acknowledged at once: the time until the host hears it is how it learns what the link carries.
    public func videoShown(_ sequence: UInt32, decodeMs: Double) {
        guard started else { return }
        unshownKeys = 0
        if !awaitingScreen, let firstVideo, sequence >= firstVideo { frameArrived() }
        meter.decoded(at: clock(), ms: decodeMs)
        acknowledgeVideo(sequence)
    }

    /// The picture could not be decoded. It still counts as received; what follows is useless until a key frame.
    public func videoFailed(_ sequence: UInt32) {
        guard started else { return }
        needsVideoKey = true
        acknowledgeVideo(sequence)
        if unshownKeys >= Self.maxUnshownKeys { refuseVideo() } else { requestVideoKey() }
    }

    /// So many pictures that need nothing before them, and not one showed: this device cannot play what the host sends.
    nonisolated static let maxUnshownKeys = 3

    private func refuseVideo() {
        videoCodecs = []
        leaveVideo()
        awaitingScreen = true
        try? send("start-streaming", streamPayload())
    }

    private func acknowledgeVideo(_ sequence: UInt32) { try? send("video-ack", ["seq": Int(sequence)]) }

    private func requestVideoKey() {
        guard videoKeyTask == nil else { return }
        let wait = lastVideoKeyRequest + timing.videoKeyInterval - clock()
        guard wait > 0 else {
            lastVideoKeyRequest = clock()
            try? send("video-key")
            return
        }
        // Not dropped: on a still screen nothing else would ever ask again.
        let sleep = self.sleep
        videoKeyTask = Task { [weak self] in
            try? await sleep(wait)
            guard !Task.isCancelled, let self else { return }
            self.videoKeyTask = nil
            if self.started, self.needsVideoKey { self.requestVideoKey() }
        }
    }

    private func handleVideo(_ items: [Any]) {
        guard started, let data = Self.binary(in: items) else { return }
        guard let packet = DesktopVideoPacket.parse(data) else {
            malformedFrames += 1
            unshownKeys += 1
            if let sequence = DesktopVideoPacket.sequence(in: data) { videoFailed(sequence) }
            return
        }
        // From before the host announced this screen, or after a hole: it cannot be drawn, but the host waits for the answer.
        let follows = packet.isKey || (!needsVideoKey && lastVideo.map { $0 &+ 1 == packet.sequence } == true)
        guard !awaitingScreen, follows, let onVideo else {
            needsVideoKey = true
            acknowledgeVideo(packet.sequence)
            if !awaitingScreen, onVideo != nil { requestVideoKey() }
            return
        }
        needsVideoKey = false
        lastVideo = packet.sequence
        if firstVideo == nil { firstVideo = packet.sequence }
        if packet.isKey { unshownKeys += 1 }
        isVideo = true
        videoPause = nil
        videoSize = (packet.width, packet.height)
        meter.received(at: clock(), bytes: data.count, isNew: !packet.isRefinement, hostDelay: packet.hostDelayMs)
        onVideo(packet)
    }

    private func handleVideoStopped(_ items: [Any]) {
        guard started else { return }
        let payload = items.first as? [String: Any]
        let reason = String((payload?["reason"] as? String ?? "").prefix(40))
        videoPause = VideoPause(reason: reason, retryIn: WireNumber.int(payload?["retryInMs"], in: 1...86_400_000).map { Double($0) / 1000 })
        leaveVideo()
        guard reason == "user-stopped" else { return }
        noFrameTask?.cancel(); noFrameTask = nil
        state = .unavailable(.stoppedAtComputer)
    }

    private func leaveVideo() {
        videoKeyTask?.cancel(); videoKeyTask = nil
        needsVideoKey = true
        firstVideo = nil
        isVideo = false
        quality = nil
        meter.clear()
        onVideoStopped?()
    }

    private func frameArrived() {
        guard state != .streaming else { return }
        noFrameTask?.cancel(); noFrameTask = nil
        sawFrame = true
        state = .streaming
    }

    /// What the stream does right now; nil while nothing streams.
    public func stats() -> StreamStats? {
        guard state == .streaming else { return nil }
        let sum = meter.summary(at: clock())
        // Tiles are placed on the full canvas, but their pictures are made smaller on a slow link.
        func tiles(_ edge: Int?) -> Int { Int((Double(edge ?? 0) * min(quality?.outputScale ?? 1, 1)).rounded()) }
        return StreamStats(picturesPerSecond: sum.picturesPerSecond, kbps: sum.kbps, hostDelayMs: isVideo ? sum.hostDelay : nil,
                           roundTripMs: isVideo ? quality?.rttMs : nil, decodeMs: isVideo ? sum.decodeMs : nil,
                           codec: isVideo ? quality?.codec?.name.uppercased() : nil,
                           width: isVideo ? videoSize?.width ?? 0 : tiles(screen?.width), height: isVideo ? videoSize?.height ?? 0 : tiles(screen?.height),
                           limitKbps: quality?.bitrate.map { $0 / 1000 })
    }

    // MARK: mouse

    /// The connection input may go to, nil (refuse, send nothing) while the screen is not showing.
    private func inputConnection() throws -> HostConnection? {
        guard started, state == .streaming, screen != nil else { return nil }
        return try current()
    }

    /// Move the pointer. At most one event per `moveInterval`; the last position of a burst still goes out.
    public func moveMouse(x: Double, y: Double) throws {
        guard try inputConnection() != nil, Self.finite(x, y) else { return }
        let (px, py) = (Self.percent(x), Self.percent(y))
        // Something waits in the ordered queue: this move goes behind it, replacing a move that already waits there.
        if !keyQueue.isEmpty || keyTask != nil {
            moveTask?.cancel(); moveTask = nil
            pendingMove = nil
            if case .move? = keyQueue.last { keyQueue[keyQueue.count - 1] = .move(px, py) } else { keyQueue.append(.move(px, py)) }
            return
        }
        let wait = lastMoveSent + timing.moveInterval - clock()
        if wait <= 0 && moveTask == nil {
            lastMoveSent = clock()
            try send("mouse-move", ["x": px, "y": py])
            return
        }
        pendingMove = (px, py)
        guard moveTask == nil else { return }
        let sleep = self.sleep
        moveTask = Task { [weak self] in
            try? await sleep(max(wait, 0.001))
            guard !Task.isCancelled, let self else { return }
            self.moveTask = nil
            self.flushMove()
        }
    }

    private func flushMove() {
        guard started, state == .streaming, let move = pendingMove else { pendingMove = nil; return }
        pendingMove = nil
        lastMoveSent = clock()
        try? send("mouse-move", ["x": move.x, "y": move.y])
    }

    /// - Parameter smallest: what is smaller than this (percent of the screen) is not clicked; `onClickWithheld` tells. Nil clicks
    ///   whatever is there, and so does a host without `ScreenInfo.assist`.
    public func click(x: Double, y: Double, button: Button = .left, double: Bool = false, smallest: DesktopZoom.Size? = nil) throws {
        guard Self.finite(x, y) else { return }
        var payload = Self.point(x, y, ["button": button.rawValue])
        if double { payload["double"] = true }
        if let smallest, screen?.assist != nil { payload["smallest"] = ["w": smallest.width, "h": smallest.height] }
        try pointerEvent("mouse-click", payload)
    }

    /// Hold a button down at a point; moves while it is held drag (host side). Pair every press with a release.
    public func press(x: Double, y: Double, button: Button = .left) throws {
        guard held == nil, Self.finite(x, y) else { return }
        // Recorded BEFORE it is sent: a press that fails half way must still be released.
        guard try inputConnection() != nil else { return }
        held = (button, Self.percent(x), Self.percent(y))
        pressSent = false
        do { try pointerEvent("mouse-press", Self.point(x, y, ["button": button.rawValue])) } catch { held = nil; throw error }
    }

    /// Let go of the button this session pressed. Allowed whatever the state; when the connection is gone the release is
    /// owed and goes out first thing after the next `start`. Does nothing when no button is down.
    public func release(x: Double, y: Double, button: Button = .left) throws {
        guard let h = held else { return }
        let at = Self.finite(x, y) ? (Self.percent(x), Self.percent(y)) : (h.x, h.y)
        held = (h.button, at.0, at.1)
        moveTask?.cancel(); moveTask = nil
        pendingMove = nil
        // In order behind whatever is queued (a press that waits must go first). `held` stays set until the release is
        // actually sent, so a link that breaks in between still owes it.
        if started, state == .streaming, let conn = activeConnection, conn.state == .admitted {
            try enqueue(.pointer("mouse-release", Self.point(at.0, at.1, ["button": h.button.rawValue])))
        } else {
            releaseHeld()
        }
    }

    /// Sends the release this session still owes (a button it pressed, whose release could not be sent because the link was
    /// gone), if there is an admitted connection now, and, once, repeats a release that was sent only a moment before the
    /// link changed (it may have gone into a dead link). The owner calls it as soon as a new connection is admitted, so the
    /// host does not keep a button down until the old connection times out. Does nothing when nothing is owed or recent.
    public func releaseOwed() {
        releaseHeld()
        guard held == nil, let last = lastRelease, clock() - last.at <= Self.releaseRecheckWindow,
              let conn = connection(), conn.state == .admitted, lastReleaseConnection !== conn else { return }
        lastRelease = nil                                            // once
        try? conn.send("mouse-release", Self.point(last.x, last.y, ["button": last.button.rawValue]))
    }

    /// Sends the release for a button that is down, if the link allows; otherwise it stays owed.
    private func releaseHeld() {
        guard let h = held, let conn = activeConnection else { return }
        // A press that never left the phone (still queued, or dropped) left nothing on the computer to release.
        guard pressSent else { held = nil; return }
        let payload = Self.point(h.x, h.y, ["button": h.button.rawValue])
        do {
            try conn.send("mouse-release", payload)
            noteReleaseSent(h, on: conn)
            held = nil
            pressSent = false
            lastMoveSent = clock()
        } catch {}                                                   // the link failed between the check and the send: still owed
    }

    private func noteReleaseSent(_ h: (button: Button, x: Double, y: Double), on conn: HostConnection) {
        lastRelease = (h.x, h.y, h.button, clock())
        lastReleaseConnection = conn
    }

    public func dragSelect(startX: Double, startY: Double, endX: Double, endY: Double) throws {
        guard Self.finite(startX, startY, endX, endY) else { return }
        try pointerEvent("mouse-drag-select", ["startX": Self.percent(startX), "startY": Self.percent(startY),
                                               "endX": Self.percent(endX), "endY": Self.percent(endY)])
    }

    /// `amount` is the host's scroll units (it uses 60 when omitted).
    public func scroll(_ direction: ScrollDirection, amount: Int? = nil) throws {
        guard try inputConnection() != nil else { return }
        var payload: [String: Any] = ["direction": direction.rawValue]
        if let amount { payload["amount"] = amount }
        try enqueue(.pointer("scroll", payload))
    }

    /// Continuous 2D trackpad scroll with Apple Trackpad gesture & momentum phases.
    /// Carries legacy `direction`/`amount` alongside `deltaX`/`deltaY` so older hosts also scroll smoothly.
    public func scrollTrackpad(deltaX: Int, deltaY: Int, phase: ScrollPhase = .changed, momentumPhase: MomentumPhase = .none) throws {
        guard try inputConnection() != nil else { return }
        let clampedX = max(-1000, min(1000, deltaX))
        let clampedY = max(-1000, min(1000, deltaY))
        var payload: [String: Any] = [
            "deltaX": clampedX,
            "deltaY": clampedY,
            "continuous": true,
            "phase": phase.rawValue,
            "momentumPhase": momentumPhase.rawValue,
        ]
        if abs(clampedY) >= abs(clampedX), clampedY != 0 {
            payload["direction"] = clampedY > 0 ? ScrollDirection.up.rawValue : ScrollDirection.down.rawValue
            payload["amount"] = abs(clampedY)
        } else if clampedX != 0 {
            payload["direction"] = clampedX > 0 ? ScrollDirection.left.rawValue : ScrollDirection.right.rawValue
            payload["amount"] = abs(clampedX)
            payload["horizontal"] = true
        }
        if keyQueue.isEmpty && keyTask == nil {
            try send("scroll", payload)
        } else {
            try enqueue(.pointer("scroll", payload))
        }
    }

    /// Events that carry their own position replace a move still waiting its turn.
    private func pointerEvent(_ event: String, _ payload: [String: Any]) throws {
        guard try inputConnection() != nil else { return }
        moveTask?.cancel(); moveTask = nil
        pendingMove = nil
        try enqueue(.pointer(event, payload))
    }

    // MARK: keyboard

    /// A key by its robotjs name (`enter`, `escape`, `tab`, `backspace`, `delete`, `up`, `down`, `left`, `right`, `home`,
    /// `end`, `pageup`, `pagedown`, `f1`..`f12`, `space`) or a single character. With a modifier other than shift a
    /// single character is a shortcut (`c` + `command`); without one the host types it as text unless `raw` is true,
    /// in which case a single ASCII letter/digit is sent via physical `keyTap` so the host OS's active IME receives it.
    public func press(key: String, modifiers: [Modifier] = [], raw: Bool = false) throws {
        guard !key.isEmpty, try inputConnection() != nil else { return }
        try enqueue(.key(key, modifiers, raw))
    }

    /// Typed text. A line break is sent as an Enter key press and a tab as a Tab key press (`KeyText`); other control
    /// characters are dropped. Long text is cut into chunks and paced. The host types text and keys in the order they
    /// arrive and never drops one, so the order against `press(key:)` is kept and the pacing is only courtesy.
    public func typeText(_ text: String) throws {
        guard !text.isEmpty, try inputConnection() != nil else { return }
        for piece in KeyText.pieces(from: text) {
            switch piece {
            case .key(let name): try enqueue(.key(name, [], false))
            case .text(let string): for chunk in Self.chunks(of: string) { try enqueue(.text(chunk)) }
            }
        }
    }

    /// Pieces of at most `textChunkLimit` UTF-16 units, never cutting a character. One character that is longer than the
    /// limit by itself (a stack of combining marks) is cut between its scalars.
    nonisolated static func chunks(of text: String) -> [String] {
        var result: [String] = []
        var chunk = ""
        var units = 0
        func add(_ piece: String) {
            let n = piece.utf16.count
            if units + n > textChunkLimit, !chunk.isEmpty { result.append(chunk); chunk = ""; units = 0 }
            chunk += piece
            units += n
        }
        for character in text {
            let s = String(character)
            if s.utf16.count > textChunkLimit {
                for scalar in s.unicodeScalars { add(String(scalar)) }
            } else {
                add(s)
            }
        }
        if !chunk.isEmpty { result.append(chunk) }
        return result
    }

    private func enqueue(_ action: KeyAction) throws {
        _ = try current()
        if case .text(let more) = action, case .text(let queued)? = keyQueue.last,
           queued.utf16.count + more.utf16.count <= Self.textChunkLimit {
            keyQueue[keyQueue.count - 1] = .text(queued + more)
        } else {
            keyQueue.append(action)
        }
        guard keyTask == nil else { return }       // the waiting task will get to it
        pumpKeyboard()
    }

    private func pumpKeyboard() {
        while let next = keyQueue.first {
            guard started, state == .streaming else { keyQueue = []; return }
            let wait = lastKeySent + lastKeyGap - clock()
            if wait > 0 {
                let sleep = self.sleep
                keyTask = Task { [weak self] in
                    try? await sleep(wait)
                    guard !Task.isCancelled, let self else { return }
                    self.keyTask = nil
                    self.pumpKeyboard()
                }
                return
            }
            keyQueue.removeFirst()
            lastKeySent = clock()
            switch next {
            case .text(let text):
                lastKeyGap = timing.typeTextInterval
                try? send("type-text", ["text": text])
            case .key(let key, let modifiers, let raw):
                lastKeyGap = timing.keyInterval
                var payload: [String: Any] = ["key": key, "modifier": modifiers.map(\.rawValue)]
                if raw { payload["raw"] = true }
                try? send("key-press", payload)
            case .pointer(let event, let payload):
                lastKeyGap = 0                      // the host orders them itself; no pacing needed
                do {
                    try send(event, payload)
                    if event == "mouse-press" { pressSent = true }
                    if event == "mouse-release", let h = held, let conn = activeConnection {
                        noteReleaseSent(h, on: conn)
                        held = nil
                        pressSent = false
                    }
                } catch {}                          // a release that could not be sent stays owed
                lastMoveSent = clock()
            case .move(let x, let y):
                lastKeyGap = timing.moveInterval
                lastMoveSent = clock()
                try? send("mouse-move", ["x": x, "y": y])
            }
        }
    }

    // MARK: wire

    /// What runs stays on the connection it was started on, also when a better one has appeared: events on two ways overtake
    /// each other, and a release before its press leaves the button down. The owner moves it with `stop` and `start`.
    private var activeConnection: HostConnection? { started ? bound ?? connection() : connection() }

    private func current() throws -> HostConnection {
        guard let conn = activeConnection, conn.state == .admitted else { throw HostError.notAdmitted }
        return conn
    }

    /// The connection the stream runs on is up, whether or not it is still the preferred one.
    public var isOnLiveConnection: Bool { started && bound?.state == .admitted }

    /// The stream runs on this connection.
    public func isRunning(on connection: HostConnection) -> Bool { started && bound === connection }

    /// A button is held or typed text still waits to be sent: not the moment to change the connection.
    public var isBusy: Bool { held != nil || !keyQueue.isEmpty || keyTask != nil }

    private func send(_ event: String, _ payload: [String: Any]? = nil) throws {
        try current().send(event, payload)
    }

    private func bind(to conn: HostConnection) {
        guard bound !== conn else { return }
        unbind()
        bound = conn
        subscriptions = [
            conn.on("screen-dimensions") { [weak self] items in self?.handleScreen(items) },
            conn.on("monitors") { [weak self] items in self?.handleMonitors(items) },
            conn.on("frame_meta") { [weak self] items in self?.handleFrameMeta(items) },
            conn.on("tiles-bin-v2") { [weak self] items in self?.handleTiles(items) },
            conn.on("remote:ready") { [weak self] _ in self?.handleRemoteReady() },
            conn.on("remote:unavailable") { [weak self] _ in self?.handleUnavailable(.hostUnavailable) },
            conn.on("screen-error") { [weak self] items in self?.handleScreenError(items) },
            conn.on("input:rejected") { [weak self] items in self?.handleInputRejected(items) },
            conn.on("stream-quality") { [weak self] items in self?.handleStreamQuality(items) },
            conn.on("video-bin-v1") { [weak self] items in self?.handleVideo(items) },
            conn.on("video-stopped") { [weak self] items in self?.handleVideoStopped(items) },
            conn.on("click-withheld") { [weak self] items in self?.handleClickWithheld(items) },
            conn.on("typing-place") { [weak self] items in self?.handleTypingPlace(items) },
        ]
    }

    private func unbind() {
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        bound = nil
    }

    /// Asks a macOS host to open System Settings -> Accessibility and trigger the native TCC prompt for 9Vibe.
    public func requestHostAccessibilityPrompt() throws {
        try send("request-accessibility")
    }

    // MARK: what is on the desktop

    private static func size(_ any: Any?) -> DesktopZoom.Size? {
        guard let d = any as? [String: Any], let w = WireNumber.double(d["width"], in: 1...Double(maxCanvasEdge)),
              let h = WireNumber.double(d["height"], in: 1...Double(maxCanvasEdge)) else { return nil }
        return DesktopZoom.Size(width: w, height: h)
    }

    private func sendTypingWatch() {
        // Off is always said: the computer may have stopped offering it after it was switched on.
        guard started, screen?.assist != nil || !watchesTyping else { return }
        try? send("typing-watch", ["on": watchesTyping])
    }

    private func handleClickWithheld(_ items: [Any]) {
        guard started, let d = items.first as? [String: Any], let x = WireNumber.double(d["x"], in: 0...100), let y = WireNumber.double(d["y"], in: 0...100) else { return }
        onClickWithheld?(WithheldClick(x: x, y: y, target: DesktopRect(wire: d["rect"])))
    }

    private func handleTypingPlace(_ items: [Any]) {
        guard started, watchesTyping else { return }
        let d = items.first as? [String: Any]
        guard let rect = DesktopRect(wire: d?["rect"]) else { onTypingPlace?(nil); return }
        onTypingPlace?(TypingPlace(field: WireNumber.int(d?["field"], in: 0...Int(Int32.max)) ?? 0, rect: rect, isCaret: d?["caret"] as? Bool == true))
    }

    /// The windows on the computer; nil when it cannot say.
    public func windows() async throws -> [DesktopWindow]? {
        guard screen?.assist != nil else { return nil }
        let answer = try await current().request("desktop-windows", [String: Any](), timeout: 6)
        return DesktopWindow.list(wire: (answer as? [String: Any])?["windows"])
    }

    /// Brings a window to the front.
    /// - Returns: the display it is on and where (percent of that display); nil when it is gone or did not come.
    public func show(_ window: DesktopWindow) async throws -> (monitor: Int, rect: DesktopRect)? {
        let answer = try await current().request("desktop-show", ["id": window.id], timeout: 6)
        guard let shown = (answer as? [String: Any])?["shown"] as? [String: Any], let rect = DesktopRect(wire: shown["rect"]),
              let monitor = WireNumber.int(shown["monitorIndex"], in: 0...Self.maxMonitorIndex) else { return nil }
        return (monitor, rect)
    }

    // MARK: host events

    /// The largest capture edge accepted (8K is 7680); beyond that the number is garbage, not a screen.
    public nonisolated static let maxCanvasEdge = 16_384
    /// The host lists a handful of monitors; an index beyond this is garbage.
    public nonisolated static let maxMonitorIndex = 255

    private func handleScreen(_ items: [Any]) {
        guard started, let d = items.first as? [String: Any],
              let w = WireNumber.int(d["width"], in: 1...Self.maxCanvasEdge),
              let h = WireNumber.int(d["height"], in: 1...Self.maxCanvasEdge) else { return }
        let info = ScreenInfo(width: w, height: h,
                              tileWidth: WireNumber.int(d["tileWidth"], in: 0...Self.maxCanvasEdge) ?? 0,
                              tileHeight: WireNumber.int(d["tileHeight"], in: 0...Self.maxCanvasEdge) ?? 0,
                              tileCount: WireNumber.int(d["tileCount"], in: 0...1_000_000) ?? 0,
                              scaleFactor: WireNumber.double(d["scaleFactor"], in: 0...16) ?? 1,
                              originalWidth: WireNumber.int(d["originalWidth"], in: 1...Self.maxCanvasEdge) ?? w,
                              originalHeight: WireNumber.int(d["originalHeight"], in: 1...Self.maxCanvasEdge) ?? h,
                              cursorCaptured: d["cursorCaptured"] as? Bool == true,
                              inputControlAllowed: (d["inputControlAllowed"] as? Bool) ?? true,
                              clickAtOnce: d["clickAtOnce"] as? Bool == true, assist: Self.size(d["assist"]))
        let couldAssist = screen?.assist != nil && !awaitingScreen
        screen = info
        awaitingScreen = false
        onScreen?(info)
        // A start of the stream, or one whose video came back, has forgotten it.
        if !couldAssist, watchesTyping { sendTypingWatch() }
        // A screen size alone proves nothing about capture: the host answers with its monitor's metadata even when the
        // capture itself fails. Only a tile ends the waiting.
    }

    private func handleMonitors(_ items: [Any]) {
        guard let d = items.first as? [String: Any], let rows = d["list"] as? [[String: Any]] else { return }
        monitors = rows.prefix(Self.maxMonitorIndex + 1).compactMap { row in
            guard let index = WireNumber.int(row["index"], in: 0...Self.maxMonitorIndex) else { return nil }
            return Monitor(index: index, name: String((row["name"] as? String ?? "").prefix(80)),
                           width: WireNumber.int(row["width"], in: 0...Self.maxCanvasEdge) ?? 0,
                           height: WireNumber.int(row["height"], in: 0...Self.maxCanvasEdge) ?? 0,
                           x: WireNumber.int(row["x"], in: -1_000_000...1_000_000) ?? 0,
                           y: WireNumber.int(row["y"], in: -1_000_000...1_000_000) ?? 0,
                           scale: WireNumber.double(row["scale"], in: 0...16) ?? 1,
                           primary: row["primary"] as? Bool == true)
        }
        let hostActive = WireNumber.int(d["activeIndex"], in: 0...Self.maxMonitorIndex)
        activeMonitorIndex = hostActive
        if let preferred = preferredMonitorIndex {
            if monitors.contains(where: { $0.index == preferred }) {
                // Reconcile if host started on a different display (e.g. older host without monitorIndex in start-streaming).
                if started && hostActive != preferred {
                    try? selectMonitor(preferred)
                }
            } else if !monitors.isEmpty {
                // Previously selected monitor was physically disconnected; fall back to host's active display.
                preferredMonitorIndex = hostActive
            }
        }
        onMonitors?()
    }

    private func handleFrameMeta(_ items: [Any]) {
        guard started else { return }
        if let index = WireNumber.int((items.first as? [String: Any])?["monitorIndex"], in: 0...Self.maxMonitorIndex) {
            activeMonitorIndex = index
            onMonitors?()
        }
        onReset?()
    }

    private func handleTiles(_ items: [Any]) {
        guard started, let data = Self.binary(in: items) else { return }
        guard let batch = try? TileBatch.parse(data) else { malformedFrames += 1; return }
        if batch.tiles.isEmpty {
            // Nothing to draw, but the host counts the frame in flight until acked.
            if batch.skipped > 0 { acknowledge(timestamp: batch.timestamp) }
            return
        }
        if awaitingScreen {
            // From before the host announced this screen (the stream before a restart, the monitor before a switch): painting
            // it would put the old picture on the new canvas. Acked, so the host does not stall waiting for it.
            acknowledge(timestamp: batch.timestamp)
            return
        }
        if isVideo { leaveVideo() }
        meter.received(at: clock(), bytes: data.count, isNew: batch.timestamp != lastTileTimestamp)
        lastTileTimestamp = batch.timestamp
        frameArrived()
        onBatch?(batch)
    }

    /// The host (re)attached its remote handlers for this connection. Start again unless frames already flow: a
    /// `start-streaming` that arrived before the handlers existed was lost.
    private func handleRemoteReady() {
        guard started, !sawFrame, let conn = bound, conn === connection() else { return }
        awaitingScreen = true
        if let preferred = preferredMonitorIndex {
            try? conn.send("get-screen-dimensions", ["monitorIndex": preferred])
        } else {
            try? conn.send("get-screen-dimensions")
        }
        try? conn.send("set-focus", Self.focusPayload(zoom: focus.zoom, viewerWidth: focus.viewerWidth, dpr: focus.dpr, quality: focus.quality, fastStart: fastStartEnabled))
        try? conn.send("start-streaming", streamPayload())
        if videoRegion != nil { sendVideoRegion() }
    }

    private func handleStreamQuality(_ items: [Any]) {
        guard started, let d = items.first as? [String: Any],
              let tierRaw = d["tier"] as? String,
              let tier = QualityTier(rawValue: tierRaw) else { return }
        let mode = (d["mode"] as? String).flatMap(QualityMode.init(rawValue:)) ?? (focus.quality ?? .auto)
        let scale = WireNumber.double(d["outputScale"], in: 0.1...4.0) ?? tier.targetScale
        let info = StreamQuality(mode: mode, tier: tier, outputScale: scale,
                                 jpegQuality: WireNumber.int(d["jpegQuality"], in: 10...100) ?? tier.targetQuality,
                                 rttMs: WireNumber.int(d["rttMs"], in: 0...60_000),
                                 codec: (d["codec"] as? String).flatMap(DesktopVideoPacket.Codec.init(name:)),
                                 bitrate: WireNumber.int(d["bitrate"], in: 0...1_000_000_000), fps: WireNumber.int(d["fps"], in: 0...240))
        quality = info
        onQualityChange?(info)
    }

    private static func isRelease(_ action: KeyAction) -> Bool {
        if case .pointer(let event, _) = action { return event == "mouse-release" }
        return false
    }

    private static func isPress(_ action: KeyAction) -> Bool {
        if case .pointer(let event, _) = action { return event == "mouse-press" }
        return false
    }

    /// The host refuses everything from this device until it hears `input:resume {epoch}` (it sent `input:rejected {reason,
    /// epoch}`). So: drop what is still queued here (sending more only feeds the refusal, and a half-sent command must not
    /// continue), KEEP a queued release (a button left down is worse than anything else; the host never refuses one), keep
    /// `held` truthful, tell the owner, and answer with the epoch.
    private func handleInputRejected(_ items: [Any]) {
        guard started else { return }
        let pressWasQueued = keyQueue.contains(where: Self.isPress)
        keyQueue = keyQueue.filter(Self.isRelease)
        if pressWasQueued {
            // The press never reached the host, so there is nothing to release, and the queued release has no button to let go.
            held = nil
            pressSent = false
            keyQueue = []
        }
        keyTask?.cancel(); keyTask = nil
        onInputRejected?()
        if let epoch = WireNumber.int((items.first as? [String: Any])?["epoch"], in: 0...Self.maxEpoch) {
            try? send("input:resume", ["epoch": epoch])
        }
        pumpKeyboard()                                  // a kept release goes out now
    }

    /// JavaScript's largest exact integer: the host reads the epoch as a number.
    public nonisolated static let maxEpoch = 9_007_199_254_740_991

    private func handleUnavailable(_ reason: Reason) {
        guard started, !sawFrame else { return }
        noFrameTask?.cancel(); noFrameTask = nil
        state = .unavailable(reason)
    }

    private func handleScreenError(_ items: [Any]) {
        guard started, !sawFrame else { return }
        let text = String(((items.first as? [String: Any])?["error"] as? String ?? "").prefix(200))
        handleUnavailable(.captureFailed(text))
    }

    /// Waiting for the first tile: ask for a full frame once (`noFrameRetry`), say "still waiting" (`slowHint`), give up
    /// (`noFrameTimeout`). A tile that arrives after giving up still brings the screen up.
    private func armNoFrameTimer() {
        noFrameTask?.cancel()
        let (retry, hint, timeout, sleep) = (timing.noFrameRetry, timing.slowHint, timing.noFrameTimeout, self.sleep)
        noFrameTask = Task { [weak self] in
            @MainActor func waiting(_ me: RemoteDesktopSession?) -> RemoteDesktopSession? {
                guard !Task.isCancelled, let me, me.started, !me.sawFrame else { return nil }
                return me
            }
            try? await sleep(retry)
            guard let a = waiting(self) else { return }
            try? a.requestFullFrame()
            try? await sleep(max(hint - retry, 0))
            guard let b = waiting(self) else { return }
            b.state = .stillWaiting
            try? await sleep(max(timeout - hint, 0))
            guard let c = waiting(self) else { return }
            c.state = .unavailable(.noFrames)
        }
    }

    // MARK: helpers

    /// The frame attachment: Socket.IO hands binary over as `Data`; a byte array is accepted too.
    nonisolated static func binary(in items: [Any]) -> Data? {
        if let d = items.first as? Data { return d }
        if let bytes = items.first as? [UInt8] { return Data(bytes) }
        return nil
    }

    /// A NaN or infinite coordinate means a broken gesture: the event is dropped, never turned into a click at the corner.
    nonisolated static func finite(_ values: Double...) -> Bool { values.allSatisfy(\.isFinite) }

    nonisolated static func percent(_ value: Double) -> Double { min(max(value, 0), 100) }

    nonisolated static func point(_ x: Double, _ y: Double, _ extra: [String: Any]) -> [String: Any] {
        var payload = extra
        payload["x"] = percent(x)
        payload["y"] = percent(y)
        return payload
    }

    nonisolated static func focusPayload(zoom: Double, viewerWidth: Double, dpr: Double, quality: QualityMode? = nil, fastStart: Bool = false) -> [String: Any] {
        guard let quality else {
            var base: [String: Any] = ["rect": NSNull(), "zoom": zoom, "viewerWidth": viewerWidth, "dpr": dpr]
            if fastStart { base["fastStart"] = true }
            return base
        }
        let tier = quality.fixedTier ?? .ultra
        // Backward-compatible effective width hint so even an older host without `quality` support adjusts sharpness.
        let compatWidth: Double = switch quality {
        case .auto, .ultra: max(viewerWidth, 1600)
        case .high: max(viewerWidth, 960)
        case .standard: min(max(viewerWidth, 420), 680)
        case .smooth: min(max(viewerWidth, 260), 420)
        }
        let compatZoom: Double = switch quality {
        case .auto, .ultra: max(zoom, 1.0)
        case .high: min(max(zoom, 0.85), 1.0)
        case .standard: 0.72
        case .smooth: 0.50
        }
        var payload: [String: Any] = [
            "rect": NSNull(),
            "zoom": compatZoom,
            "viewerWidth": compatWidth,
            "dpr": dpr,
            "quality": quality.rawValue,
            "targetScale": tier.targetScale,
            "targetQuality": tier.targetQuality,
            "adaptive": quality == .auto,
        ]
        if fastStart { payload["fastStart"] = true }
        return payload
    }
}
