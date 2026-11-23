import SwiftUI

/// Which AI agent (if any) runs in a terminal session, used to show the right icon (never an emoji).
enum AgentKind: Equatable, Sendable {
    case claude
    case codex
    case terminal

    /// Infers the agent from the host's `agent` tag, falling back to Claude Code's OSC title prefix when untagged.
    static func from(agent: String?, title: String? = nil) -> AgentKind {
        if let raw = agent?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            if raw.hasPrefix("claude") { return .claude }
            if raw.hasPrefix("codex") || raw.hasPrefix("openai") { return .codex }
        }
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("✳") || trimmed.hasPrefix("✻") || trimmed.hasPrefix("✴") { return .claude }
            let lower = trimmed.lowercased()
            if lower == "claude" || lower.hasPrefix("claude ") || lower.hasPrefix("claude-") { return .claude }
            if lower == "codex" || lower.hasPrefix("codex ") { return .codex }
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

/// Crisp icon for a session: official pixel-art Claude mascot, geometric Codex knot, or `>_` terminal badge.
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
            case .terminal:
                TerminalBadge()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Official Claude Code pixel-art mascot rendered on its exact 16x10 pixel grid in terracotta (#D97757).
struct ClaudePixelMascot: View {
    static let terracotta = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)

    // Exact 16x10 pixel rectangles: head, eye row (3 segments), arms+body, lower body, 4 legs.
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

/// Crisp monochrome Codex geometric 6-loop knot inside a rounded white badge for dark surfaces.
struct CodexKnotBadge: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.white)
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

/// Compact dark rounded badge with `>_` for plain shell terminals.
struct TerminalBadge: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.white.opacity(0.14))
            Image(systemName: "apple.terminal")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
        }
    }
}
