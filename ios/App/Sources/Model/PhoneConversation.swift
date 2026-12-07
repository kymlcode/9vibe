import Foundation
import VibeConversation
import VibeTransport

// What the phone adds to the conversation it shares with the Mac app (ios/VibeConversation).

extension HostSession: ConversationHost {
    var computerID: UUID { profile.id }
    var computerName: String { profile.name }
    var isConnected: Bool { phase == .connected }
    func inferredAgent(for terminalID: String) -> String? { AgentKind.from(agent: nil, title: summary(for: terminalID)?.name).engineId }
}

extension ConversationModel {
    /// The agent as the phone's icons and menus know it.
    var agentKind: AgentKind { AgentKind.from(agent: activeEngineOverride ?? summary?.agent ?? status?.tool, title: summary?.name) }

    nonisolated static func prettyModelName(_ id: String) -> String {
        let stripped = id.components(separatedBy: "/").last ?? id
        return stripped
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { part -> String in
                let lower = part.lowercased()
                if lower == "gpt" { return "GPT" }
                if lower == "o1" || lower == "o3" || lower == "o4" { return lower }
                return part.prefix(1).uppercased() + part.dropFirst()
            }
            .joined(separator: " ")
    }
}

/// Triggers the highlight pulse of a quoted passage when its chip in the composer is tapped.
struct IOSCitationHighlight: Equatable, Sendable {
    let nonce: UUID
    let entryID: String
    let quotedText: String

    init(citation: ChatCitation) {
        self.nonce = UUID()
        self.entryID = citation.entryID
        self.quotedText = citation.quotedText
    }
}

/// Completed `@file` or `#skill` inline token inside the draft text.
struct IOSInlineMention: Equatable, Identifiable, Sendable {
    enum Kind: String, Equatable, Sendable { case file, skill }
    let kind: Kind
    let value: String
    let range: NSRange
    var id: String { "\(kind.rawValue):\(range.location):\(value)" }

    static func extract(from text: String) -> [IOSInlineMention] {
        let ns = text as NSString
        let len = ns.length
        guard len >= 2 else { return [] }
        var out: [IOSInlineMention] = []
        var i = 0
        while i < len {
            let ch = ns.character(at: i)
            let isAtStart = (i == 0) || isBoundary(ns.character(at: i - 1))
            if isAtStart && (ch == 0x40 || ch == 0x23) {
                let kind: Kind = (ch == 0x40) ? .file : .skill
                var end = i + 1
                while end < len && !isWhitespace(ns.character(at: end)) { end += 1 }
                let tokenLen = end - i
                if tokenLen >= 2 {
                    let raw = ns.substring(with: NSRange(location: i + 1, length: tokenLen - 1))
                    let trimmed = trimTrailingPunctuation(raw)
                    if !trimmed.isEmpty {
                        out.append(IOSInlineMention(
                            kind: kind,
                            value: trimmed,
                            range: NSRange(location: i, length: 1 + (trimmed as NSString).length)
                        ))
                    }
                }
                i = end
            } else {
                i += 1
            }
        }
        return out
    }

    private static func isWhitespace(_ u: unichar) -> Bool {
        u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0x3000
    }

    private static func isBoundary(_ u: unichar) -> Bool {
        isWhitespace(u) || u == 0x28 || u == 0x5B || u == 0x2C || u == 0x3A || u == 0xFF0C || u == 0x3002
    }

    private static func trimTrailingPunctuation(_ s: String) -> String {
        var result = s
        let trailing: Set<Character> = [",", ";", ":", ")", "]", "}", "，", "。", "；", "：", "）", "】"]
        while let last = result.last, trailing.contains(last) { result.removeLast() }
        return result
    }
}

/// CLI slash command catalog matching Desktop Workbench `ComposerSlashCommand`.
struct IOSSlashCommand: Identifiable, Equatable, Sendable {
    let id: String
    let command: String
    let description: String

    static func catalog(for agent: AgentKind) -> [IOSSlashCommand] {
        switch agent {
        case .claude:
            return [
                .init(id: "model", command: "/model", description: String(appLocalized: "Switch active model")),
                .init(id: "compact", command: "/compact", description: String(appLocalized: "Compact conversation context")),
                .init(id: "clear", command: "/clear", description: String(appLocalized: "Clear conversation history")),
                .init(id: "plan", command: "/plan", description: String(appLocalized: "Switch to plan mode")),
                .init(id: "review", command: "/review", description: String(appLocalized: "Review recent code changes")),
                .init(id: "cost", command: "/cost", description: String(appLocalized: "Show session token usage & cost")),
                .init(id: "status", command: "/status", description: String(appLocalized: "Show CLI session status")),
                .init(id: "doctor", command: "/doctor", description: String(appLocalized: "Check CLI installation & health")),
            ]
        case .codex:
            return [
                .init(id: "model", command: "/model", description: String(appLocalized: "Switch Codex model & reasoning effort")),
                .init(id: "compact", command: "/compact", description: String(appLocalized: "Compact conversation context")),
                .init(id: "clear", command: "/clear", description: String(appLocalized: "Start a fresh conversation")),
                .init(id: "review", command: "/review", description: String(appLocalized: "Review working tree diff")),
                .init(id: "plan", command: "/plan", description: String(appLocalized: "Toggle planning mode")),
                .init(id: "status", command: "/status", description: String(appLocalized: "Show active session status")),
                .init(id: "doctor", command: "/doctor", description: String(appLocalized: "Check Codex environment")),
            ]
        case .antigravity:
            return [
                .init(id: "model", command: "/model", description: String(appLocalized: "Switch Antigravity model")),
                .init(id: "plan", command: "/plan", description: String(appLocalized: "Plan changes before executing")),
                .init(id: "compact", command: "/compact", description: String(appLocalized: "Compact conversation context")),
                .init(id: "clear", command: "/clear", description: String(appLocalized: "Start a fresh conversation")),
                .init(id: "status", command: "/status", description: String(appLocalized: "Show active session status")),
                .init(id: "doctor", command: "/doctor", description: String(appLocalized: "Check Antigravity CLI health")),
            ]
        case .opencode, .omp, .pi, .devin, .hermes, .cursor, .grok, .gemini, .kimi:
            return [
                .init(id: "model", command: "/model", description: String(appLocalized: "Switch active model")),
                .init(id: "compact", command: "/compact", description: String(appLocalized: "Compact conversation context")),
                .init(id: "clear", command: "/clear", description: String(appLocalized: "Start a fresh conversation")),
                .init(id: "status", command: "/status", description: String(appLocalized: "Show active session status")),
            ]
        case .terminal:
            return [
                .init(id: "clear", command: "/clear", description: String(appLocalized: "Clear conversation output")),
                .init(id: "status", command: "/status", description: String(appLocalized: "Show session status")),
            ]
        }
    }
}

/// A `SKILL.md` on the computer, found through `RemoteFiles`.
struct IOSRemoteSkill: Identifiable, Equatable, Hashable, Sendable {
    enum Source: String, Sendable {
        case project
        case personal

        var label: String {
            switch self {
            case .project: String(appLocalized: "Project")
            case .personal: String(appLocalized: "Personal")
            }
        }
    }

    let id: String
    let name: String
    let description: String
    let source: Source
    let path: String

    /// Looks through the skill folders of the project and of the person.
    @MainActor
    static func scanRemote(files: RemoteFiles, workspaceRoot: String?) async -> [IOSRemoteSkill] {
        var roots: [(path: String, source: Source)] = []
        if let root = workspaceRoot, !root.isEmpty {
            let norm = (root as NSString).standardizingPath
            roots.append(((norm as NSString).appendingPathComponent(".agents/skills"), .project))
            roots.append(((norm as NSString).appendingPathComponent(".claude/skills"), .project))
        }
        if let homeListing = try? await files.list(nil, showHidden: false) {
            let home = (homeListing.path as NSString).standardizingPath
            roots.append(((home as NSString).appendingPathComponent(".claude/skills"), .personal))
            roots.append(((home as NSString).appendingPathComponent(".agents/skills"), .personal))
            roots.append(((home as NSString).appendingPathComponent(".codex/skills"), .personal))
        }

        var seenNames = Set<String>()
        var results: [IOSRemoteSkill] = []

        for root in roots {
            guard let listing = try? await files.list(root.path, showHidden: false) else { continue }
            let folders = listing.entries.filter { $0.kind == .folder && !$0.name.hasPrefix(".") }.prefix(60)
            for folder in folders {
                let skillPath = (folder.path as NSString).appendingPathComponent("SKILL.md")
                guard let textFile = try? await files.readText(skillPath) else { continue }
                let meta = SkillFrontmatter.parse(textFile.content, fallbackName: folder.name)
                let key = meta.name.lowercased()
                guard seenNames.insert(key).inserted else { continue }
                results.append(IOSRemoteSkill(
                    id: "\(root.source.rawValue):\(meta.name)",
                    name: meta.name,
                    description: meta.description,
                    source: root.source,
                    path: skillPath
                ))
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
