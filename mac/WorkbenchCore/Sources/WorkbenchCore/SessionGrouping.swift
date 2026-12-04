import Foundation
import VibeTransport

/// The sidebar's lifecycle sections (T3-style): what needs the person first, then what is running, then what finished.
public enum SessionSection: String, CaseIterable, Identifiable, Sendable {
    case needsInput
    case working
    case done
    case idle

    public var id: String { rawValue }
}

public struct SessionRow: Identifiable, Equatable, Sendable {
    public let computerID: UUID
    public let summary: TerminalSession.Summary
    public let status: TerminalSession.AgentStatus?
    public let agent: AgentKind?

    public var id: String { "\(computerID.uuidString):\(summary.id)" }
    public var terminalID: String { summary.id }

    public init(computerID: UUID, summary: TerminalSession.Summary, status: TerminalSession.AgentStatus?) {
        self.computerID = computerID
        self.summary = summary
        self.status = status
        self.agent = AgentKind.resolve(summary.agent) ?? AgentKind.resolve(status?.tool)
    }

    public var section: SessionSection {
        switch status?.state {
        case .blocked: .needsInput
        case .working: .working
        case .done: .done
        case .idle, .sleep, .none: .idle
        }
    }

    /// Folder the session runs in, for grouping and for the review panel.
    public var folder: String? { summary.cwd ?? summary.workspacePath }

    public var ownBranch: String? { summary.ownBranch }
    public var taskFolder: RemoteGit.Worktree? { summary.taskFolder }
}

public enum SessionGrouping {
    /// Rows by section in display order; inside a section, the newest first (sessions without a date keep host order).
    public static func sections(_ rows: [SessionRow]) -> [(section: SessionSection, rows: [SessionRow])] {
        SessionSection.allCases.compactMap { section in
            let inSection = rows.enumerated().filter { $0.element.section == section }
                .sorted { lhs, rhs in
                    let l = lhs.element.summary.createdAt ?? 0, r = rhs.element.summary.createdAt ?? 0
                    return l != r ? l > r : lhs.offset < rhs.offset
                }
                .map(\.element)
            return inSection.isEmpty ? nil : (section, inSection)
        }
    }

    /// Case-insensitive match on the session name, folder, agent and status message (the ⌘K palette and sidebar filter).
    public static func filter(_ rows: [SessionRow], query: String) -> [SessionRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return rows }
        return rows.filter { row in
            [row.summary.name, row.folder, row.agent?.displayName, row.status?.message, row.ownBranch]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    /// How many sessions wait for the person (the Dock badge).
    public static func attentionCount(_ rows: [SessionRow]) -> Int {
        rows.filter { $0.section == .needsInput }.count
    }

    /// A workspace folder group in the sidebar, matching the iOS app's `HomeHubView.SessionGroup`.
    public struct WorkspaceGroup: Identifiable, Equatable, Sendable {
        public let id: String
        public let workspaceId: String?
        public let title: String
        public let path: String?
        public let rows: [SessionRow]

        public init(id: String, workspaceId: String?, title: String, path: String?, rows: [SessionRow]) {
            self.id = id
            self.workspaceId = workspaceId
            self.title = title
            self.path = path
            self.rows = rows
        }
    }

    /// Groups sessions by host workspaces (matching iOS `HomeHubView.groupedSessions`), with ungrouped terminals
    /// collected in a fallback group ("Workspace" when no workspaces exist, or "Other terminals" otherwise).
    public static func byWorkspace(
        rows: [SessionRow],
        workspaces: [TerminalSession.HostWorkspace],
        emptyWorkspaceTitle: String = "Workspace",
        otherTerminalsTitle: String = "Other terminals"
    ) -> [WorkspaceGroup] {
        var result: [WorkspaceGroup] = []
        var claimed = Set<String>()
        for ws in workspaces {
            let matching = rows.filter { $0.summary.workspaceId == ws.id }
            for r in matching { claimed.insert(r.terminalID) }
            result.append(WorkspaceGroup(id: ws.id, workspaceId: ws.id, title: ws.name, path: ws.path, rows: matching))
        }
        let ungrouped = rows.filter { !claimed.contains($0.terminalID) }
        if !ungrouped.isEmpty || result.isEmpty {
            let fallbackTitle = result.isEmpty ? emptyWorkspaceTitle : otherTerminalsTitle
            result.append(WorkspaceGroup(id: "__other__", workspaceId: nil, title: fallbackTitle, path: nil, rows: ungrouped))
        }
        return result
    }
}
