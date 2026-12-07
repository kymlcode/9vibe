import Foundation
import VibeConversation
import VibeTransport

/// Scans local project and personal `SKILL.md` directories for the composer `#` skills picker,
/// detects active `@` (file), `#` (skill), and `/` (slash command) composer triggers at the caret,
/// and provides the per-agent slash command catalog.
public enum SkillScanner {
    public enum SourceKind: String, Hashable, Sendable {
        case project
        case personal
        case system

        public var label: String {
            switch self {
            case .project: "Project"
            case .personal: "Personal"
            case .system: "System"
            }
        }
    }

    public struct Skill: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let description: String
        public let source: SourceKind
        public let path: String

        public init(id: String, name: String, description: String, source: SourceKind, path: String) {
            self.id = id
            self.name = name
            self.description = description
            self.source = source
            self.path = path
        }
    }

    public static func scan(
        workspaceRoot: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [Skill] {
        var searchDirs: [(URL, SourceKind)] = []
        if let root = workspaceRoot, !root.isEmpty {
            let rootURL = URL(fileURLWithPath: root)
            searchDirs.append((rootURL.appendingPathComponent(".claude/skills"), .project))
            searchDirs.append((rootURL.appendingPathComponent(".agents/skills"), .project))
            searchDirs.append((rootURL.appendingPathComponent(".codex/skills"), .project))
            searchDirs.append((rootURL.appendingPathComponent(".cursor/skills"), .project))
        }
        searchDirs.append((homeDirectory.appendingPathComponent(".claude/skills"), .personal))
        searchDirs.append((homeDirectory.appendingPathComponent(".agents/skills"), .personal))
        searchDirs.append((homeDirectory.appendingPathComponent(".codex/skills"), .personal))
        searchDirs.append((homeDirectory.appendingPathComponent(".cursor/skills"), .personal))
        searchDirs.append((homeDirectory.appendingPathComponent(".gemini/skills"), .personal))

        // Also check Antigravity builtin skills if present under ~/.t3/userdata/providers/antigravity/*/antigravity-acp/builtin/skills
        let agProviders = homeDirectory.appendingPathComponent(".t3/userdata/providers/antigravity")
        if let children = try? FileManager.default.contentsOfDirectory(at: agProviders, includingPropertiesForKeys: nil) {
            for child in children {
                let builtin = child.appendingPathComponent("antigravity-acp/builtin/skills")
                if FileManager.default.fileExists(atPath: builtin.path) {
                    searchDirs.append((builtin, .system))
                }
            }
        }

        let fm = FileManager.default
        var results: [Skill] = []
        var seenNames = Set<String>()

        for (dir, source) in searchDirs {
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let resolved = entry.resolvingSymlinksInPath()
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let skillFile = resolved.appendingPathComponent("SKILL.md")
                guard fm.fileExists(atPath: skillFile.path) else { continue }
                let meta = parseSkillFrontmatter(at: skillFile, fallbackName: entry.lastPathComponent)
                let key = meta.name.lowercased()
                guard seenNames.insert(key).inserted else { continue }
                results.append(Skill(
                    id: "\(source.rawValue):\(meta.name)",
                    name: meta.name,
                    description: meta.description,
                    source: source,
                    path: skillFile.path
                ))
            }
        }

        return results.sorted {
            if $0.source != $1.source {
                let order: [SourceKind: Int] = [.project: 0, .personal: 1, .system: 2]
                return (order[$0.source] ?? 9) < (order[$1.source] ?? 9)
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func parseSkillFrontmatter(at url: URL, fallbackName: String) -> (name: String, description: String) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return (fallbackName, "")
        }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 16_384)) ?? Data()
        guard let text = String(data: data, encoding: .utf8) else {
            return (fallbackName, "")
        }
        return SkillFrontmatter.parse(text, fallbackName: fallbackName)
    }
}

/// Slash command definition for the composer `/` menu, tailored to each agent CLI.
public struct ComposerSlashCommand: Identifiable, Hashable, Sendable {
    public let id: String
    public let command: String
    public let description: String
    public let insertsTrailingSpace: Bool

    public init(command: String, description: String, insertsTrailingSpace: Bool = false) {
        self.id = command
        self.command = command
        self.description = description
        self.insertsTrailingSpace = insertsTrailingSpace
    }

    public static func catalog(for agent: AgentKind?) -> [ComposerSlashCommand] {
        var common: [ComposerSlashCommand] = [
            ComposerSlashCommand(command: "/model", description: AppText.string("Switch active model for this session"), insertsTrailingSpace: true),
            ComposerSlashCommand(command: "/compact", description: AppText.string("Compact conversation context to free token budget")),
            ComposerSlashCommand(command: "/clear", description: AppText.string("Clear conversation history and start fresh")),
            ComposerSlashCommand(command: "/status", description: AppText.string("Show session status, active model and usage")),
            ComposerSlashCommand(command: "/help", description: AppText.string("Show available CLI slash commands")),
        ]
        switch agent?.id {
        case "claude":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/cost", description: AppText.string("Show token usage and estimated cost")),
                ComposerSlashCommand(command: "/context", description: AppText.string("Inspect current context window usage")),
                ComposerSlashCommand(command: "/review", description: AppText.string("Review code changes or pull request")),
                ComposerSlashCommand(command: "/plan", description: AppText.string("Switch into planning mode before editing")),
                ComposerSlashCommand(command: "/memory", description: AppText.string("Edit CLAUDE.md project memory")),
                ComposerSlashCommand(command: "/init", description: AppText.string("Initialize project CLAUDE.md instructions")),
                ComposerSlashCommand(command: "/diff", description: AppText.string("Inspect git changes in this repository")),
                ComposerSlashCommand(command: "/resume", description: AppText.string("Resume a previous Claude Code session")),
                ComposerSlashCommand(command: "/doctor", description: AppText.string("Run Claude Code environment diagnostics")),
            ])
        case "codex":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/review", description: AppText.string("Review uncommitted changes or a commit")),
                ComposerSlashCommand(command: "/diff", description: AppText.string("Show git diff of workspace changes")),
                ComposerSlashCommand(command: "/approvals", description: AppText.string("Configure approval policy")),
                ComposerSlashCommand(command: "/new", description: AppText.string("Start a new Codex conversation")),
                ComposerSlashCommand(command: "/init", description: AppText.string("Create AGENTS.md in this workspace")),
            ])
        case "antigravity":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/plan", description: AppText.string("Step-by-step planning before execution")),
                ComposerSlashCommand(command: "/grill-me", description: AppText.string("Interactive interview to align on design")),
                ComposerSlashCommand(command: "/boost", description: AppText.string("Deep thinking & rigorous verification mode")),
                ComposerSlashCommand(command: "/teamwork", description: AppText.string("Coordinate autonomous agents in parallel")),
                ComposerSlashCommand(command: "/learn", description: AppText.string("Persist a correction or setup rule")),
                ComposerSlashCommand(command: "/goal", description: AppText.string("Run thoroughly until the goal is complete")),
            ])
        case "opencode":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/models", description: AppText.string("Browse available OpenCode models")),
                ComposerSlashCommand(command: "/sessions", description: AppText.string("Switch between OpenCode sessions")),
                ComposerSlashCommand(command: "/undo", description: AppText.string("Revert the last assistant edit")),
                ComposerSlashCommand(command: "/redo", description: AppText.string("Restore a reverted edit")),
            ])
        default:
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/diff", description: AppText.string("Show current repository diff")),
                ComposerSlashCommand(command: "/review", description: AppText.string("Review code changes")),
            ])
        }
        return common
    }
}
