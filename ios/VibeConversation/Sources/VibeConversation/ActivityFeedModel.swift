import Foundation
import VibeTransport

/// One task/checklist item extracted from agent progress tools (`TodoWrite`, `TaskCreate`/`TaskUpdate`,
/// `update_plan`, `update_steps`), powering the 1:1 T3 Code Task Progress Panel.
public struct TaskProgressStep: Identifiable, Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case pending
        case inProgress
        case completed
    }

    public let id: String
    public let content: String
    public let activeForm: String?
    public let status: Status

    public init(id: String, content: String, activeForm: String? = nil, status: Status) {
        self.id = id
        self.content = content
        self.activeForm = activeForm
        self.status = status
    }

    public var displayText: String {
        if status == .inProgress, let activeForm, !activeForm.isEmpty {
            return activeForm
        }
        return content
    }
}

/// One proposed implementation plan extracted from `ExitPlanMode`, `write_plan`, or `<proposed_plan>` blocks,
/// powering the 1:1 T3 Code `ProposedPlanCard`.
public struct ProposedPlan: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let markdown: String
    public let timestamp: Double?

    public init(id: String, title: String, markdown: String, timestamp: Double? = nil) {
        self.id = id
        self.title = title
        self.markdown = markdown
        self.timestamp = timestamp
    }
}

/// A grouped turn work log containing consecutive reasoning (`thinking`) and tool activity (`tool`) items,
/// matching T3 Code's `WorkLog.tsx` + `TimelineWorkGroupRows.tsx` + `AgentElapsed.tsx`.
public struct WorkLogGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let items: [TerminalSession.TranscriptItem]
    public let startedAt: Double?
    public let endedAt: Double?
    public let isRunning: Bool

    public init(
        id: String,
        items: [TerminalSession.TranscriptItem],
        startedAt: Double? = nil,
        endedAt: Double? = nil,
        isRunning: Bool = false
    ) {
        self.id = id
        self.items = items
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.isRunning = isRunning
    }

    public var toolCount: Int {
        items.filter { $0.role == .tool }.count
    }

    public var thinkingCount: Int {
        items.filter { $0.role == .thinking }.count
    }

    public var hasErrors: Bool {
        items.contains { $0.status == "error" }
    }

    /// Formats an elapsed duration in seconds matching T3 Code `AgentElapsed.tsx` / `orchestrationTimingCopy.ts` (`formatDuration`):
    /// `< 60s` -> `"12s"`, `>= 60s` -> `"1m 23s"`, `>= 3600s` -> `"1h 2m"`.
    public static func formatElapsed(seconds rawSeconds: TimeInterval) -> String {
        let total = max(0, Int(rawSeconds.rounded(.down)))
        if total < 60 {
            return "\(total)s"
        }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return seconds > 0 ? "\(minutes)m \(seconds)s" : "\(minutes)m"
    }

    /// Locale-aware duration string matching T3 Code's `WorkingTimer` (`已工作 12秒` / `Working for 12s`)
    /// and settled `TurnFoldTimelineRow` (`已工作 3.4秒` / `Worked for 3.4s`).
    public static func formatLocalizedElapsed(
        seconds rawSeconds: TimeInterval,
        settled: Bool = false,
        locale: Locale = AppText.locale
    ) -> String {
        let language = locale.language.languageCode?.identifier ?? locale.identifier
        let isZh = language == "zh" && locale.language.script?.identifier != "Hant"
        let clamped = max(0, rawSeconds)
        // Chinese and English are written out by hand; every other language is formatted by the system in its own locale.
        if !isZh && language != "en" { return formatElapsed(seconds: clamped, settled: settled, locale: locale) }
        if settled && clamped > 0.05 && clamped < 10.0 {
            let oneDec = String(format: "%.1f", clamped)
            return isZh ? "\(oneDec)秒" : "\(oneDec)s"
        }
        let total = max(0, Int(clamped.rounded(.down)))
        if total < 60 {
            return isZh ? "\(total)秒" : "\(total)s"
        }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            if isZh {
                return minutes > 0 ? "\(hours)小时\(minutes)分" : "\(hours)小时"
            }
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if isZh {
            return seconds > 0 ? "\(minutes)分\(seconds)秒" : "\(minutes)分"
        }
        return seconds > 0 ? "\(minutes)m \(seconds)s" : "\(minutes)m"
    }

    private static func formatElapsed(seconds clamped: TimeInterval, settled: Bool, locale: Locale) -> String {
        if settled && clamped > 0.05 && clamped < 10.0 {
            return Duration.seconds(clamped).formatted(
                Duration.UnitsFormatStyle(allowedUnits: [.seconds], width: .narrow, fractionalPart: .show(length: 1)).locale(locale))
        }
        let total = max(0, Int(clamped.rounded(.down)))
        let units: Set<Duration.UnitsFormatStyle.Unit> = total < 60 ? [.seconds] : total < 3600 ? [.minutes, .seconds] : [.hours, .minutes]
        return Duration.seconds(total).formatted(Duration.UnitsFormatStyle(allowedUnits: units, width: .narrow).locale(locale))
    }

    /// Computes completed elapsed duration in seconds when both start and end timestamps exist.
    public var completedDurationSeconds: TimeInterval? {
        guard let s = startedAt, let e = endedAt, e > s else { return nil }
        let diffSec = (e - s) / 1000.0
        guard diffSec >= 0.1, diffSec < 24 * 3600 else { return nil }
        return diffSec
    }
}

/// Pure parsers extracting live Task Progress steps & Proposed Plans from transcript/tool events.
public enum ActivityFeedParser {
    private static let todoToolNames: Set<String> = [
        "todowrite", "todo_write", "todo_list", "todo", "update_plan", "update_steps"
    ]
    private static let taskCreateNames: Set<String> = ["taskcreate", "task_create"]
    private static let taskUpdateNames: Set<String> = ["taskupdate", "task_update"]
    private static let planToolNames: Set<String> = ["exitplanmode", "write_plan"]

    /// Extracts task progress strictly from the CURRENT turn (after the latest user message), settling any
    /// leftover `.inProgress` items to `.pending` when the turn is no longer active so stopped turns never spin.
    public static func extractCurrentTurnTaskProgress(
        from items: [TerminalSession.TranscriptItem],
        isTurnActive: Bool
    ) -> [TaskProgressStep] {
        let turnSlice: [TerminalSession.TranscriptItem]
        if let lastUserIdx = items.lastIndex(where: { $0.role == .user }) {
            turnSlice = Array(items[(lastUserIdx + 1)...])
        } else {
            turnSlice = items
        }
        let raw = extractTaskProgress(from: turnSlice)
        guard !isTurnActive else { return raw }
        return raw.map { step in
            guard step.status == .inProgress else { return step }
            return TaskProgressStep(id: step.id, content: step.content, activeForm: step.activeForm, status: .pending)
        }
    }

    /// Extracts structured checklist steps from a single todo/plan tool item for T3 Code inline `WorkLogEntryRow` inspection.
    public static func extractToolSteps(
        from item: TerminalSession.TranscriptItem,
        isTurnActive: Bool = false
    ) -> [TaskProgressStep]? {
        guard item.role == .tool else { return nil }
        let name = (item.title ?? "").lowercased()
        guard todoToolNames.contains(name),
              let raw = item.rawInput,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let parsed = parseStepsArray(from: obj)
        guard !parsed.isEmpty else { return nil }
        let allowRunning = isTurnActive || item.status == "running"
        if allowRunning { return parsed }
        return parsed.map { step in
            guard step.status == .inProgress else { return step }
            return TaskProgressStep(id: step.id, content: step.content, activeForm: step.activeForm, status: .pending)
        }
    }

    /// Extracts the latest task progress checklist across all transcript items.
    public static func extractTaskProgress(from items: [TerminalSession.TranscriptItem]) -> [TaskProgressStep] {
        var latestSteps: [TaskProgressStep] = []
        var incrementalTasks: [String: TaskProgressStep] = [:]
        var incrementalOrder: [String] = []

        for item in items where item.role == .tool {
            let name = (item.title ?? "").lowercased()
            guard let raw = item.rawInput, let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if todoToolNames.contains(name) {
                let parsed = parseStepsArray(from: obj)
                if !parsed.isEmpty {
                    latestSteps = parsed
                    incrementalTasks.removeAll()
                    incrementalOrder.removeAll()
                }
            } else if taskCreateNames.contains(name) {
                let id = (obj["id"] as? String) ?? (obj["taskId"] as? String) ?? "task-\(item.id)"
                let subject = (obj["subject"] as? String)
                    ?? (obj["title"] as? String)
                    ?? (obj["content"] as? String)
                    ?? ""
                let activeForm = obj["activeForm"] as? String
                if !subject.isEmpty {
                    let step = TaskProgressStep(
                        id: id,
                        content: subject,
                        activeForm: activeForm,
                        status: parseStatus(obj["status"] as? String)
                    )
                    if incrementalTasks[id] == nil { incrementalOrder.append(id) }
                    incrementalTasks[id] = step
                    latestSteps = incrementalOrder.compactMap { incrementalTasks[$0] }
                }
            } else if taskUpdateNames.contains(name) {
                let id = (obj["taskId"] as? String) ?? (obj["id"] as? String) ?? ""
                guard !id.isEmpty else { continue }
                let statusStr = (obj["status"] as? String)?.lowercased()
                if statusStr == "deleted" {
                    incrementalTasks.removeValue(forKey: id)
                    incrementalOrder.removeAll { $0 == id }
                    latestSteps = incrementalOrder.compactMap { incrementalTasks[$0] }
                    continue
                }
                if let existing = incrementalTasks[id] {
                    let updated = TaskProgressStep(
                        id: id,
                        content: (obj["subject"] as? String) ?? (obj["title"] as? String) ?? existing.content,
                        activeForm: (obj["activeForm"] as? String) ?? existing.activeForm,
                        status: statusStr != nil ? parseStatus(statusStr) : existing.status
                    )
                    incrementalTasks[id] = updated
                    latestSteps = incrementalOrder.compactMap { incrementalTasks[$0] }
                }
            }
        }
        return latestSteps
    }

    /// Parses a `TodoWrite` / `update_plan` / `update_steps` JSON payload into ordered `TaskProgressStep`s.
    public static func parseStepsArray(from obj: [String: Any]) -> [TaskProgressStep] {
        let rawList = (obj["todos"] as? [[String: Any]])
            ?? (obj["steps"] as? [[String: Any]])
            ?? (obj["plan"] as? [[String: Any]])
            ?? []
        return rawList.enumerated().compactMap { idx, row in
            let text = ((row["content"] as? String)
                ?? (row["title"] as? String)
                ?? (row["step"] as? String)
                ?? (row["description"] as? String)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let activeForm = (row["activeForm"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = (row["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "step-\(idx)"
            return TaskProgressStep(
                id: id,
                content: text,
                activeForm: activeForm?.isEmpty == true ? nil : activeForm,
                status: parseStatus(row["status"] as? String)
            )
        }
    }

    /// Extracts a proposed plan from an `ExitPlanMode` / `write_plan` tool item or `<proposed_plan>` assistant text.
    public static func extractProposedPlan(from item: TerminalSession.TranscriptItem) -> ProposedPlan? {
        if item.role == .tool, planToolNames.contains((item.title ?? "").lowercased()) {
            if let raw = item.rawInput, let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let md = ((obj["plan"] as? String) ?? (obj["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !md.isEmpty {
                    return ProposedPlan(
                        id: "plan-\(item.id)",
                        title: extractPlanTitle(from: md),
                        markdown: md,
                        timestamp: item.timestamp
                    )
                }
            }
            if let detail = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines), detail.count > 40 {
                return ProposedPlan(
                    id: "plan-\(item.id)",
                    title: extractPlanTitle(from: detail),
                    markdown: detail,
                    timestamp: item.timestamp
                )
            }
        }
        if item.role == .assistant,
           let start = item.text.range(of: "<proposed_plan>"),
           let end = item.text.range(of: "</proposed_plan>", range: start.upperBound..<item.text.endIndex) {
            let md = String(item.text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !md.isEmpty {
                return ProposedPlan(
                    id: "plan-\(item.id)",
                    title: extractPlanTitle(from: md),
                    markdown: md,
                    timestamp: item.timestamp
                )
            }
        }
        return nil
    }

    public static func extractPlanTitle(from markdown: String) -> String {
        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                let cleaned = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return AppText.string("Implementation Plan")
    }

    /// Extracts a live-evolving preview of an actively streaming `thinking` trace (modeled on T3 Code's
    /// `LiveWorkEntryTimelineRow` + `liveThoughtLine`): surfaces the latest non-empty paragraph/lines as tokens
    /// stream in so long reasoning phases never freeze on the first 90 characters.
    public static func liveThoughtPreview(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let paragraphs = trimmed
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
        let latest = paragraphs.last ?? trimmed
        let cleaned = latest
            .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 340 { return cleaned }
        return "…" + String(cleaned.suffix(340))
    }

    /// Concise single-line summary for a settled `Thought` row (matching T3 Code `liveThoughtLine`).
    public static func settledThoughtSummary(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let boldRange = trimmed.range(of: #"^\*\*([^*]+)\*\*"#, options: .regularExpression) {
            let heading = trimmed[boldRange].replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !heading.isEmpty { return heading }
        }
        let firstLine = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") } ?? ""
        return firstLine
            .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    private static func parseStatus(_ raw: String?) -> TaskProgressStep.Status {
        switch (raw ?? "").lowercased() {
        case "completed", "done", "finished", "checked":
            return .completed
        case "in_progress", "inprogress", "running", "active":
            return .inProgress
        default:
            return .pending
        }
    }
}
