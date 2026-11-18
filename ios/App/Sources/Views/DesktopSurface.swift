import SwiftUI
import UIKit
import VibeTransport

/// The remote screen with touch control. Two modes (`RemoteDesktopModel.Mode`):
///
///  - Touchpad: a finger moves the pointer RELATIVELY, like a laptop trackpad. Tap = left click, double tap = double
///    click, two-finger tap = right click, two-finger drag = scroll, touch and hold then drag = press, drag, release.
///    The picture is panned with three fingers and zoomed with a pinch.
///  - Direct: a tap clicks AT that point. One finger pans a zoomed picture; two-finger tap, two-finger drag and hold-and-drag
///    work as above, at the fingers' position.
struct DesktopSurface: UIViewRepresentable {
    let model: RemoteDesktopModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> DesktopScrollView {
        let view = DesktopScrollView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: DesktopScrollView, context: Context) {
        context.coordinator.update(mode: model.mode, screen: model.screen, fitRequest: model.fitRequest,
                                   keyboardVisible: model.keyboardVisible)
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let model: RemoteDesktopModel
        private weak var view: DesktopScrollView?
        private let keyInput = DesktopKeyInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

        private let padPan = UIPanGestureRecognizer()
        private let scrollPan = UIPanGestureRecognizer()
        private let tap = UITapGestureRecognizer()
        private let doubleTap = UITapGestureRecognizer()
        private let twoFingerTap = UITapGestureRecognizer()
        private let longPress = UILongPressGestureRecognizer()

        private var lastPoint = CGPoint.zero
        private var scrollTotal = CGPoint.zero
        private var scrollAccum = CGPoint.zero
        private var dragging = false
        private var appliedMode: RemoteDesktopModel.Mode?
        private var appliedFit = 0
        private var appliedSize: (Int, Int)?

        /// How far the pointer moves per unit of finger travel in touchpad mode.
        private static let gain = 1.6
        /// Scrolling as the web client does it: a unit of travel past the threshold, times a multiplier.
        private static let scrollThreshold = 15.0
        private static let scrollMultiplier = 1.5

        init(model: RemoteDesktopModel) { self.model = model }

        func attach(to view: DesktopScrollView) {
            self.view = view
            view.delegate = self
            view.renderer = model.renderer
            view.onPainted = { [weak self] timestamp in self?.model.painted(timestamp) }
            view.onLayout = { [weak self, weak view] size in
                guard let self, let view else { return }
                self.model.viewportChanged(width: size.width, dpr: Double(view.traitCollection.displayScale))
            }

            padPan.minimumNumberOfTouches = 1; padPan.maximumNumberOfTouches = 1
            padPan.addTarget(self, action: #selector(padPanned(_:)))
            scrollPan.minimumNumberOfTouches = 2; scrollPan.maximumNumberOfTouches = 2
            scrollPan.addTarget(self, action: #selector(scrollPanned(_:)))
            tap.addTarget(self, action: #selector(tapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
            tap.require(toFail: doubleTap)
            twoFingerTap.numberOfTouchesRequired = 2
            twoFingerTap.addTarget(self, action: #selector(twoFingerTapped(_:)))
            longPress.minimumPressDuration = 0.4
            longPress.allowableMovement = 12
            longPress.addTarget(self, action: #selector(longPressed(_:)))
            // The picture can be panned while a finger rests for a long press: let the press win once it has begun.
            padPan.require(toFail: longPress)
            for g in [padPan, scrollPan, tap, doubleTap, twoFingerTap, longPress] as [UIGestureRecognizer] {
                g.delegate = self
                view.addGestureRecognizer(g)
            }

            keyInput.onText = { [weak self] text in self?.model.type(text) }
            keyInput.onBackspace = { [weak self] in self?.model.backspace() }
            keyInput.onKey = { [weak self] name, mods in self?.model.hardwareKey(name, modifiers: mods) }
            keyInput.onResign = { [weak self] in self?.model.keyboardVisible = false }
            keyInput.isAccessibilityElement = false
            view.addSubview(keyInput)
        }

        func update(mode: RemoteDesktopModel.Mode, screen: RemoteDesktopSession.ScreenInfo?, fitRequest: Int, keyboardVisible: Bool) {
            guard let view else { return }
            if let screen, appliedSize?.0 != screen.width || appliedSize?.1 != screen.height {
                appliedSize = (screen.width, screen.height)
                view.setCanvas(pixelWidth: screen.width, pixelHeight: screen.height)
                view.placeCursor(percent: model.cursor, follow: false)
            }
            if appliedFit != fitRequest {
                appliedFit = fitRequest
                view.fitToWindow()
            }
            if appliedMode != mode {
                appliedMode = mode
                let touchpad = mode == .touchpad
                padPan.isEnabled = touchpad
                // Touchpad: the picture moves with three fingers. Direct: one finger moves it (it only moves when zoomed in).
                view.panGestureRecognizer.minimumNumberOfTouches = touchpad ? 3 : 1
                view.panGestureRecognizer.maximumNumberOfTouches = touchpad ? 3 : 1
                view.cursorView.isHidden = !touchpad
                view.placeCursor(percent: model.cursor, follow: false)
            }
            if keyboardVisible != keyInput.isFirstResponder {
                if keyboardVisible { keyInput.becomeFirstResponder() } else { keyInput.resignFirstResponder() }
            }
        }

        // MARK: UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { view?.contentView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { view?.zoomDidChange() }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with sceneView: UIView?, atScale scale: CGFloat) {
            guard let view, view.minimumZoomScale > 0 else { return }
            model.zoomChanged(relativeZoom: Double(scale / view.minimumZoomScale))
        }

        // MARK: gestures

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Two fingers can mean a pinch or a scroll; the scroll handler tells them apart.
            g === scrollPan && other === view?.pinchGestureRecognizer
        }

        private func contentPoint(_ g: UIGestureRecognizer) -> CGPoint { g.location(in: view?.contentView) }

        @objc private func padPanned(_ g: UIPanGestureRecognizer) {
            guard let view else { return }
            let now = g.location(in: nil)
            switch g.state {
            case .began:
                lastPoint = now
            case .changed:
                let d = view.percentDelta(ofScreenPoints: CGPoint(x: now.x - lastPoint.x, y: now.y - lastPoint.y))
                lastPoint = now
                model.moveCursor(byPercent: d.x * Self.gain, d.y * Self.gain)
                view.placeCursor(percent: model.cursor, follow: true)
            default:
                break
            }
        }

        @objc private func tapped(_ g: UITapGestureRecognizer) { click(g, double: false) }
        @objc private func doubleTapped(_ g: UITapGestureRecognizer) { click(g, double: true) }
        @objc private func twoFingerTapped(_ g: UITapGestureRecognizer) { click(g, button: .right) }

        private func click(_ g: UITapGestureRecognizer, button: RemoteDesktopSession.Button = .left, double: Bool = false) {
            guard g.state == .ended, let view else { return }
            let direct = model.mode == .direct
            model.click(button: button, double: double, at: direct ? view.percent(of: contentPoint(g)) : nil)
            view.placeCursor(percent: model.cursor, follow: false)
        }

        @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
            guard let view else { return }
            let direct = model.mode == .direct
            switch g.state {
            case .began:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                lastPoint = g.location(in: nil)
                dragging = true
                model.beginDrag(at: direct ? view.percent(of: contentPoint(g)) : nil)
            case .changed:
                guard dragging else { return }
                if direct {
                    let p = view.percent(of: contentPoint(g))
                    model.setCursor(x: p.x, y: p.y)
                } else {
                    let now = g.location(in: nil)
                    let d = view.percentDelta(ofScreenPoints: CGPoint(x: now.x - lastPoint.x, y: now.y - lastPoint.y))
                    lastPoint = now
                    model.moveCursor(byPercent: d.x * Self.gain, d.y * Self.gain)
                }
                view.placeCursor(percent: model.cursor, follow: true)
            case .ended, .cancelled, .failed:
                guard dragging else { return }
                dragging = false
                model.endDrag(at: direct && g.state == .ended ? view.percent(of: contentPoint(g)) : nil)
            default:
                break
            }
        }

        @objc private func scrollPanned(_ g: UIPanGestureRecognizer) {
            guard let view else { return }
            switch g.state {
            case .began:
                scrollTotal = .zero; scrollAccum = .zero
                let direct = model.mode == .direct
                model.prepareScroll(at: direct ? view.percent(of: contentPoint(g)) : nil)
                view.placeCursor(percent: model.cursor, follow: false)
            case .changed:
                // A pinch also has two fingers moving: while the zoom is changing, it is not a scroll.
                if let pinch = view.pinchGestureRecognizer, pinch.state == .changed, abs(pinch.scale - 1) > 0.04 {
                    g.setTranslation(.zero, in: nil)
                    return
                }
                let t = g.translation(in: nil)
                g.setTranslation(.zero, in: nil)
                scrollTotal.x += t.x; scrollTotal.y += t.y
                // Along the axis the fingers mostly travel; the other is left alone.
                if abs(scrollTotal.x) > abs(scrollTotal.y) * 1.5 {
                    emitScroll(&scrollAccum.x, t.x, positive: .left, negative: .right)
                } else {
                    emitScroll(&scrollAccum.y, t.y, positive: .up, negative: .down)
                }
            default:
                break
            }
        }

        /// The page follows the fingers, as on the phone itself: fingers moving down scroll up, fingers moving right scroll left.
        private func emitScroll(_ accum: inout CGFloat, _ delta: CGFloat, positive: RemoteDesktopSession.ScrollDirection,
                                negative: RemoteDesktopSession.ScrollDirection) {
            let total = accum + delta
            guard abs(total) >= Self.scrollThreshold else { accum = total; return }
            accum = 0
            let amount = max(1, Int((abs(total) * Self.scrollMultiplier).rounded()))
            model.scroll(total > 0 ? positive : negative, amount: amount)
        }
    }
}
