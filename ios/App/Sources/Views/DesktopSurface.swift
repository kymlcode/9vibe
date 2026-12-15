import SwiftUI
import UIKit
import VibeTransport

/// A tap judged by what the finger did (`TouchPolicy.isTap`), not by UIKit's tap recogniser, which also accepts a finger
/// that rested for a second or crept a long way. It recognises only when every finger lifted, there were exactly
/// `fingers` of them, none moved `tapSlop` points, and the touch was shorter than `tapMaxDuration`.
final class DesktopTapRecognizer: UIGestureRecognizer {
    let fingers: Int
    /// Where the fingers were when they lifted, in the window's coordinates and in the content view's.
    private(set) var windowLocation = CGPoint.zero
    private(set) var contentLocation = CGPoint.zero
    var contentView: UIView?

    private var down: [UITouch: CGPoint] = [:]
    private var beganContentLocation = CGPoint.zero
    private var beganAt: TimeInterval = 0
    private var mostFingers = 0
    private var farthest = 0.0
    private var lastLocation = CGPoint.zero
    private var touchDownTimes: [TimeInterval] = []
    private var liftOffTimes: [TimeInterval] = []
    private var startWindowPoints: [CGPoint] = []
    private var anyNearEdge = false

    init(fingers: Int, target: Any?, action: Selector?) {
        self.fingers = fingers
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if down.isEmpty {
            beganAt = event.timestamp
            mostFingers = 0
            farthest = 0
            touchDownTimes.removeAll(keepingCapacity: true)
            liftOffTimes.removeAll(keepingCapacity: true)
            startWindowPoints.removeAll(keepingCapacity: true)
            anyNearEdge = false
            if let first = touches.first {
                beganContentLocation = first.location(in: contentView)
            }
        }
        let bounds = view?.window?.bounds ?? view?.bounds ?? .zero
        let edgeInset = CGFloat(TouchPolicy.twoFingerEdgeInset)
        for t in touches {
            let pt = t.location(in: nil)
            down[t] = pt
            touchDownTimes.append(event.timestamp)
            startWindowPoints.append(pt)
            if bounds.width > 0 && bounds.height > 0 {
                if pt.x < bounds.minX + edgeInset || pt.x > bounds.maxX - edgeInset ||
                   pt.y < bounds.minY + edgeInset || pt.y > bounds.maxY - edgeInset {
                    anyNearEdge = true
                }
            }
        }
        mostFingers = max(mostFingers, down.count)
        if mostFingers > fingers || touchDownTimes.count > fingers {
            state = .failed
            return
        }
        if fingers == 2 && touchDownTimes.count == 2 {
            let dt = abs(touchDownTimes[1] - touchDownTimes[0])
            if dt > TouchPolicy.twoFingerTouchDownWindow || anyNearEdge {
                state = .failed
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches {
            guard let start = down[t] else { continue }
            let now = t.location(in: nil)
            farthest = max(farthest, Double(hypot(now.x - start.x, now.y - start.y)))
        }
        if !TouchPolicy.isTap(movement: farthest, duration: event.timestamp - beganAt) { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        var sumWindow = CGPoint.zero, sumContent = CGPoint.zero
        for t in touches {
            let w = t.location(in: nil), c = t.location(in: contentView)
            sumWindow.x += w.x; sumWindow.y += w.y; sumContent.x += c.x; sumContent.y += c.y
            liftOffTimes.append(event.timestamp)
        }
        let n = CGFloat(max(touches.count, 1))
        lastLocation = CGPoint(x: sumWindow.x / n, y: sumWindow.y / n)
        let c = CGPoint(x: sumContent.x / n, y: sumContent.y / n)
        for t in touches { down[t] = nil }
        guard down.isEmpty else { return }                                   // wait for the last finger
        let duration = event.timestamp - beganAt
        let valid: Bool
        if fingers == 2 {
            if mostFingers == 2 && touchDownTimes.count == 2 && liftOffTimes.count == 2 && startWindowPoints.count == 2 {
                let tdDelta = abs(touchDownTimes[1] - touchDownTimes[0])
                let loDelta = abs(liftOffTimes[1] - liftOffTimes[0])
                let dist = Double(hypot(startWindowPoints[1].x - startWindowPoints[0].x,
                                        startWindowPoints[1].y - startWindowPoints[0].y))
                valid = TouchPolicy.isTwoFingerTap(
                    touchDownDelta: tdDelta,
                    liftOffDelta: loDelta,
                    fingerDistance: dist,
                    maxMovement: farthest,
                    duration: duration,
                    nearEdge: anyNearEdge
                )
            } else {
                valid = false
            }
        } else {
            valid = mostFingers == 1 && touchDownTimes.count == 1
                && TouchPolicy.isTap(movement: farthest, duration: duration)
        }
        if valid {
            windowLocation = lastLocation
            // Single-finger Direct taps aim at the initial touchdown spot, avoiding slight thumb roll during lift-off.
            contentLocation = (fingers == 1) ? beganContentLocation : c
            state = .ended
        } else {
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }

    override func reset() {
        down = [:]
        mostFingers = 0
        farthest = 0
        touchDownTimes.removeAll(keepingCapacity: true)
        liftOffTimes.removeAll(keepingCapacity: true)
        startWindowPoints.removeAll(keepingCapacity: true)
        anyNearEdge = false
    }
}

/// The remote screen with touch control. Two modes (`RemoteDesktopModel.Mode`):
///
///  - Touchpad: a finger moves the pointer RELATIVELY, like a laptop trackpad. Tap = left click, double tap = double
///    click, two-finger tap = right click, two-finger drag = scroll, hold still then drag = press, drag, release.
///    The picture is panned with three fingers and zoomed with a pinch.
///  - Direct: a tap clicks AT that point (a tap in the black margin around the picture does nothing). One finger pans a
///    zoomed picture; two-finger tap, two-finger drag and hold-and-drag work as above, at the fingers' position.
///
/// What counts as a tap, a hold, a scroll or a pinch is decided by the rules in `VibeTransport` (`TouchPolicy`,
/// `TapSequencer`, `LongPressDrag`, `TwoFingerGesture`, `ScrollAccumulator`, `ScreenMapping`), which are unit tested; the
/// wiring to UIKit below was only compiled, never run on a device.
struct DesktopSurface: UIViewRepresentable {
    let model: RemoteDesktopModel
    var canvasBackground: UIColor = .black
    var centerInWindowVertically: Bool = false

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> DesktopScrollView {
        let view = DesktopScrollView()
        view.setCanvasBackground(canvasBackground)
        view.centerInWindowVertically = centerInWindowVertically
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: DesktopScrollView, context: Context) {
        view.setCanvasBackground(canvasBackground)
        view.centerInWindowVertically = centerInWindowVertically
        if view.renderer !== model.renderer {
            view.renderer = model.renderer
            view.setVideo(model.video.makeLayer())
        }
        view.showsVideo = model.showsVideo
        view.videoRegion = model.videoRegion
        view.videoAwaits = model.videoAwaitsRegion
        view.videoBackdrop = model.videoBackdrop
        view.ensureDisplayLinkWired(wake: model.isStreaming)
        context.coordinator.update(mode: model.mode, screen: model.screen, fitRequest: model.fitRequest,
                                   fillRequest: model.fillRequest, zoomRequest: model.zoomRequest,
                                   keyboardVisible: model.keyboardVisible, streaming: model.isStreaming)
    }

    static func dismantleUIView(_ uiView: DesktopScrollView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    /// Bridges `CADisplayLink` without creating a retain cycle with `Coordinator`.
    private final class MomentumDriver: NSObject {
        private var link: CADisplayLink?
        private let onTick: @MainActor (TimeInterval) -> Void

        init(onTick: @escaping @MainActor (TimeInterval) -> Void) {
            self.onTick = onTick
            super.init()
        }

        @MainActor func start() {
            guard link == nil else { return }
            let dl = CADisplayLink(target: self, selector: #selector(fired(_:)))
            dl.add(to: .main, forMode: .common)
            link = dl
        }

        @MainActor func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func fired(_ dl: CADisplayLink) {
            let ts = dl.timestamp
            MainActor.assumeIsolated { onTick(ts) }
        }

        deinit {
            link?.invalidate()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let model: RemoteDesktopModel
        private weak var view: DesktopScrollView?
        private let keyInput = DesktopKeyInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

        private let padPan = UIPanGestureRecognizer()
        private let scrollPan = UIPanGestureRecognizer()
        private var tap: DesktopTapRecognizer?
        private var twoFingerTap: DesktopTapRecognizer?
        private let longPress = UILongPressGestureRecognizer()

        private var lastPoint = CGPoint.zero
        private var lastMoveTime: TimeInterval = 0
        private var sequencer = TapSequencer()
        private var doubleTapTask: Task<Void, Never>?
        private var longPressDrag = LongPressDrag()
        private var twoFinger: TwoFingerGesture?
        private var trackpadScroll = TrackpadScrollEngine()
        private var scrollMomentum = ScrollMomentum()
        private var momentumDriver: MomentumDriver?
        private var momentumLastTimestamp: TimeInterval = 0
        private var momentumFirstTick = true
        private var scrollStartCentroid = CGPoint.zero
        private var scrollStarted = false
        private var scrollStartOffset: CGPoint?
        private var scrollStartZoomScale: CGFloat?
        private var scrollLockedViewport = false
        private var appliedMode: RemoteDesktopModel.Mode?
        private var appliedFit = 0
        private var appliedFill = 0
        private var appliedSize: (Int, Int)?
        private var appliedZoom = 0

        /// The last tap in direct mode: where it clicked (percent), where the finger was in the view, and whether it was a double.
        private var lastTap: (target: CGPoint, finger: CGPoint, isDouble: Bool)?
        /// The text field the picture was enlarged for, and whether it is still as that left it: then closing the keyboard undoes it.
        private var typingField: Int?
        private var isZoomedForTyping = false

        init(model: RemoteDesktopModel) { self.model = model }

        private var now: Double { ProcessInfo.processInfo.systemUptime }

        func teardown() {
            cancelPending()
            momentumDriver?.stop()
            momentumDriver = nil
        }

        func attach(to view: DesktopScrollView) {
            self.view = view
            view.delegate = self
            view.renderer = model.renderer
            view.setVideo(model.video.makeLayer())
            view.onSnapshot = { [weak self] timestamp, needsResync in
                guard let self else { return }
                if timestamp > 0 { self.model.painted(timestamp) }
                if needsResync { self.model.resyncNeeded() }
            }
            view.onLayout = { [weak self, weak view] size in
                guard let self, let view else { return }
                self.model.viewportChanged(width: size.width, dpr: Double(view.traitCollection.displayScale))
                // The keyboard came up and took a part of the view: the place where one types may be under it.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.model.isTyping, let place = self.model.typingPlace else { return }
                    self.show(.typing(place))
                }
            }
            view.onShowsWhole = { [weak self] whole in
                DispatchQueue.main.async { if let self, self.model.isZoomedIn == whole { self.model.isZoomedIn = !whole } }
            }
            view.onZoomChange = { [weak self] relative in
                self?.model.zoomChanged(relativeZoom: relative)
            }
            view.onRegion = { [weak self] region in self?.model.shownRegionChanged(region) }

            padPan.minimumNumberOfTouches = 1; padPan.maximumNumberOfTouches = 1
            padPan.addTarget(self, action: #selector(padPanned(_:)))
            scrollPan.minimumNumberOfTouches = 2; scrollPan.maximumNumberOfTouches = 2
            scrollPan.addTarget(self, action: #selector(scrollPanned(_:)))

            let tap = DesktopTapRecognizer(fingers: 1, target: self, action: #selector(tapped(_:)))
            let twoFingerTap = DesktopTapRecognizer(fingers: 2, target: self, action: #selector(twoFingerTapped(_:)))
            tap.contentView = view.contentView; twoFingerTap.contentView = view.contentView
            self.tap = tap; self.twoFingerTap = twoFingerTap

            // Holding still: the long press only ARMS a drag (a few points of drift cancel it). The button goes down on the
            // first movement afterwards, so holding and lifting does nothing.
            longPress.minimumPressDuration = TouchPolicy.longPressDuration
            longPress.allowableMovement = CGFloat(TouchPolicy.longPressSlop)
            longPress.addTarget(self, action: #selector(longPressed(_:)))
            // The pointer pan waits until the long press has failed (the finger moved), so the two never both act.
            padPan.require(toFail: longPress)
            for g in [padPan, scrollPan, tap, twoFingerTap, longPress] as [UIGestureRecognizer] {
                g.delegate = self
                view.addGestureRecognizer(g)
            }

            keyInput.onText = { [weak self] text in self?.model.type(text) }
            keyInput.onBackspace = { [weak self] in self?.model.backspace() }
            keyInput.onKey = { [weak self] name, mods in self?.model.hardwareKey(name, modifiers: mods) }
            keyInput.onResign = { [weak self] in self?.model.keyboardVisible = false }
            keyInput.onComposing = { [weak self] text in self?.model.composing = text }
            keyInput.mayRepeat = { [weak self] in self?.model.mayRepeatKeys ?? false }
            keyInput.isAccessibilityElement = false
            view.addSubview(keyInput)
        }

        func update(mode: RemoteDesktopModel.Mode, screen: RemoteDesktopSession.ScreenInfo?, fitRequest: Int,
                    fillRequest: Int, zoomRequest: RemoteDesktopModel.ZoomRequest?, keyboardVisible: Bool, streaming: Bool) {
            guard let view else { return }
            if let screen, appliedSize?.0 != screen.width || appliedSize?.1 != screen.height {
                appliedSize = (screen.width, screen.height)
                view.setCanvas(pixelWidth: screen.width, pixelHeight: screen.height)
                view.placeCursor(percent: model.cursor, follow: false)
            }
            if appliedFill != fillRequest {
                appliedFill = fillRequest
                view.fillToWindow(aroundPercent: model.cursor)
            }
            if appliedFit != fitRequest {
                appliedFit = fitRequest
                view.fitToWindow()
            }
            if let zoomRequest, appliedZoom != zoomRequest.number {
                // A view that was just made did not see the old ones, and must not act on one from long ago.
                let isNew = appliedZoom != 0 || Date().timeIntervalSince(zoomRequest.made) < 1.5
                appliedZoom = zoomRequest.number
                if isNew { show(zoomRequest.reason) }
            }
            if appliedMode != mode {
                appliedMode = mode
                let touchpad = mode == .touchpad
                padPan.isEnabled = touchpad
                // Touchpad: the picture moves with three fingers from the start. Direct: one finger moves it (only when zoomed in).
                view.panGestureRecognizer.minimumNumberOfTouches = touchpad ? 3 : 1
                view.panGestureRecognizer.maximumNumberOfTouches = touchpad ? 3 : 1
                view.placeCursor(percent: model.cursor, follow: false)
            }
            // Hide the local synthetic pointer whenever Direct mode is active OR the host capture backend already burns
            // the OS hardware cursor into the streamed pixels (preventing duplicate mouse pointers on screen).
            let showLocalCursor = (mode == .touchpad) && (screen?.cursorCaptured != true)
            if view.cursorView.isHidden != !showLocalCursor {
                view.cursorView.isHidden = !showLocalCursor
            }
            if !streaming { cancelPending(); keyInput.stopAllRepeats() }          // a disconnect ends a held key at once
            if keyboardVisible != keyInput.isFirstResponder {
                if keyboardVisible { keyInput.becomeFirstResponder() } else { keyInput.resignFirstResponder() }
            }
        }

        /// The picture went away (or never came): nothing half-done may complete later.
        private func cancelPending() {
            doubleTapTask?.cancel(); doubleTapTask = nil
            sequencer.cancel()
            stopMomentum(sendEnd: false)
            unlockViewportIfNeeded()
        }

        private func startMomentumCoast() {
            momentumLastTimestamp = 0
            momentumFirstTick = true
            if momentumDriver == nil {
                momentumDriver = MomentumDriver { [weak self] ts in
                    self?.momentumTick(ts)
                }
            }
            momentumDriver?.start()
        }

        private func stopMomentum(sendEnd: Bool) {
            let wasCoasting = scrollMomentum.isCoasting
            scrollMomentum.stop()
            momentumDriver?.stop()
            momentumLastTimestamp = 0
            momentumFirstTick = true
            if sendEnd && wasCoasting && model.isStreaming {
                model.scrollTrackpad(deltaX: 0, deltaY: 0, phase: .none, momentumPhase: .end)
            }
        }

        private func momentumTick(_ timestamp: TimeInterval) {
            guard model.isStreaming, scrollMomentum.isCoasting else {
                stopMomentum(sendEnd: false)
                return
            }
            let dt = momentumLastTimestamp > 0 ? max(0.004, min(0.05, timestamp - momentumLastTimestamp)) : (1.0 / 60.0)
            momentumLastTimestamp = timestamp
            let tick = scrollMomentum.step(dt: dt)
            if tick.dx != 0 || tick.dy != 0 {
                let phase: RemoteDesktopSession.MomentumPhase = momentumFirstTick ? .begin : .continue
                momentumFirstTick = false
                model.scrollTrackpad(deltaX: tick.dx, deltaY: tick.dy, phase: .none, momentumPhase: phase)
            }
            if tick.finished {
                momentumDriver?.stop()
                momentumLastTimestamp = 0
                if !momentumFirstTick {
                    model.scrollTrackpad(deltaX: 0, deltaY: 0, phase: .none, momentumPhase: .end)
                }
                momentumFirstTick = true
            }
        }

        private func unlockViewportIfNeeded() {
            guard scrollLockedViewport, let view else {
                scrollLockedViewport = false
                scrollStartOffset = nil
                scrollStartZoomScale = nil
                return
            }
            scrollLockedViewport = false
            scrollStartOffset = nil
            scrollStartZoomScale = nil
            view.isScrollEnabled = true
            view.pinchGestureRecognizer?.isEnabled = true
        }

        // MARK: showing a place larger

        private func show(_ reason: RemoteDesktopModel.ZoomRequest.Reason) {
            guard let view, let computer = model.computerSize else { return }
            let zoom = DesktopZoom(computer: computer, view: view.viewSize)
            let now = view.scale(of: computer)
            switch reason {
            case .target(let rect, let point):
                // Only for the tap that was held back, and not when a second one made it a double click, which is not held back.
                guard let tap = lastTap, !tap.isDouble, hypot(tap.target.x - point.x, tap.target.y - point.y) < 0.01 else { return }
                lastTap = nil
                let scale = zoom.scale(forTarget: rect, from: now)
                // What was aimed at stays under the finger, so the second tap goes to the same place.
                let middle = rect.map { DesktopZoom.Point(x: $0.midX, y: $0.midY) } ?? .init(x: Double(point.x), y: Double(point.y))
                let isWide = rect.map { $0.width / 100 * computer.width * scale > Double(view.bounds.width) * 0.6 } ?? false
                let aim = isWide ? DesktopZoom.Point(x: Double(point.x), y: middle.y) : middle
                view.move(to: zoom.offset(of: aim, at: .init(x: Double(tap.finger.x), y: Double(tap.finger.y)), scale: scale), scale: scale, of: computer)
                isZoomedForTyping = false
                if let rect { view.showTarget(rect) }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                model.explainZoom()
            case .typing(let place):
                let scale = typingField == place.field ? now : zoom.scale(forLine: place.rect, from: now)
                typingField = place.field
                if scale > now { isZoomedForTyping = isZoomedForTyping || view.showsWhole }
                // Enlarged around the place itself, from where it is in the view now.
                let caret = DesktopZoom.Point(x: place.rect.x, y: place.rect.y)
                let finger = DesktopZoom.Point(x: place.rect.x / 100 * computer.width * now - view.corner.x, y: place.rect.y / 100 * computer.height * now - view.corner.y)
                let from = scale > now ? zoom.offset(of: caret, at: finger, scale: scale) : view.corner
                let to = zoom.offset(following: place.rect, from: from, scale: scale)
                guard scale > now || abs(to.x - view.corner.x) > 0.5 || abs(to.y - view.corner.y) > 0.5 else { return }
                view.move(to: to, scale: scale, of: computer)
            case .typingEnded:
                typingField = nil
                if isZoomedForTyping { view.showWhole() }
                isZoomedForTyping = false
            case .window(let rect):
                let scale = zoom.scale(forWindow: rect)
                view.move(to: zoom.offset(of: .init(x: rect.midX, y: rect.midY), at: .init(x: zoom.view.width / 2, y: zoom.view.height / 2), scale: scale), scale: scale, of: computer)
                isZoomedForTyping = false
            }
        }

        // MARK: UIScrollViewDelegate

        /// From here on the picture is where the person put it.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with sceneView: UIView?) { isZoomedForTyping = false }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { view?.contentView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { view?.zoomDidChange() }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with sceneView: UIView?, atScale scale: CGFloat) {
            guard let view, view.minimumZoomScale > 0 else { return }
            model.zoomChanged(relativeZoom: Double(scale / view.minimumZoomScale))
        }

        // MARK: gestures

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // The tap recognisers only watch; the two-finger scroll runs next to the scroll view's pinch and decides by itself which it is.
            if g is DesktopTapRecognizer || other is DesktopTapRecognizer { return true }
            return g === scrollPan && other === view?.pinchGestureRecognizer
        }

        /// In the coordinates of the view that holds the picture, which turn with the interface and do not scroll. The
        /// window's (`in: nil`) gave a landscape finger's travel on the wrong axes on iPhone (owner report 2026-12-15).
        private func windowPoint(_ g: UIGestureRecognizer) -> CGPoint { g.location(in: view?.superview) }

        @objc private func padPanned(_ g: UIPanGestureRecognizer) {
            guard let view else { return }
            let pt = windowPoint(g)
            let t = now
            switch g.state {
            case .began:
                stopMomentum(sendEnd: true)
                lastPoint = pt
                lastMoveTime = t
            case .changed:
                let dx = pt.x - lastPoint.x
                let dy = pt.y - lastPoint.y
                let dt = max(t - lastMoveTime, 0.008)
                lastPoint = pt
                lastMoveTime = t
                let speed = Double(hypot(dx, dy)) / dt
                let gain = PointerAcceleration.gain(pointsPerSecond: speed)
                let d = view.percentDelta(ofScreenPoints: CGPoint(x: dx, y: dy))
                model.moveCursor(byPercent: Double(d.x) * gain, Double(d.y) * gain)
                view.placeCursor(percent: model.cursor, follow: true)
            default:
                break
            }
        }

        // MARK: taps

        @objc private func tapped(_ g: DesktopTapRecognizer) {
            guard g.state == .ended, let view, model.isStreaming else { return }
            stopMomentum(sendEnd: true)
            let direct = model.mode == .direct
            // A tap in the black margin around the picture is not a tap on the screen.
            let target: CGPoint? = direct ? view.percent(of: g.contentLocation) : nil
            if direct && target == nil { return }
            // With the trackpad the click goes where the cursor is, so that is what is checked for being too small.
            let aimed: CGPoint? = target ?? model.cursor
            let atOnce = model.screen?.clickAtOnce == true
            switch sequencer.tap(x: Double(g.windowLocation.x), y: Double(g.windowLocation.y), time: now) {
            case .double:
                doubleTapTask?.cancel(); doubleTapTask = nil
                // Both halves of a double click have to go to the same place, and the finger comes down a little beside the first.
                let first = atOnce && direct ? lastTap?.target ?? target : target
                model.click(double: true, at: first)
                lastTap?.isDouble = true
                view.showClickPulse(percent: model.cursor)
            case .deferSingle(let token):
                // While the picture moves to a place it was sent to, the finger is not on what it was aimed at.
                guard !(direct && view.isMoving) else { sequencer.cancel(); return }
                lastTap = aimed.map { target in
                    let inView = view.contentView.convert(point(of: target, in: view), to: view)
                    return (target, CGPoint(x: inView.x - view.bounds.minX, y: inView.y - view.bounds.minY), false)
                }
                doubleTapTask?.cancel()
                if atOnce {
                    clickOnce(at: target, aimed: aimed, in: view)
                    break
                }
                // A double click must not be preceded by a single one: the single click waits for the second tap.
                doubleTapTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(TouchPolicy.doubleTapWindow * 1_000_000_000))
                    guard !Task.isCancelled, let self, let view = self.view else { return }
                    if self.sequencer.windowEnded(token: token) { self.clickOnce(at: target, aimed: aimed, in: view) }
                }
            }
            view.placeCursor(percent: model.cursor, follow: false)
        }

        private func point(of percent: CGPoint, in view: DesktopScrollView) -> CGPoint {
            CGPoint(x: percent.x / 100 * view.contentView.bounds.width, y: percent.y / 100 * view.contentView.bounds.height)
        }

        private func clickOnce(at target: CGPoint?, aimed: CGPoint?, in view: DesktopScrollView) {
            var smallest: DesktopZoom.Size?
            if aimed != nil, model.autoZoom, let computer = model.computerSize {
                smallest = DesktopZoom(computer: computer, view: view.viewSize).smallestTarget(at: view.scale(of: computer))
            }
            model.click(at: target, smallest: smallest)
            view.showClickPulse(percent: model.cursor)
        }

        @objc private func twoFingerTapped(_ g: DesktopTapRecognizer) {
            guard g.state == .ended, let view, model.isStreaming else { return }
            let direct = model.mode == .direct
            let target: CGPoint? = direct ? view.percent(of: g.contentLocation) : nil
            if direct, target == nil { return }
            cancelPending()
            model.click(button: .right, at: target)
            view.placeCursor(percent: model.cursor, follow: false)
            view.showClickPulse(percent: model.cursor)
        }

        // MARK: hold, then drag

        @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
            guard let view else { return }
            let direct = model.mode == .direct
            switch g.state {
            case .began:
                guard model.isStreaming else { return }
                stopMomentum(sendEnd: true)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                lastPoint = windowPoint(g)
                lastMoveTime = now
                longPressDrag.fired()
            case .changed:
                let pt = windowPoint(g)
                let dx = Double(pt.x - lastPoint.x), dy = Double(pt.y - lastPoint.y)
                lastPoint = pt
                for action in longPressDrag.moved(dx: dx, dy: dy) { perform(action, direct: direct, view: view, gesture: g) }
            case .ended, .cancelled, .failed:
                for action in longPressDrag.ended() { perform(action, direct: direct, view: view, gesture: g, cancelled: g.state != .ended) }
            default:
                break
            }
        }

        private func perform(_ action: LongPressDrag.Action, direct: Bool, view: DesktopScrollView, gesture g: UIGestureRecognizer,
                             cancelled: Bool = false) {
            switch action {
            case .press:
                // Direct mode presses where the finger is; one in the margin starts nothing.
                if direct {
                    guard let p = view.percent(of: g.location(in: view.contentView)) else { longPressDrag = LongPressDrag(); return }
                    model.beginDrag(at: p)
                } else {
                    model.beginDrag()
                }
            case .move(let dx, let dy):
                if direct {
                    if let p = view.percent(of: g.location(in: view.contentView), clamped: true) { model.setCursor(x: Double(p.x), y: Double(p.y)) }
                } else {
                    let t = now
                    let dt = max(t - lastMoveTime, 0.008)
                    lastMoveTime = t
                    let speed = hypot(dx, dy) / dt
                    let gain = PointerAcceleration.gain(pointsPerSecond: speed)
                    let d = view.percentDelta(ofScreenPoints: CGPoint(x: dx, y: dy))
                    model.moveCursor(byPercent: Double(d.x) * gain, Double(d.y) * gain)
                }
                view.placeCursor(percent: model.cursor, follow: true)
            case .release:
                if direct, !cancelled, let p = view.percent(of: g.location(in: view.contentView), clamped: true) { model.endDrag(at: p) } else { model.endDrag() }
            }
        }

        // MARK: two fingers

        @objc private func scrollPanned(_ g: UIPanGestureRecognizer) {
            guard let view else { return }
            switch g.state {
            case .began:
                // Placing two fingers down immediately brakes any active momentum coast (1:1 Apple Trackpad behavior).
                stopMomentum(sendEnd: true)
                guard g.numberOfTouches == 2 else { return }
                let (a, b) = (g.location(ofTouch: 0, in: view.superview), g.location(ofTouch: 1, in: view.superview))
                let cx = Double((a.x + b.x) / 2), cy = Double((a.y + b.y) / 2)
                scrollStartCentroid = CGPoint(x: cx, y: cy)
                twoFinger = TwoFingerGesture(distance: Double(hypot(a.x - b.x, a.y - b.y)), centroidX: cx,
                                             centroidY: cy, time: now)
                scrollStarted = false
                scrollStartOffset = view.contentOffset
                scrollStartZoomScale = view.zoomScale
                // In Direct mode, Finger 1 landing milliseconds before Finger 2 can briefly engage UIScrollView's
                // 1-finger pan; cancel it right away so two-finger scrolling never drags the remote screen!
                if view.panGestureRecognizer.state == .began || view.panGestureRecognizer.state == .changed {
                    view.panGestureRecognizer.isEnabled = false
                    view.panGestureRecognizer.isEnabled = true
                }
                trackpadScroll.reset()
                scrollMomentum.reset()
                g.setTranslation(.zero, in: view.superview)
            case .changed:
                guard var gesture = twoFinger, g.numberOfTouches == 2 else { return }
                let (a, b) = (g.location(ofTouch: 0, in: view.superview), g.location(ofTouch: 1, in: view.superview))
                let cx = Double((a.x + b.x) / 2), cy = Double((a.y + b.y) / 2)
                let time = now
                let intent = gesture.update(distance: Double(hypot(a.x - b.x, a.y - b.y)), centroidX: cx,
                                            centroidY: cy, time: time)
                twoFinger = gesture
                // Undecided and pinch send nothing: no scroll, and no mouse move either.
                guard intent == .scroll, model.isStreaming else { g.setTranslation(.zero, in: view.superview); return }
                if !scrollStarted {
                    scrollStarted = true
                    // Lock UIScrollView pan & pinch for the duration of this two-finger scroll and restore any tiny
                    // pre-decision offset drift so scrolling a remote webpage NEVER moves the remote desktop canvas.
                    scrollLockedViewport = true
                    view.pinchGestureRecognizer?.isEnabled = false
                    view.isScrollEnabled = false
                    if let startZoom = scrollStartZoomScale, abs(view.zoomScale - startZoom) > 0.001 {
                        view.setZoomScale(startZoom, animated: false)
                    }
                    if let startOffset = scrollStartOffset {
                        view.setContentOffset(startOffset, animated: false)
                    }
                    let direct = model.mode == .direct
                    let centre = view.percent(of: g.location(in: view.contentView), clamped: true)
                    model.prepareScroll(at: direct ? centre : nil)
                    view.placeCursor(percent: model.cursor, follow: false)
                    // Feed the initial finger travel since touch-down so scroll engages instantaneously with zero jump.
                    let initDX = cx - Double(scrollStartCentroid.x)
                    let initDY = cy - Double(scrollStartCentroid.y)
                    let step = trackpadScroll.add(dx: initDX, dy: initDY, time: time)
                    scrollMomentum.record(scaledDX: step.scaledDX, scaledDY: step.scaledDY, time: time)
                    model.scrollTrackpad(deltaX: step.dx, deltaY: step.dy, phase: .began, momentumPhase: .none)
                    g.setTranslation(.zero, in: view.superview)
                    return
                }
                let t = g.translation(in: view.superview)
                g.setTranslation(.zero, in: view.superview)
                let step = trackpadScroll.add(dx: Double(t.x), dy: Double(t.y), time: time)
                scrollMomentum.record(scaledDX: step.scaledDX, scaledDY: step.scaledDY, time: time)
                if step.dx != 0 || step.dy != 0 {
                    model.scrollTrackpad(deltaX: step.dx, deltaY: step.dy, phase: .changed, momentumPhase: .none)
                }
            case .ended:
                if scrollStarted && model.isStreaming {
                    model.scrollTrackpad(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: .none)
                    if scrollMomentum.beginCoast(at: now) {
                        startMomentumCoast()
                    }
                }
                twoFinger = nil
                scrollStarted = false
                unlockViewportIfNeeded()
            default:
                if scrollStarted && model.isStreaming {
                    model.scrollTrackpad(deltaX: 0, deltaY: 0, phase: .cancelled, momentumPhase: .none)
                }
                stopMomentum(sendEnd: false)
                twoFinger = nil
                scrollStarted = false
                unlockViewportIfNeeded()
            }
        }
    }
}
