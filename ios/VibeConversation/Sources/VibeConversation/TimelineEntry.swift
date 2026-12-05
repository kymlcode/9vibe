import Foundation
import VibeTransport

/// Consecutive activity items folded into T3 Code work logs & proposed plans so long agent turns stay crisp and scannable.
public enum TimelineEntry: Identifiable, Equatable {
    case message(TerminalSession.TranscriptItem)
    case tools([TerminalSession.TranscriptItem])
    case workLog(WorkLogGroup)
    case plan(ProposedPlan)

    public var id: String {
        switch self {
        case .message(let item): "m\(item.id)"
        case .tools(let items): "t\(items.first?.id ?? 0)-\(items.count)"
        case .workLog(let group): group.id
        case .plan(let plan): plan.id
        }
    }

    /// Legacy grouping helper kept for existing callers & unit tests.
    public static func build(_ items: [TerminalSession.TranscriptItem]) -> [TimelineEntry] {
        var out: [TimelineEntry] = []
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

    /// 1:1 T3 Code Activity Feed builder:
    /// Groups consecutive reasoning (`thinking`) and tool activity (`tool`) into collapsible `WorkLogGroup`s
    /// with start/end elapsed timestamps, marks the active trailing work log as live while `isTurnRunning`,
    /// and promotes `ExitPlanMode` / `<proposed_plan>` blocks into dedicated `ProposedPlan` cards.
    public static func buildActivityFeed(
        _ items: [TerminalSession.TranscriptItem],
        isTurnRunning: Bool = false
    ) -> [TimelineEntry] {
        var out: [TimelineEntry] = []
        var workRun: [TerminalSession.TranscriptItem] = []
        var pendingPlans: [ProposedPlan] = []
        var lastUserTs: Double? = nil

        func flushWork(endedBy nextTs: Double?, isTailRunning: Bool) {
            guard !workRun.isEmpty else { return }
            let startTs = workRun.compactMap(\.timestamp).min() ?? lastUserTs
            let endTs = nextTs ?? workRun.compactMap(\.timestamp).max()
            let groupId = "w\(workRun.first?.id ?? 0)"
            out.append(.workLog(WorkLogGroup(
                id: groupId,
                items: workRun,
                startedAt: startTs,
                endedAt: isTailRunning ? nil : endTs,
                isRunning: isTailRunning
            )))
            workRun.removeAll(keepingCapacity: true)
            for plan in pendingPlans {
                out.append(.plan(plan))
            }
            pendingPlans.removeAll(keepingCapacity: true)
        }

        for item in items {
            switch item.role {
            case .thinking, .tool:
                workRun.append(item)
                if let plan = ActivityFeedParser.extractProposedPlan(from: item) {
                    pendingPlans.append(plan)
                }
            case .user:
                flushWork(endedBy: item.timestamp, isTailRunning: false)
                lastUserTs = item.timestamp
                out.append(.message(item))
            case .assistant:
                flushWork(endedBy: item.timestamp, isTailRunning: false)
                if let plan = ActivityFeedParser.extractProposedPlan(from: item) {
                    // Strip the raw <proposed_plan> XML wrapper if prose also surrounds it.
                    let stripped = item.text.replacingOccurrences(
                        of: #"<proposed_plan>[\s\S]*?</proposed_plan>"#,
                        with: "",
                        options: .regularExpression
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !stripped.isEmpty {
                        out.append(.message(TerminalSession.TranscriptItem(
                            id: item.id,
                            role: .assistant,
                            title: item.title,
                            text: stripped,
                            detail: item.detail,
                            timestamp: item.timestamp
                        )))
                    }
                    out.append(.plan(plan))
                } else {
                    out.append(.message(item))
                }
            case .terminal:
                flushWork(endedBy: item.timestamp, isTailRunning: false)
                out.append(.message(item))
            }
        }
        flushWork(endedBy: nil, isTailRunning: isTurnRunning)
        return out
    }
}
