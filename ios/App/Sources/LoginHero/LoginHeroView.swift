import QuartzCore
import SwiftUI
import UIKit

/// The pixel-art animation behind the welcome screen. It is there with the first picture of the screen and needs nothing to load.
struct LoginHeroView: UIViewRepresentable {
    let controller: LoginHeroController
    let isLight: Bool
    /// False stops it where it is.
    let isActive: Bool
    let reduceMotion: Bool
    /// The free part of the screen between the bar and the text above the buttons, from the top of this view. Nothing is drawn without it.
    let stageTop: CGFloat
    let stageBottom: CGFloat

    func makeUIView(context: Context) -> HeroUIView {
        let view = HeroUIView(palette: HeroPalette(light: isLight))
        controller.view = view
        return view
    }

    func updateUIView(_ view: HeroUIView, context: Context) {
        view.show(palette: HeroPalette(light: isLight), stage: stageBottom - stageTop > 60 ? Double(stageTop)...Double(stageBottom) : nil,
                  isMoving: isActive && !reduceMotion, isStill: reduceMotion)
    }

    static func dismantleUIView(_ view: HeroUIView, coordinator: ()) { view.stop() }
}

/// Forwards the gestures of the welcome screen's stage, so that the animation takes no touches from the buttons.
@MainActor
final class LoginHeroController {
    fileprivate weak var view: HeroUIView?
    func sendPointer(_ phase: HeroStage.Pointer, x: CGFloat, y: CGFloat) { view?.pointer(phase, x: x, y: y) }
}

@MainActor
final class HeroUIView: UIView {
    override static var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }

    private let renderer: HeroRenderer?
    private var stage = HeroStage()
    private var space: ClosedRange<Double>?
    private var laidOut: (CGSize, CGFloat, ClosedRange<Double>)?
    private var link: CADisplayLink?
    private var isMoving = false
    private var isStill = false
    /// The first letters are typed already.
    private var time = 0.16
    private var lastTick: CFTimeInterval?

    init(palette: HeroPalette) {
        renderer = HeroRenderer(palette: palette, isChinese: Locale.preferredLanguages.first?.hasPrefix("zh") == true)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        metal.device = renderer?.device
        metal.pixelFormat = HeroRenderer.pixelFormat
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        backgroundColor = UIColor(cgColor: CGColor(srgbRed: CGFloat(palette.bg.r) / 255, green: CGFloat(palette.bg.g) / 255, blue: CGFloat(palette.bg.b) / 255, alpha: 1))
        // A picture is skipped in the background, and without motion none follows by itself; the scale may be another one by then.
        NotificationCenter.default.addObserver(self, selector: #selector(drawAgain), name: UIApplication.didBecomeActiveNotification, object: nil)
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: Self, _: UITraitCollection) in view.setNeedsLayout() }
        stage.onHaptic = { haptic in
            switch haptic {
            case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .selection: UISelectionFeedbackGenerator().selectionChanged()
            }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(palette: HeroPalette, stage space: ClosedRange<Double>?, isMoving: Bool, isStill: Bool) {
        renderer?.show(palette)
        self.space = space
        self.isMoving = isMoving
        self.isStill = isStill
        run()
        setNeedsLayout()
    }

    func pointer(_ phase: HeroStage.Pointer, x: CGFloat, y: CGFloat) {
        guard x.isFinite, y.isFinite else { return }
        stage.pointer(phase, x: x, y: y)
        if link == nil { draw(dt: 0) }
    }

    @objc private func drawAgain() { setNeedsLayout() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        run()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let space, bounds.width > 0, bounds.height > 0, let window else { return }
        let scale = window.screen.scale
        if laidOut.map({ $0 != (bounds.size, scale, space) }) ?? true {
            laidOut = (bounds.size, scale, space)
            stage.lay(width: bounds.width, height: bounds.height, stage: space)
            metal.contentsScale = scale
            metal.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        }
        // Together with the rest of the screen, not a picture later.
        draw(dt: 0, withLayout: true)
    }

    // MARK: running

    private func run() {
        guard isMoving, window != nil else {
            link?.invalidate()
            (link, lastTick) = (nil, nil)
            return
        }
        guard link == nil else { return }
        let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.tick))
        let rate: Float = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        isMoving = false
        run()
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let dt = lastTick.map { min(0.1, max(0, link.timestamp - $0)) } ?? 0
        lastTick = link.timestamp
        time += dt
        draw(dt: dt)
    }

    private func draw(dt: Double, withLayout: Bool = false) {
        guard let renderer, laidOut != nil, UIApplication.shared.applicationState != .background, let drawable = metal.nextDrawable() else { return }
        let frame = stage.advance(to: isStill ? HeroScore.still : time, dt: dt, beats: renderer.beats)
        guard let buffer = renderer.draw(stage, frame, into: drawable.texture, scale: metal.contentsScale) else { return }
        metal.presentsWithTransaction = withLayout
        if withLayout {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
    }

    /// `CADisplayLink` keeps its target.
    private final class Tick: NSObject {
        weak var view: HeroUIView?
        init(_ view: HeroUIView) { self.view = view }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            if let view { view.tick(link) } else { link.invalidate() }
        }
    }
}
