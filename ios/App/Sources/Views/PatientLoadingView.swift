import SwiftUI

/// Maps a session's `CalmStatusTone` to gentle, low-anxiety status colors (never alarming red while connecting or reconnecting).
@MainActor
enum CalmStatusColor {
    static func color(for tone: HostSession.CalmStatusTone, theme: AppTheme) -> Color {
        switch tone {
        case .connected:
            return Color(red: 0.22, green: 0.78, blue: 0.45)
        case .connecting:
            return theme.swiftUIAccent
        case .offline:
            return Color.orange.opacity(0.72)
        case .attention:
            return Color(red: 0.88, green: 0.40, blue: 0.36)
        case .idle:
            return theme.swiftUIMuted.opacity(0.6)
        }
    }

    static func color(for session: HostSession?, theme: AppTheme) -> Color {
        color(for: session?.calmStatusTone ?? .idle, theme: theme)
    }
}

/// Minimalist 2pt indeterminate hairline track with a smooth GPU-animated monochrome shuttle pill
/// (zero MainActor redraw overhead, native 120Hz ProMotion, respects Reduce Motion).
struct CalmProgressTrack: View {
    var height: CGFloat = 2
    var accent: Color = TerminalSettings.shared.appTheme.swiftUIForeground
    var trackOpacity: Double = 0.10
    /// Optional subtle determinate baseline (0...1) rendered beneath the gliding shuttle.
    var baselineFraction: Double? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gliding = false

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let clampedFloor = baselineFraction.map { min(max($0, 0), 1) } ?? 0
        let ink = theme.swiftUIForeground

        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 2)
            let shuttleWidth = max(28, w * 0.32)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(ink.opacity(trackOpacity))

                if clampedFloor > 0 {
                    Capsule(style: .continuous)
                        .fill(ink.opacity(theme.isLight ? 0.18 : 0.22))
                        .frame(width: max(h, w * clampedFloor))
                        .animation(.easeOut(duration: 0.55), value: clampedFloor)
                }

                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: ink.opacity(0.55), location: 0.45),
                                .init(color: ink.opacity(0.72), location: 0.55),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: shuttleWidth, height: h)
                    .offset(x: reduceMotion ? (w - shuttleWidth) * 0.5 : (gliding ? w : -shuttleWidth))
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 1.45).repeatForever(autoreverses: false),
                        value: gliding
                    )
            }
            .clipShape(Capsule(style: .continuous))
        }
        .frame(height: height)
        .onAppear {
            if !reduceMotion { gliding = true }
        }
        .accessibilityHidden(true)
    }
}

/// Architectural filled geometric rotating & morphing loading indicator (replaces all circular spinners).
/// Two solid rounded-square plates rotate continuously while smoothly morphing between a crisp rounded
/// square (0° alignment) and a solid 8-point chamfered diamond-star (45° offset), 100% GPU-composited.
struct TaoGeometricLoader: View {
    enum Size {
        case mini
        case small
        case regular
        case large
        case custom(CGFloat)

        var points: CGFloat {
            switch self {
            case .mini: 10
            case .small: 13
            case .regular: 17
            case .large: 24
            case .custom(let value): value
            }
        }
    }

    var size: Size = .regular
    var color: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false
    @State private var morphing = false

    var body: some View {
        let dim = size.points
        let plate = dim * 0.72
        let cornerRadius = max(1.6, plate * 0.27)

        ZStack {
            plateView(side: plate, cornerRadius: cornerRadius)
            plateView(side: plate, cornerRadius: cornerRadius)
                .rotationEffect(.degrees(morphing ? 45 : 0))
                .scaleEffect(morphing ? 0.90 : 1.0)
        }
        .scaleEffect(morphing ? 0.94 : 1.0)
        .rotationEffect(.degrees(spinning ? 360 : 0))
        .opacity(reduceMotion ? (morphing ? 0.45 : 0.88) : 1.0)
        .frame(width: dim, height: dim)
        .onAppear {
            if reduceMotion {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    morphing = true
                }
            } else {
                withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) {
                    spinning = true
                }
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    morphing = true
                }
            }
        }
    }

    @ViewBuilder
    private func plateView(side: CGFloat, cornerRadius: CGFloat) -> some View {
        if let color {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(color)
                .frame(width: side, height: side)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.foreground)
                .frame(width: side, height: side)
        }
    }
}

/// Minimalist architectural connection indicator built on TAO's filled geometric morphing loader
/// (zero circular ring spinners, 100% GPU CoreAnimation).
private struct MinimalConnectionMark: View {
    var size: CGFloat = 46
    var symbol: String? = nil
    var theme: AppTheme

    var body: some View {
        let isCompact = symbol == nil
        let loaderDim = isCompact ? size : max(20, size * 0.44)
        TaoGeometricLoader(
            size: .custom(loaderDim),
            color: theme.swiftUIForeground.opacity(0.88)
        )
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Minimalist, calm connection & screen-wake waiting view aligned with 9Vibe's editorial Day/Night aesthetic.
struct PatientLoadingView: View {
    enum Kind {
        case computer(name: String)
        case screen
        case reconnecting
    }

    let kind: Kind
    var detailOverride: LocalizedStringKey? = nil
    var compact: Bool = false

    @State private var startedAt = Date()

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var symbolName: String {
        switch kind {
        case .computer: "desktopcomputer"
        case .screen: "display"
        case .reconnecting: "arrow.triangle.2.circlepath"
        }
    }

    private var titleText: LocalizedStringKey {
        switch kind {
        case .computer(let name): "Connecting to \(name)…"
        case .screen: "Connecting to the screen…"
        case .reconnecting: "Reconnecting smoothly…"
        }
    }

    private func stageText(elapsed: TimeInterval) -> LocalizedStringKey {
        switch kind {
        case .computer:
            if elapsed < 1.8 { return "Establishing encrypted direct link…" }
            if elapsed < 5.0 { return "Syncing workspaces and sessions…" }
            return "Almost ready — waiting for your computer…"
        case .screen:
            if elapsed < 2.5 { return "Waking remote display…" }
            if elapsed < 7.0 { return "Capturing and encoding first frame…" }
            return "Still preparing screen capture — first frame can take a moment…"
        case .reconnecting:
            if elapsed < 2.5 { return "Restoring encrypted connection…" }
            return "Automatically reconnecting in the background…"
        }
    }

    private func baselineFraction(elapsed: TimeInterval) -> Double {
        let t = max(elapsed, 0)
        return min(0.86, 0.18 + 0.68 * (1 - exp(-t / 4.2)))
    }

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.9)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            if compact {
                compactBody(elapsed: elapsed)
            } else {
                fullBody(elapsed: elapsed)
            }
        }
        .onAppear { startedAt = Date() }
    }

    private func compactBody(elapsed: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                MinimalConnectionMark(size: 15, symbol: nil, theme: theme)
                Text(titleText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }

            CalmProgressTrack(height: 2, baselineFraction: baselineFraction(elapsed: elapsed))

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(theme.swiftUIMuted)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: Int(elapsed / 2.0))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    private func fullBody(elapsed: TimeInterval) -> some View {
        VStack(alignment: .center, spacing: 16) {
            MinimalConnectionMark(size: 56, symbol: symbolName, theme: theme)

            VStack(spacing: 5) {
                Text(titleText)
                    .font(.system(size: 16, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(theme.swiftUIForeground)
                    .multilineTextAlignment(.center)

                Text(detailOverride ?? stageText(elapsed: elapsed))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(theme.swiftUIMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.28), value: Int(elapsed / 2.2))
            }

            CalmProgressTrack(height: 2, baselineFraction: baselineFraction(elapsed: elapsed))
                .frame(maxWidth: 132)
        }
        .frame(maxWidth: 276, alignment: .center)
    }
}
