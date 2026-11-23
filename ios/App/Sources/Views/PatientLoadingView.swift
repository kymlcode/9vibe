import SwiftUI

/// Reassuring, multi-stage loading indicator used when cold-starting a connection or waiting for the first
/// remote desktop frame so unavoidable network/capture waits feel responsive and transparent instead of stuck.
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
    @State private var pulse = false

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var iconName: String {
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
        // Asymptotic gentle progress (18% -> 92%) so users always see steady forward motion without falsely hitting 100%.
        let t = Double(max(elapsed, 0))
        return min(0.92, 0.18 + 0.74 * (1 - exp(-t / 6.0)))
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
        .onAppear {
            startedAt = Date()
            withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    private func compactBody(elapsed: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(theme.swiftUIAccent.opacity(pulse ? 0.28 : 0.10))
                        .frame(width: 26, height: 26)
                        .scaleEffect(pulse ? 1.12 : 0.92)
                    Image(systemName: iconName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Text(stageText(elapsed: elapsed))
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                }
                Spacer(minLength: 6)
                if elapsed >= 1 {
                    Text(verbatim: "\(elapsed)s")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(theme.swiftUIMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.swiftUISurfaceElevated, in: Capsule())
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.swiftUIBorder.opacity(0.6))
                    Capsule()
                        .fill(theme.swiftUIAccent)
                        .frame(width: max(24, geo.size.width * progressFraction(elapsed: elapsed)))
                        .animation(.easeOut(duration: 0.7), value: elapsed)
                }
            }
            .frame(height: 3)
        }
        .padding(10)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
    }

    private func fullBody(elapsed: Int) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(theme.swiftUIAccent.opacity(pulse ? 0.35 : 0.12), lineWidth: 2)
                    .frame(width: 72, height: 72)
                    .scaleEffect(pulse ? 1.18 : 0.92)
                Circle()
                    .fill(theme.swiftUIAccent.opacity(0.14))
                    .frame(width: 54, height: 54)
                Image(systemName: iconName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
            }

            VStack(spacing: 6) {
                Text(titleText)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(detailOverride ?? stageText(elapsed: elapsed))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(theme.swiftUIAccent)
                        .frame(width: max(28, geo.size.width * progressFraction(elapsed: elapsed)))
                        .animation(.easeOut(duration: 0.7), value: elapsed)
                }
            }
            .frame(maxWidth: 220, maxHeight: 4)

            if elapsed >= 2 {
                HStack(spacing: 6) {
                    Circle().fill(theme.swiftUIAccent).frame(width: 6, height: 6).opacity(pulse ? 1 : 0.35)
                    Text(verbatim: "\(elapsed)s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }
}
