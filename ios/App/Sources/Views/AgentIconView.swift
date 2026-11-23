import SwiftUI

/// Which AI agent (if any) runs in a terminal session, used to show the right icon (never an emoji).
enum AgentKind: Equatable, Sendable {
    case claude
    case codex
    case antigravity
    case terminal

    /// Infers the agent from the host's `agent` tag, falling back to OSC title prefixes when untagged.
    static func from(agent: String?, title: String? = nil) -> AgentKind {
        if let raw = agent?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            if raw.hasPrefix("claude") { return .claude }
            if raw.hasPrefix("codex") || raw.hasPrefix("openai") { return .codex }
            if raw.hasPrefix("antigravity") || raw == "agy" { return .antigravity }
        }
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("✳") || trimmed.hasPrefix("✻") || trimmed.hasPrefix("✴") { return .claude }
            let lower = trimmed.lowercased()
            if lower == "claude" || lower.hasPrefix("claude ") || lower.hasPrefix("claude-") { return .claude }
            if lower == "codex" || lower.hasPrefix("codex ") { return .codex }
            if lower == "antigravity" || lower.hasPrefix("antigravity ") || lower == "agy" { return .antigravity }
        }
        return .terminal
    }

    /// Strips leading dingbats/emoji that Claude Code sets in OSC titles so iOS never draws a color emoji next to the pixel mascot.
    static func cleanTitle(_ title: String, kind: AgentKind) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .claude else { return trimmed }
        let scalarsToStrip: Set<UnicodeScalar> = [
            "\u{2733}", "\u{273B}", "\u{2734}", "\u{1F916}", "\u{FE0F}", "\u{FE0E}",
            "\u{2802}", "\u{2810}", "\u{2808}", "\u{2820}", "\u{2804}", "\u{2801}",
            "\u{2809}", "\u{280B}", "\u{2819}", "\u{2839}", "\u{2838}", "\u{283C}",
            "\u{2834}", "\u{2826}", "\u{2827}", "\u{2807}", "\u{280F}"
        ]
        var scalars = trimmed.unicodeScalars
        var stripped = false
        while let first = scalars.first, scalarsToStrip.contains(first) {
            scalars.removeFirst()
            stripped = true
        }
        guard stripped else { return trimmed }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? trimmed : cleaned
    }
}

/// Crisp icon for a session: official pixel-art Claude mascot, geometric Codex knot, Antigravity mark, or `>_` terminal badge.
struct AgentIconView: View {
    let kind: AgentKind
    var size: CGFloat = 16

    var body: some View {
        Group {
            switch kind {
            case .claude:
                ClaudePixelMascot()
            case .codex:
                CodexKnotBadge()
            case .antigravity:
                AntigravityLogoView()
            case .terminal:
                TerminalBadge()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Official Antigravity vector silhouette (from viewBox 0 0 180 180) with its 4-color gradient mesh.
struct AntigravityLogoShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 180
        let sy = rect.height / 180
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var p = Path()
        p.move(to: pt(144.248, 149.062))
        p.addCurve(to: pt(152.685, 140.625), control1: pt(151.748, 154.688), control2: pt(162.998, 150.938))
        p.addCurve(to: pt(89.8727, 28.125), control1: pt(121.748, 110.625), control2: pt(128.31, 28.125))
        p.addCurve(to: pt(27.0602, 140.625), control1: pt(51.4352, 28.125), control2: pt(57.9977, 110.625))
        p.addCurve(to: pt(35.4977, 149.062), control1: pt(15.8102, 151.875), control2: pt(27.9977, 154.688))
        p.addCurve(to: pt(89.8727, 94.6875), control1: pt(64.5602, 129.375), control2: pt(62.6852, 94.6875))
        p.addCurve(to: pt(144.248, 149.062), control1: pt(117.06, 94.6875), control2: pt(115.185, 129.375))
        p.closeSubpath()
        return p
    }
}

struct AntigravityLogoView: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                Color(red: 49 / 255, green: 134 / 255, blue: 255 / 255)
                // Green left glow (#00B95C)
                Circle()
                    .fill(Color(red: 0, green: 185 / 255, blue: 92 / 255))
                    .frame(width: s * 0.72, height: s * 0.72)
                    .offset(x: -s * 0.36, y: -s * 0.08)
                    .blur(radius: s * 0.18)
                // Yellow top glow (#FFE432 / #FBBC04)
                Circle()
                    .fill(Color(red: 255 / 255, green: 224 / 255, blue: 50 / 255))
                    .frame(width: s * 0.62, height: s * 0.62)
                    .offset(x: -s * 0.14, y: -s * 0.34)
                    .blur(radius: s * 0.16)
                // Red top-right glow (#FC413D)
                Circle()
                    .fill(Color(red: 252 / 255, green: 65 / 255, blue: 61 / 255))
                    .frame(width: s * 0.72, height: s * 0.72)
                    .offset(x: s * 0.32, y: -s * 0.22)
                    .blur(radius: s * 0.18)
                // Blue bottom-right lift (#3186FF / #749BFF)
                Circle()
                    .fill(Color(red: 49 / 255, green: 134 / 255, blue: 255 / 255))
                    .frame(width: s * 0.75, height: s * 0.75)
                    .offset(x: s * 0.12, y: s * 0.36)
                    .blur(radius: s * 0.18)
            }
            .frame(width: s, height: s)
            .clipShape(AntigravityLogoShape())
        }
    }
}

/// Official Claude Code pixel-art mascot rendered on its exact 16x10 pixel grid in terracotta (#D97757).
struct ClaudePixelMascot: View {
    static let terracotta = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)

    private static let rects: [(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat)] = [
        (2, 0, 12, 2),
        (2, 2, 2, 2), (5, 2, 6, 2), (12, 2, 2, 2),
        (0, 4, 16, 2),
        (2, 6, 12, 2),
        (3, 8, 1, 2), (5, 8, 1, 2), (10, 8, 1, 2), (12, 8, 1, 2),
    ]

    var body: some View {
        Canvas { ctx, size in
            let cell = min(size.width / 16, size.height / 10)
            let dx = (size.width - cell * 16) / 2
            let dy = (size.height - cell * 10) / 2
            for r in Self.rects {
                let rect = CGRect(x: dx + r.x * cell, y: dy + r.y * cell, width: r.w * cell, height: r.h * cell)
                ctx.fill(Path(rect), with: .color(Self.terracotta))
            }
        }
    }
}

/// Crisp monochrome Codex geometric 6-loop knot inside a rounded white badge.
struct CodexKnotBadge: View {
    private var theme: TerminalTheme { TerminalSettings.shared.activeTheme }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: theme.isLight ? 0.75 : 0))
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) * 0.25
                let strokeWidth = max(1.1, min(size.width, size.height) * 0.085)
                let style = StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
                for i in 0..<6 {
                    let angle = CGFloat(i) * (.pi / 3)
                    let center = CGPoint(x: c.x + cos(angle) * radius * 0.62, y: c.y + sin(angle) * radius * 0.62)
                    var arc = Path()
                    arc.addArc(center: center, radius: radius * 0.72,
                               startAngle: .radians(angle - .pi * 0.68),
                               endAngle: .radians(angle + .pi * 0.62), clockwise: false)
                    ctx.stroke(arc, with: .color(.black), style: style)
                }
            }
            .padding(1.5)
        }
    }
}

/// Compact rounded badge with `>_` for plain shell terminals, adapting to the active light/dark theme.
struct TerminalBadge: View {
    private var theme: TerminalTheme { TerminalSettings.shared.activeTheme }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(theme.swiftUIForeground.opacity(0.14))
            Image(systemName: "apple.terminal")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
        }
    }
}
