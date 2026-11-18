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
@MainActor
public final class RemoteDesktopSession {
    public enum State: Equatable, Sendable {
        case idle
        /// Asked to stream; nothing has been drawn yet.
        case waitingForHost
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

    public enum Button: String, Sendable { case left, right, middle }
    public enum ScrollDirection: String, Sendable { case up, down, left, right }
    /// Names the host's robotjs takes.
    public enum Modifier: String, Sendable { case control, command, alt, shift }

    public struct Timing: Sendable {
        /// Minimum gap between two `mouse-move` events (the host drops moves within 8 ms of each other).
        public var moveInterval: TimeInterval = 1.0 / 60
        /// Minimum gap after a `type-text` (the host drops a call within 100 ms of the last one).
        public var typeTextInterval: TimeInterval = 0.15
        /// Minimum gap after a `key-press` (the host drops the same key within 10 ms).
        public var keyInterval: TimeInterval = 0.03
        /// Acks within this window are merged into one carrying the newest timestamp. 0 sends each at once.
        public var ackCoalesce: TimeInterval = 1.0 / 60
        /// With no tile yet after this long, ask for a full frame once.
        public var noFrameRetry: TimeInterval = 2.5
        /// With no tile yet after this long, give up waiting and report `.unavailable(.noFrames)`.
        public var noFrameTimeout: TimeInterval = 8
        /// Once the host has announced a screen size (so it is capturing) the first tile gets this long, counted from that announcement.
        public var slowHostGrace: TimeInterval = 60
        public init() {}
    }

    /// The host truncates `type-text` at 1000 UTF-16 units; stay well under it.
    public nonisolated static let textChunkLimit = 500

    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public private(set) var screen: ScreenInfo?
    public private(set) var monitors: [Monitor] = []
    public private(set) var activeMonitorIndex: Int?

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

    private let connection: @MainActor () -> HostConnection?
    private let timing: Timing
    private let clock: () -> TimeInterval
    private var bound: HostConnection?
    private var subscriptions: [HostConnection.Subscription] = []
    private var started = false
    private var sawFrame = false
    private var screenSeen = false
    private var noFrameTask: Task<Void, Never>?

    private var pendingAck: Double?
    private var ackTask: Task<Void, Never>?

    private var lastMoveSent: TimeInterval = -.infinity
    private var pendingMove: (x: Double, y: Double)?
    private var moveTask: Task<Void, Never>?
    private var held: (button: Button, x: Double, y: Double)?

    private enum KeyAction { case text(String), key(String, [Modifier]) }
    private var keyQueue: [KeyAction] = []
    private var keyTask: Task<Void, Never>?
    private var lastKeySent: TimeInterval = -.infinity
    private var lastKeyGap: TimeInterval = 0

    public init(connection: @escaping @MainActor () -> HostConnection?, timing: Timing = Timing(),
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.connection = connection
        self.timing = timing
        self.clock = clock
    }

    // MARK: lifecycle

    /// Ask the host to stream. `viewerWidth` is the view's width in points and `dpr` the screen scale: the host picks
    /// how sharp to encode from them (`set-focus`). Safe to call again (after a reconnect, or coming back to the
    /// foreground): the host restarts with a full frame.
    public func start(viewerWidth: Double, dpr: Double) throws {
        let conn = try current()
        bind(to: conn)
        started = true
        sawFrame = false
        screenSeen = false
        state = .waitingForHost
        // Order matters: the size first (the host also re-sends the monitor list with it), then the quality profile, then frames.
        try conn.send("get-screen-dimensions")
        try conn.send("set-focus", Self.focusPayload(zoom: 1, viewerWidth: viewerWidth, dpr: dpr))
        try conn.send("start-streaming")
        armNoFrameTimer()
    }

    /// The view is zoomed or resized: the host re-picks the encoding sharpness (it only changes when the tier does).
    public func setViewport(zoom: Double, viewerWidth: Double, dpr: Double) throws {
        try current().send("set-focus", Self.focusPayload(zoom: zoom, viewerWidth: viewerWidth, dpr: dpr))
    }

    /// Ask for a whole frame again (an empty hash list means "I have nothing").
    public func requestFullFrame() throws {
        try current().send("request-screen-with-hashes", ["tileHashes": [Any]()])
    }

    /// Tell the host the person is interacting, so it leaves its slow idle frame rate (the web client sends it before input).
    public func boostStream() throws { try current().send("boost-stream") }

    public func selectMonitor(_ index: Int) throws {
        try current().send("select_monitor", ["index": index])
        sawFrame = false
        screenSeen = false
        if started { state = .waitingForHost; armNoFrameTimer() }
    }

    /// Stop streaming and let go of the connection. A button still held on the computer is released first.
    public func stop() {
        if started {
            if let held { try? send("mouse-release", Self.point(held.x, held.y, ["button": held.button.rawValue])) }
            // Best effort: the link may already be gone, and the host stops streaming when the socket closes anyway.
            try? send("stop-streaming")
        }
        halt()
        state = .idle
    }

    /// The link went away (the app reconnects with a new connection and calls `start` again). Nothing can be sent now.
    public func connectionLost() {
        guard started else { return }
        halt()
        state = .idle
    }

    private func halt() {
        started = false
        held = nil
        noFrameTask?.cancel(); noFrameTask = nil
        ackTask?.cancel(); ackTask = nil
        pendingAck = nil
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
        let wait = timing.ackCoalesce
        ackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.ackTask = nil
            self?.flushAck()
        }
    }

    private func flushAck() {
        guard let ts = pendingAck else { return }
        pendingAck = nil
        // The exact f64 the host sent: it releases every in-flight frame with a timestamp up to it.
        try? send("tile-ack", ["ts": ts])
    }

    // MARK: mouse

    /// Move the pointer. At most one event per `moveInterval`; the last position of a burst still goes out.
    public func moveMouse(x: Double, y: Double) throws {
        _ = try current()
        guard Self.finite(x, y) else { return }
        let (px, py) = (Self.percent(x), Self.percent(y))
        let wait = lastMoveSent + timing.moveInterval - clock()
        if wait <= 0 && moveTask == nil {
            lastMoveSent = clock()
            try send("mouse-move", ["x": px, "y": py])
            return
        }
        pendingMove = (px, py)
        guard moveTask == nil else { return }
        moveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 0.001) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.moveTask = nil
            self.flushMove()
        }
    }

    private func flushMove() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        lastMoveSent = clock()
        try? send("mouse-move", ["x": move.x, "y": move.y])
    }

    public func click(x: Double, y: Double, button: Button = .left, double: Bool = false) throws {
        guard Self.finite(x, y) else { return }
        var payload = Self.point(x, y, ["button": button.rawValue])
        if double { payload["double"] = true }
        try pointerEvent("mouse-click", payload)
    }

    /// Hold a button down at a point; moves while it is held drag (host side). Pair every press with a release.
    public func press(x: Double, y: Double, button: Button = .left) throws {
        guard Self.finite(x, y) else { return }
        try pointerEvent("mouse-press", Self.point(x, y, ["button": button.rawValue]))
        held = (button, Self.percent(x), Self.percent(y))
    }

    public func release(x: Double, y: Double, button: Button = .left) throws {
        guard Self.finite(x, y) else { return }
        try pointerEvent("mouse-release", Self.point(x, y, ["button": button.rawValue]))
        held = nil
    }

    public func dragSelect(startX: Double, startY: Double, endX: Double, endY: Double) throws {
        guard Self.finite(startX, startY, endX, endY) else { return }
        try pointerEvent("mouse-drag-select", ["startX": Self.percent(startX), "startY": Self.percent(startY),
                                               "endX": Self.percent(endX), "endY": Self.percent(endY)])
    }

    /// `amount` is the host's scroll units (it uses 60 when omitted).
    public func scroll(_ direction: ScrollDirection, amount: Int? = nil) throws {
        var payload: [String: Any] = ["direction": direction.rawValue]
        if let amount { payload["amount"] = amount }
        try current().send("scroll", payload)
    }

    /// Events that carry their own position replace a move still waiting its turn.
    private func pointerEvent(_ event: String, _ payload: [String: Any]) throws {
        let conn = try current()
        moveTask?.cancel(); moveTask = nil
        pendingMove = nil
        try conn.send(event, payload)
        lastMoveSent = clock()
    }

    // MARK: keyboard

    /// A key by its robotjs name (`enter`, `escape`, `tab`, `backspace`, `delete`, `up`, `down`, `left`, `right`, `home`,
    /// `end`, `pageup`, `pagedown`, `f1`..`f12`, `space`) or a single character. With a modifier other than shift a
    /// single character is a shortcut (`c` + `command`); without one the host types it as text.
    public func press(key: String, modifiers: [Modifier] = []) throws {
        guard !key.isEmpty else { return }
        try enqueue(.key(key, modifiers))
    }

    /// Typed text. Long text is cut into chunks and paced, and text typed in quick succession is merged into one call,
    /// because the host drops a `type-text` that follows another within 100 ms. Order against `press(key:)` is kept.
    public func typeText(_ text: String) throws {
        guard !text.isEmpty else { return }
        _ = try current()
        var chunk = ""
        var units = 0
        for character in text {
            let n = String(character).utf16.count
            if units + n > Self.textChunkLimit, !chunk.isEmpty {
                try enqueue(.text(chunk))
                chunk = ""; units = 0
            }
            chunk.append(character)
            units += n
        }
        if !chunk.isEmpty { try enqueue(.text(chunk)) }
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
            let wait = lastKeySent + lastKeyGap - clock()
            if wait > 0 {
                keyTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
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
            case .key(let key, let modifiers):
                lastKeyGap = timing.keyInterval
                try? send("key-press", ["key": key, "modifier": modifiers.map(\.rawValue)])
            }
        }
    }

    // MARK: wire

    private func current() throws -> HostConnection {
        guard let conn = connection(), conn.state == .admitted else { throw HostError.notAdmitted }
        return conn
    }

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
        ]
    }

    private func unbind() {
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        bound = nil
    }

    // MARK: host events

    private func handleScreen(_ items: [Any]) {
        guard started, let d = items.first as? [String: Any], let w = RemoteFiles.int(d["width"]),
              let h = RemoteFiles.int(d["height"]), (1...Self.maxCanvasEdge).contains(w), (1...Self.maxCanvasEdge).contains(h) else { return }
        let info = ScreenInfo(width: w, height: h,
                              tileWidth: RemoteFiles.int(d["tileWidth"]) ?? 0, tileHeight: RemoteFiles.int(d["tileHeight"]) ?? 0,
                              tileCount: RemoteFiles.int(d["tileCount"]) ?? 0,
                              scaleFactor: RemoteFiles.double(d["scaleFactor"]) ?? 1,
                              originalWidth: RemoteFiles.int(d["originalWidth"]) ?? w,
                              originalHeight: RemoteFiles.int(d["originalHeight"]) ?? h)
        screen = info
        onScreen?(info)
        // The host answered with a real screen size, so it IS capturing (a host that cannot capture reports no size): the
        // first tile is only slow (measured: 30 s per capture on macOS 26 with node-screenshots 0.2.8). Keep waiting longer.
        guard !sawFrame else { return }
        screenSeen = true
        if state == .unavailable(.noFrames) { state = .waitingForHost }
        armNoFrameTimer(afterScreen: true)
    }

    /// The largest capture edge accepted (8K is 7680); beyond that the number is garbage, not a screen.
    public nonisolated static let maxCanvasEdge = 16_384

    private func handleMonitors(_ items: [Any]) {
        guard let d = items.first as? [String: Any], let rows = d["list"] as? [[String: Any]] else { return }
        monitors = rows.compactMap { row in
            guard let index = RemoteFiles.int(row["index"]) else { return nil }
            return Monitor(index: index, name: row["name"] as? String ?? "", width: RemoteFiles.int(row["width"]) ?? 0,
                           height: RemoteFiles.int(row["height"]) ?? 0, x: RemoteFiles.int(row["x"]) ?? 0,
                           y: RemoteFiles.int(row["y"]) ?? 0, scale: RemoteFiles.double(row["scale"]) ?? 1,
                           primary: row["primary"] as? Bool == true)
        }
        activeMonitorIndex = RemoteFiles.int(d["activeIndex"])
        onMonitors?()
    }

    private func handleFrameMeta(_ items: [Any]) {
        guard started else { return }
        if let index = RemoteFiles.int((items.first as? [String: Any])?["monitorIndex"]) {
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
        if state != .streaming {
            noFrameTask?.cancel(); noFrameTask = nil
            sawFrame = true
            state = .streaming
        }
        onBatch?(batch)
    }

    /// The host (re)attached its remote handlers for this connection. Start again unless frames already flow: a
    /// `start-streaming` that arrived before the handlers existed was lost.
    private func handleRemoteReady() {
        guard started, !sawFrame, let conn = bound, conn === connection() else { return }
        try? conn.send("get-screen-dimensions")
        try? conn.send("start-streaming")
    }

    private func handleUnavailable(_ reason: Reason) {
        guard started, !sawFrame else { return }
        noFrameTask?.cancel(); noFrameTask = nil
        state = .unavailable(reason)
    }

    private func handleScreenError(_ items: [Any]) {
        guard started, !sawFrame else { return }
        let text = (items.first as? [String: Any])?["error"] as? String ?? ""
        handleUnavailable(.captureFailed(text))
    }

    private func armNoFrameTimer(afterScreen: Bool = false) {
        noFrameTask?.cancel()
        let (retry, timeout, grace) = (timing.noFrameRetry, timing.noFrameTimeout, timing.slowHostGrace)
        noFrameTask = Task { [weak self] in
            if afterScreen {
                try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            } else {
                try? await Task.sleep(nanoseconds: UInt64(retry * 1_000_000_000))
                guard !Task.isCancelled, let self, self.started, !self.sawFrame else { return }
                try? self.requestFullFrame()
                try? await Task.sleep(nanoseconds: UInt64(max(timeout - retry, 0) * 1_000_000_000))
                // A screen size arrived meanwhile: its own timer (armed by handleScreen) decides.
                guard !Task.isCancelled, !self.screenSeen else { return }
            }
            guard !Task.isCancelled, let self, self.started, !self.sawFrame else { return }
            self.state = .unavailable(.noFrames)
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

    nonisolated static func focusPayload(zoom: Double, viewerWidth: Double, dpr: Double) -> [String: Any] {
        ["rect": NSNull(), "zoom": zoom, "viewerWidth": viewerWidth, "dpr": dpr]
    }
}
