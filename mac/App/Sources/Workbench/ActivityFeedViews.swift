import AppKit
import SwiftUI
import VibeTransport
import WorkbenchCore

// MARK: - 1:1 T3 Code Exact 24x24 Lucide Vector Icons (`TimelineUserMessageRow.tsx` + `TimelineToolActivityIcon.tsx`)

enum T3LucideIcon: Equatable, Sendable {
    case pencil
    case copy
    case check
    case brain
    case hammer
    case wrench
    case terminal
    case eye
    case squarePen
    case search
    case globe
    case listTodo
    case bot
    case code
    case browser
    case smartphone
    case pullRequest
    case messageCircle
    case zap
    case circleAlert
    case x
    case chevronRight
    case chevronDown

    static func forTool(_ toolName: String?) -> T3LucideIcon {
        let lower = (toolName ?? "").lowercased()
        if lower.contains("todo") || lower.contains("update_plan") || lower.contains("update_steps") || lower.contains("checklist") {
            return .listTodo
        }
        if lower.contains("read") || lower.contains("view") || lower.contains("cat") || lower.contains("monitor") {
            return .eye
        }
        if lower.contains("edit") || lower.contains("write") || lower.contains("patch") || lower.contains("replace") {
            return .squarePen
        }
        if lower.contains("bash") || lower.contains("run") || lower.contains("shell") || lower.contains("command") || lower.contains("exec") {
            return .terminal
        }
        if lower.contains("web") || lower.contains("fetch") || lower.contains("http") || lower.contains("url") {
            return .globe
        }
        if lower.contains("search") || lower.contains("grep") || lower.contains("glob") || lower.contains("find") {
            return .search
        }
        if lower.contains("preview") || lower.contains("browser") || lower.contains("computer") {
            return .browser
        }
        if lower.contains("device") || lower.contains("simulator") || lower.contains("emulator") {
            return .smartphone
        }
        if lower.contains("pr") || lower.contains("pull_request") {
            return .pullRequest
        }
        if lower.contains("ask") || lower.contains("question") || lower.contains("approval") {
            return .messageCircle
        }
        if lower.contains("agent") || lower.contains("subagent") || lower.contains("delegate") || lower.contains("swarm") {
            return .bot
        }
        if lower.contains("repl") || lower.contains("eval") {
            return .code
        }
        return .wrench
    }
}

/// Crisp vector renderer for T3 Code's exact 24×24 Lucide SVG paths (`strokeWidth=2`, `round` caps & joins).
struct T3LucideIconView: View {
    let icon: T3LucideIcon
    var size: CGFloat = 14
    var strokeWidth: CGFloat = 2.0

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 24.0
            let ox = (canvasSize.width - 24.0 * s) * 0.5
            let oy = (canvasSize.height - 24.0 * s) * 0.5
            let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: ox + x * s, y: oy + y * s) }
            let rect = { (x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) in
                CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s)
            }
            let style = StrokeStyle(lineWidth: max(1.15, strokeWidth * s), lineCap: .round, lineJoin: .round)
            var stroke = Path()
            var fill = Path()

            switch icon {
            case .pencil:
                // Exact Lucide `PencilIcon`: M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z + m15 5 4 4
                stroke.move(to: p(17.188, 2.825))
                stroke.addCurve(to: p(21.174, 6.812), control1: p(18.5, 1.513), control2: p(22.486, 5.5))
                stroke.addLine(to: p(7.827, 20.161))
                stroke.addQuadCurve(to: p(6.997, 20.658), control: p(7.45, 20.53))
                stroke.addLine(to: p(2.644, 21.978))
                stroke.addQuadCurve(to: p(2.021, 21.356), control: p(2.14, 21.86))
                stroke.addLine(to: p(3.342, 17.004))
                stroke.addQuadCurve(to: p(3.842, 16.174), control: p(3.47, 16.55))
                stroke.closeSubpath()
                stroke.move(to: p(15, 5))
                stroke.addLine(to: p(19, 9))

            case .copy:
                stroke.addRoundedRect(in: rect(8, 8, 14, 14), cornerSize: CGSize(width: 2 * s, height: 2 * s))
                stroke.move(to: p(4, 16))
                stroke.addQuadCurve(to: p(2, 14), control: p(2, 16))
                stroke.addLine(to: p(2, 4))
                stroke.addQuadCurve(to: p(4, 2), control: p(2, 2))
                stroke.addLine(to: p(14, 2))
                stroke.addQuadCurve(to: p(16, 4), control: p(16, 2))

            case .check:
                stroke.move(to: p(20, 6))
                stroke.addLine(to: p(9, 17))
                stroke.addLine(to: p(4, 12))

            case .brain:
                // Exact Lucide `BrainIcon` (2-hemisphere brain)
                stroke.move(to: p(12, 18))
                stroke.addLine(to: p(12, 5))
                // Left hemisphere lobes
                stroke.move(to: p(12, 5))
                stroke.addCurve(to: p(6.402, 6.5), control1: p(11.2, 2.2), control2: p(6.8, 2.5))
                stroke.move(to: p(6.003, 5.125))
                stroke.addCurve(to: p(3.477, 10.895), control1: p(3.2, 5.6), control2: p(2.2, 8.8))
                stroke.move(to: p(6, 18))
                stroke.addCurve(to: p(4, 10.536), control1: p(3.0, 17.6), control2: p(1.8, 13.0))
                stroke.move(to: p(12, 18))
                stroke.addCurve(to: p(4.033, 17.483), control1: p(11.2, 21.8), control2: p(5.2, 21.4))
                // Right hemisphere lobes
                stroke.move(to: p(12, 5))
                stroke.addCurve(to: p(17.598, 6.5), control1: p(12.8, 2.2), control2: p(17.2, 2.5))
                stroke.move(to: p(17.997, 5.125))
                stroke.addCurve(to: p(20.523, 10.895), control1: p(20.8, 5.6), control2: p(21.8, 8.8))
                stroke.move(to: p(18, 18))
                stroke.addCurve(to: p(20, 10.536), control1: p(21.0, 17.6), control2: p(22.2, 13.0))
                stroke.move(to: p(12, 18))
                stroke.addCurve(to: p(19.967, 17.483), control1: p(12.8, 21.8), control2: p(18.8, 21.4))
                // Inner fold
                stroke.move(to: p(9, 13))
                stroke.addQuadCurve(to: p(12, 9), control: p(11.2, 11.8))
                stroke.addQuadCurve(to: p(15, 13), control: p(12.8, 11.8))

            case .hammer:
                stroke.move(to: p(15, 12))
                stroke.addLine(to: p(5.6, 21.4))
                stroke.addQuadCurve(to: p(2.6, 18.4), control: p(3.4, 20.6))
                stroke.addLine(to: p(12, 9))
                stroke.move(to: p(18, 15))
                stroke.addLine(to: p(22, 11))
                stroke.move(to: p(9, 3))
                stroke.addLine(to: p(12.5, 3))
                stroke.addQuadCurve(to: p(16.8, 4.8), control: p(15, 3))
                stroke.addLine(to: p(21.5, 11.5))
                stroke.move(to: p(9, 3))
                stroke.addQuadCurve(to: p(12, 8.5), control: p(12, 5.5))
                stroke.addLine(to: p(12, 10))
                stroke.addLine(to: p(14, 12))

            case .wrench:
                stroke.move(to: p(14.7, 6.3))
                stroke.addLine(to: p(17.7, 9.3))
                stroke.addLine(to: p(20.8, 6.2))
                stroke.addCurve(to: p(12.5, 13.5), control1: p(22.2, 10.5), control2: p(17.5, 15.2))
                stroke.addLine(to: p(5.5, 20.5))
                stroke.addQuadCurve(to: p(2.5, 17.5), control: p(3.2, 19.8))
                stroke.addLine(to: p(9.5, 10.5))
                stroke.addCurve(to: p(16.8, 2.2), control1: p(7.8, 5.5), control2: p(12.5, 0.8))
                stroke.closeSubpath()

            case .terminal:
                stroke.move(to: p(4, 17))
                stroke.addLine(to: p(10, 11))
                stroke.addLine(to: p(4, 5))
                stroke.move(to: p(12, 19))
                stroke.addLine(to: p(20, 19))

            case .eye:
                stroke.move(to: p(2.1, 12))
                stroke.addCurve(to: p(21.9, 12), control1: p(5.5, 5), control2: p(18.5, 5))
                stroke.addCurve(to: p(2.1, 12), control1: p(18.5, 19), control2: p(5.5, 19))
                stroke.addEllipse(in: rect(9, 9, 6, 6))

            case .squarePen:
                stroke.move(to: p(12, 3))
                stroke.addLine(to: p(5, 3))
                stroke.addQuadCurve(to: p(3, 5), control: p(3, 3))
                stroke.addLine(to: p(3, 19))
                stroke.addQuadCurve(to: p(5, 21), control: p(3, 21))
                stroke.addLine(to: p(19, 21))
                stroke.addQuadCurve(to: p(21, 19), control: p(21, 21))
                stroke.addLine(to: p(21, 12))
                stroke.move(to: p(18.4, 2.6))
                stroke.addQuadCurve(to: p(21.4, 5.6), control: p(21.4, 2.6))
                stroke.addLine(to: p(12.4, 14.6))
                stroke.addLine(to: p(8.5, 15.5))
                stroke.addLine(to: p(9.4, 11.6))
                stroke.closeSubpath()

            case .search:
                stroke.addEllipse(in: rect(3, 3, 16, 16))
                stroke.move(to: p(21, 21))
                stroke.addLine(to: p(16.66, 16.66))

            case .globe:
                stroke.addEllipse(in: rect(2, 2, 20, 20))
                stroke.move(to: p(2, 12))
                stroke.addLine(to: p(22, 12))
                stroke.move(to: p(12, 2))
                stroke.addCurve(to: p(12, 22), control1: p(17, 7), control2: p(17, 17))
                stroke.move(to: p(12, 2))
                stroke.addCurve(to: p(12, 22), control1: p(7, 7), control2: p(7, 17))

            case .listTodo:
                stroke.addRoundedRect(in: rect(3, 4, 6, 6), cornerSize: CGSize(width: 1 * s, height: 1 * s))
                stroke.move(to: p(3, 17))
                stroke.addLine(to: p(5, 19))
                stroke.addLine(to: p(9, 15))
                stroke.move(to: p(13, 5)); stroke.addLine(to: p(21, 5))
                stroke.move(to: p(13, 12)); stroke.addLine(to: p(21, 12))
                stroke.move(to: p(13, 19)); stroke.addLine(to: p(21, 19))

            case .bot:
                stroke.move(to: p(12, 8))
                stroke.addLine(to: p(12, 4))
                stroke.addLine(to: p(8, 4))
                stroke.addRoundedRect(in: rect(4, 8, 16, 12), cornerSize: CGSize(width: 2 * s, height: 2 * s))
                stroke.move(to: p(2, 14)); stroke.addLine(to: p(4, 14))
                stroke.move(to: p(20, 14)); stroke.addLine(to: p(22, 14))
                stroke.move(to: p(9, 13)); stroke.addLine(to: p(9, 15))
                stroke.move(to: p(15, 13)); stroke.addLine(to: p(15, 15))

            case .code:
                stroke.move(to: p(18, 16)); stroke.addLine(to: p(22, 12)); stroke.addLine(to: p(18, 8))
                stroke.move(to: p(6, 8)); stroke.addLine(to: p(2, 12)); stroke.addLine(to: p(6, 16))
                stroke.move(to: p(14.5, 4)); stroke.addLine(to: p(9.5, 20))

            case .browser:
                stroke.move(to: p(8.5, 19))
                stroke.addLine(to: p(5.5, 19))
                stroke.addQuadCurve(to: p(3, 16.5), control: p(3, 19))
                stroke.addLine(to: p(3, 5.5))
                stroke.addQuadCurve(to: p(5.5, 3), control: p(3, 3))
                stroke.addLine(to: p(17.5, 3))
                stroke.addQuadCurve(to: p(20, 5.5), control: p(20, 3))
                stroke.addLine(to: p(20, 10))
                fill.addEllipse(in: rect(6.5, 6.3, 1.8, 1.8))
                stroke.move(to: p(11.2, 7.2)); stroke.addLine(to: p(15.5, 7.2))
                fill.move(to: p(12.4, 11.4))
                fill.addLine(to: p(19.9, 14.0))
                fill.addLine(to: p(16.5, 15.6))
                fill.addLine(to: p(15.0, 19.2))
                fill.closeSubpath()

            case .smartphone:
                stroke.addRoundedRect(in: rect(5, 2, 14, 20), cornerSize: CGSize(width: 2 * s, height: 2 * s))
                stroke.move(to: p(12, 18)); stroke.addLine(to: p(12.05, 18))

            case .pullRequest:
                stroke.addEllipse(in: rect(2, 3, 6, 6))
                stroke.move(to: p(5, 9)); stroke.addLine(to: p(5, 21))
                stroke.addEllipse(in: rect(16, 15, 6, 6))
                stroke.move(to: p(15, 9)); stroke.addLine(to: p(12, 6)); stroke.addLine(to: p(15, 3))
                stroke.move(to: p(12, 6)); stroke.addLine(to: p(17, 6))
                stroke.addQuadCurve(to: p(19, 8), control: p(19, 6))
                stroke.addLine(to: p(19, 15))

            case .messageCircle:
                stroke.addEllipse(in: rect(2, 2, 20, 20))

            case .zap:
                stroke.move(to: p(13, 2))
                stroke.addLine(to: p(3, 14))
                stroke.addLine(to: p(12, 14))
                stroke.addLine(to: p(11, 22))
                stroke.addLine(to: p(21, 10))
                stroke.addLine(to: p(12, 10))
                stroke.closeSubpath()

            case .circleAlert:
                stroke.addEllipse(in: rect(2, 2, 20, 20))
                stroke.move(to: p(12, 8)); stroke.addLine(to: p(12, 12))
                stroke.move(to: p(12, 16)); stroke.addLine(to: p(12.05, 16))

            case .x:
                stroke.move(to: p(18, 6)); stroke.addLine(to: p(6, 18))
                stroke.move(to: p(6, 6)); stroke.addLine(to: p(18, 18))

            case .chevronRight:
                stroke.move(to: p(9, 18)); stroke.addLine(to: p(15, 12)); stroke.addLine(to: p(9, 6))

            case .chevronDown:
                stroke.move(to: p(6, 9)); stroke.addLine(to: p(12, 15)); stroke.addLine(to: p(18, 9))
            }

            if !stroke.isEmpty {
                ctx.stroke(stroke, with: .foreground, style: style)
            }
            if !fill.isEmpty {
                ctx.fill(fill, with: .foreground)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 1:1 T3 Code `ActivityShimmerOverlay` / `live-tool-shine` (`TimelineRowParts.tsx:44-63`, `index.css:578-687`):
/// Sweeps a soft 72pt foreground spotlight smoothly across the icon + label on a 2.2s cycle while active.
struct T3LiveShimmerLabel: View {
    let icon: T3LucideIcon
    let text: String
    var iconSize: CGFloat = 15

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let phase = CGFloat((context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2)) / 2.2)
            baseContent(highlighted: false)
                .overlay {
                    GeometryReader { geo in
                        let w = max(60, geo.size.width)
                        let spotW: CGFloat = 72
                        let offsetX = -spotW + phase * (w + spotW * 2)
                        baseContent(highlighted: true)
                            .mask(
                                HStack(spacing: 0) {
                                    LinearGradient(
                                        stops: [
                                            .init(color: .clear, location: 0.0),
                                            .init(color: .black.opacity(0.25), location: 0.18),
                                            .init(color: .black, location: 0.50),
                                            .init(color: .black.opacity(0.25), location: 0.82),
                                            .init(color: .clear, location: 1.0),
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .frame(width: spotW)
                                    Spacer(minLength: 0)
                                }
                                .offset(x: offsetX)
                            )
                    }
                    .allowsHitTesting(false)
                }
        }
    }

    private func baseContent(highlighted: Bool) -> some View {
        HStack(spacing: 7) {
            T3LucideIconView(icon: icon, size: iconSize)
                .foregroundStyle(highlighted ? Color.primary : Color.secondary.opacity(0.72))
                .frame(width: 18, alignment: .center)
            Text(verbatim: text)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(highlighted ? Color.primary : Color.secondary)
                .lineLimit(1)
        }
    }
}

/// 1:1 T3 Code `WorkingTimelineRow` + `ThinkingTimelineRow` (`TimelineWorkGroupRows.tsx:352-384, 443-540`)
/// displayed immediately when the user sends a prompt (before the first work-log item arrives).
struct T3PendingTurnIndicatorView: View {
    let startedAt: Date
    var showThinkingRow: Bool = true
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: `WorkingTimelineRow` (`border-b border-border/60 pb-2 pt-1`, `Working for Xs` / `已工作 xx秒`)
            HStack(spacing: 6) {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                    let formatted = WorkLogGroup.formatLocalizedElapsed(seconds: elapsed, settled: false, locale: locale)
                    Text("Working for \(formatted)")
                        .font(.system(size: 13, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)
            .padding(.bottom, 7)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(WorkbenchTheme.composerBorder(for: colorScheme).opacity(0.7))
                    .frame(height: 1)
            }

            // Row 2: `ThinkingTimelineRow` (`BrainIcon` + shimmering `Thinking` / `思考中`)
            if showThinkingRow {
                T3LiveShimmerLabel(icon: .brain, text: String(appLocalized: "Thinking"))
                    .padding(.vertical, 2)
            }
        }
    }
}

// MARK: - 1:1 T3 Code Timestamps (`TimelineRowParts.tsx`)

enum TimelineTimeFormat {
    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let fullDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    static func shortClock(epochMs: Double?) -> String? {
        guard let epochMs, epochMs > 0 else { return nil }
        let sec = epochMs > 1e11 ? epochMs / 1000.0 : epochMs
        return shortTimeFormatter.string(from: Date(timeIntervalSince1970: sec))
    }

    static func fullTooltip(epochMs: Double?) -> String? {
        guard let epochMs, epochMs > 0 else { return nil }
        let sec = epochMs > 1e11 ? epochMs / 1000.0 : epochMs
        return fullDateTimeFormatter.string(from: Date(timeIntervalSince1970: sec))
    }
}

/// Trailing clock timestamp matching T3 Code `TimelineRowTimestamp` (`11px`, `tabular-nums`, hover tooltip with full date/time).
struct TimelineRowTimestampView: View {
    let epochMs: Double?
    var muted: Bool = true
    /// Off while the timestamp sits in a hidden (`opacity-0`) hover row, so it shows no tooltip.
    var tooltipEnabled: Bool = true

    var body: some View {
        if let short = TimelineTimeFormat.shortClock(epochMs: epochMs) {
            Text(short)
                .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                .foregroundStyle(muted ? .tertiary : .secondary)
                .t3Tooltip(verbatim: TimelineTimeFormat.fullTooltip(epochMs: epochMs) ?? short, enabled: tooltipEnabled)
        }
    }
}

// MARK: - 1:1 T3 Code Timeline History Control (`MessagesTimeline.tsx#TimelineHistoryControl`)

/// Centered hairline-flanked button at the top of the timeline (`── Load earlier turns ──`)
/// replicating T3 Code's `TimelineHistoryControl` 1:1.
struct TimelineHistoryControlView: View {
    let hasMoreHistory: Bool
    let isLoading: Bool
    let errorText: String?
    let onLoadEarlier: () -> Void
    @State private var hovered = false

    var body: some View {
        if hasMoreHistory || errorText != nil {
            VStack(spacing: 6) {
                if hasMoreHistory {
                    Button(action: onLoadEarlier) {
                        HStack(spacing: 12) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.12))
                                .frame(height: 1)

                            HStack(spacing: 6) {
                                if isLoading {
                                    TaoGeometricLoader(size: .mini)
                                }
                                Text(isLoading ? "Loading earlier turns…" : "Load earlier turns")
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(hovered && !isLoading ? .primary : .secondary)
                            }
                            .fixedSize()

                            Rectangle()
                                .fill(Color.primary.opacity(0.12))
                                .frame(height: 1)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 }
                    .t3Tooltip("Load earlier conversation turns")
                    .disabled(isLoading)
                }

                if let errorText, !errorText.isEmpty {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.bottom, 4)
        }
    }
}

// MARK: - 1:1 T3 Code Activity Feed / Work Log (`WorkLog.tsx` + `TimelineWorkGroupRows.tsx` + `TimelineWorkEntryRow.tsx`)

/// Collapsible turn work-log block combining reasoning (`thinking`) and tool activity (`tool`) entries:
/// - When `group.isRunning` is true: renders T3 Code's `WorkingTimelineRow` (`Working for Xs` / `已工作 xx秒` over `border-b`)
///   + live-streaming `LiveWorkEntryTimelineRow` (with `BrainIcon`, live reasoning sentences, and `Thinking` shimmer).
/// - When completed: folds into T3 Code's `TurnFoldTimelineRow` (`Worked for X.Xs` / `已工作 X.X秒` + rotating chevron);
///   clicking toggles the full activity trace of `BrainIcon` thoughts and Lucide tool rows.
struct WorkLogGroupView: View {
    let group: WorkLogGroup
    var fallbackTurnStart: Date? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @State private var userExpanded: Bool? = nil

    private var isExpanded: Bool {
        userExpanded ?? group.isRunning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    userExpanded = !isExpanded
                }
            } label: {
                HStack(spacing: 6) {
                    if !group.isRunning {
                        if group.hasErrors {
                            T3LucideIconView(icon: .circleAlert, size: 14)
                                .foregroundStyle(Color.orange)
                                .frame(width: 16, height: 16)
                        } else {
                            T3LucideIconView(icon: headerLucideIcon, size: 14)
                                .foregroundStyle(.secondary.opacity(0.8))
                                .frame(width: 16, height: 16)
                        }
                    }

                    headerTitle
                        .lineLimit(1)

                    if !stepBadgesSummary.isEmpty {
                        Text("·")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.quaternary)
                        Text(stepBadgesSummary)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    T3LucideIconView(icon: isExpanded ? .chevronDown : .chevronRight, size: 13)
                        .foregroundStyle(.tertiary)

                    Spacer(minLength: 8)

                    TimelineRowTimestampView(epochMs: group.startedAt)
                }
                .padding(.horizontal, 2)
                .padding(.top, 2)
                .padding(.bottom, 7)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(WorkbenchTheme.composerBorder(for: colorScheme).opacity(0.7))
                        .frame(height: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3PointerCursor()
            .t3Tooltip(isExpanded ? "Collapse activity log" : "Expand activity log")

            if isExpanded {
                let lastID = group.items.last?.id
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(group.items) { item in
                        WorkLogEntryRow(
                            item: item,
                            isLatestLiveItem: group.isRunning && item.id == lastID
                        )
                    }
                }
                .padding(.leading, group.isRunning ? 2 : 12)
                .overlay(alignment: .leading) {
                    if !group.isRunning {
                        Rectangle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12))
                            .frame(width: 1.5)
                    }
                }
                .padding(.leading, group.isRunning ? 0 : 6)
                .padding(.top, 1)
            }
        }
        .onChange(of: group.isRunning) { oldRunning, nowRunning in
            // Auto-collapse once a live turn settles unless the user explicitly toggled it open.
            if oldRunning && !nowRunning && userExpanded == nil {
                userExpanded = false
            }
        }
    }

    @ViewBuilder
    private var headerTitle: some View {
        if group.isRunning {
            let startDate: Date = {
                if let ms = group.startedAt, ms > 0 {
                    return Date(timeIntervalSince1970: ms > 1e11 ? ms / 1000.0 : ms)
                }
                return fallbackTurnStart ?? Date()
            }()
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(startDate))
                let formatted = WorkLogGroup.formatLocalizedElapsed(seconds: elapsed, settled: false, locale: locale)
                Text("Working for \(formatted)")
                    .font(.system(size: 13, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else if let duration = group.completedDurationSeconds {
            let formatted = WorkLogGroup.formatLocalizedElapsed(seconds: duration, settled: true, locale: locale)
            Text("Worked for \(formatted)")
                .font(.system(size: 13, weight: .regular).monospacedDigit())
                .foregroundStyle(.secondary)
        } else if group.toolCount == 0 && group.thinkingCount > 0 {
            Text("Thought")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
        } else {
            Text("Worked")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
        }
    }

    private var headerLucideIcon: T3LucideIcon {
        if group.toolCount == 0 && group.thinkingCount > 0 {
            return .brain
        }
        let tools = group.items.filter { $0.role == .tool }
        let icons = Set(tools.map { T3LucideIcon.forTool($0.title) })
        if icons.count == 1, let only = icons.first {
            return only
        }
        return tools.count > 1 ? .hammer : .wrench
    }

    private var stepBadgesSummary: String {
        let tools = group.items.filter { $0.role == .tool }
        if tools.isEmpty {
            return group.thinkingCount > 1 ? String(appLocalized: "\(group.thinkingCount) thoughts") : ""
        }
        if tools.count == 1, let only = tools.first {
            let name = only.title ?? String(appLocalized: "Tool")
            let snippet = only.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return snippet.isEmpty ? name : "\(name): \(snippet.prefix(64))"
        }
        let unique = tools.compactMap(\.title).reduce(into: [String]()) { acc, name in
            if !acc.contains(name) { acc.append(name) }
        }
        let label = unique.prefix(3).joined(separator: ", ")
        return String(appLocalized: "\(tools.count) steps (\(label))")
    }
}

/// One row inside `WorkLogGroupView` (1:1 T3 Code `LiveWorkEntryTimelineRow.tsx` + `TimelineWorkEntryRow.tsx`):
/// - Live streaming `.thinking` (`isLatestLiveItem == true`): shows `BrainIcon` + up to 4 live-evolving lines of
///   streaming reasoning (`liveThoughtPreview`) + shimmering `Thinking / 思考中` row; clicking opens full trace!
/// - Settled `.thinking`: shows `BrainIcon` + `Thought / 已思考` + concise summary + rotating chevron.
/// - `.tool`: shows exact T3 Lucide tool icon (with live shimmer while `running`), checklist/detail drawer, and clock time.
struct WorkLogEntryRow: View {
    let item: TerminalSession.TranscriptItem
    var isLatestLiveItem: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = false

    var body: some View {
        if item.role == .thinking {
            thinkingRow
        } else {
            toolRow
        }
    }

    private var thinkingRow: some View {
        let livePreview = ActivityFeedParser.liveThoughtPreview(item.text)
        let settledPreview = ActivityFeedParser.settledThoughtSummary(item.text)

        return VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { expanded.toggle() }
            } label: {
                if isLatestLiveItem && !expanded {
                    VStack(alignment: .leading, spacing: 5) {
                        if !livePreview.isEmpty {
                            HStack(alignment: .top, spacing: 7) {
                                T3LucideIconView(icon: .brain, size: 15)
                                    .foregroundStyle(.secondary.opacity(0.72))
                                    .frame(width: 18, height: 18)
                                    .padding(.top, 1)
                                Text(verbatim: livePreview)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(2)
                                    .lineLimit(4)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        T3LiveShimmerLabel(icon: .brain, text: String(appLocalized: "Thinking"))
                    }
                    .contentShape(Rectangle())
                } else {
                    HStack(spacing: 7) {
                        T3LucideIconView(icon: .brain, size: 14)
                            .foregroundStyle(.secondary.opacity(0.78))
                            .frame(width: 18)
                        Text(isLatestLiveItem ? "Thinking" : "Thought")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        if !expanded && !settledPreview.isEmpty {
                            Text(verbatim: settledPreview)
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        T3LucideIconView(icon: expanded ? .chevronDown : .chevronRight, size: 11)
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 6)
                        TimelineRowTimestampView(epochMs: item.timestamp)
                    }
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .t3PointerCursor()
            .t3Tooltip(expanded ? "Collapse thought" : "Expand thought")

            if expanded {
                ScrollView {
                    Text(item.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 4)
                }
                .frame(maxHeight: 280)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1.5)
                }
                .padding(.leading, 9)
                .padding(.top, 2)
            }
        }
    }

    private var toolRow: some View {
        let isError = item.status == "error"
        let isRunning = item.status == "running"
        let todoSteps = ActivityFeedParser.extractToolSteps(from: item, isTurnActive: isRunning)
        let hasDetail = !(item.detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let canExpand = hasDetail || todoSteps != nil
        let toolIcon = T3LucideIcon.forTool(todoSteps != nil ? "todo_list" : item.title)
        let displayTitle = todoSteps != nil ? String(appLocalized: "Checklist") : (item.title ?? "tool")
        let displaySummary: String = {
            if let todoSteps {
                let done = todoSteps.filter { $0.status == .completed }.count
                return String(appLocalized: "\(done)/\(todoSteps.count) tasks completed")
            }
            return item.text
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 7) {
                if isRunning {
                    let liveText = displaySummary.isEmpty ? displayTitle : "\(displayTitle)  \(displaySummary)"
                    T3LiveShimmerLabel(icon: toolIcon, text: String(liveText.prefix(96)), iconSize: 14)
                } else {
                    T3LucideIconView(icon: isError ? .circleAlert : toolIcon, size: 14)
                        .foregroundStyle(isError ? Color.red : Color.secondary.opacity(0.78))
                        .frame(width: 18)

                    Text(verbatim: displayTitle)
                        .font(.system(size: 11.5, weight: .semibold, design: todoSteps != nil ? .default : .monospaced))
                        .foregroundStyle(isError ? Color.red : Color.primary.opacity(0.86))

                    if !displaySummary.isEmpty {
                        Text(displaySummary)
                            .font(.system(size: 11.5, design: todoSteps != nil ? .default : .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(expanded ? nil : 1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }

                if canExpand {
                    Button {
                        withAnimation(.easeInOut(duration: 0.13)) { expanded.toggle() }
                    } label: {
                        T3LucideIconView(icon: expanded ? .chevronDown : .chevronRight, size: 11)
                            .foregroundStyle(.tertiary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .t3PointerCursor()
                    .t3Tooltip(expanded ? "Hide tool output" : "Show tool output")
                }

                if isError {
                    T3LucideIconView(icon: .x, size: 11)
                        .foregroundStyle(Color.red.opacity(0.55))
                }

                Spacer(minLength: 6)

                TimelineRowTimestampView(epochMs: item.timestamp)
            }

            if expanded, let todoSteps {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(todoSteps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(step.status == .completed ? "✓" : (step.status == .inProgress ? "◉" : "○"))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(step.status == .completed ? Color.green : (step.status == .inProgress ? Color.accentColor : Color.secondary))
                            Text(step.displayText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(step.status == .completed ? .secondary : .primary)
                                .strikethrough(step.status == .completed, color: .secondary.opacity(0.45))
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 0.75)
                )
                .padding(.leading, 21)
            } else if expanded, let detail = item.detail, !detail.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(isError ? Color.red.opacity(0.9) : Color.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (isError ? Color.red.opacity(0.06) : Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035)),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isError ? Color.red.opacity(0.25) : WorkbenchTheme.composerBorder(for: colorScheme),
                            lineWidth: 0.75
                        )
                )
                .padding(.leading, 21)
            }
        }
    }

    static func symbol(for toolName: String?) -> String {
        let lower = (toolName ?? "").lowercased()
        if lower.contains("read") || lower.contains("view") || lower.contains("cat") { return "doc.text" }
        if lower.contains("edit") || lower.contains("write") || lower.contains("patch") { return "pencil" }
        if lower.contains("bash") || lower.contains("run") || lower.contains("shell") || lower.contains("command") { return "terminal" }
        if lower.contains("search") || lower.contains("grep") || lower.contains("glob") || lower.contains("find") { return "magnifyingglass" }
        if lower.contains("todo") || lower.contains("task") || lower.contains("plan") || lower.contains("step") { return "checklist" }
        if lower.contains("web") || lower.contains("fetch") || lower.contains("url") { return "globe" }
        if lower.contains("agent") || lower.contains("subagent") { return "person.2" }
        return "wrench.and.screwdriver"
    }
}

// MARK: - 1:1 T3 Code Task Progress Panel

/// Collapsible docked Task Progress Card showing live agent checklist steps (`TodoWrite` / `update_plan` / `update_steps`)
/// with completion ratio, linear progress bar, and T3 Code status indicators.
struct TaskProgressPanel: View {
    let steps: [TaskProgressStep]
    var onClose: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = true
    @State private var closeHovered = false

    private var completedCount: Int {
        steps.filter { $0.status == .completed }.count
    }

    private var activeStep: TaskProgressStep? {
        steps.first { $0.status == .inProgress }
    }

    private var progress: Double {
        guard !steps.isEmpty else { return 0 }
        return Double(completedCount) / Double(steps.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: completedCount == steps.count ? "checkmark.circle.fill" : "checklist")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(completedCount == steps.count ? Color.green : Color.accentColor)

                        Text("Tasks")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)

                        Text("\(completedCount)/\(steps.count)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.07), in: Capsule())

                        if !expanded, let active = activeStep {
                            Text(active.displayText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 8)

                        // Compact inline progress bar
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                                Capsule()
                                    .fill(completedCount == steps.count ? Color.green : Color.accentColor)
                                    .frame(width: max(0, geo.size.width * progress))
                                    .animation(.easeInOut(duration: 0.22), value: progress)
                            }
                        }
                        .frame(width: 56, height: 4)

                        Image(systemName: expanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, onClose == nil ? 12 : 4)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .t3Tooltip(expanded ? "Collapse task progress" : "Expand task progress")

                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(closeHovered ? .primary : .secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(closeHovered ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { closeHovered = $0 }
                    .padding(.trailing, 8)
                    .t3Tooltip("Close task progress")
                }
            }

            if expanded {
                Divider().opacity(0.55)
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(steps) { step in
                            HStack(alignment: .top, spacing: 8) {
                                stepStatusIcon(step.status)
                                    .frame(width: 14, height: 15)
                                    .padding(.top, 1)
                                Text(step.displayText)
                                    .font(.system(size: 12, weight: step.status == .inProgress ? .medium : .regular))
                                    .foregroundStyle(stepForeground(step.status))
                                    .strikethrough(step.status == .completed, color: .secondary.opacity(0.5))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 148)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(WorkbenchTheme.composerSurface(for: colorScheme).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func stepStatusIcon(_ status: TaskProgressStep.Status) -> some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.green)
        case .inProgress:
            TaoGeometricLoader(size: .mini)
        case .pending:
            Image(systemName: "circle")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        }
    }

    private func stepForeground(_ status: TaskProgressStep.Status) -> Color {
        switch status {
        case .completed: .secondary
        case .inProgress: .primary
        case .pending: .secondary.opacity(0.85)
        }
    }
}

// MARK: - 1:1 T3 Code Proposed Plan Card (`ProposedPlanCard.tsx`)

/// Collapsible plan card with `Plan` badge, extracted title, rendered markdown preview with fade mask,
/// copy button, and expand/collapse toggle matching T3 Code `ProposedPlanCard.tsx`.
struct ProposedPlanCardView: View {
    let plan: ProposedPlan
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = false
    @State private var copied = false

    private var isLongPlan: Bool {
        plan.markdown.components(separatedBy: .newlines).count > 10 || plan.markdown.count > 650
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Plan")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())

                Text(plan.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                TimelineRowTimestampView(epochMs: plan.timestamp)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plan.markdown, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(copied ? .green : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .t3Tooltip("Copy plan Markdown")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.6)

            ZStack(alignment: .bottom) {
                SelectableMessageTextView(
                    entryID: "plan-\(plan.id)",
                    blockIndex: 0,
                    rawText: plan.markdown,
                    isCode: false,
                    unifiedRichMarkdown: true,
                    activeHighlight: nil,
                    onSelectionChanged: onSelectionChanged
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: (!expanded && isLongPlan) ? 200 : nil, alignment: .topLeading)
                .clipped()

                if !expanded && isLongPlan {
                    LinearGradient(
                        colors: [
                            WorkbenchTheme.composerSurface(for: colorScheme).opacity(0),
                            WorkbenchTheme.composerSurface(for: colorScheme).opacity(0.95)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 52)
                    .allowsHitTesting(false)
                }
            }

            if isLongPlan {
                Divider().opacity(0.5)
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Collapse plan" : "Expand full plan")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .t3Tooltip(expanded ? "Collapse plan" : "Expand full plan")
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(WorkbenchTheme.composerSurface(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
        )
    }
}

// MARK: - 1:1 T3 Code "Edit from here?" Confirmation Modal (`ChatOverlayHosts.tsx` `RevertConfirmHost`)

struct PendingRewindRequest: Identifiable, Equatable {
    let id = UUID()
    let entryID: String
    let reverseUserIndex: Int
    let messageText: String
    /// True until the host answered whether this turn has a file checkpoint.
    var checkingCapability: Bool = true
    /// T3 `fileRestore !== null`: "Revert files too" is enabled only when the turn's files can be restored.
    var canRevertFiles: Bool = false
}

/// 1:1 port of T3 Code's `RevertConfirmHost` `AlertDialog`:
/// title "Edit from here?", the rewind description, and the footer
/// `Cancel` (outline) · `Revert files too` (destructive-outline, disabled without a file checkpoint) ·
/// `Revert and keep changes` (primary). Esc cancels; clicking the backdrop does nothing (Base UI alert dialog).
struct EditFromHereModal: View {
    let request: PendingRewindRequest
    let onCancel: () -> Void
    let onConfirm: (_ restoreFiles: Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false

    var body: some View {
        ZStack {
            // `dialog-backdrop`: dims the window; an alert dialog is not dismissed by outside clicks.
            Color.black.opacity(colorScheme == .dark ? 0.5 : 0.32)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {}

            VStack(alignment: .leading, spacing: 0) {
                // AlertDialogHeader: `flex flex-col gap-2 p-6 text-left`
                VStack(alignment: .leading, spacing: 8) {
                    Text("Edit from here?")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Rewind chat to before this message. Your prompt and attachments return to the composer. “Revert files too” also undoes your own edits.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)

                // AlertDialogFooter: `flex justify-end gap-2 px-6 py-4 border-t bg-muted/72`
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel", action: onCancel)
                        .buttonStyle(T3DialogButtonStyle(kind: .outline))
                        .keyboardShortcut(.cancelAction)

                    Button {
                        onConfirm(true)
                    } label: {
                        HStack(spacing: 5) {
                            if request.checkingCapability {
                                TaoGeometricLoader(size: .mini)
                            }
                            Text("Revert files too")
                        }
                    }
                    .buttonStyle(T3DialogButtonStyle(kind: .destructiveOutline))
                    .disabled(!request.canRevertFiles)

                    Button {
                        onConfirm(false)
                    } label: {
                        Text("Revert and keep changes")
                    }
                    .buttonStyle(T3DialogButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.03))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(WorkbenchTheme.composerBorder(for: colorScheme))
                        .frame(height: 1)
                }
            }
            .frame(maxWidth: 512)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(WorkbenchTheme.popoverSurface(for: colorScheme))
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
            )
            .padding(16)
            // `data-starting-style:scale-98 data-starting-style:opacity-0 duration-200`
            .scaleEffect(appeared ? 1 : 0.98)
            .opacity(appeared ? 1 : 0)
        }
        .onAppear {
            T3TooltipController.shared.pushModalShield()
            // Like the web dialog taking focus: Return answers the dialog, not the composer underneath.
            NSApp.keyWindow?.makeFirstResponder(nil)
            withAnimation(.easeInOut(duration: 0.2)) { appeared = true }
        }
        .onDisappear {
            T3TooltipController.shared.popModalShield()
        }
    }
}

/// T3 Code `Button` variants used by dialog footers (`outline`, `destructive-outline`, default/primary).
struct T3DialogButtonStyle: ButtonStyle {
    enum Kind { case outline, destructiveOutline, primary }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        T3DialogButtonBody(configuration: configuration, kind: kind)
    }

    private struct T3DialogButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(border, lineWidth: kind == .primary ? 0 : 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { inside in
                    hovered = inside && isEnabled
                    if inside && isEnabled {
                        NSCursor.pointingHand.set()
                    }
                }
                .t3PointerCursor(enabled: isEnabled)
        }

        private var pressedOrHovered: Bool { configuration.isPressed || hovered }

        private var foreground: Color {
            switch kind {
            case .outline: return .primary
            case .destructiveOutline: return Color.red
            case .primary: return Color.white
            }
        }

        private var fill: Color {
            switch kind {
            case .outline:
                return Color.primary.opacity(pressedOrHovered ? 0.07 : (colorScheme == .dark ? 0.03 : 0.0))
            case .destructiveOutline:
                return Color.red.opacity(pressedOrHovered ? 0.1 : 0.0)
            case .primary:
                return Color.accentColor.opacity(configuration.isPressed ? 0.8 : (hovered ? 0.9 : 1.0))
            }
        }

        private var border: Color {
            switch kind {
            case .outline: return WorkbenchTheme.composerBorder(for: colorScheme)
            case .destructiveOutline: return Color.red.opacity(0.35)
            case .primary: return .clear
            }
        }
    }
}
