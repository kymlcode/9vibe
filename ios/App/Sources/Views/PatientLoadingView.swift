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

/// Silky 60fps gliding progress bar that replaces anxious spinners and red dots during brief connection waits.
struct CalmProgressTrack: View {
    var height: CGFloat = 3
    var accent: Color = TerminalSettings.shared.appTheme.swiftUIAccent
    var trackOpacity: Double = 0.14
    /// Optional determinate floor (0...1) blended softly behind the gliding highlight.
    var baselineFraction: Double? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let period = 1.85
            let raw = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
            // Smooth cubic ease-in-out glide across [-0.38, 1.05] so the luminous highlight breathes calmly.
            let eased = raw < 0.5 ? 4 * raw * raw * raw : 1 - pow(-2 * raw + 2, 3) / 2
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let segW = max(36, w * 0.40)
                let startX = -segW + (w + segW) * eased
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(accent.opacity(trackOpacity))
                    if let baseline = baselineFraction, baseline > 0 {
                        Capsule()
                            .fill(accent.opacity(0.28))
                            .frame(width: max(height * 2, w * min(max(baseline, 0), 1)))
                    }
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    accent.opacity(0.05),
                                    accent.opacity(0.75),
                                    accent,
                                    accent.opacity(0.75),
                                    accent.opacity(0.05)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: segW)
                        .offset(x: startX)
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Calm, soothing progress-bar waiting view for connection, reconnect, and screen-capture startup waits.
/// Intentionally omits red indicators, spinning wheels, and ticking second counters to keep brief waits effortless.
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

    private var titleText: LocalizedStringKey {
        switch kind {
        case .computer(let name): "Connecting to \(name)…"
        case .screen: "Connecting to the screen…"
        case .reconnecting: "Reconnecting smoothly…"
        }
    }

    private var symbolName: String {
        switch kind {
        case .computer: "bolt.horizontal.circle"
        case .screen: "display"
        case .reconnecting: "wave.3.right"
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
        return min(0.88, 0.22 + 0.66 * (1 - exp(-t / 4.5)))
    }

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.6)) { context in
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                Text(titleText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }

            CalmProgressTrack(height: 3, accent: theme.swiftUIAccent, baselineFraction: baselineFraction(elapsed: elapsed))

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.system(size: 11))
                .foregroundStyle(theme.swiftUIMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
    }

    private func fullBody(elapsed: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                Text(titleText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Spacer(minLength: 4)
            }

            CalmProgressTrack(height: 3.5, accent: theme.swiftUIAccent, baselineFraction: baselineFraction(elapsed: elapsed))

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 288, alignment: .leading)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))
    }
}
