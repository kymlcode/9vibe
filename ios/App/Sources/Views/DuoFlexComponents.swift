import SwiftUI
import UIKit
import VibeTransport

// MARK: - iPhone Duo Flex Laptop Split Container & Crease Divider

/// Splits **Remote Desktop** on iPhone Duo's inner screen in Half-Folded Portrait cleanly across the
/// physical horizontal hinge:
/// - **Upper Half**: unobstructed live remote Mac display (`desktopScreenLayer`).
/// - **Hinge Crease Gutter**: safe bar straddling Apple's iOS 27.1+ `.division` region (or `screenMidY` fallback).
/// - **Lower Half**: Remote Desktop toolbar, multi-touch MacBook trackpad, shortcuts, and built-in QWERTY keyboard.
/// All non-Remote-Desktop pages stay identical to the flat unfolded layout.
struct DuoFlexSplitContainer<Upper: View, Lower: View>: View {
    let badgeTitle: String
    var badgeSubtitle: String? = nil
    var splitRatio: CGFloat = DuoLayoutPolicy.flexUpperSplitRatio
    var gutterHeight: CGFloat = DuoLayoutPolicy.flexHingeGutterHeight
    /// When true, aligns the crease divider directly to Apple's `.division` reserved region (when reported)
    /// or the physical horizontal screen midpoint (`screenMidY`) so nested containers never drift off the fold.
    var alignToPhysicalHinge: Bool = true
    @ViewBuilder let upper: () -> Upper
    @ViewBuilder let lower: () -> Lower

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        GeometryReader { geo in
            let systemDivision: CGRect? = {
                #if compiler(>=6.0)
                if #available(iOS 27.1, *) {
                    return geo.reservedRegions(kind: .division)
                        .first(where: { $0.frame.width > geo.size.width * 0.5 && $0.frame.minY > 60 && $0.frame.maxY < geo.size.height - 60 })?
                        .frame
                }
                #endif
                return nil
            }()
            let safeGutter = max(14, max(gutterHeight, systemDivision?.height ?? 0))
            let available = max(0, geo.size.height - safeGutter)
            let upperHeight: CGFloat = {
                guard available > 220 else { return floor(available * splitRatio) }
                let minSection = min(140, available * 0.32)
                if alignToPhysicalHinge, let division = systemDivision {
                    let desiredUpper = division.midY - safeGutter * 0.5
                    return floor(min(max(desiredUpper, minSection), available - minSection))
                }
                if alignToPhysicalHinge {
                    let screenHeight = UIScreen.main.bounds.height
                    let globalMinY = geo.frame(in: .global).minY
                    let screenMidY = screenHeight * splitRatio
                    let desiredUpper = screenMidY - globalMinY - safeGutter * 0.5
                    let clamped = min(max(desiredUpper, minSection), available - minSection)
                    return floor(clamped)
                }
                return floor(available * splitRatio)
            }()
            let lowerHeight = max(0, available - upperHeight)

            VStack(spacing: 0) {
                upper()
                    .frame(width: geo.size.width, height: upperHeight, alignment: .top)
                    .clipped()

                DuoFlexHingeDivider(title: badgeTitle, subtitle: badgeSubtitle)
                    .frame(width: geo.size.width, height: safeGutter)

                lower()
                    .frame(width: geo.size.width, height: lowerHeight, alignment: .top)
                    .clipped()
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("duo-flex-laptop-split")
    }
}

/// Subtle crease-safe divider bar running along the physical horizontal fold in Flex Laptop Mode.
struct DuoFlexHingeDivider: View {
    let title: String
    var subtitle: String? = nil

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        ZStack {
            theme.swiftUISurfaceElevated.opacity(theme.isLight ? 0.92 : 0.96)
            VStack(spacing: 0) {
                Rectangle().fill(theme.swiftUIBorder.opacity(0.65)).frame(height: 0.5)
                Spacer(minLength: 0)
                Rectangle().fill(theme.swiftUIBorder.opacity(0.65)).frame(height: 0.5)
            }
            HStack(spacing: 6) {
                Capsule()
                    .fill(theme.swiftUIMuted.opacity(0.35))
                    .frame(width: 24, height: 3)
                Text(verbatim: title)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text("·")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.55))
                    Text(verbatim: subtitle)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.8))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Capsule()
                    .fill(theme.swiftUIMuted.opacity(0.35))
                    .frame(width: 24, height: 3)
            }
            .padding(.horizontal, 12)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Flex Laptop Mode: MacBook-Style Trackpad & Shortcut Control Deck for Remote Desktop

/// Precision multi-touch laptop trackpad surface for iPhone Duo Flex Laptop Mode:
/// - 1-finger drag moves cursor smoothly across the upper Mac screen.
/// - 1-finger tap = Left Click; double-tap = Double Click.
/// - 2-finger tap = Right Click; 2-finger pan = smooth natural trackpad scroll.
struct DuoFlexTrackpadDeck: View {
    let model: RemoteDesktopModel
    let controlling: Bool
    let onToggleKeyboard: () -> Void
    let keyboardActive: Bool
    @State private var dragLocked = false

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let primaryMod: RemoteDesktopSession.Modifier = model.controlShortcuts ? .control : .command
        let modSym = model.controlShortcuts ? "⌃" : "⌘"
        VStack(spacing: 8) {
            // Row 1: Compact Mac/PC modifiers & essential shortcuts
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    shortcutKey("Esc") { model.pressKey("escape") }
                    shortcutKey("Tab") { model.pressKey("tab") }
                    modifierChip("⌘", modifier: .command)
                    modifierChip("⌃", modifier: .control)
                    modifierChip("⌥", modifier: .alt)
                    modifierChip("⇧", modifier: .shift)
                    Divider().frame(height: 18)
                    shortcutKey("\(modSym)C") { model.shortcut("c", [primaryMod]) }
                    shortcutKey("\(modSym)V") { model.shortcut("v", [primaryMod]) }
                    shortcutKey("\(modSym)Z") { model.shortcut("z", [primaryMod]) }
                    shortcutKey("\(modSym)␣") { model.shortcut("space", [primaryMod]) }
                    Divider().frame(height: 18)
                    arrowKey("arrow.left", key: "left")
                    arrowKey("arrow.down", key: "down")
                    arrowKey("arrow.up", key: "up")
                    arrowKey("arrow.right", key: "right")
                    shortcutKey("⌫") { model.backspace() }
                    shortcutKey("↵") { model.pressKey("enter") }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 32)

            // Row 2: Large precision multi-touch glass trackpad
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(theme.swiftUISurfaceElevated.opacity(theme.isLight ? 0.88 : 0.92))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.swiftUIBorder, lineWidth: 1)

                DuoTrackpadGestureSurface(model: model, controlling: controlling)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(spacing: 4) {
                    Image(systemName: "hand.point.up.left")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.32))
                    Text("Trackpad · 1-finger move/click · 2-finger scroll/right-click")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.45))
                        .multilineTextAlignment(.center)
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 12)
            .accessibilityIdentifier("duo-flex-trackpad-surface")

            // Row 3: Physical-style Left Click / Drag Lock / Right Click / Keyboard bar
            HStack(spacing: 8) {
                trackpadButton(title: String(appLocalized: "Left Click"), symbol: "cursorarrow.click") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.click(button: .left)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if dragLocked {
                        model.endDrag()
                        dragLocked = false
                    } else {
                        model.beginDrag()
                        dragLocked = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: dragLocked ? "hand.pinch.fill" : "hand.draw")
                            .font(.system(size: 12, weight: .semibold))
                        Text(dragLocked ? String(appLocalized: "Drop") : String(appLocalized: "Drag"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(dragLocked ? .white : theme.swiftUIForeground)
                    .frame(width: 74, height: 38)
                    .background(
                        dragLocked ? theme.swiftUIAccent : theme.swiftUISurfaceElevated,
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(theme.swiftUIBorder, lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)

                trackpadButton(title: String(appLocalized: "Right Click"), symbol: "cursorarrow.click.2") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.click(button: .right)
                }

                Button(action: onToggleKeyboard) {
                    Image(systemName: keyboardActive ? "keyboard.chevron.compact.down" : "keyboard")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(keyboardActive ? .white : theme.swiftUIForeground)
                        .frame(width: 44, height: 38)
                        .background(
                            keyboardActive ? theme.swiftUIAccent : theme.swiftUISurfaceElevated,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(theme.swiftUIBorder, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keyboard")
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 8)
    }

    private func trackpadButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(verbatim: title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(theme.swiftUIForeground)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private func modifierChip(_ label: String, modifier: RemoteDesktopSession.Modifier) -> some View {
        let armed = model.armed.contains(modifier)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            model.toggleArmed(modifier)
        } label: {
            Text(verbatim: label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(armed ? .white : theme.swiftUIForeground)
                .frame(minWidth: 32, minHeight: 28)
                .padding(.horizontal, 6)
                .background(
                    armed ? theme.swiftUIAccent : theme.swiftUISurfaceElevated,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    private func shortcutKey(_ label: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(verbatim: label)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(theme.swiftUIForeground)
                .frame(minWidth: 32, minHeight: 28)
                .padding(.horizontal, 7)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    private func arrowKey(_ symbol: String, key: String) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.pressKey(key)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.swiftUIForeground)
                .frame(width: 30, height: 28)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }
}

/// UIKit gesture surface backing `DuoFlexTrackpadDeck` for zero-latency 1-finger pointer motion,
/// tap/double-tap click, 2-finger right-click, and 2-finger precision trackpad scrolling.
private struct DuoTrackpadGestureSurface: UIViewRepresentable {
    let model: RemoteDesktopModel
    let controlling: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model: model, controlling: controlling) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let oneFingerPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleMove(_:)))
        oneFingerPan.minimumNumberOfTouches = 1
        oneFingerPan.maximumNumberOfTouches = 1

        let twoFingerScroll = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleScroll(_:)))
        twoFingerScroll.minimumNumberOfTouches = 2
        twoFingerScroll.maximumNumberOfTouches = 2

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        singleTap.require(toFail: doubleTap)

        let twoFingerTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleRightTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2

        view.addGestureRecognizer(oneFingerPan)
        view.addGestureRecognizer(twoFingerScroll)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(twoFingerTap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.model = model
        context.coordinator.controlling = controlling
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: RemoteDesktopModel
        var controlling: Bool
        private var lastPanPoint: CGPoint = .zero
        private var lastScrollPoint: CGPoint = .zero

        init(model: RemoteDesktopModel, controlling: Bool) {
            self.model = model
            self.controlling = controlling
        }

        @objc func handleMove(_ gr: UIPanGestureRecognizer) {
            guard controlling, let view = gr.view else { return }
            let loc = gr.location(in: view)
            switch gr.state {
            case .began:
                lastPanPoint = loc
            case .changed:
                let dx = loc.x - lastPanPoint.x
                let dy = loc.y - lastPanPoint.y
                lastPanPoint = loc
                let w = max(view.bounds.width, 200)
                let h = max(view.bounds.height, 140)
                // Comfortable laptop trackpad gain so one swipe crosses the upper Mac screen smoothly.
                let dxPct = Double(dx / w) * 145.0
                let dyPct = Double(dy / h) * 145.0
                model.moveCursor(byPercent: dxPct, dyPct)
            default:
                break
            }
        }

        @objc func handleScroll(_ gr: UIPanGestureRecognizer) {
            guard controlling, let view = gr.view else { return }
            let loc = gr.location(in: view)
            switch gr.state {
            case .began:
                lastScrollPoint = loc
                model.prepareScroll()
            case .changed:
                let dx = Int((loc.x - lastScrollPoint.x) * 1.6)
                let dy = Int((loc.y - lastScrollPoint.y) * 1.6)
                if dx != 0 || dy != 0 {
                    lastScrollPoint = loc
                    model.scrollTrackpad(deltaX: dx, deltaY: dy, phase: .changed)
                }
            case .ended, .cancelled:
                model.scrollTrackpad(deltaX: 0, deltaY: 0, phase: .ended)
            default:
                break
            }
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard controlling else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.click(button: .left)
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard controlling else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            model.click(button: .left, double: true)
        }

        @objc func handleRightTap(_ gr: UITapGestureRecognizer) {
            guard controlling else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.click(button: .right)
        }
    }
}
