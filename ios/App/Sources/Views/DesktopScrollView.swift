import UIKit
import VibeTransport

/// Authentic macOS-style arrow cursor (solid black body with crisp white outer outline and subtle shadow),
/// drawn so the exact arrow tip sits at `(0, 0)` for pixel-accurate click targeting.
final class MacPointerView: UIView {
    private let outlineLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 24, height: 28))
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        layer.anchorPoint = .zero   // (0, 0) IS the exact click hotspot!

        // Classic macOS arrow pointer coordinates anchored with sharp tip at (0, 0).
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0.0, y: 0.0))
        path.addLine(to: CGPoint(x: 0.0, y: 17.5))
        path.addLine(to: CGPoint(x: 4.3, y: 13.4))
        path.addLine(to: CGPoint(x: 7.4, y: 20.6))
        path.addLine(to: CGPoint(x: 10.2, y: 19.3))
        path.addLine(to: CGPoint(x: 7.1, y: 12.2))
        path.addLine(to: CGPoint(x: 12.6, y: 12.2))
        path.close()

        outlineLayer.path = path.cgPath
        outlineLayer.fillColor = UIColor.white.cgColor
        outlineLayer.strokeColor = UIColor.white.cgColor
        outlineLayer.lineWidth = 2.6
        outlineLayer.lineJoin = .round
        outlineLayer.lineCap = .round
        outlineLayer.shadowColor = UIColor.black.cgColor
        outlineLayer.shadowOpacity = 0.45
        outlineLayer.shadowRadius = 2.0
        outlineLayer.shadowOffset = CGSize(width: 0.5, height: 1.5)
        layer.addSublayer(outlineLayer)

        fillLayer.path = path.cgPath
        fillLayer.fillColor = UIColor.black.cgColor
        layer.addSublayer(fillLayer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}

/// Adaptive macOS-style pointer acceleration curve for trackpad mode:
/// slow micro-movements stay ultra-precise (< 1.0x gain) for small UI controls, while fast swipes accelerate smoothly.
enum PointerAcceleration {
    static func gain(pointsPerSecond speed: Double) -> Double {
        let v = max(0, speed.isFinite ? speed : 0)
        if v <= 90 { return 0.65 + (v / 90) * 0.20 }            // 0.65 -> 0.85 (precision zone)
        if v <= 360 { return 0.85 + ((v - 90) / 270) * 0.55 }   // 0.85 -> 1.40 (normal zone)
        let extra = min(1.0, (v - 360) / 640)
        return 1.40 + extra * 0.85                               // 1.40 -> 2.25 (fast swipe across display)
    }
}

/// The computer's screen in a zoomable, pannable view. The picture is one layer whose contents are replaced by finished
/// snapshots from `DesktopRenderer`, at most once per display refresh; each snapshot's frame timestamp is then reported
/// through `onSnapshot` so the host can send the next frame. Hardware video has its own layer on top of that one
/// (`setVideo`), which the player fills by itself.
///
/// The content is sized in points as pixels / screen scale, so at zoom 1 one captured pixel is one device pixel. The
/// minimum zoom is "the whole screen fits" and is where the view starts, and stays through rotation until the person zooms.
final class DesktopScrollView: UIScrollView {
    let contentView = UIView()
    /// The macOS-style pointer mark (touchpad mode). It lives inside the content so it moves with the picture.
    let cursorView = MacPointerView()

    var renderer: DesktopRenderer? {
        didSet {
            wireRendererWake()
        }
    }

    private func wireRendererWake() {
        // The link sleeps while nothing changes, and wakes when the renderer has something.
        renderer?.onDirty = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.link?.isPaused = false }
            }
        }
    }

    /// Guarantees the display link and renderer wake callback remain active across SwiftUI view updates and tab switches.
    func ensureDisplayLinkWired(wake: Bool = false) {
        wireRendererWake()
        if window != nil && link == nil {
            let proxy = LinkTarget(self)
            let dl = CADisplayLink(target: proxy, selector: #selector(LinkTarget.tick))
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            dl.add(to: .main, forMode: .common)
            dl.isPaused = false
            link = dl
        } else if wake {
            link?.isPaused = false
        }
    }
    /// How automatic layout resizing keeps the remote desktop framed.
    enum AutoZoomMode: Equatable {
        /// Entire remote desktop fits inside the viewport (letterboxed if aspect ratios differ).
        case fit
        /// Remote desktop scales up to fill 100% of the viewport edge-to-edge (immersive full-screen).
        case fill
    }

    /// A snapshot was shown: its frame timestamp (0 when none) to acknowledge, and whether frames were dropped.
    var onSnapshot: ((_ timestamp: Double, _ needsResync: Bool) -> Void)?
    /// The view's size changed (points): the host picks its encoding sharpness from the width.
    var onLayout: ((CGSize) -> Void)?
    /// Programmatic auto-zoom changed the relative zoom (`zoomScale / fitScale`): inform the host so capture sharpness matches.
    var onZoomChange: ((Double) -> Void)?
    /// When true (portrait Canvas Tabs mode with stacked top chrome and no bottom chrome), vertically centers the fitted
    /// picture against the screen's vertical midpoint (`window.bounds.midY`) instead of the bottom-shifted scroll bounds.
    var centerInWindowVertically: Bool = false {
        didSet {
            guard oldValue != centerInWindowVertically else { return }
            recenterIfNeeded()
        }
    }

    private var link: CADisplayLink?
    private var snapshotPending = false
    private var lastBounds = CGSize.zero
    private var lastOriginInWindow: CGPoint?
    private var contentPoints = CGSize.zero
    private(set) var autoZoomMode: AutoZoomMode = .fit
    private var isAutoZoomed = true {
        didSet { if isAutoZoomed != oldValue { onShowsWhole?(isAutoZoomed) } }
    }
    /// The picture was moved away from the whole screen, or is back.
    var onShowsWhole: ((Bool) -> Void)?
    private var fillFocusPercent = CGPoint(x: 50, y: 50)
    private var isUpdatingZoom = false
    /// The picture is on its way to a place it was sent to: a tap now would hit something else than what was aimed at.
    private(set) var isMoving = false
    private var movement = 0
    private var lastReportedRelativeZoom: Double = 1.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        decelerationRate = .fast
        contentView.backgroundColor = .black
        contentView.layer.contentsGravity = .resize
        contentView.layer.magnificationFilter = .linear
        contentView.layer.minificationFilter = .trilinear
        backdropLayer.contentsGravity = .resize
        backdropLayer.magnificationFilter = .linear
        backdropLayer.isHidden = true
        contentView.layer.insertSublayer(backdropLayer, at: 0)
        addSubview(contentView)

        contentView.addSubview(cursorView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit { link?.invalidate() }

    private var videoLayer: CALayer?
    /// The whole screen as it was before a part of it was enlarged, under the picture of that part (roadmap 1.7).
    private let backdropLayer = CALayer()

    /// Above the tile picture and the backdrop, below the pointer mark.
    func setVideo(_ layer: CALayer) {
        videoLayer?.removeFromSuperlayer()
        videoLayer = layer
        withoutAnimation { contentView.layer.insertSublayer(layer, above: backdropLayer) }
        placeVideo()
    }

    var showsVideo = false {
        didSet {
            guard showsVideo != oldValue else { return }
            placeVideo()
            recenterIfNeeded()
        }
    }

    /// The part of the computer's display the video picture is of, nil for all of it.
    var videoRegion: DesktopVideoPacket.Region? { didSet { if videoRegion != oldValue { placeVideo() } } }
    /// A picture of another part is on its way: until it is there the backdrop shows.
    var videoAwaits = false { didSet { if videoAwaits != oldValue { placeVideo() } } }
    var videoBackdrop: CGImage? { didSet { if videoBackdrop !== oldValue { placeVideo() } } }

    private func placeVideo() {
        let whole = contentView.bounds
        withoutAnimation {
            videoLayer?.frame = videoRegion.map {
                CGRect(x: whole.width * $0.x, y: whole.height * $0.y, width: whole.width * $0.w, height: whole.height * $0.h)
            } ?? whole
            videoLayer?.isHidden = !showsVideo || videoAwaits
            backdropLayer.frame = whole
            backdropLayer.contents = videoBackdrop
            backdropLayer.isHidden = !showsVideo || videoBackdrop == nil || (videoRegion == nil && !videoAwaits)
        }
    }

    // MARK: the part that shows (roadmap 1.7)

    /// This much larger than the whole screen, or more, and the computer is told which part shows.
    static let regionZoom: CGFloat = 1.3
    /// How long the picture has to stand still before that.
    private static let regionSettle = 0.15
    /// The part that shows changed and stood still for a moment (nil: about all of it).
    var onRegion: ((DesktopVideoPacket.Region?) -> Void)?
    /// What was seen last; `.none` before the first look, so that a new view always says it once.
    private var seenRegion: DesktopVideoPacket.Region?? = .none
    private var regionGeneration = 0

    /// The part of the computer's display that shows, with a quarter of it more on each side for small moves; nil when the picture
    /// is not enlarged, or that is all of it.
    var shownRegion: DesktopVideoPacket.Region? {
        let size = contentView.bounds.size
        guard size.width > 0, size.height > 0, fitScale > 0, zoomScale / fitScale >= Self.regionZoom else { return nil }
        let seen = convert(bounds, to: contentView).intersection(contentView.bounds)
        guard !seen.isNull, seen.width > 0, seen.height > 0 else { return nil }
        let (w, h) = (seen.width / size.width, seen.height / size.height)
        let x0 = max(seen.minX / size.width - w / 4, 0), y0 = max(seen.minY / size.height - h / 4, 0)
        let x1 = min(seen.maxX / size.width + w / 4, 1), y1 = min(seen.maxY / size.height + h / 4, 1)
        guard x1 - x0 < 0.999 || y1 - y0 < 0.999 else { return nil }
        func rounded(_ v: CGFloat) -> Double { (Double(v) * 1000).rounded() / 1000 }
        return .init(x: rounded(x0), y: rounded(y0), w: rounded(x1 - x0), h: rounded(y1 - y0))
    }

    /// A scroll view lays itself out on every move and zoom.
    private func reportRegionWhenStill() {
        guard onRegion != nil else { return }
        let region = shownRegion
        if case .some(let seen) = seenRegion, seen == region { return }
        seenRegion = .some(region)
        regionGeneration += 1
        let mine = regionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionSettle) { [weak self] in
            guard let self, self.regionGeneration == mine else { return }
            self.onRegion?(region)
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    func setCanvasBackground(_ color: UIColor) {
        if backgroundColor != color { backgroundColor = color }
        if contentView.backgroundColor != color { contentView.backgroundColor = color }
    }

    // MARK: picture

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let proxy = LinkTarget(self)
        let link = CADisplayLink(target: proxy, selector: #selector(LinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        link.isPaused = false                                 // one look at what is already there, then it pauses if idle
        self.link = link
        recenterIfNeeded()
        // SwiftUI may finish laying out stacked Canvas top bars 1-3 frames after `didMoveToWindow` without changing
        // `DesktopScrollView.bounds.size`; re-verify window-relative vertical centering promptly so it never lingers at top.
        for delayMs in [40, 140, 320] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                guard let self, self.window != nil else { return }
                self.recenterIfNeeded()
            }
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        recenterIfNeeded()
    }

    fileprivate func tick() {
        if let win = window {
            let originInWin = convert(CGPoint.zero, to: win)
            if originInWin != lastOriginInWindow {
                lastOriginInWindow = originInWin
                recenterIfNeeded()
            }
        }
        guard !snapshotPending, let renderer else { return }
        snapshotPending = true
        renderer.snapshot { [weak self] snapshot in
            guard let self else { return }
            snapshotPending = false
            if let image = snapshot.image {
                let wasEmpty = (contentView.layer.contents == nil)
                contentView.layer.contents = image
                if wasEmpty { recenterIfNeeded() }
            }
            if snapshot.timestamp > 0 || snapshot.needsResync { onSnapshot?(snapshot.timestamp, snapshot.needsResync) }
            if snapshot.isIdle { link?.isPaused = true }
        }
    }

    private final class LinkTarget: NSObject {
        weak var view: DesktopScrollView?
        init(_ view: DesktopScrollView) { self.view = view }
        @objc func tick() { MainActor.assumeIsolated { view?.tick() } }
    }

    // MARK: size and zoom

    /// The host announced the screen size (capture pixels).
    func setCanvas(pixelWidth: Int, pixelHeight: Int) {
        guard pixelWidth > 0, pixelHeight > 0 else { return }
        let scale = max(traitCollection.displayScale, 1)
        let size = CGSize(width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
        guard size != contentPoints else { return }
        contentPoints = size
        zoomScale = 1                                         // set the frame at scale 1, or it would be scaled twice
        contentView.frame = CGRect(origin: .zero, size: size)
        placeVideo()
        contentSize = size
        isAutoZoomed = true
        updateZoomLimits()
    }

    func fitToWindow() {
        autoZoomMode = .fit
        isAutoZoomed = true
        updateZoomLimits()
    }

    /// Scales the remote screen to fill 100% of the viewport edge-to-edge (zero wasted black margins), centered around
    /// `cursor` (percent coordinates). `minimumZoomScale` stays at `fitScale` so the user can always pinch out freely.
    func fillToWindow(aroundPercent cursor: CGPoint = CGPoint(x: 50, y: 50)) {
        autoZoomMode = .fill
        fillFocusPercent = cursor
        isAutoZoomed = true
        updateZoomLimits()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportRegionWhenStill()
        let originInWin = window.map { convert(CGPoint.zero, to: $0) }
        if bounds.size != lastBounds {
            lastBounds = bounds.size
            lastOriginInWindow = originInWin
            updateZoomLimits()
            onLayout?(bounds.size)
        } else if originInWin != lastOriginInWindow {
            lastOriginInWindow = originInWin
            recenterIfNeeded()
        }
    }

    /// Where the whole picture fits, as a zoom scale.
    var fitScale: CGFloat {
        guard contentPoints.width > 0, contentPoints.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / contentPoints.width, bounds.height / contentPoints.height)
    }

    /// Where the picture fills 100% of the viewport edge-to-edge without letterboxing.
    var fillScale: CGFloat {
        guard contentPoints.width > 0, contentPoints.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return max(bounds.width / contentPoints.width, bounds.height / contentPoints.height)
    }

    private var targetAutoScale: CGFloat {
        autoZoomMode == .fill ? fillScale : fitScale
    }

    private func updateZoomLimits() {
        guard contentPoints.width > 0, bounds.width > 0, bounds.height > 0 else { return }
        isUpdatingZoom = true
        defer { isUpdatingZoom = false }
        let fit = fitScale
        let fill = fillScale
        let target = autoZoomMode == .fill ? fill : fit
        if autoZoomMode == .fit {
            isAutoZoomed = isAutoZoomed || abs(zoomScale - minimumZoomScale) < 0.001
        }
        minimumZoomScale = fit
        maximumZoomScale = max(max(fit, fill) * 8, 2)
        if isAutoZoomed {
            zoomScale = target
            isAutoZoomed = true
        }
        centerContent()
        if isAutoZoomed {
            if autoZoomMode == .fill {
                scrollToCenter(aroundPercent: fillFocusPercent)
            } else {
                contentOffset = .zero
            }
        }
        updateCursorScale()
        reportZoom()
    }

    private func reportZoom() {
        guard fitScale > 0 else { return }
        let relative = Double(zoomScale / fitScale)
        guard abs(relative - lastReportedRelativeZoom) > 0.02 else { return }
        lastReportedRelativeZoom = relative
        onZoomChange?(relative)
    }

    // MARK: showing a place larger

    /// Points here per point of the computer's screen.
    func scale(of computer: DesktopZoom.Size) -> Double { Double(contentView.frame.width) / computer.width }

    /// The corner of the picture at the corner of the view, and the view itself, as `DesktopZoom` counts them.
    var corner: DesktopZoom.Point { .init(x: Double(contentOffset.x), y: Double(contentOffset.y)) }
    var viewSize: DesktopZoom.Size { .init(width: Double(bounds.width), height: Double(bounds.height)) }
    /// The whole screen, or as much as fills the view: nobody moved the picture away from that.
    var showsWhole: Bool { isAutoZoomed }

    /// Moves the picture there. `scale` as in `scale(of:)`, `corner` for that scale.
    func move(to corner: DesktopZoom.Point, scale: Double, of computer: DesktopZoom.Size, animated: Bool = true) {
        guard contentPoints.width > 0, bounds.width > 0, scale.isFinite, scale > 0 else { return }
        let zoom = min(max(scale * computer.width / Double(contentPoints.width), Double(minimumZoomScale)), Double(maximumZoomScale))
        animate(animated) { [self] in
            isAutoZoomed = false
            if abs(Double(zoomScale) - zoom) > 0.0005 { zoomScale = CGFloat(zoom) }
            centerContent()
            contentOffset = CGPoint(x: corner.x, y: corner.y)
            updateCursorScale()
        }
        reportZoom()
    }

    /// Back to the whole screen, or to the filled view when that was what it showed.
    func showWhole(animated: Bool = true) {
        isAutoZoomed = true
        animate(animated) { [self] in updateZoomLimits() }
    }

    private func animate(_ animated: Bool, _ change: @escaping () -> Void) {
        let body = { [self] in
            isUpdatingZoom = true
            change()
            isUpdatingZoom = false
        }
        guard animated, window != nil else { return body() }
        movement += 1
        let mine = movement
        isMoving = true
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: body) { [weak self] _ in
            if self?.movement == mine { self?.isMoving = false }
        }
    }

    /// Draws a frame around the thing that was too small, so that one sees where to tap.
    func showTarget(_ rect: DesktopRect) {
        let size = contentView.bounds.size
        let z = max(zoomScale, 0.01)
        let frame = CGRect(x: rect.x / 100 * size.width, y: rect.y / 100 * size.height, width: rect.width / 100 * size.width, height: rect.height / 100 * size.height)
            .insetBy(dx: -3 / z, dy: -3 / z)
        let mark = CAShapeLayer()
        mark.path = UIBezierPath(roundedRect: frame, cornerRadius: min(6 / z, frame.height / 2)).cgPath
        mark.fillColor = UIColor.clear.cgColor
        mark.strokeColor = UIColor.systemBlue.cgColor
        mark.lineWidth = 2 / z
        contentView.layer.addSublayer(mark)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + 0.9
        fade.duration = 0.4
        fade.isRemovedOnCompletion = false
        fade.fillMode = .forwards
        mark.add(fade, forKey: "fade")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) { mark.removeFromSuperlayer() }
    }

    private func scrollToCenter(aroundPercent percent: CGPoint) {
        let w = contentView.frame.width
        let h = contentView.frame.height
        let px = CGFloat(min(max(percent.x, 0), 100)) / 100
        let py = CGFloat(min(max(percent.y, 0), 100)) / 100
        let maxX = max(w - bounds.width, 0)
        let maxY = max(h - bounds.height, 0)
        let targetX = w > bounds.width ? min(max(px * w - bounds.width / 2, 0), maxX) : 0
        let targetY = h > bounds.height ? min(max(py * h - bounds.height / 2, 0), maxY) : 0
        contentOffset = CGPoint(x: targetX, y: targetY)
    }

    /// Computes top and bottom `contentInset` so a smaller fitted picture is centered either inside `bounds`
    /// or, when `centerInWindowVertically` is enabled, aligned with the screen's vertical midpoint (`windowHeight / 2`)
    /// clamped safely within `[0, boundsHeight - contentHeight]` so it never clips under top bars or off the bottom.
    static func verticalInsets(
        contentHeight: CGFloat,
        boundsHeight: CGFloat,
        viewMinYInWindow: CGFloat?,
        windowHeight: CGFloat?,
        centerInWindowVertically: Bool
    ) -> (top: CGFloat, bottom: CGFloat) {
        let slack = boundsHeight - contentHeight
        guard slack > 0.001 else { return (0, 0) }
        var top = slack / 2
        if centerInWindowVertically, let minY = viewMinYInWindow, let winH = windowHeight, winH > 0 {
            let desiredTop = (winH - contentHeight) / 2 - minY
            top = min(max(desiredTop, 0), slack)
        }
        let bottom = max(0, slack - top)
        return (top, bottom)
    }

    private func recenterIfNeeded() {
        guard contentPoints.width > 0, bounds.width > 0, bounds.height > 0 else { return }
        centerContent()
        if isAutoZoomed && autoZoomMode == .fit {
            if contentOffset != .zero {
                contentOffset = .zero
            }
        }
    }

    /// Positions `contentView.frame.origin` directly inside `bounds` (with `contentInset = .zero`), matching Apple's
    /// canonical `UIScrollView` centering pattern so UIKit's initial SwiftUI hosting layout pass resetting `contentOffset`
    /// to `.zero` NEVER pins a fitted remote desktop frame to the top edge (`y = 0`).
    func centerContent() {
        let w = contentView.frame.width, h = contentView.frame.height
        let left = (bounds.width - w) / 2
        let viewMinYInWindow = window.map { convert(CGPoint.zero, to: $0).y }
        let vertical = Self.verticalInsets(
            contentHeight: h,
            boundsHeight: bounds.height,
            viewMinYInWindow: viewMinYInWindow,
            windowHeight: window?.bounds.height,
            centerInWindowVertically: centerInWindowVertically
        )
        let originX = left > 0.001 ? left : 0
        let originY = vertical.top > 0.001 ? vertical.top : 0
        if contentInset != .zero {
            contentInset = .zero
        }
        if abs(contentView.frame.origin.x - originX) > 0.25 || abs(contentView.frame.origin.y - originY) > 0.25 {
            contentView.frame.origin = CGPoint(x: originX, y: originY)
        }
    }

    /// Called when a pinch changes the zoom.
    func zoomDidChange() {
        guard !isUpdatingZoom else { return }
        isAutoZoomed = abs(zoomScale - targetAutoScale) < 0.005
        centerContent()
        updateCursorScale()
    }

    // MARK: cursor mark and input geometry

    /// The mark keeps one size on screen however far the picture is zoomed.
    private func updateCursorScale() {
        let z = max(zoomScale, 0.01)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorView.transform = CGAffineTransform(scaleX: 1 / z, y: 1 / z)
        CATransaction.commit()
    }

    /// Put the mark at a position in percent of the screen. When zoomed in, the view follows it if it would leave the window.
    func placeCursor(percent: CGPoint, follow: Bool) {
        let size = contentView.bounds.size
        let point = CGPoint(x: percent.x / 100 * size.width, y: percent.y / 100 * size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorView.layer.position = point
        CATransaction.commit()
        guard follow, zoomScale > minimumZoomScale + 0.001 else { return }
        let margin = 48 / zoomScale
        scrollRectToVisible(CGRect(x: point.x - margin, y: point.y - margin, width: margin * 2, height: margin * 2), animated: false)
    }

    /// Brief precision ripple at the exact arrow tip when clicking so the person sees the exact target pixel.
    func showClickPulse(percent: CGPoint) {
        let size = contentView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let point = CGPoint(x: percent.x / 100 * size.width, y: percent.y / 100 * size.height)
        let ring = CAShapeLayer()
        let r: CGFloat = 9 / max(zoomScale, 0.01)
        ring.path = UIBezierPath(ovalIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)).cgPath
        ring.position = point
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        ring.lineWidth = 1.6 / max(zoomScale, 0.01)
        contentView.layer.addSublayer(ring)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.45
        scale.toValue = 1.35
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.24
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        ring.add(group, forKey: "click-pulse")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { ring.removeFromSuperlayer() }
    }

    /// A point in the picture as percent of the screen. nil when the picture has no size yet or the point is in the black
    /// margin around it: that is not on the screen, and its nearest edge pixel is never what was meant.
    func percent(of pointInContent: CGPoint, clamped: Bool = false) -> CGPoint? {
        let size = contentView.bounds.size
        guard let p = ScreenMapping.percent(x: Double(pointInContent.x), y: Double(pointInContent.y), width: Double(size.width),
                                            height: Double(size.height), clamped: clamped) else { return nil }
        return CGPoint(x: p.x, y: p.y)
    }

    /// A finger movement (points on screen) as movement in percent of the screen.
    func percentDelta(ofScreenPoints d: CGPoint) -> CGPoint {
        let frame = contentView.frame.size
        guard frame.width > 0, frame.height > 0 else { return .zero }
        return CGPoint(x: d.x / frame.width * 100, y: d.y / frame.height * 100)
    }
}
