import Foundation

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
        let lines = text.components(separatedBy: .newlines)
        var name = fallbackName
        var description = ""
        var bodyStartIndex = 0

        // Parse YAML frontmatter strictly on top-level (column-0) keys so nested fields
        // (e.g. `inputs:\n  - name: API_KEY\n    description: ...`) never overwrite skill metadata.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var i = 1
            while i < lines.count {
                let raw = lines[i]
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed == "---" || trimmed == "..." {
                    bodyStartIndex = i + 1
                    break
                }
                // Only inspect column-0 keys (not indented sub-blocks like `metadata:` or `inputs:`).
                let isTopLevel = !raw.hasPrefix(" ") && !raw.hasPrefix("\t")
                if isTopLevel, raw.hasPrefix("name:") {
                    let val = stripYamlQuotes(String(raw.dropFirst(5)))
                    if !val.isEmpty { name = val }
                    i += 1
                    continue
                }
                if isTopLevel, raw.hasPrefix("description:") {
                    let rhs = String(raw.dropFirst(12)).trimmingCharacters(in: .whitespaces)
                    let blockIndicators: Set<String> = ["|", "|-", "|+", ">", ">-", ">+"]
                    if rhs.isEmpty || blockIndicators.contains(rhs) {
                        var blockLines: [String] = []
                        var j = i + 1
                        while j < lines.count {
                            let next = lines[j]
                            let nextTrim = next.trimmingCharacters(in: .whitespaces)
                            if nextTrim == "---" || nextTrim == "..." { break }
                            if nextTrim.isEmpty {
                                blockLines.append("")
                                j += 1
                                continue
                            }
                            if !next.hasPrefix(" ") && !next.hasPrefix("\t") {
                                break
                            }
                            blockLines.append(nextTrim)
                            j += 1
                        }
                        let joined = blockLines
                            .filter { !$0.isEmpty }
                            .joined(separator: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !joined.isEmpty { description = stripYamlQuotes(joined) }
                        i = j
                        continue
                    } else {
                        // Single-line or wrapped plain/quoted scalar (collect any indented continuation lines).
                        var parts = [rhs]
                        var j = i + 1
                        while j < lines.count {
                            let next = lines[j]
                            let nextTrim = next.trimmingCharacters(in: .whitespaces)
                            if nextTrim.isEmpty || nextTrim == "---" || nextTrim == "..." { break }
                            if !next.hasPrefix(" ") && !next.hasPrefix("\t") { break }
                            parts.append(nextTrim)
                            j += 1
                        }
                        let val = stripYamlQuotes(parts.joined(separator: " "))
                        if !val.isEmpty { description = val }
                        i = j
                        continue
                    }
                }
                i += 1
            }
        }

        // Fallback: if frontmatter omitted `description`, extract the first plain text paragraph from body.
        if description.isEmpty && bodyStartIndex < lines.count {
            var para: [String] = []
            for raw in lines[bodyStartIndex...] {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.isEmpty {
                    if !para.isEmpty { break }
                    continue
                }
                if t.hasPrefix("#") || t.hasPrefix("```") || t.hasPrefix("---") {
                    if !para.isEmpty { break }
                    continue
                }
                para.append(t)
                if para.count >= 3 { break }
            }
            description = para.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return (name, description)
    }

    private static func stripYamlQuotes(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
        }
        return s.trimmingCharacters(in: .whitespaces)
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
            ComposerSlashCommand(command: "/model", description: "Switch active model for this session", insertsTrailingSpace: true),
            ComposerSlashCommand(command: "/compact", description: "Compact conversation context to free token budget"),
            ComposerSlashCommand(command: "/clear", description: "Clear conversation history and start fresh"),
            ComposerSlashCommand(command: "/status", description: "Show session status, active model and usage"),
            ComposerSlashCommand(command: "/help", description: "Show available CLI slash commands"),
        ]
        switch agent?.id {
        case "claude":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/cost", description: "Show token usage and estimated cost"),
                ComposerSlashCommand(command: "/context", description: "Inspect current context window usage"),
                ComposerSlashCommand(command: "/review", description: "Review code changes or pull request"),
                ComposerSlashCommand(command: "/plan", description: "Switch into planning mode before editing"),
                ComposerSlashCommand(command: "/memory", description: "Edit CLAUDE.md project memory"),
                ComposerSlashCommand(command: "/init", description: "Initialize project CLAUDE.md instructions"),
                ComposerSlashCommand(command: "/diff", description: "Inspect git changes in this repository"),
                ComposerSlashCommand(command: "/resume", description: "Resume a previous Claude Code session"),
                ComposerSlashCommand(command: "/doctor", description: "Run Claude Code environment diagnostics"),
            ])
        case "codex":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/review", description: "Review uncommitted changes or a commit"),
                ComposerSlashCommand(command: "/diff", description: "Show git diff of workspace changes"),
                ComposerSlashCommand(command: "/approvals", description: "Configure approval policy"),
                ComposerSlashCommand(command: "/new", description: "Start a new Codex conversation"),
                ComposerSlashCommand(command: "/init", description: "Create AGENTS.md in this workspace"),
            ])
        case "antigravity":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/plan", description: "Step-by-step planning before execution"),
                ComposerSlashCommand(command: "/grill-me", description: "Interactive interview to align on design"),
                ComposerSlashCommand(command: "/boost", description: "Deep thinking & rigorous verification mode"),
                ComposerSlashCommand(command: "/teamwork", description: "Coordinate autonomous agents in parallel"),
                ComposerSlashCommand(command: "/learn", description: "Persist a correction or setup rule"),
                ComposerSlashCommand(command: "/goal", description: "Run thoroughly until the goal is complete"),
            ])
        case "opencode":
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/models", description: "Browse available OpenCode models"),
                ComposerSlashCommand(command: "/sessions", description: "Switch between OpenCode sessions"),
                ComposerSlashCommand(command: "/undo", description: "Revert the last assistant edit"),
                ComposerSlashCommand(command: "/redo", description: "Restore a reverted edit"),
            ])
        default:
            common.append(contentsOf: [
                ComposerSlashCommand(command: "/diff", description: "Show current repository diff"),
                ComposerSlashCommand(command: "/review", description: "Review code changes"),
            ])
        }
        return common
    }
}

/// Detects active `@` (file mention), `#` (skill, replacing T3 Code's `$`), and `/` (slash command) triggers at the caret.
public enum ComposerTriggerDetector {
    public enum Kind: String, Equatable, Sendable {
        case file      // @
        case skill     // #
        case command   // /
    }

    public struct Match: Equatable, Sendable {
        public let kind: Kind
        public let query: String
        /// UTF-16 offset range in the text (including the leading `@`, `#`, or `/`).
        public let utf16Range: NSRange

        public init(kind: Kind, query: String, utf16Range: NSRange) {
            self.kind = kind
            self.query = query
            self.utf16Range = utf16Range
        }
    }

    /// Inspects the token immediately before `cursorUTF16` in `text`.
    public static func detect(in text: String, cursorUTF16: Int) -> Match? {
        let ns = text as NSString
        let clamped = max(0, min(ns.length, cursorUTF16))
        guard clamped > 0 else { return nil }

        // Walk backward to the start of the current whitespace-delimited token.
        var tokenStart = clamped
        while tokenStart > 0 {
            let ch = ns.character(at: tokenStart - 1)
            if isWhitespaceUTF16(ch) { break }
            tokenStart -= 1
        }
        let tokenLen = clamped - tokenStart
        guard tokenLen >= 1 else { return nil }

        let token = ns.substring(with: NSRange(location: tokenStart, length: tokenLen))
        guard let first = token.first else { return nil }
        let query = String(token.dropFirst())
        let range = NSRange(location: tokenStart, length: tokenLen)

        switch first {
        case "@":
            return Match(kind: .file, query: query, utf16Range: range)
        case "#":
            return Match(kind: .skill, query: query, utf16Range: range)
        case "/":
            // Slash command only triggers at the beginning of the prompt or at the start of a line (no extra `/` in path).
            if tokenStart == 0 || ns.character(at: tokenStart - 1) == 0x0A {
                if !query.contains("/") {
                    return Match(kind: .command, query: query, utf16Range: range)
                }
            }
            return nil
        default:
            return nil
        }
    }

    private static func isWhitespaceUTF16(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x3000
    }
}
