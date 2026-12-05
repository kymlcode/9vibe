import Foundation

/// The agent CLIs the workbench can start inside a terminal, and how their approval prompts are answered.
public struct AgentKind: Hashable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    /// What is typed into a fresh shell to start it; nil for a plain shell.
    public let command: String?

    public init(id: String, displayName: String, command: String?) {
        self.id = id
        self.displayName = displayName
        self.command = command
    }

    public static let shell = AgentKind(id: "shell", displayName: "Shell", command: nil)
    public static let claude = AgentKind(id: "claude", displayName: "Claude Code", command: "claude")
    public static let codex = AgentKind(id: "codex", displayName: "Codex", command: "codex")
    public static let antigravity = AgentKind(id: "antigravity", displayName: "Antigravity", command: "agy")
    public static let gemini = AgentKind(id: "gemini", displayName: "Gemini CLI", command: "gemini")
    public static let opencode = AgentKind(id: "opencode", displayName: "OpenCode", command: "opencode")
    public static let cursor = AgentKind(id: "cursor", displayName: "Cursor Agent", command: "cursor-agent")
    public static let kimi = AgentKind(id: "kimi", displayName: "Kimi Code", command: "kimi")
    public static let grok = AgentKind(id: "grok", displayName: "Grok CLI", command: "grok")
    public static let omp = AgentKind(id: "omp", displayName: "OMP", command: "omp")
    public static let pi = AgentKind(id: "pi", displayName: "Pi", command: "pi")
    public static let devin = AgentKind(id: "devin", displayName: "Devin", command: "devin")
    public static let hermes = AgentKind(id: "hermes", displayName: "Hermes", command: "hermes")

    public static let all: [AgentKind] = [.claude, .codex, .antigravity, .gemini, .opencode, .cursor, .kimi, .grok, .omp, .pi, .devin, .hermes, .shell]

    /// Maps what the host reports (`agent` on a session, `tool` on a status, or `foregroundProcess`) to a known agent.
    public static func resolve(_ raw: String?) -> AgentKind? {
        guard let trimmed = raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let base = (trimmed as NSString).lastPathComponent
        var normalized = base.hasSuffix("-ui") ? String(base.dropLast(3)) : base
        if normalized.hasSuffix(".exe") { normalized = String(normalized.dropLast(4)) }
        switch normalized {
        case "claude", "claude-code", "claudecode": return .claude
        case "codex": return .codex
        case "antigravity", "agy": return .antigravity
        case "gemini", "gemini-cli": return .gemini
        case "opencode": return .opencode
        case "cursor", "cursor-agent": return .cursor
        case "kimi", "kimi-code": return .kimi
        case "grok": return .grok
        case "omp": return .omp
        case "pi": return .pi
        case "devin": return .devin
        case "hermes": return .hermes
        case "shell", "zsh", "bash", "sh", "fish", "login": return .shell
        default: return all.first { $0.id == normalized }
        }
    }

    /// Resolves all unique non-shell AI providers that ACTUALLY sent conversation turns in a session,
    /// falling back to the current active agent or foreground process ONLY when no conversed history exists yet.
    public static func resolveAll(
        agentsUsed: [String]?,
        agent: String? = nil,
        foregroundProcess: String? = nil
    ) -> [AgentKind] {
        var out: [AgentKind] = []
        var seen = Set<String>()
        func append(_ raw: String?) {
            guard let kind = resolve(raw), kind != .shell else { return }
            if seen.insert(kind.id).inserted {
                out.append(kind)
            }
        }
        if let agentsUsed {
            for raw in agentsUsed { append(raw) }
        }
        // Only fall back to the active/foreground agent when no provider has conversed yet;
        // merely switching to another provider without sending a message must NOT stack its logo!
        if out.isEmpty {
            append(agent)
            if out.isEmpty {
                append(foregroundProcess)
            }
        }
        return out
    }

    /// Strips leading dingbats/braille spinners that Claude Code puts in OSC titles, matching the iOS app.
    public static func cleanTitle(_ title: String, agent: AgentKind?) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard agent == .claude else { return trimmed }
        let scalarsToStrip: Set<UnicodeScalar> = [
            "\u{2733}", "\u{273B}", "\u{2734}", "\u{1F916}", "\u{FE0F}", "\u{FE0E}",
            "\u{2802}", "\u{2810}", "\u{2808}", "\u{2820}", "\u{2804}", "\u{2801}",
            "\u{2809}", "\u{280B}", "\u{2819}", "\u{2839}", "\u{2838}", "\u{283C}",
            "\u{2834}", "\u{2826}", "\u{2827}", "\u{2807}", "\u{280F}",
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

    /// A selectable model option for the T3-style composer model picker.
    public struct ModelOption: Hashable, Identifiable, Sendable {
        public let id: String
        public let displayName: String
        public let badge: String?
        /// Command typed into the running TUI to switch to this model (e.g. `/model claude-opus-4-6`).
        public let switchCommand: String

        public init(id: String, displayName: String, badge: String? = nil, switchCommand: String) {
            self.id = id
            self.displayName = displayName
            self.badge = badge
            self.switchCommand = switchCommand
        }
    }

    /// Reasoning / thinking effort level shown in the T3-style composer bar.
    public enum ReasoningEffort: String, CaseIterable, Identifiable, Sendable {
        case low
        case medium
        case high
        case xhigh
        case max

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .low: "Low"
            case .medium: "Medium"
            case .high: "High"
            case .xhigh: "XHigh"
            case .max: "Max"
            }
        }
    }

    /// Curated models per agent CLI (modeled on T3 Code's model picker).
    public var models: [ModelOption] {
        switch id {
        case "claude":
            return [
                ModelOption(id: "claude-opus-5-5", displayName: "Claude Opus 5.5", badge: "Flagship", switchCommand: "/model claude-opus-5-5"),
                ModelOption(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5", badge: "Balanced", switchCommand: "/model claude-sonnet-5-5"),
                ModelOption(id: "claude-fable-5-2", displayName: "Claude Fable 5.2", badge: "Reasoning", switchCommand: "/model claude-fable-5-2"),
                ModelOption(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5", badge: "Fast", switchCommand: "/model claude-haiku-5-5"),
                ModelOption(id: "default", displayName: "Default", badge: nil, switchCommand: "/model default"),
            ]
        case "codex":
            return [
                ModelOption(id: "gpt-5.4", displayName: "GPT-5.4", badge: "Flagship", switchCommand: "/model gpt-5.4"),
                ModelOption(id: "gpt-5.3-codex", displayName: "GPT-5.3 Codex", badge: "Coding", switchCommand: "/model gpt-5.3-codex"),
                ModelOption(id: "gpt-5.4-mini", displayName: "GPT-5.4 Mini", badge: "Fast", switchCommand: "/model gpt-5.4-mini"),
                ModelOption(id: "o3", displayName: "o3", badge: "Reasoning", switchCommand: "/model o3"),
            ]
        case "antigravity":
            return [
                ModelOption(id: "claude-opus-4-6", displayName: "Claude Opus 4.6", badge: "Flagship", switchCommand: "/model claude-opus-4-6"),
                ModelOption(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", badge: "Google", switchCommand: "/model gemini-2.5-pro"),
                ModelOption(id: "claude-sonnet-4-6", displayName: "Claude Sonnet 4.6", badge: "Balanced", switchCommand: "/model claude-sonnet-4-6"),
                ModelOption(id: "gpt-5.4", displayName: "GPT-5.4", badge: "OpenAI", switchCommand: "/model gpt-5.4"),
            ]
        case "gemini":
            return [
                ModelOption(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", badge: "Flagship", switchCommand: "/model gemini-2.5-pro"),
                ModelOption(id: "gemini-2.5-flash", displayName: "Gemini 2.5 Flash", badge: "Fast", switchCommand: "/model gemini-2.5-flash"),
            ]
        case "cursor":
            return [
                ModelOption(id: "claude-4.6-opus", displayName: "Claude Opus 4.6", badge: "Flagship", switchCommand: "/model claude-4.6-opus"),
                ModelOption(id: "claude-4.6-sonnet", displayName: "Claude Sonnet 4.6", badge: "Balanced", switchCommand: "/model claude-4.6-sonnet"),
                ModelOption(id: "gpt-5.4", displayName: "GPT-5.4", badge: "OpenAI", switchCommand: "/model gpt-5.4"),
                ModelOption(id: "auto", displayName: "Auto", badge: nil, switchCommand: "/model auto"),
            ]
        case "opencode":
            return [
                ModelOption(id: "claude-opus-4-6", displayName: "Claude Opus 4.6", badge: nil, switchCommand: "/models"),
                ModelOption(id: "gpt-5.4", displayName: "GPT-5.4", badge: nil, switchCommand: "/models"),
                ModelOption(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", badge: nil, switchCommand: "/models"),
            ]
        case "kimi":
            return [
                ModelOption(id: "kimi-k2", displayName: "Kimi K2", badge: "Flagship", switchCommand: "/model kimi-k2"),
                ModelOption(id: "kimi-k2-thinking", displayName: "Kimi K2 Thinking", badge: "Reasoning", switchCommand: "/model kimi-k2-thinking"),
            ]
        case "grok":
            return [
                ModelOption(id: "grok-4", displayName: "Grok 4", badge: "Flagship", switchCommand: "/model grok-4"),
                ModelOption(id: "grok-3-mini", displayName: "Grok 3 Mini", badge: "Fast", switchCommand: "/model grok-3-mini"),
            ]
        default:
            return []
        }
    }
}

/// Answering an agent's permission prompt (the TUI shows a numbered menu) with the keystroke that menu expects.
public enum ApprovalDecision: String, CaseIterable, Sendable {
    case allowOnce
    case allowAlways
    case deny
}

public enum ApprovalKeys {
    /// The bytes to type for a decision, or nil when this agent has no such option (the UI hides that button).
    public static func keys(for decision: ApprovalDecision, agent: AgentKind?) -> String? {
        switch decision {
        case .deny:
            return "\u{1b}"                                   // Esc cancels every agent's permission menu
        case .allowOnce:
            switch agent?.id {
            case "codex": return "y"
            case "claude", "antigravity", "gemini", "kimi": return "1"
            default: return "\r"                              // the highlighted (first) option
            }
        case .allowAlways:
            switch agent?.id {
            case "codex": return "a"
            case "claude", "antigravity", "gemini", "kimi": return "2"
            default: return nil
            }
        }
    }

    /// Interrupting a running turn: agents stop on Esc, a plain shell needs Ctrl-C.
    public static func interrupt(agent: AgentKind?) -> String {
        guard let agent, agent != .shell else { return "\u{03}" }
        return "\u{1b}"
    }
}
