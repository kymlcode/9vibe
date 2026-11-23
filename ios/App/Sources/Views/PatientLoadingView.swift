import SwiftUI

/// Minimalist, refined text + hairline progress bar for connection and screen-capture startup waits.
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
        case .reconnecting: "Reconnecting…"
        }
    }

    private func stageText(elapsed: Int) -> LocalizedStringKey {
        switch kind {
        case .computer:
            if elapsed < 2 { return "Locating your computer…" }
            if elapsed < 5 { return "Establishing encrypted tunnel…" }
            return "Syncing workspaces and sessions…"
        case .screen:
            if elapsed < 3 { return "Waking remote display…" }
            if elapsed < 8 { return "Capturing and encoding first frame…" }
            return "Still preparing screen capture — first frame can take a few seconds…"
        case .reconnecting:
            if elapsed < 3 { return "Restoring encrypted connection…" }
            return "Waiting for your computer to respond…"
        }
    }

    private func progressFraction(elapsed: Int) -> Double {
        let t = Double(max(elapsed, 0))
        return min(0.92, 0.16 + 0.76 * (1 - exp(-t / 6.0)))
    }

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1.0)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
            if compact {
                compactBody(elapsed: elapsed)
            } else {
                fullBody(elapsed: elapsed)
            }
        }
        .onAppear { startedAt = Date() }
    }

    private func compactBody(elapsed: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(titleText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: String(format: "%02ds", elapsed))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.swiftUIMuted)
            }

            progressTrack(fraction: progressFraction(elapsed: elapsed), height: 2)

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.system(size: 11))
                .foregroundStyle(theme.swiftUIMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
    }

    private func fullBody(elapsed: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(titleText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(verbatim: String(format: "%02ds", elapsed))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            progressTrack(fraction: progressFraction(elapsed: elapsed), height: 2.5)

            Text(detailOverride ?? stageText(elapsed: elapsed))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 268, alignment: .leading)
    }

    private func progressTrack(fraction: Double, height: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [theme.swiftUIAccent.opacity(0.72), theme.swiftUIAccent],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: max(22, geo.size.width * fraction))
                    .animation(.easeOut(duration: 0.8), value: fraction)
            }
        }
        .frame(height: height)
    }
}
