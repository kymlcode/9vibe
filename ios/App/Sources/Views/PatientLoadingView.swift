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

/// Crisp retro-pixel segmented progress bar (sharp pixel blocks gliding smoothly at 60fps — zero blurry card chrome).
struct CalmProgressTrack: View {
    var height: CGFloat = 5
    var accent: Color = TerminalSettings.shared.appTheme.swiftUIAccent
    var trackOpacity: Double = 0.16
    /// Optional determinate floor (0...1) rendered as softly lit pixel blocks behind the gliding highlight.
    var baselineFraction: Double? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let period = 1.65
            let raw = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
            let eased = raw < 0.5 ? 4 * raw * raw * raw : 1 - pow(-2 * raw + 2, 3) / 2
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let h = max(geo.size.height, 2.5)
                if h <= 3.2 {
                    // Ultra-slim inline hairline (e.g. Canvas sub-bar bottom edge)
                    let segW = max(36, w * 0.36)
                    let startX = -segW + (w + segW) * eased
                    ZStack(alignment: .leading) {
                        Rectangle().fill(accent.opacity(trackOpacity))
                        Rectangle()
                            .fill(accent)
                            .frame(width: segW)
                            .offset(x: startX)
                    }
                    .clipped()
                } else {
                    // Crisp pixel-block bar: discrete square/rectangular blocks with 2pt pixel gutters
                    let blockW = max(5, min(9, h * 1.45))
                    let gap: CGFloat = 2
                    let step = blockW + gap
                    let count = max(8, Int(floor((w + gap) / step)))
                    let waveCenter = -2.5 + (Double(count) + 5.0) * eased
                    let litFloor = baselineFraction.map { Int((min(max($0, 0), 1) * Double(count)).rounded(.down)) } ?? 0

                    HStack(spacing: gap) {
                        ForEach(0..<count, id: \.self) { idx in
                            let dist = abs(Double(idx) - waveCenter)
                            let alpha: Double = {
                                if dist < 1.2 { return 1.0 }
                                if dist < 2.4 { return 0.72 }
                                if dist < 3.6 { return 0.40 }
                                if idx < litFloor { return 0.30 }
                                return trackOpacity
                            }()
                            Rectangle()
                                .fill(accent.opacity(alpha))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Pure pixel-style typography + animated pixel progress bar with ZERO background box containers.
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
        return min(0.88, 0.20 + 0.68 * (1 - exp(-t / 4.2)))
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
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(theme.swiftUIAccent)
                    .frame(width: 5, height: 5)
                Text(titleText)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(0.4)
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }

            CalmProgressTrack(height: 5, accent: theme.swiftUIAccent, baselineFraction: baselineFraction(elapsed: elapsed))

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(theme.swiftUIMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    /// Background-free pure pixel text + pixel progress bar (no card boxes, no material containers).
    private func fullBody(elapsed: TimeInterval) -> some View {
        VStack(alignment: .center, spacing: 12) {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(theme.swiftUIAccent)
                    .frame(width: 6, height: 6)
                Text(titleText)
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(theme.swiftUIForeground)
            }

            CalmProgressTrack(height: 6, accent: theme.swiftUIAccent, baselineFraction: baselineFraction(elapsed: elapsed))
                .frame(maxWidth: 236)

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.swiftUIMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 280)
    }
}
