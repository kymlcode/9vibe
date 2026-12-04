import Foundation
import Observation
import VibeTransport

// MARK: - iOS Timeline Entry, Citations, Mentions, Triggers & Remote Skills (1:1 Desktop Workbench Core Parity)

/// Consecutive tool steps folded into one expandable group, identical to Mac `TimelineEntry`.
enum IOSTimelineEntry: Identifiable, Equatable, Sendable {
    case message(TerminalSession.TranscriptItem)
    case tools([TerminalSession.TranscriptItem])

    var id: String {
        switch self {
        case .message(let item): "m\(item.id)"
        case .tools(let items): "t\(items.first?.id ?? 0)-\(items.count)"
        }
    }

    static func build(_ items: [TerminalSession.TranscriptItem]) -> [IOSTimelineEntry] {
        var out: [IOSTimelineEntry] = []
        var run: [TerminalSession.TranscriptItem] = []
        func flush() { if !run.isEmpty { out.append(.tools(run)); run = [] } }
        for item in items {
            if item.role == .tool {
                run.append(item)
            } else {
                flush()
                out.append(.message(item))
            }
        }
        flush()
        return out
    }
}

/// One quoted passage from a chat message with optional user annotation (supports multiple citations).
struct IOSChatCitation: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let entryID: String
    let quotedText: String
    var comment: String

    init(id: UUID = UUID(), entryID: String, quotedText: String, comment: String = "") {
        self.id = id
        self.entryID = entryID
        self.quotedText = quotedText
        self.comment = comment
    }

    var chipLabel: String {
        let flatQuote = quotedText.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortQuote = flatQuote.count > 36 ? String(flatQuote.prefix(36)) + "…" : flatQuote
        let trimmedComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedComment.isEmpty {
            return "“\(shortQuote)”"
        }
        let flatComment = trimmedComment.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let shortComment = flatComment.count > 32 ? String(flatComment.prefix(32)) + "…" : flatComment
        return "\(shortComment) · “\(shortQuote)”"
    }

    static func composePrompt(citations: [IOSChatCitation], body: String) -> String {
        guard !citations.isEmpty else { return body }
        var sections: [String] = []
        for (idx, c) in citations.enumerated() {
            let quotedLines = c.quotedText
                .components(separatedBy: .newlines)
                .map { "> \($0)" }
                .joined(separator: "\n")
            let header = citations.count > 1 ? "[Citation \(idx + 1)]" : "[Citation]"
            let trimmedComment = c.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedComment.isEmpty {
                sections.append("\(header)\n\(quotedLines)")
            } else {
                sections.append("\(header)\n\(quotedLines)\nNote: \(trimmedComment)")
            }
        }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            sections.append(trimmedBody)
        }
        return sections.joined(separator: "\n\n")
    }
}

/// Triggers the 1:1 T3 Code highlight pulse when tapping a citation chip in the composer.
struct IOSCitationHighlight: Equatable, Sendable {
    let nonce: UUID
    let entryID: String
    let quotedText: String

    init(citation: IOSChatCitation) {
        self.nonce = UUID()
        self.entryID = citation.entryID
        self.quotedText = citation.quotedText
    }
}

/// Active `@file` / `#skill` / `/` command trigger detected at the end of the composer draft.
struct IOSComposerTrigger: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case file
        case skill
        case command
    }
    let kind: Kind
    let query: String
    let utf16Range: NSRange

    static func detect(in text: String) -> IOSComposerTrigger? {
        let ns = text as NSString
        let cursor = ns.length
        guard cursor > 0 else { return nil }
        var idx = cursor
        while idx > 0 {
            let ch = ns.character(at: idx - 1)
            if ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D || ch == 0x3000 { break }
            idx -= 1
        }
        guard idx < cursor else { return nil }
        let lead = ns.character(at: idx)
        let query = ns.substring(with: NSRange(location: idx + 1, length: cursor - idx - 1))
        let range = NSRange(location: idx, length: cursor - idx)

        if lead == 0x40 { // '@'
            return IOSComposerTrigger(kind: .file, query: query, utf16Range: range)
        }
        if lead == 0x23 { // '#'
            return IOSComposerTrigger(kind: .skill, query: query, utf16Range: range)
        }
        if lead == 0x2F { // '/' only at start of line
            let atLineStart = (idx == 0) || ns.character(at: idx - 1) == 0x0A || ns.character(at: idx - 1) == 0x0D
            if atLineStart && !query.contains("/") {
                return IOSComposerTrigger(kind: .command, query: query, utf16Range: range)
            }
        }
        return nil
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
                .init(id: "model", command: "/model", description: "Switch active model"),
                .init(id: "compact", command: "/compact", description: "Compact conversation context"),
                .init(id: "clear", command: "/clear", description: "Clear conversation history"),
                .init(id: "plan", command: "/plan", description: "Switch to plan mode"),
                .init(id: "review", command: "/review", description: "Review recent code changes"),
                .init(id: "cost", command: "/cost", description: "Show session token usage & cost"),
                .init(id: "status", command: "/status", description: "Show CLI session status"),
                .init(id: "doctor", command: "/doctor", description: "Check CLI installation & health"),
            ]
        case .codex:
            return [
                .init(id: "model", command: "/model", description: "Switch Codex model & reasoning effort"),
                .init(id: "compact", command: "/compact", description: "Compact conversation context"),
                .init(id: "clear", command: "/clear", description: "Start a fresh conversation"),
                .init(id: "review", command: "/review", description: "Review working tree diff"),
                .init(id: "plan", command: "/plan", description: "Toggle planning mode"),
                .init(id: "status", command: "/status", description: "Show active session status"),
                .init(id: "doctor", command: "/doctor", description: "Check Codex environment"),
            ]
        case .antigravity:
            return [
                .init(id: "model", command: "/model", description: "Switch Antigravity model"),
                .init(id: "plan", command: "/plan", description: "Plan changes before executing"),
                .init(id: "compact", command: "/compact", description: "Compact conversation context"),
                .init(id: "clear", command: "/clear", description: "Start a fresh conversation"),
                .init(id: "status", command: "/status", description: "Show active session status"),
                .init(id: "doctor", command: "/doctor", description: "Check Antigravity CLI health"),
            ]
        case .opencode, .omp, .pi, .devin, .hermes, .cursor, .grok, .gemini, .kimi:
            return [
                .init(id: "model", command: "/model", description: "Switch active model"),
                .init(id: "compact", command: "/compact", description: "Compact conversation context"),
                .init(id: "clear", command: "/clear", description: "Start a fresh conversation"),
                .init(id: "status", command: "/status", description: "Show active session status"),
            ]
        case .terminal:
            return [
                .init(id: "clear", command: "/clear", description: "Clear conversation output"),
                .init(id: "status", command: "/status", description: "Show session status"),
            ]
        }
    }
}

/// Remote `SKILL.md` discovered on the connected host computer via `RemoteFiles`.
struct IOSRemoteSkill: Identifiable, Equatable, Hashable, Sendable {
    enum Source: String, Sendable {
        case project
        case personal

        var label: String {
            switch self {
            case .project: String(localized: "Project")
            case .personal: String(localized: "Personal")
            }
        }
    }

    let id: String
    let name: String
    let description: String
    let source: Source
    let path: String

    /// Scans project & personal skill roots on the remote Mac via `RemoteFiles` and parses each `SKILL.md`
    /// using the exact same column-0 top-level YAML + multiline block scalar logic as Mac `SkillScanner`.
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
                let meta = parseSkillFrontmatter(textFile.content, fallbackName: folder.name)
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

    /// Parses top-level YAML frontmatter (`name`, `description`, including `|` / `>` multiline scalars) without letting
    /// indented nested keys (e.g. `inputs: - name: ...`) overwrite skill metadata.
    static func parseSkillFrontmatter(_ raw: String, fallbackName: String) -> (name: String, description: String) {
        let content = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var name = fallbackName
        var desc = ""
        var bodyStartIndex = 0
        let lines = content.components(separatedBy: "\n")

        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var closingIndex: Int?
            for i in 1..<lines.count where lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                closingIndex = i
                break
            }
            if let endIdx = closingIndex {
                bodyStartIndex = endIdx + 1
                var i = 1
                while i < endIdx {
                    let line = lines[i]
                    let isTopLevel = !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("\t")
                    if isTopLevel {
                        if let value = parseTopLevelScalar(lines: lines, index: &i, endIdx: endIdx, key: "name") {
                            if !value.isEmpty { name = value }
                            continue
                        }
                        if let value = parseTopLevelScalar(lines: lines, index: &i, endIdx: endIdx, key: "description") {
                            if !value.isEmpty { desc = value }
                            continue
                        }
                    }
                    i += 1
                }
            }
        }

        if desc.isEmpty {
            let bodyLines = lines.dropFirst(bodyStartIndex)
            var paragraph: [String] = []
            for rawLine in bodyLines {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    if !paragraph.isEmpty { break }
                    continue
                }
                if trimmed.hasPrefix("#") || trimmed.hasPrefix("```") {
                    if !paragraph.isEmpty { break }
                    continue
                }
                paragraph.append(trimmed)
                if paragraph.joined(separator: " ").count >= 240 { break }
            }
            desc = paragraph.joined(separator: " ")
        }

        return (name, desc)
    }

    private static func parseTopLevelScalar(lines: [String], index: inout Int, endIdx: Int, key: String) -> String? {
        let line = lines[index]
        guard line.lowercased().hasPrefix("\(key):") else { return nil }
        let afterColon = String(line.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
        index += 1

        if afterColon.isEmpty || afterColon == "|" || afterColon == "|-" || afterColon == "|+" ||
           afterColon == ">" || afterColon == ">-" || afterColon == ">+" {
            var collected: [String] = []
            while index < endIdx {
                let next = lines[index]
                if next.trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                    continue
                }
                if !next.hasPrefix(" ") && !next.hasPrefix("\t") { break }
                collected.append(next.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            return collected.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var parts = [unquoteYAML(afterColon)]
        while index < endIdx {
            let next = lines[index]
            if next.trimmingCharacters(in: .whitespaces).isEmpty { break }
            if !next.hasPrefix(" ") && !next.hasPrefix("\t") { break }
            parts.append(next.trimmingCharacters(in: .whitespaces))
            index += 1
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unquoteYAML(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2 && ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }
}

enum IOSApprovalDecision: Sendable {
    case allowOnce
    case allowAlways
    case deny
}

enum IOSApprovalKeys {
    static func keys(for decision: IOSApprovalDecision, agent: AgentKind) -> String? {
        switch (agent, decision) {
        case (.claude, .allowOnce), (.antigravity, .allowOnce): return "1"
        case (.claude, .allowAlways), (.antigravity, .allowAlways): return "2"
        case (.claude, .deny), (.antigravity, .deny): return "\u{1b}"
        case (.codex, .allowOnce): return "y"
        case (.codex, .allowAlways): return "a"
        case (.codex, .deny): return "\u{1b}"
        case (.terminal, .allowOnce): return "\r"
        case (.terminal, .allowAlways): return nil
        case (.terminal, .deny): return "\u{1b}"
        case (_, .allowOnce): return "y"
        case (_, .allowAlways): return "a"
        case (_, .deny): return "\u{1b}"
        }
    }

    static func interrupt(agent: AgentKind) -> String {
        switch agent {
        case .terminal: return "\u{03}"
        case .claude, .codex, .antigravity, .opencode, .omp, .pi, .devin, .hermes, .cursor, .grok, .gemini, .kimi: return "\u{1b}"
        }
    }
}

// MARK: - iOS Canvas GUI Conversation Model (1:1 Mac ConversationModel)

@MainActor @Observable
final class IOSConversationModel {
    enum Load: Equatable { case idle, loading, loaded, failed(String) }

    let terminalID: String
    private(set) var items: [TerminalSession.TranscriptItem] = []
    private(set) var timelineEntries: [IOSTimelineEntry] = []
    private(set) var source: TerminalSession.SessionTranscript.Source?
    private(set) var totalCount = 0
    private(set) var truncated = false
    private(set) var load: Load = .idle
    private(set) var isRefreshing = false
    private(set) var pendingPrompts: [String] = []
    private(set) var lastUpdated: Date?

    /// How many transcript items the host is asked for. Starts at 600 for complete initial hydration on open
    /// and pages backwards via `beforeIndex` (`loadOlder`) all the way to Turn 1 without byte-ceiling drops.
    private(set) var itemLimit = IOSConversationModel.baseItemLimit
    private(set) var isLoadingOlder = false
    /// A larger window brought no older items (the host's byte ceiling was reached first on a legacy host).
    private(set) var olderExhausted = false
    static let baseItemLimit = 600
    static let maxItemLimit = 20000

    /// Older entries exist on the computer that are not loaded yet (supports both Structured AI and Transcript modes).
    var canLoadOlder: Bool {
        if isStructuredAI {
            return structuredHasMore && oldestLoadedSeq > 1 && !olderExhausted
        }
        if hasPaginatedTranscript || transcriptStartIndex > 0 {
            return transcriptStartIndex > 0 && !olderExhausted
        }
        return truncated && !olderExhausted && itemLimit < Self.maxItemLimit
    }

    /// The next, larger transcript window: 300 -> 1000 -> 3500 -> 10000 -> 20000.
    static func nextItemLimit(after current: Int) -> Int {
        if current < 1000 { return 1000 }
        if current < 3500 { return 3500 }
        if current < 10000 { return 10000 }
        return maxItemLimit
    }

    /// The host numbers items by their position in the returned tail, so every id shifts by one each time a new item
    /// arrives or the window grows. Re-number them by their absolute position in the whole conversation so SwiftUI keeps
    /// row identity (no full timeline rebuild and no scroll jump while the agent streams or older items load).
    static func stabilizedItems(_ items: [TerminalSession.TranscriptItem], totalCount: Int) -> [TerminalSession.TranscriptItem] {
        guard let last = items.last else { return items }
        let base = totalCount - (last.id + 1)
        guard base > 0 else { return items }
        return items.map {
            TerminalSession.TranscriptItem(
                id: $0.id + base, role: $0.role, title: $0.title, text: $0.text, detail: $0.detail,
                timestamp: $0.timestamp, status: $0.status, rawInput: $0.rawInput
            )
        }
    }

    // Live structured AI protocol state
    private(set) var isStructuredAI = false
    private(set) var isTurnRunning = false
    private(set) var activeModel: String = ""
    private(set) var activeEffort: String = ""
    private(set) var permissionMode: String?
    private(set) var modelOptions: [RemoteAI.ModelOption] = []
    /// All locally installed & configured providers returned by host `ai:allModels`.
    private(set) var availableProviders: [RemoteAI.ProviderCatalog] = []
    /// Host-synced favorite models (cached locally in UserDefaults and broadcast across Mac & iOS).
    private(set) var favoriteModels: [RemoteAI.FavoriteModel] = IOSConversationModel.loadCachedFavorites()
    /// Ordered unique list of provider engines that actually sent turns in this session (drives stacked logos).
    private(set) var agentsUsed: [String] = []
    private(set) var activeEngineOverride: String?
    private(set) var activePermission: RemoteAI.PermissionRequest?
    private(set) var lastError: String?
    /// Incremented after a provider switch / full timeline swap so views keep scroll position valid.
    private(set) var layoutResetNonce: Int = 0

    // Per-session persisted composer draft & multi-citations
    var draft: String = ""
    var citations: [IOSChatCitation] = []

    @ObservationIgnored private weak var session: HostSession?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var aiSub: HostConnection.Subscription?
    @ObservationIgnored private var providersSub: HostConnection.Subscription?
    @ObservationIgnored private var favoritesSub: HostConnection.Subscription?
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var attachingAI = false
    @ObservationIgnored private var switchingProvider = false
    @ObservationIgnored private var refreshingCatalog = false
    @ObservationIgnored private var switchGeneration: UInt64 = 0
    @ObservationIgnored private var hasExplicitModelSelection = false
    @ObservationIgnored private var userLockedUIMode = false
    @ObservationIgnored private var nextItemID = 10_000
    @ObservationIgnored private var toolItemIndexByCallID: [String: Int] = [:]
    @ObservationIgnored private var localSystemItems: [TerminalSession.TranscriptItem] = []
    @ObservationIgnored private var structuredEvents: [RemoteAI.WireEvent] = []
    @ObservationIgnored private var oldestLoadedSeq: Int = 0
    @ObservationIgnored private var structuredHasMore: Bool = false
    @ObservationIgnored private var transcriptStartIndex: Int = 0
    @ObservationIgnored private var transcriptSupportsCursor: Bool = false
    @ObservationIgnored private var hasPaginatedTranscript: Bool = false
    @ObservationIgnored private var fastPollUntil: Date = .distantPast

    init(session: HostSession, terminalID: String) {
        self.session = session
        self.terminalID = terminalID
    }

    var status: TerminalSession.AgentStatus? { session?.agentStatus(for: terminalID) }
    var summary: TerminalSession.Summary? { session?.summary(for: terminalID) }
    var agent: AgentKind {
        AgentKind.from(agent: activeEngineOverride ?? summary?.agent ?? status?.tool, title: summary?.name)
    }

    var engineId: String? {
        RemoteAI.normalizedEngine(from: activeEngineOverride)
            ?? RemoteAI.normalizedEngine(from: summary?.agent)
            ?? RemoteAI.normalizedEngine(from: status?.tool)
            ?? agent.engineId
    }

    var hasConversation: Bool {
        !items.isEmpty || !localSystemItems.isEmpty
    }

    var allItems: [TerminalSession.TranscriptItem] {
        localSystemItems.isEmpty ? items : (items + localSystemItems)
    }

    private func rebuildTimelineEntries() {
        let combined = localSystemItems.isEmpty ? items : (items + localSystemItems)
        timelineEntries = IOSTimelineEntry.build(combined)
    }

    // MARK: Lifecycle

    func startLive() {
        guard pollTask == nil else { return }
        if let session {
            subscribeToProviderUpdates(on: session)
        }
        if summary?.agent?.lowercased().hasSuffix("-ui") == true {
            Task { [weak self] in
                await self?.attachStructuredAI(forceModeSwitch: false)
                await self?.refreshModelCatalog()
            }
        } else {
            Task { [weak self] in
                await self?.refreshModelCatalog()
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.isStructuredAI {
                    await self.refresh()
                }
                let interval: TimeInterval
                if self.isStructuredAI {
                    interval = 8.0
                } else if Date() < self.fastPollUntil {
                    interval = 0.45
                } else {
                    switch self.status?.state {
                    case .working: interval = 1.0
                    case .blocked: interval = 1.6
                    default: interval = self.pendingPrompts.isEmpty ? 5.0 : 1.0
                    }
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stopLive() {
        pollTask?.cancel()
        pollTask = nil
        aiSub?.cancel()
        aiSub = nil
        providersSub?.cancel()
        providersSub = nil
        favoritesSub?.cancel()
        favoritesSub = nil
    }

    /// Resets structured AI state when handing the session off to the CLI `TerminalHost`, preventing
    /// stale `isStructuredAI == true` from blocking transcript sync when returning to Chat mode.
    func detachStructuredAIForTerminalMode() {
        stopLive()
        userLockedUIMode = false
        isStructuredAI = false
        attachingAI = false
        isTurnRunning = false
    }

    /// Immediately syncs any CLI-side turns/output when returning from Terminal mode to Chat mode.
    func syncOnReturnFromTerminal() async {
        let hostInUIMode = summary?.agent?.lowercased().hasSuffix("-ui") == true
        if !hostInUIMode {
            isStructuredAI = false
        }
        await refresh()
    }

    /// The Retry button of the error screen: shows the loading screen again, which a poll does not.
    func retry() async {
        guard case .failed(let message) = load else { return await refresh() }
        load = .loading
        await refresh()
        // Nothing could be read (no connection), and no read is running that will tell.
        if case .loading = load, !fetching { load = .failed(message) }
    }

    func refresh() async {
        guard !fetching, !switchingProvider, let session, session.phase == .connected else { return }
        let hostInUIMode = summary?.agent?.lowercased().hasSuffix("-ui") == true
        if isStructuredAI && summary?.agent != nil && !hostInUIMode && !userLockedUIMode && activeEngineOverride == nil {
            isStructuredAI = false
        }
        if isStructuredAI {
            await attachStructuredAI(forceModeSwitch: false)
            return
        }
        fetching = true
        defer { fetching = false }
        // Only the first read shows the loading screen: this also runs as a poll, and a conversation without messages stays empty.
        if case .idle = load { load = .loading }
        do {
            let t = try await session.fetchTranscript(for: terminalID, maxItems: itemLimit)
            // Discard stale transcript response if a provider switch or structured AI attach landed mid-flight.
            guard !isStructuredAI, !switchingProvider else { return }
            if shouldKeepVisibleHistory(insteadOf: t) {
                load = .loaded
                lastUpdated = Date()
                return
            }
            let tail = Self.stabilizedItems(t.items, totalCount: t.totalCount)
            let merged: [TerminalSession.TranscriptItem]
            let effectiveStartIndex: Int
            if hasPaginatedTranscript,
               t.source == .transcript,
               t.startIndex > 0,
               !items.isEmpty,
               let firstLoadedId = items.first?.id,
               firstLoadedId < t.startIndex {
                let keptOlder = items.filter { $0.id < t.startIndex }
                merged = keptOlder + tail
                effectiveStartIndex = min(transcriptStartIndex, keptOlder.first?.id ?? t.startIndex)
            } else {
                merged = tail
                effectiveStartIndex = t.startIndex
                if t.startIndex == 0 { hasPaginatedTranscript = false }
            }
            if merged != items {
                items = merged
                rebuildTimelineEntries()
            }
            if !hasExplicitModelSelection {
                if let m = t.model, !m.isEmpty { activeModel = m }
                if let e = t.effort, !e.isEmpty { activeEffort = e }
            }
            source = t.source
            if !t.agentsUsed.isEmpty { agentsUsed = t.agentsUsed }
            totalCount = t.totalCount
            transcriptStartIndex = effectiveStartIndex
            transcriptSupportsCursor = t.hasExplicitStartIndex
            truncated = effectiveStartIndex > 0 || (t.truncated && !hasPaginatedTranscript)
            pendingPrompts = Self.unconfirmed(pendingPrompts, against: merged)
            load = .loaded
            lastUpdated = Date()
        } catch {
            if case .loading = load { load = .failed(String(describing: error)) }
        }
    }

    private func shouldKeepVisibleHistory(insteadOf transcript: TerminalSession.SessionTranscript) -> Bool {
        let hasChat = items.contains { $0.role == .user || $0.role == .assistant }
        if transcript.source == .pty {
            return summary?.agent?.lowercased().hasSuffix("-ui") == true
                || userLockedUIMode || activeEngineOverride != nil || hasChat
        }
        // An empty poll during materialization is not the structured conversation_reset event.
        return transcript.items.isEmpty && hasChat
    }

    /// The user reached the top of the timeline: page backwards via cursor `beforeIndex` (or `aiHistory`
    /// in Structured AI mode) all the way to Turn 1 without re-downloading the tail or hitting byte ceilings.
    func loadOlder() async {
        guard canLoadOlder, !isLoadingOlder, let session, session.phase == .connected else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }

        if isStructuredAI {
            let beforeCount = items.count
            do {
                var prependedAny = false
                for _ in 0..<4 {
                    guard structuredHasMore, oldestLoadedSeq > 1 else { break }
                    let chunk = try await session.ai.history(
                        sessionId: terminalID,
                        before: oldestLoadedSeq,
                        maxBytes: 160 * 1024
                    )
                    let older = chunk.events.filter { ($0.seq ?? Int.max) < oldestLoadedSeq }
                    guard !older.isEmpty else {
                        structuredHasMore = false
                        break
                    }
                    structuredEvents.insert(contentsOf: older, at: 0)
                    oldestLoadedSeq = older.first?.seq ?? max(1, oldestLoadedSeq - older.count)
                    structuredHasMore = chunk.hasMore && oldestLoadedSeq > 1
                    prependedAny = true
                }
                if prependedAny {
                    rebuildFromStructuredEvents(structuredEvents)
                    lastUpdated = Date()
                }
                if items.count <= beforeCount && !structuredHasMore {
                    olderExhausted = true
                }
            } catch {
                lastError = error.localizedDescription
            }
            return
        }

        // Cursor-based transcript pagination (`beforeIndex`) for arbitrarily long histories.
        if source == .transcript, transcriptSupportsCursor, transcriptStartIndex > 0 {
            let previousStart = transcriptStartIndex
            do {
                let page = try await session.fetchTranscript(for: terminalID, maxItems: 600, beforeIndex: previousStart)
                if page.startIndex < previousStart && !page.items.isEmpty {
                    let currentFirstId = items.first?.id ?? previousStart
                    let older = page.items.filter { $0.id < currentFirstId }
                    if !older.isEmpty {
                        items.insert(contentsOf: older, at: 0)
                        hasPaginatedTranscript = true
                        transcriptStartIndex = page.startIndex
                        totalCount = max(totalCount, page.totalCount)
                        truncated = transcriptStartIndex > 0
                        rebuildTimelineEntries()
                        lastUpdated = Date()
                        return
                    }
                }
            } catch {
                lastError = error.localizedDescription
                return
            }
        }

        let before = items.count
        itemLimit = Self.nextItemLimit(after: itemLimit)
        var waited = 0
        while fetching, waited < 200 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        await refresh()
        if items.count <= before { olderExhausted = true }
    }

    /// Explicit user-triggered refresh from the CWD bar button: shows spinner feedback, reloads transcript/AI replay
    /// even if a previous background poll was in flight, and refreshes the live CLI model catalog.
    func forceRefresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let startedAt = Date()
        defer {
            let elapsed = Date().timeIntervalSince(startedAt)
            if elapsed < 0.32 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64((0.32 - elapsed) * 1_000_000_000))
                    self?.isRefreshing = false
                }
            } else {
                isRefreshing = false
            }
        }
        guard let session else { return }
        if session.phase != .connected {
            await session.retry()
            guard session.phase == .connected else { return }
        }
        olderExhausted = false
        if isStructuredAI {
            attachingAI = false
            _ = await attachStructuredAI(forceModeSwitch: false)
            await refreshModelCatalog(force: true)
            return
        }
        fetching = true
        defer { fetching = false }
        do {
            let t = try await session.fetchTranscript(for: terminalID, maxItems: itemLimit)
            guard !isStructuredAI, !switchingProvider, !shouldKeepVisibleHistory(insteadOf: t) else { return }
            hasPaginatedTranscript = false
            items = Self.stabilizedItems(t.items, totalCount: t.totalCount)
            rebuildTimelineEntries()
            if !hasExplicitModelSelection {
                if let m = t.model, !m.isEmpty { activeModel = m }
                if let e = t.effort, !e.isEmpty { activeEffort = e }
            }
            source = t.source
            if !t.agentsUsed.isEmpty { agentsUsed = t.agentsUsed }
            totalCount = t.totalCount
            transcriptStartIndex = t.startIndex
            truncated = t.startIndex > 0 || t.truncated
            pendingPrompts = Self.unconfirmed(pendingPrompts, against: t.items)
            load = .loaded
            lastUpdated = Date()
        } catch {
            if items.isEmpty { load = .failed(String(describing: error)) }
        }
        await refreshModelCatalog(force: true)
    }

    func refreshModelCatalog(force: Bool = false) async {
        guard let session, session.phase == .connected else { return }
        if refreshingCatalog && !force { return }
        refreshingCatalog = true
        defer { refreshingCatalog = false }
        subscribeToProviderUpdates(on: session)
        let cwd = summary?.cwd ?? summary?.workspacePath
        do {
            let allCat = try await session.ai.allModels(sessionId: terminalID, cwd: cwd, force: force)
            if !allCat.providers.isEmpty {
                availableProviders = allCat.providers
            }
            if !allCat.favoriteModels.isEmpty || !favoriteModels.isEmpty {
                favoriteModels = allCat.favoriteModels
                Self.saveCachedFavorites(allCat.favoriteModels)
            }
            agentsUsed = allCat.agentsUsed
            if !hasExplicitModelSelection, activeEngineOverride == nil, !allCat.activeEngine.isEmpty {
                activeEngineOverride = allCat.activeEngine
            }
            let targetEng = engineId ?? (allCat.activeEngine.isEmpty ? nil : allCat.activeEngine)
            if let targetEng,
               let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
               !activeProv.modelOptions.isEmpty {
                modelOptions = activeProv.modelOptions
            }
            if !hasExplicitModelSelection {
                let normPair = RemoteAI.normalizeLegacyModelSelection(
                    engine: targetEng ?? "",
                    model: allCat.activeModel,
                    effort: allCat.activeEffort
                )
                if !normPair.model.isEmpty {
                    activeModel = normPair.model
                } else if activeModel.isEmpty,
                          let targetEng,
                          let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
                          !activeProv.defaultModel.isEmpty {
                    activeModel = activeProv.defaultModel
                }
                if !normPair.effort.isEmpty {
                    activeEffort = normPair.effort
                } else if activeEffort.isEmpty,
                          let targetEng,
                          let activeProv = allCat.providers.first(where: { $0.engine.caseInsensitiveCompare(targetEng) == .orderedSame }),
                          !activeProv.defaultEffort.isEmpty {
                    activeEffort = activeProv.defaultEffort
                }
            }
            return
        } catch {
            // Host may be an older version without `ai:allModels`; fall through to `ai:models`.
        }

        guard let eng = engineId else { return }
        do {
            let cat = try await session.ai.models(engine: eng, sessionId: terminalID, cwd: cwd, force: force)
            if !cat.modelOptions.isEmpty {
                modelOptions = cat.modelOptions
            }
            if !hasExplicitModelSelection {
                if !cat.sessionModel.isEmpty {
                    activeModel = cat.sessionModel
                } else if activeModel.isEmpty, !cat.defaultModel.isEmpty {
                    activeModel = cat.defaultModel
                }
                if !cat.sessionEffort.isEmpty {
                    activeEffort = cat.sessionEffort
                } else if activeEffort.isEmpty, !cat.defaultEffort.isEmpty {
                    activeEffort = cat.defaultEffort
                }
            }
        } catch {
            // Host may not advertise ai:models; fallback catalog still works.
        }
    }

    @discardableResult
    func attachStructuredAI(forceModeSwitch: Bool = true) async -> Bool {
        guard let session, session.phase == .connected, let eng = engineId, !switchingProvider else { return false }
        if attachingAI { return isStructuredAI }
        attachingAI = true
        defer { attachingAI = false }

        do {
            if forceModeSwitch {
                userLockedUIMode = true
                if summary?.agent?.lowercased().hasSuffix("-ui") != true {
                    try await session.setSessionMode(terminalID, mode: "ui")
                }
            }
            subscribeToAIEvents(on: session)
            let cwd = summary?.cwd ?? summary?.workspacePath
            var createOpts: [String: Any] = [:]
            if !activeModel.isEmpty { createOpts["model"] = activeModel }
            if !activeEffort.isEmpty { createOpts["effort"] = activeEffort }
            if let pm = permissionMode, !pm.isEmpty { createOpts["mode"] = pm }
            let result = try await session.ai.create(sessionId: terminalID, engine: eng, cwd: cwd, options: createOpts)
            isStructuredAI = true
            source = .transcript
            isTurnRunning = result.isTurnRunning
            if !result.modelOptions.isEmpty { modelOptions = result.modelOptions }
            if !result.agentsUsed.isEmpty { agentsUsed = result.agentsUsed }
            if !hasExplicitModelSelection || activeModel.isEmpty {
                if !result.model.isEmpty { activeModel = result.model }
            }
            if !hasExplicitModelSelection || activeEffort.isEmpty {
                if !result.effort.isEmpty { activeEffort = result.effort }
            }
            permissionMode = result.permissionMode
            activePermission = result.activePermission

            // Preserve any older chunks already paginated in this session when seqs connect cleanly.
            let incomingFirstSeq = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
            if !structuredEvents.isEmpty,
               incomingFirstSeq > 1,
               let ourOldest = structuredEvents.first?.seq,
               ourOldest < incomingFirstSeq {
                let keptOlder = structuredEvents.filter { ($0.seq ?? Int.max) < incomingFirstSeq }
                structuredEvents = keptOlder + result.events
                oldestLoadedSeq = structuredEvents.first?.seq ?? incomingFirstSeq
            } else {
                structuredEvents = result.events
                oldestLoadedSeq = incomingFirstSeq
                structuredHasMore = result.hasMore && oldestLoadedSeq > 1
            }

            // Auto-pull larger history chunks immediately if the initial 32KB tail holds too few turns.
            await autoPullStructuredHistoryIfNeeded(on: session, minUserTurns: 10, maxChunks: 4, maxBytes: 256 * 1024)

            rebuildFromStructuredEvents(structuredEvents, preservingVisibleHistory: true)

            pendingPrompts = Self.unconfirmed(pendingPrompts, against: items)
            load = .loaded
            lastUpdated = Date()
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// 1:1 T3 Code silent immediate model & effort switching (NEVER tears down PTY TUI or sends `/model` prompt).
    func switchModel(_ modelID: String? = nil, effort: String? = nil, mode: String? = nil) async throws {
        let cleanModel = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let cleanModel, !cleanModel.isEmpty {
            let norm = RemoteAI.normalizeLegacyModelSelection(engine: engineId ?? "", model: cleanModel, effort: cleanEffort ?? "")
            activeModel = norm.model
            if cleanEffort == nil && !norm.effort.isEmpty {
                activeEffort = norm.effort
            }
            hasExplicitModelSelection = true
        }
        if let cleanEffort {
            activeEffort = cleanEffort
            hasExplicitModelSelection = true
        }
        if let cleanMode, !cleanMode.isEmpty {
            permissionMode = cleanMode
        }

        guard let session, session.phase == .connected, engineId != nil else {
            lastError = nil
            return
        }

        do {
            try await session.ai.setOptions(
                sessionId: terminalID,
                engine: engineId,
                model: cleanModel,
                effort: cleanEffort,
                mode: cleanMode
            )
            lastError = nil
        } catch RemoteAI.AIError.notConnected {
            lastError = nil
        }
    }

    /// Zero-latency cross-provider switch (mirrors Mac `ConversationModel.switchProvider` & T3 Code).
    func switchProvider(
        _ targetEngine: String,
        model: String? = nil,
        effort: String? = nil
    ) async throws {
        guard let normalized = RemoteAI.normalizedEngine(from: targetEngine) else {
            throw RemoteAI.AIError.hostRefused("Unsupported provider: \(targetEngine)")
        }
        if let targetProv = availableProviders.first(where: { $0.engine.caseInsensitiveCompare(normalized) == .orderedSame }),
           !targetProv.available {
            let reason = targetProv.unavailableReason ?? "\(targetProv.label) is currently unavailable."
            lastError = reason
            throw RemoteAI.AIError.hostRefused(reason)
        }
        if normalized == engineId {
            try await switchModel(model, effort: effort)
            return
        }
        if isTurnRunning {
            throw RemoteAI.AIError.hostRefused("Stop the current turn before switching providers.")
        }
        guard let session, session.phase == .connected else {
            throw RemoteAI.AIError.notConnected
        }

        switchGeneration &+= 1
        let gen = switchGeneration

        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousEngine = activeEngineOverride
        let previousModel = activeModel
        let previousEffort = activeEffort
        let previousModelOptions = modelOptions
        let previousAgentsUsed = agentsUsed
        let previousHasExplicitModelSelection = hasExplicitModelSelection
        let previousItems = items
        let previousTotalCount = totalCount
        let previousTruncated = truncated

        userLockedUIMode = true
        activeEngineOverride = normalized
        hasExplicitModelSelection = true
        if let cleanModel, !cleanModel.isEmpty {
            activeModel = cleanModel
        } else if let prov = availableProviders.first(where: { $0.engine == normalized }) {
            activeModel = prov.defaultModel
        } else {
            activeModel = ""
        }
        if let cleanEffort, !cleanEffort.isEmpty {
            activeEffort = cleanEffort
        } else if let prov = availableProviders.first(where: { $0.engine == normalized }) {
            activeEffort = prov.defaultEffort
        } else {
            activeEffort = ""
        }
        if let prov = availableProviders.first(where: { $0.engine == normalized }), !prov.modelOptions.isEmpty {
            modelOptions = prov.modelOptions
        }
        // Do NOT optimistically append `normalized` to `agentsUsed` — stacked logos must only
        // include providers that actually sent conversation turns, not mere switches.

        switchingProvider = true
        defer {
            if gen == switchGeneration {
                switchingProvider = false
            }
        }

        do {
            subscribeToAIEvents(on: session)
            let cwd = summary?.cwd ?? summary?.workspacePath
            let result = try await session.ai.switchProvider(
                sessionId: terminalID,
                engine: normalized,
                model: cleanModel,
                effort: cleanEffort,
                cwd: cwd
            )
            guard gen == switchGeneration else { return }

            activeEngineOverride = result.engine
            if !result.modelOptions.isEmpty { modelOptions = result.modelOptions }
            if !result.model.isEmpty { activeModel = result.model }
            if !result.effort.isEmpty { activeEffort = result.effort }
            agentsUsed = result.agentsUsed

            session.applyLocalAgentUpdate(
                sessionId: terminalID,
                agent: "\(result.engine)-ui",
                agentsUsed: agentsUsed
            )

            // Zero-latency lazy switch: keep existing chat turns untouched, or hydrate archived events if empty.
            if result.lazy {
                let currentHasChat = items.contains { $0.role == .user || $0.role == .assistant }
                if !currentHasChat && !result.events.isEmpty {
                    source = .transcript
                    structuredEvents = result.events
                    oldestLoadedSeq = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
                    structuredHasMore = result.hasMore && oldestLoadedSeq > 1
                    rebuildFromStructuredEvents(structuredEvents)
                    load = .loaded
                    lastUpdated = Date()
                }
                lastError = nil
                return
            }

            isStructuredAI = true
            source = .transcript
            permissionMode = result.permissionMode
            activePermission = result.activePermission
            isTurnRunning = result.isTurnRunning

            structuredEvents = result.events
            oldestLoadedSeq = result.fromSeq > 0 ? result.fromSeq : (result.events.first?.seq ?? 0)
            structuredHasMore = result.hasMore && oldestLoadedSeq > 1

            let targetTurns = max(16, previousItems.reduce(0) { $0 + ($1.role == .user ? 1 : 0) })
            await autoPullStructuredHistoryIfNeeded(
                on: session,
                minUserTurns: targetTurns,
                maxChunks: 8,
                maxBytes: 256 * 1024
            )
            guard gen == switchGeneration else { return }

            rebuildFromStructuredEvents(structuredEvents)

            let hasDrawable = items.contains { $0.role == .user || $0.role == .assistant || $0.role == .tool || $0.role == .thinking }
            let previousHadDrawable = previousItems.contains { $0.role == .user || $0.role == .assistant || $0.role == .tool || $0.role == .thinking }
            if (items.isEmpty || (!hasDrawable && previousHadDrawable)) && !previousItems.isEmpty {
                items = previousItems
                totalCount = previousTotalCount
                truncated = previousTruncated
                rebuildTimelineEntries()
            }

            layoutResetNonce += 1
            lastUpdated = Date()
            lastError = nil
        } catch {
            if gen == switchGeneration {
                activeEngineOverride = previousEngine
                activeModel = previousModel
                activeEffort = previousEffort
                modelOptions = previousModelOptions
                agentsUsed = previousAgentsUsed
                hasExplicitModelSelection = previousHasExplicitModelSelection
                lastError = error.localizedDescription
            }
            throw error
        }
    }

    private func autoPullStructuredHistoryIfNeeded(
        on session: HostSession,
        minUserTurns: Int,
        maxChunks: Int,
        maxBytes: Int
    ) async {
        var pulls = 0
        while structuredHasMore && oldestLoadedSeq > 1 && pulls < maxChunks {
            let loadedUserTurns = structuredEvents.reduce(0) { $0 + ($1.event == "user_message" ? 1 : 0) }
            guard loadedUserTurns < minUserTurns else { break }
            pulls += 1
            guard let extra = try? await session.ai.history(
                sessionId: terminalID,
                before: oldestLoadedSeq,
                maxBytes: maxBytes
            ) else { break }
            let older = extra.events.filter { ($0.seq ?? Int.max) < oldestLoadedSeq }
            guard !older.isEmpty else {
                structuredHasMore = false
                break
            }
            structuredEvents.insert(contentsOf: older, at: 0)
            oldestLoadedSeq = older.first?.seq ?? oldestLoadedSeq
            structuredHasMore = extra.hasMore && oldestLoadedSeq > 1
        }
    }

    // MARK: Sending prompts, slash commands, skills, attachments & interrupts

    func sendPrompt(_ outgoingText: String, attachments: [RemoteAI.Attachment] = []) async throws {
        guard let session, session.phase == .connected else { throw RemoteAI.AIError.notConnected }
        let trimmed = outgoingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        if attachments.isEmpty {
            let lower = trimmed.lowercased()
            if lower == "/status" {
                let infoLines = [
                    "Engine: \(engineId ?? "shell")",
                    "Model: \(activeModel.isEmpty ? "default" : activeModel)",
                    "Effort: \(activeEffort.isEmpty ? "default" : activeEffort)",
                    "Mode: \(isStructuredAI ? "Structured AI" : "Terminal PTY")",
                    "Working directory: \(summary?.cwd ?? summary?.workspacePath ?? "-")",
                    "Session ID: \(terminalID)",
                ].joined(separator: "\n")
                appendLocalTerminalOutput(title: "/status", text: infoLines)
                return
            }
            if lower == "/doctor", let eng = engineId {
                appendLocalTerminalOutput(title: "/doctor", text: "Running \(eng) diagnostics…")
                let out = try await session.ai.doctor(engine: eng, cwd: summary?.cwd ?? summary?.workspacePath)
                if !localSystemItems.isEmpty { localSystemItems.removeLast() }
                appendLocalTerminalOutput(title: "/doctor", text: out.isEmpty ? "Environment OK." : out)
                return
            }
            if lower == "/plan", engineId != nil {
                try await switchModel(mode: "plan")
                appendLocalTerminalOutput(title: "/plan", text: "Switched session to Plan mode.")
                return
            }
            if lower.hasPrefix("/model ") {
                let slug = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !slug.isEmpty {
                    try await switchModel(slug)
                    return
                }
            }
        }

        if let eng = engineId {
            if trimmed != "/clear",
               let targetProv = availableProviders.first(where: { $0.engine.caseInsensitiveCompare(eng) == .orderedSame }),
               !targetProv.available {
                let reason = targetProv.unavailableReason ?? "\(targetProv.label) is currently unavailable."
                lastError = reason
                throw RemoteAI.AIError.hostRefused(reason)
            }
            subscribeToAIEvents(on: session)
            if !isStructuredAI {
                if userLockedUIMode || activeEngineOverride != nil {
                    isStructuredAI = true
                    source = .transcript
                } else {
                    let attached = await attachStructuredAI(forceModeSwitch: true)
                    if !attached {
                        try send(trimmed)
                        return
                    }
                }
            }
            if trimmed == "/clear" {
                let hadLocal = !localSystemItems.isEmpty
                localSystemItems.removeAll()
                pendingPrompts.removeAll()
                if hadLocal { rebuildTimelineEntries() }
            } else {
                isTurnRunning = true
            }
            do {
                let cwd = summary?.cwd ?? summary?.workspacePath
                _ = try await session.ai.sendPrompt(
                    sessionId: terminalID,
                    message: trimmed,
                    cwd: cwd,
                    attachments: attachments,
                    engine: eng,
                    model: activeModel.isEmpty ? nil : activeModel,
                    effort: activeEffort.isEmpty ? nil : activeEffort
                )
                if trimmed != "/clear", !agentsUsed.contains(eng) {
                    agentsUsed.append(eng)
                    session.applyLocalAgentUpdate(
                        sessionId: terminalID,
                        agent: "\(eng)-ui",
                        agentsUsed: agentsUsed
                    )
                }
                lastError = nil
                return
            } catch {
                isTurnRunning = false
                throw error
            }
        }

        if !attachments.isEmpty {
            for att in attachments {
                try await session.attachFileToTerminal(filename: att.filename, mimeType: att.mimeType, data: att.data, to: terminalID)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        if !trimmed.isEmpty {
            try send(trimmed)
        } else {
            try sendKey("\r")
        }
        fastPollUntil = Date().addingTimeInterval(5.0)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            await self?.refresh()
        }
    }

    func send(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let session else { return }
        let payload = trimmed.contains("\n") ? "\u{1b}[200~\(trimmed)\u{1b}[201~" : trimmed
        try session.sendRawInput(payload, to: terminalID)
        fastPollUntil = Date().addingTimeInterval(4.0)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, let session = self.session else { return }
            try? session.sendRawInput("\r", to: self.terminalID)
        }
        pendingPrompts.append(trimmed)
    }

    func answer(_ decision: IOSApprovalDecision) throws {
        guard let session else { return }
        if isStructuredAI, let perm = activePermission {
            let behavior = decision == .deny ? "deny" : "allow"
            activePermission = nil
            Task { [weak self] in
                guard let self else { return }
                try? await session.ai.resolvePermission(sessionId: self.terminalID, requestId: perm.requestId, behavior: behavior)
            }
            return
        }
        guard let keys = IOSApprovalKeys.keys(for: decision, agent: agent) else { return }
        try session.sendRawInput(keys, to: terminalID)
    }

    func stopTurn() async throws {
        guard let session else { throw RemoteAI.AIError.notConnected }
        pendingPrompts.removeAll()
        if isStructuredAI {
            isTurnRunning = false
            activePermission = nil
            try await session.ai.stop(sessionId: terminalID)
            return
        }
        try interrupt()
    }

    func interrupt() throws {
        guard let session else { return }
        pendingPrompts.removeAll()
        if isStructuredAI {
            isTurnRunning = false
            Task { [weak self] in
                guard let self else { return }
                try? await session.ai.stop(sessionId: self.terminalID)
            }
            return
        }
        let primary = IOSApprovalKeys.interrupt(agent: agent)
        try session.sendRawInput(primary, to: terminalID)
        if primary == "\u{1b}" {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard let self, let session = self.session, self.status?.state == .working else { return }
                try? session.sendRawInput("\u{03}", to: self.terminalID)
            }
        }
    }

    func sendKey(_ bytes: String) throws {
        try session?.sendRawInput(bytes, to: terminalID)
    }

    private func appendLocalTerminalOutput(title: String, text: String) {
        nextItemID += 1
        localSystemItems.append(TerminalSession.TranscriptItem(id: nextItemID, role: .terminal, title: title, text: text))
        rebuildTimelineEntries()
        lastUpdated = Date()
    }

    // MARK: Live AI Event Stream

    private func subscribeToAIEvents(on session: HostSession) {
        if aiSub != nil { return }
        aiSub = session.ai.subscribe { [weak self] wire in
            guard let self, wire.sessionId == self.terminalID else { return }
            self.applyStructuredEvent(wire)
        }
    }

    func isFavoriteModel(engine: String, model: String) -> Bool {
        let key = RemoteAI.FavoriteModel(engine: engine, model: model).compositeKey
        return favoriteModels.contains { $0.compositeKey == key }
    }

    func toggleFavoriteModel(engine: String, model: String) {
        let target = RemoteAI.FavoriteModel(engine: engine, model: model)
        guard !target.engine.isEmpty, !target.model.isEmpty else { return }
        let currentlyFav = favoriteModels.contains { $0.compositeKey == target.compositeKey }
        let nextFav = !currentlyFav
        if nextFav {
            favoriteModels.append(target)
        } else {
            favoriteModels.removeAll { $0.compositeKey == target.compositeKey }
        }
        Self.saveCachedFavorites(favoriteModels)
        guard let session, session.phase == .connected else { return }
        Task { [weak self] in
            if let synced = try? await session.ai.setFavoriteModel(engine: target.engine, model: target.model, favorite: nextFav) {
                self?.favoriteModels = synced
                Self.saveCachedFavorites(synced)
            }
        }
    }

    private static let favoritesDefaultsKey = "tao.favoriteModels.v1"

    private static func loadCachedFavorites() -> [RemoteAI.FavoriteModel] {
        guard let data = UserDefaults.standard.data(forKey: favoritesDefaultsKey),
              let decoded = try? JSONDecoder().decode([RemoteAI.FavoriteModel].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveCachedFavorites(_ favorites: [RemoteAI.FavoriteModel]) {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: favoritesDefaultsKey)
        }
    }

    private func subscribeToProviderUpdates(on session: HostSession) {
        if favoritesSub == nil {
            favoritesSub = session.ai.subscribeFavoritesUpdated { [weak self] favorites in
                guard let self else { return }
                self.favoriteModels = favorites
                Self.saveCachedFavorites(favorites)
            }
        }
        if providersSub != nil { return }
        providersSub = session.ai.subscribeProvidersUpdated { [weak self] providers in
            guard let self, !providers.isEmpty else { return }
            self.availableProviders = providers
            if let eng = self.engineId,
               let activeProv = providers.first(where: { $0.engine.caseInsensitiveCompare(eng) == .orderedSame }),
               !activeProv.modelOptions.isEmpty {
                self.modelOptions = activeProv.modelOptions
            }
        }
    }

    private func rebuildFromStructuredEvents(_ events: [RemoteAI.WireEvent], preservingVisibleHistory: Bool = false) {
        let retained = preservingVisibleHistory ? items : []
        let retainedTools = preservingVisibleHistory ? toolItemIndexByCallID : [:]
        items.removeAll(keepingCapacity: true)
        toolItemIndexByCallID.removeAll(keepingCapacity: true)
        nextItemID = 1
        for ev in events {
            applyStructuredEvent(ev, isReplay: true)
        }
        if items.isEmpty, !retained.isEmpty, !events.contains(where: { $0.event == "conversation_reset" }) {
            items = retained
            nextItemID = retained.map(\.id).max() ?? 1
            toolItemIndexByCallID = retainedTools
            return
        }
        rebuildTimelineEntries()
        truncated = structuredHasMore
        totalCount = structuredHasMore ? max(items.count + max(oldestLoadedSeq - 1, 1), totalCount) : items.count
    }

    private func applyStructuredEvent(_ wire: RemoteAI.WireEvent, isReplay: Bool = false) {
        if !isReplay {
            if wire.event == "conversation_reset" {
                structuredEvents.removeAll()
                oldestLoadedSeq = 0
                structuredHasMore = false
            } else {
                structuredEvents.append(wire)
            }
        }
        let data = wire.data
        let eventTs: Double? = wire.timestamp
            ?? (data["timestamp"] as? NSNumber)?.doubleValue
            ?? (isReplay ? nil : Date().timeIntervalSince1970 * 1000.0)
        var itemsChanged = false
        switch wire.event {
        case "conversation_reset":
            items.removeAll()
            localSystemItems.removeAll()
            toolItemIndexByCallID.removeAll()
            pendingPrompts.removeAll()
            isTurnRunning = data["isTurnRunning"] as? Bool == true
            activePermission = nil
            lastError = nil
            itemsChanged = true

        case "init":
            let initEngine = RemoteAI.normalizedEngine(from: data["engine"] as? String)
            if !isReplay,
               let override = RemoteAI.normalizedEngine(from: activeEngineOverride),
               let initEng = initEngine,
               initEng != override {
                return
            }
            if let opts = data["modelOptions"] {
                let parsed = RemoteAI.parseModelOptions(opts)
                if !parsed.isEmpty { modelOptions = parsed }
            }
            if (!hasExplicitModelSelection || activeModel.isEmpty),
               let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }
            if (!hasExplicitModelSelection || activeEffort.isEmpty),
               let e = data["effort"] as? String, !e.isEmpty {
                activeEffort = e
            }
            if let pm = data["permissionMode"] as? String, !pm.isEmpty {
                permissionMode = pm
            }
            if (activeEngineOverride == nil || !hasExplicitModelSelection),
               let eng = data["engine"] as? String, !eng.isEmpty {
                activeEngineOverride = eng
            }
            if let used = data["agentsUsed"] as? [String], !used.isEmpty {
                agentsUsed = used
            }

        case "provider_switched":
            if let toEng = data["toEngine"] as? String, !toEng.isEmpty {
                activeEngineOverride = toEng
            }
            if let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }

        case "options_changed":
            if let m = data["model"] as? String, !m.isEmpty {
                activeModel = m
            }
            if let e = data["effort"] as? String, !e.isEmpty {
                activeEffort = e
            }
            if let pm = data["mode"] as? String, !pm.isEmpty {
                permissionMode = pm
            }

        case "user_message":
            let text = (data["text"] as? String) ?? ""
            if !text.isEmpty {
                nextItemID += 1
                items.append(TerminalSession.TranscriptItem(id: nextItemID, role: .user, text: text, timestamp: eventTs))
                pendingPrompts = Self.unconfirmed(pendingPrompts, against: items)
                itemsChanged = true
            }
            if !isReplay { isTurnRunning = true }

        case "thinking":
            let chunk = (data["text"] as? String) ?? ""
            guard !chunk.isEmpty else { return }
            if let last = items.last, last.role == .thinking {
                items[items.count - 1] = TerminalSession.TranscriptItem(
                    id: last.id, role: .thinking, title: last.title, text: last.text + chunk,
                    timestamp: last.timestamp ?? eventTs
                )
            } else {
                nextItemID += 1
                items.append(TerminalSession.TranscriptItem(id: nextItemID, role: .thinking, text: chunk, timestamp: eventTs))
            }
            itemsChanged = true
            if !isReplay { isTurnRunning = true }

        case "delta":
            let chunk = (data["text"] as? String) ?? ""
            guard !chunk.isEmpty else { return }
            if let last = items.last, last.role == .assistant {
                items[items.count - 1] = TerminalSession.TranscriptItem(
                    id: last.id, role: .assistant, title: last.title, text: last.text + chunk,
                    timestamp: last.timestamp ?? eventTs
                )
            } else {
                nextItemID += 1
                items.append(TerminalSession.TranscriptItem(id: nextItemID, role: .assistant, text: chunk, timestamp: eventTs))
            }
            itemsChanged = true
            if !isReplay { isTurnRunning = true }

        case "tool_start", "tool_use", "tool_child":
            let callId = (data["id"] as? String) ?? UUID().uuidString
            let name = (data["name"] as? String) ?? "tool"
            let summary = Self.summarizeToolInput(data["input"])
            let initialStatus = isReplay ? "done" : "running"
            if let existingIdx = toolItemIndexByCallID[callId], existingIdx < items.count {
                let prev = items[existingIdx]
                items[existingIdx] = TerminalSession.TranscriptItem(
                    id: prev.id, role: .tool, title: name,
                    text: summary.isEmpty ? prev.text : summary, detail: prev.detail,
                    timestamp: prev.timestamp ?? eventTs, status: prev.status ?? initialStatus
                )
            } else {
                nextItemID += 1
                toolItemIndexByCallID[callId] = items.count
                items.append(TerminalSession.TranscriptItem(
                    id: nextItemID, role: .tool, title: name, text: summary,
                    timestamp: eventTs, status: initialStatus
                ))
            }
            itemsChanged = true
            if !isReplay { isTurnRunning = true }

        case "tool_result", "tool_result_child":
            let callId = (data["id"] as? String) ?? ""
            let errText = (data["error"] as? String) ?? ""
            let output = !errText.isEmpty ? errText : ((data["output"] as? String) ?? "")
            let statusStr: String = {
                if !errText.isEmpty || (data["status"] as? String) == "error" { return "error" }
                if let s = data["status"] as? String, !s.isEmpty { return s }
                return "done"
            }()
            if !callId.isEmpty, let idx = toolItemIndexByCallID[callId], idx < items.count {
                let prev = items[idx]
                items[idx] = TerminalSession.TranscriptItem(
                    id: prev.id, role: .tool, title: prev.title, text: prev.text,
                    detail: output.isEmpty ? prev.detail : output,
                    timestamp: prev.timestamp ?? eventTs, status: statusStr
                )
                itemsChanged = true
            } else if !output.isEmpty {
                nextItemID += 1
                let name = (data["name"] as? String) ?? "tool"
                items.append(TerminalSession.TranscriptItem(
                    id: nextItemID, role: .tool, title: name, text: name, detail: output,
                    timestamp: eventTs, status: statusStr
                ))
                itemsChanged = true
            }

        case "diff":
            let patch = (data["patch"] as? String) ?? ""
            let content = (data["content"] as? String) ?? ""
            let diffBody = (!patch.isEmpty ? patch : content).trimmingCharacters(in: .whitespacesAndNewlines)
            if !diffBody.isEmpty {
                let file = (data["file"] as? String) ?? ""
                if let last = items.last, last.role == .tool {
                    let combined = (last.detail?.isEmpty == false) ? "\(last.detail!)\n\n\(diffBody)" : diffBody
                    items[items.count - 1] = TerminalSession.TranscriptItem(
                        id: last.id, role: .tool, title: last.title, text: last.text,
                        detail: String(combined.prefix(4000)),
                        timestamp: last.timestamp ?? eventTs, status: last.status ?? "done"
                    )
                } else {
                    nextItemID += 1
                    items.append(TerminalSession.TranscriptItem(
                        id: nextItemID, role: .tool, title: "Diff",
                        text: file.isEmpty ? "File change" : file,
                        detail: String(diffBody.prefix(4000)),
                        timestamp: eventTs, status: "done"
                    ))
                }
                itemsChanged = true
            }

        case "permission_request":
            activePermission = RemoteAI.parsePermission(data)

        case "permission_resolved":
            activePermission = nil

        case "ansi":
            let chunk = (data["chunk"] as? String) ?? ""
            let cleaned = Self.stripAnsi(chunk).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                if let last = items.last, last.role == .terminal, last.title == "Output" {
                    items[items.count - 1] = TerminalSession.TranscriptItem(id: last.id, role: .terminal, title: "Output", text: last.text + "\n" + cleaned)
                } else {
                    nextItemID += 1
                    items.append(TerminalSession.TranscriptItem(id: nextItemID, role: .terminal, title: "Output", text: cleaned))
                }
                itemsChanged = true
            }

        case "cli_event":
            if let text = Self.extractCliEventText(data), !text.isEmpty {
                nextItemID += 1
                let title = (data["subtype"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "CLI"
                items.append(TerminalSession.TranscriptItem(id: nextItemID, role: .terminal, title: title, text: text))
                itemsChanged = true
            }

        case "error", "prompt_refused":
            let msg = (data["message"] as? String) ?? (data["reason"] as? String) ?? "An error occurred."
            if !msg.isEmpty {
                lastError = msg
                nextItemID += 1
                items.append(TerminalSession.TranscriptItem(id: nextItemID, role: .terminal, title: "Error", text: msg))
                itemsChanged = true
            }
            isTurnRunning = false

        case "stopped", "turn_complete":
            isTurnRunning = false
            activePermission = nil
            pendingPrompts.removeAll()
            if data["isError"] as? Bool == true, let result = data["result"] as? String, !result.isEmpty {
                lastError = result
            }

        default:
            break
        }
        if !isReplay && itemsChanged {
            rebuildTimelineEntries()
        }
        if itemsChanged {
            totalCount = items.count
            lastUpdated = Date()
        }
    }

    private nonisolated static func summarizeToolInput(_ raw: Any?) -> String {
        guard let dict = raw as? [String: Any] else { return "" }
        for key in ["command", "CommandLine", "file_path", "AbsolutePath", "TargetFile", "path", "Path", "query", "Query", "pattern"] {
            if let s = dict[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            }
        }
        if let json = try? JSONSerialization.data(withJSONObject: dict),
           let s = String(data: json, encoding: .utf8) {
            return String(s.prefix(180))
        }
        return ""
    }

    private nonisolated static func extractCliEventText(_ data: [String: Any]) -> String? {
        if let rec = data["record"] as? [String: Any] {
            if let msg = rec["message"] as? String, !msg.isEmpty { return msg }
            if let out = rec["stdout"] as? String, !out.isEmpty { return stripAnsi(out) }
            if let content = rec["content"] as? String, content.contains("<local-command-stdout>") {
                let stripped = content
                    .replacingOccurrences(of: "<local-command-stdout>", with: "")
                    .replacingOccurrences(of: "</local-command-stdout>", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return stripped.isEmpty ? nil : stripAnsi(stripped)
            }
        }
        return nil
    }

    private nonisolated static func stripAnsi(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
    }

    private nonisolated static func unconfirmed(_ pending: [String], against items: [TerminalSession.TranscriptItem]) -> [String] {
        guard !pending.isEmpty else { return [] }
        let recentUser = items.suffix(40).filter { $0.role == .user }.map { normalize($0.text) }
        return pending.filter { prompt in
            let p = normalize(prompt)
            return !recentUser.contains { $0 == p || $0.hasPrefix(p) || p.hasPrefix($0) && !$0.isEmpty }
        }
    }

    private nonisolated static func normalize(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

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
