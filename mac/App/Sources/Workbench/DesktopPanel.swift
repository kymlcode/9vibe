import AppKit
import SwiftUI
import VibeTransport
import WorkbenchCore

/// Remote desktop inside the workbench: pick a computer, see its screen, drive it with the Mac's own mouse, trackpad and
/// keyboard. Works on any connected computer; for this Mac it warns that the picture contains itself.
struct DesktopPanel: View {
    let model: WorkbenchModel
    @State private var computerID: UUID?
    @State private var controller: DesktopController?
    @State private var poppedOut = false

    private var connected: [ComputerProfile] {
        model.computers.filter { model.session(for: $0.id)?.isConnected ?? false }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Computer", selection: $computerID) {
                    Text("Choose a computer").tag(UUID?.none)
                    ForEach(connected) { p in
                        Text(verbatim: p.kind == .thisMac ? String(appLocalized: "\(p.name) (this Mac)") : p.name).tag(Optional(p.id))
                    }
                }
                .labelsHidden()
                .t3PointerCursor()
                if let controller {
                    Picker("Quality", selection: Binding(get: { controller.quality }, set: { controller.setQuality($0) })) {
                        ForEach(RemoteDesktopSession.QualityMode.allCases) { q in Text(q.title).tag(q) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .t3PointerCursor()
                    Button { controller.showsStats.toggle() } label: { Image(systemName: "gauge.with.dots.needle.67percent") }
                        .buttonStyle(.borderless)
                        .t3Tooltip("Show frame rate and delay")
                    if controller.monitors.count > 1 {
                        Menu {
                            ForEach(controller.monitors) { m in
                                Button(m.name) { controller.selectMonitor(m.index) }
                            }
                        } label: { Image(systemName: "display.2") }
                        .fixedSize()
                        .t3Tooltip("Switch remote monitor")
                    }
                    Button { DesktopWindow.show(controller: controller) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(.borderless)
                        .t3Tooltip("Open in its own window")
                }
            }
            .padding(10)
            Divider()
            if let controller {
                DesktopScreen(controller: controller).keepsLeftToRight()
            } else {
                EmptyStateView(symbol: "display", title: "Remote desktop",
                               detail: "See and control the screen of any connected computer. The host there needs Screen Recording and Accessibility.") {
                    EmptyView()
                }
            }
        }
        .onAppear {
            if computerID == nil {
                computerID = connected.first { $0.kind == .remote }?.id ?? (model.selectedSession?.profile.kind == .remote ? model.selection?.computerID : nil)
            }
            switchTo(computerID)
        }
        .onChange(of: computerID) { _, id in switchTo(id) }
        .onDisappear {
            if !DesktopWindow.isShowing(controller) { controller?.stop() }
        }
    }

    private func switchTo(_ id: UUID?) {
        if controller?.session.profile.id == id { return }
        controller?.stop()
        controller = id.flatMap { model.session(for: $0) }.map { DesktopController(session: $0) }
    }
}

extension RemoteDesktopSession.QualityMode {
    var title: LocalizedStringKey {
        switch self {
        case .auto: "Auto"
        case .ultra: "Ultra HD"
        case .high: "HD"
        case .standard: "Standard"
        case .smooth: "Smooth"
        }
    }
}

/// Owns the computer's screen while shown: starts the stream, plays the video (`DesktopVideoPlayer`) or draws tiles into one
/// bitmap (`DesktopRenderer`, shared with iOS), acknowledges frames, and turns pointer and key events into input.
@MainActor
@Observable
final class DesktopController {
    let session: ComputerSession
    private(set) var image: CGImage?
    private(set) var state: RemoteDesktopSession.State = .idle
    private(set) var screen: RemoteDesktopSession.ScreenInfo?
    private(set) var monitors: [RemoteDesktopSession.Monitor] = []
    private(set) var quality: RemoteDesktopSession.QualityMode = .auto
    /// The video layer covers the tile picture.
    private(set) var showsVideo = false
    var showsStats = UserDefaults.standard.bool(forKey: "workbenchDesktopStats") {
        didSet { UserDefaults.standard.set(showsStats, forKey: "workbenchDesktopStats") }
    }
    @ObservationIgnored let video = DesktopVideoPlayer()
    @ObservationIgnored private let renderer = DesktopRenderer()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastViewport: (Double, Double) = (1280, 2)
    @ObservationIgnored private var heldButton: RemoteDesktopSession.Button?

    init(session: ComputerSession) {
        self.session = session
        quality = UserDefaults.standard.string(forKey: "workbenchDesktopQuality").flatMap(RemoteDesktopSession.QualityMode.init(rawValue:)) ?? .auto
        video.onShown = { [weak self] shown in DispatchQueue.main.async { MainActor.assumeIsolated { self?.videoShown(shown) } } }
        video.onFailed = { [weak self] sequence in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.started { self.desktop.videoFailed(sequence) } } }
        }
    }

    private func videoShown(_ shown: DesktopVideoPlayer.Shown) {
        guard started else { return }
        desktop.videoShown(shown.sequence, decodeMs: shown.decodeMs)
        if !showsVideo && desktop.isVideo { showsVideo = true }
    }

    var hasPicture: Bool { showsVideo || image != nil }
    /// The size the picture is laid out with; only its proportions matter.
    var pictureSize: CGSize? {
        if showsVideo, let screen { return CGSize(width: screen.width, height: screen.height) }
        return image.map { CGSize(width: $0.width, height: $0.height) }
    }

    func stats() -> StreamStats? { started ? desktop.stats() : nil }

    private var desktop: RemoteDesktopSession { session.desktop }
    var isThisMac: Bool { session.profile.kind == .thisMac }

    func start(viewWidth: Double, scale: Double) {
        lastViewport = (viewWidth, scale)
        guard !started else {
            try? desktop.setViewport(zoom: 1, viewerWidth: viewWidth, dpr: scale, quality: quality)
            return
        }
        started = true
        desktop.begin(owner: self)
        desktop.onBatch = { [renderer] batch in renderer.draw(batch) }
        desktop.videoCodecs = DesktopVideoPlayer.codecs
        desktop.onVideo = { [video] packet in video.play(packet) }
        desktop.onStateChange = { [weak self] s in self?.state = s }
        desktop.onScreen = { [weak self] info in
            guard let self else { return }
            let same = self.screen.map { $0.width == info.width && $0.height == info.height } ?? false
            self.screen = info
            if !same {
                self.renderer.reset(width: info.width, height: info.height)
                self.video.reset()
            }
        }
        desktop.onReset = { [weak self] in
            guard let self, let s = self.screen else { return }
            self.renderer.reset(width: s.width, height: s.height)
            self.video.reset()
        }
        desktop.onMonitors = { [weak self] in
            guard let self else { return }
            self.monitors = self.desktop.monitors
        }
        monitors = desktop.monitors
        renderer.onDirty = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.pull() } }
        }
        try? desktop.start(viewerWidth: viewWidth, dpr: scale, quality: quality, fastStart: true)
    }

    func stop() {
        guard started else { return }
        started = false
        if let b = heldButton { try? desktop.release(x: .nan, y: .nan, button: b) }
        heldButton = nil
        renderer.onDirty = nil
        desktop.end(owner: self)
    }

    private func pull() {
        renderer.snapshot { [weak self] snap in
            guard let self else { return }
            if let img = snap.image { self.image = img }
            if snap.timestamp > 0 {
                // Only now: until the first tiles are there, the last video picture is better than an empty canvas.
                if self.showsVideo && !self.desktop.isVideo { self.showsVideo = false }
                self.desktop.acknowledge(timestamp: snap.timestamp)
            }
            if snap.needsResync { try? self.desktop.requestFullFrame() }
        }
    }

    func setQuality(_ q: RemoteDesktopSession.QualityMode) {
        quality = q
        UserDefaults.standard.set(q.rawValue, forKey: "workbenchDesktopQuality")
        try? desktop.setQuality(q)
    }

    func selectMonitor(_ index: Int) { try? desktop.selectMonitor(index) }

    func retry() {
        stop()
        start(viewWidth: lastViewport.0, scale: lastViewport.1)
    }

    // MARK: input (x, y in percent of the screen)

    func move(_ p: CGPoint) { try? desktop.moveMouse(x: p.x, y: p.y) }

    func mouseDown(_ p: CGPoint, button: RemoteDesktopSession.Button) {
        heldButton = button
        try? desktop.press(x: p.x, y: p.y, button: button)
    }

    func mouseUp(_ p: CGPoint, button: RemoteDesktopSession.Button, clickCount: Int) {
        try? desktop.release(x: p.x, y: p.y, button: button)
        heldButton = nil
        if clickCount == 2 { try? desktop.click(x: p.x, y: p.y, button: button, double: true) }
    }

    func scroll(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase) {
        let sp: RemoteDesktopSession.ScrollPhase = phase.contains(.began) ? .began : phase.contains(.ended) ? .ended
            : phase.contains(.cancelled) ? .cancelled : phase.contains(.changed) ? .changed : .none
        let mp: RemoteDesktopSession.MomentumPhase = momentum.contains(.began) ? .begin : momentum.contains(.ended) ? .end
            : momentum.contains(.changed) ? .continue : .none
        try? desktop.scrollTrackpad(deltaX: Int((-dx).rounded()), deltaY: Int((-dy).rounded()), phase: sp, momentumPhase: mp)
    }

    func key(_ event: NSEvent) {
        var mods: [RemoteDesktopSession.Modifier] = []
        let flags = event.modifierFlags
        if flags.contains(.command) { mods.append(.command) }
        if flags.contains(.control) { mods.append(.control) }
        if flags.contains(.option) { mods.append(.alt) }
        if flags.contains(.shift) { mods.append(.shift) }
        if let name = Self.keyName(event.keyCode) {
            try? desktop.press(key: name, modifiers: mods)
        } else if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            if mods.contains(where: { $0 != .shift }) {
                try? desktop.press(key: chars.lowercased(), modifiers: mods)
            } else if let typed = event.characters, !typed.isEmpty {
                try? desktop.typeText(typed)
            }
        }
    }

    static func keyName(_ code: UInt16) -> String? {
        switch code {
        case 36, 76: "enter"
        case 53: "escape"
        case 48: "tab"
        case 51: "backspace"
        case 117: "delete"
        case 49: "space"
        case 123: "left"
        case 124: "right"
        case 125: "down"
        case 126: "up"
        case 115: "home"
        case 119: "end"
        case 116: "pageup"
        case 121: "pagedown"
        case 122: "f1"
        case 120: "f2"
        case 99: "f3"
        case 118: "f4"
        case 96: "f5"
        case 97: "f6"
        case 98: "f7"
        case 100: "f8"
        case 101: "f9"
        case 109: "f10"
        case 103: "f11"
        case 111: "f12"
        default: nil
        }
    }
}

struct DesktopScreen: View {
    let controller: DesktopController

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                DesktopCanvas(controller: controller)
                overlay
                if controller.showsStats, controller.state == .streaming {
                    DesktopStatsReadout(stats: { controller.stats() })
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { controller.start(viewWidth: geo.size.width, scale: Double(NSScreen.main?.backingScaleFactor ?? 2)) }
            .onChange(of: geo.size.width) { _, w in controller.start(viewWidth: w, scale: Double(NSScreen.main?.backingScaleFactor ?? 2)) }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch controller.state {
        case .idle, .waitingForHost:
            if !controller.hasPicture { TaoGeometricLoader(size: .regular, color: .white) }
        case .stillWaiting:
            Text("Still waiting for the first picture…").foregroundStyle(.white.opacity(0.8))
        case .unavailable(let reason):
            VStack(spacing: 8) {
                Image(systemName: "display.trianglebadge.exclamationmark").font(.largeTitle)
                Text(Self.text(for: reason)).multilineTextAlignment(.center)
                Button("Try Again") { controller.retry() }
                    .t3Tooltip("Reconnect remote desktop stream")
            }
            .foregroundStyle(.white)
            .padding()
        case .streaming:
            if controller.isThisMac {
                VStack {
                    Spacer()
                    Text("This is this Mac's own screen.").font(.caption).padding(6)
                        .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white)
                        .padding(8)
                }
                .allowsHitTesting(false)
            }
        }
    }

    static func text(for reason: RemoteDesktopSession.Reason) -> LocalizedStringKey {
        switch reason {
        case .noFrames: "Nothing arrived. The host there probably lacks Screen Recording or Accessibility permission."
        case .hostUnavailable: "The computer cannot share its screen right now."
        case .captureFailed(let text): "Screen capture failed: \(text)"
        case .stoppedAtComputer: "Screen sharing was stopped on the computer."
        }
    }
}

/// What the stream does right now, updated once a second.
private struct DesktopStatsReadout: View {
    let stats: () -> StreamStats?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let s = stats() {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: s.rateText)
                    if let delay = s.delayMs { Text("Delay \(delay) ms") }
                    Text(verbatim: s.pictureText).opacity(0.75)
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

/// An AppKit view: draws the latest frame aspect-fit and forwards mouse, trackpad and keyboard events.
struct DesktopCanvas: NSViewRepresentable {
    let controller: DesktopController

    func makeNSView(context: Context) -> CanvasView {
        let v = CanvasView()
        v.controller = controller
        v.setVideo(controller.video.makeLayer())
        return v
    }

    func updateNSView(_ nsView: CanvasView, context: Context) {
        if nsView.controller !== controller {
            nsView.controller = controller
            nsView.setVideo(controller.video.makeLayer())
        }
        nsView.setImage(controller.image)
        nsView.showVideo(controller.showsVideo, size: controller.pictureSize)
    }

    final class CanvasView: NSView {
        weak var controller: DesktopController?
        private var image: CGImage?
        private var videoLayer: CALayer?
        private var videoSize: CGSize?
        private var tracking: NSTrackingArea?

        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspect
            layer?.backgroundColor = NSColor.black.cgColor
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        func setImage(_ img: CGImage?) {
            guard img !== image else { return }
            image = img
            layer?.contents = img
        }

        func setVideo(_ new: CALayer) {
            videoLayer?.removeFromSuperlayer()
            videoLayer = new
            new.isHidden = true
            layer?.addSublayer(new)
            placeVideo()
        }

        func showVideo(_ shown: Bool, size: CGSize?) {
            guard videoLayer?.isHidden == shown || size != videoSize else { return }
            videoSize = size
            placeVideo()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer?.isHidden = !shown
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            placeVideo()
        }

        private func placeVideo() {
            guard let rect = pictureRect else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer?.frame = rect
            CATransaction.commit()
        }

        /// Where the picture is: aspect-fit in the middle of the view.
        private var pictureRect: CGRect? {
            guard let size = controller?.pictureSize, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            let w = size.width * scale, h = size.height * scale
            return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        /// Point in the view -> percent of the remote screen, using the aspect-fit rectangle of the picture.
        private func percent(_ event: NSEvent) -> CGPoint? {
            guard let rect = pictureRect else { return nil }
            let p = convert(event.locationInWindow, from: nil)
            let x = (p.x - rect.minX) / rect.width * 100, y = (p.y - rect.minY) / rect.height * 100
            return CGPoint(x: min(max(x, 0), 100), y: min(max(y, 0), 100))
        }

        override func mouseMoved(with event: NSEvent) { if let p = percent(event) { controller?.move(p) } }
        override func mouseDragged(with event: NSEvent) { if let p = percent(event) { controller?.move(p) } }
        override func rightMouseDragged(with event: NSEvent) { if let p = percent(event) { controller?.move(p) } }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if let p = percent(event) { controller?.mouseDown(p, button: .left) }
        }

        override func mouseUp(with event: NSEvent) {
            if let p = percent(event) { controller?.mouseUp(p, button: .left, clickCount: event.clickCount) }
        }

        override func rightMouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if let p = percent(event) { controller?.mouseDown(p, button: .right) }
        }

        override func rightMouseUp(with event: NSEvent) {
            if let p = percent(event) { controller?.mouseUp(p, button: .right, clickCount: 1) }
        }

        override func scrollWheel(with event: NSEvent) {
            if let p = percent(event) { controller?.move(p) }
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            controller?.scroll(dx: event.scrollingDeltaX * factor, dy: event.scrollingDeltaY * factor,
                               phase: event.phase, momentum: event.momentumPhase)
        }

        override func keyDown(with event: NSEvent) { controller?.key(event) }

        /// ⌘-shortcuts go to the remote computer while the screen has focus (⌘W/⌘Q stay local).
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.type == .keyDown else { return false }
            let c = event.charactersIgnoringModifiers?.lowercased()
            if event.modifierFlags.contains(.command), c == "w" || c == "q" || c == "k" { return false }
            controller?.key(event)
            return true
        }
    }
}

/// A remote screen in its own resizable window.
@MainActor
enum DesktopWindow {
    private static var window: NSWindow?
    private static weak var current: DesktopController?

    static func isShowing(_ controller: DesktopController?) -> Bool {
        guard let controller, let window, window.isVisible else { return false }
        return current === controller
    }

    static func show(controller: DesktopController) {
        current = controller
        // The other computer's screen is not mirrored in a right-to-left language (the innermost direction wins).
        let root = DesktopScreen(controller: controller).keepsLeftToRight().frame(minWidth: 640, minHeight: 400).appLanguage()
        if let window {
            window.contentViewController = NSHostingController(rootView: AnyView(root))
        } else {
            let w = NSWindow(contentViewController: NSHostingController(rootView: AnyView(root)))
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 1280, height: 800))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        setTitle()
        window?.makeKeyAndOrderFront(nil)
        if languageObserver == nil {
            languageObserver = NotificationCenter.default.addObserver(forName: AppLanguage.didChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { setTitle() }
            }
        }
    }

    private static var languageObserver: Any?

    private static func setTitle() {
        guard let controller = current else { return }
        window?.title = String(appLocalized: "Remote Desktop — \(controller.session.profile.name)")
    }
}
