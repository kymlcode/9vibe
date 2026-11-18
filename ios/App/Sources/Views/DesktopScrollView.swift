import UIKit
import VibeTransport

/// The computer's screen in a zoomable, pannable view. The picture is one layer whose contents are replaced by finished
/// snapshots from `DesktopRenderer`, at most once per display refresh; each snapshot's frame timestamp is then reported
/// through `onPainted` so the host can send the next frame.
///
/// The content is sized in points as pixels / screen scale, so at zoom 1 one captured pixel is one device pixel. The
/// minimum zoom is "the whole screen fits" and is where the view starts, and stays through rotation until the person zooms.
final class DesktopScrollView: UIScrollView {
    let contentView = UIView()
    /// The pointer mark (touchpad mode). It lives inside the content so it moves with the picture.
    let cursorView = UIImageView(image: UIImage(systemName: "cursorarrow"))

    var renderer: DesktopRenderer? {
        didSet {
            // The link sleeps while nothing changes, and wakes when the renderer has something.
            renderer?.onDirty = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.link?.isPaused = false } } }
        }
    }
    /// A snapshot was shown: its frame timestamp (0 when none) to acknowledge, and whether frames were dropped.
    var onSnapshot: ((_ timestamp: Double, _ needsResync: Bool) -> Void)?
    /// The view's size changed (points): the host picks its encoding sharpness from the width.
    var onLayout: ((CGSize) -> Void)?

    private var link: CADisplayLink?
    private var snapshotPending = false
    private var lastBounds = CGSize.zero
    private var contentPoints = CGSize.zero
    private var wasFitted = true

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
        addSubview(contentView)

        cursorView.tintColor = .white
        cursorView.layer.anchorPoint = .zero                 // the arrow's tip is its top-left corner
        cursorView.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        cursorView.layer.shadowColor = UIColor.black.cgColor
        cursorView.layer.shadowOpacity = 0.9
        cursorView.layer.shadowRadius = 1.5
        cursorView.layer.shadowOffset = .zero
        cursorView.isUserInteractionEnabled = false
        cursorView.isAccessibilityElement = false
        contentView.addSubview(cursorView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit { link?.invalidate() }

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
    }

    fileprivate func tick() {
        guard !snapshotPending, let renderer else { return }
        snapshotPending = true
        renderer.snapshot { [weak self] snapshot in
            guard let self else { return }
            snapshotPending = false
            if let image = snapshot.image { contentView.layer.contents = image }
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
        contentSize = size
        wasFitted = true
        updateZoomLimits()
    }

    func fitToWindow() {
        wasFitted = true
        updateZoomLimits()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastBounds else { return }
        lastBounds = bounds.size
        updateZoomLimits()
        onLayout?(bounds.size)
    }

    /// Where the whole picture fits, as a zoom scale.
    var fitScale: CGFloat {
        guard contentPoints.width > 0, contentPoints.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / contentPoints.width, bounds.height / contentPoints.height)
    }

    private func updateZoomLimits() {
        guard contentPoints.width > 0, bounds.width > 0 else { return }
        let fit = fitScale
        wasFitted = wasFitted || abs(zoomScale - minimumZoomScale) < 0.001
        minimumZoomScale = fit
        maximumZoomScale = max(fit * 8, 2)
        if wasFitted {
            zoomScale = fit
            wasFitted = true
        }
        centerContent()
        if wasFitted { contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top) }
        updateCursorScale()
    }

    /// A picture smaller than the window sits in the middle of it.
    func centerContent() {
        let w = contentView.frame.width, h = contentView.frame.height
        contentInset = UIEdgeInsets(top: max((bounds.height - h) / 2, 0), left: max((bounds.width - w) / 2, 0), bottom: 0, right: 0)
    }

    /// Called when a pinch changes the zoom.
    func zoomDidChange() {
        wasFitted = abs(zoomScale - minimumZoomScale) < 0.001
        centerContent()
        updateCursorScale()
    }

    // MARK: cursor mark and input geometry

    /// The mark keeps one size on screen however far the picture is zoomed.
    private func updateCursorScale() {
        let z = max(zoomScale, 0.01)
        cursorView.transform = CGAffineTransform(scaleX: 1 / z, y: 1 / z)
    }

    /// Put the mark at a position in percent of the screen. When zoomed in, the view follows it if it would leave the window.
    func placeCursor(percent: CGPoint, follow: Bool) {
        let size = contentView.bounds.size
        let point = CGPoint(x: percent.x / 100 * size.width, y: percent.y / 100 * size.height)
        cursorView.layer.position = point
        guard follow, zoomScale > minimumZoomScale + 0.001 else { return }
        let margin = 48 / zoomScale
        scrollRectToVisible(CGRect(x: point.x - margin, y: point.y - margin, width: margin * 2, height: margin * 2), animated: false)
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
