package cc.ninevibe.conversation

import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.JsonMaps
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import org.json.JSONObject

/** One task/checklist item extracted from agent progress tools (`TodoWrite`, `TaskCreate`/`TaskUpdate`, `update_plan`, `update_steps`). */
data class TaskProgressStep(
    val id: String,
    val content: String,
    val activeForm: String? = null,
    val status: Status,
) {
    enum class Status { Pending, InProgress, Completed }

    val displayText: String
        get() = if (status == Status.InProgress && !activeForm.isNullOrEmpty()) activeForm else content
}

/** One proposed implementation plan extracted from `ExitPlanMode`, `write_plan`, or `<proposed_plan>` blocks. */
data class ProposedPlan(val id: String, val title: String, val markdown: String, val timestamp: Double? = null)

/** A grouped turn work log containing consecutive reasoning (`thinking`) and tool activity (`tool`) items. */
data class WorkLogGroup(
    val id: String,
    val items: List<TranscriptItem>,
    val startedAt: Double? = null,
    val endedAt: Double? = null,
    val isRunning: Boolean = false,
) {
    val toolCount: Int get() = items.count { it.role == TranscriptItem.Role.Tool }
    val thinkingCount: Int get() = items.count { it.role == TranscriptItem.Role.Thinking }
    val hasErrors: Boolean get() = items.any { it.status == "error" }

    /** Elapsed time in seconds when both start and end timestamps exist. */
    val completedDurationSeconds: Double?
        get() {
            val s = startedAt ?: return null
            val e = endedAt ?: return null
            if (e <= s) return null
            val diff = (e - s) / 1000.0
            if (diff < 0.1 || diff >= 24 * 3600) return null
            return diff
        }

    companion object {
        /** `< 60s` -> "12s", `>= 60s` -> "1m 23s", `>= 3600s` -> "1h 2m". */
        fun formatElapsed(seconds: Double): String {
            val total = maxOf(0, Math.floor(seconds).toInt())
            if (total < 60) return "${total}s"
            val hours = total / 3600
            val minutes = (total % 3600) / 60
            val secs = total % 60
            if (hours > 0) return if (minutes > 0) "${hours}h ${minutes}m" else "${hours}h"
            return if (secs > 0) "${minutes}m ${secs}s" else "${minutes}m"
        }

        /** Chinese and English are written out by hand (`已工作 12秒` / `Working for 12s`); any other language gets the English form. */
        fun formatLocalizedElapsed(seconds: Double, settled: Boolean = false, languageTag: String = AppText.languageTag): String {
            val tag = languageTag.lowercase()
            val isZh = tag.startsWith("zh") && !tag.contains("hant") && !tag.endsWith("-tw") && !tag.endsWith("-hk")
            val clamped = maxOf(0.0, seconds)
            if (settled && clamped > 0.05 && clamped < 10.0) {
                val oneDec = String.format(java.util.Locale.ROOT, "%.1f", clamped)
                return if (isZh) "${oneDec}秒" else "${oneDec}s"
            }
            val total = maxOf(0, Math.floor(clamped).toInt())
            if (total < 60) return if (isZh) "${total}秒" else "${total}s"
            val hours = total / 3600
            val minutes = (total % 3600) / 60
            val secs = total % 60
            if (hours > 0) {
                if (isZh) return if (minutes > 0) "${hours}小时${minutes}分" else "${hours}小时"
                return if (minutes > 0) "${hours}h ${minutes}m" else "${hours}h"
            }
            if (isZh) return if (secs > 0) "${minutes}分${secs}秒" else "${minutes}分"
            return if (secs > 0) "${minutes}m ${secs}s" else "${minutes}m"
        }
    }
}

/** Pure parsers extracting live Task Progress steps and Proposed Plans from transcript/tool events. */
object ActivityFeedParser {
    private val todoToolNames = setOf("todowrite", "todo_write", "todo_list", "todo", "update_plan", "update_steps")
    private val taskCreateNames = setOf("taskcreate", "task_create")
    private val taskUpdateNames = setOf("taskupdate", "task_update")
    private val planToolNames = setOf("exitplanmode", "write_plan")

    private fun parseObject(raw: String?): Map<String, Any?>? {
        if (raw == null) return null
        return try { JsonMaps.map(JSONObject(raw)) } catch (_: Exception) { null }
    }

    private fun settle(step: TaskProgressStep) =
        if (step.status == TaskProgressStep.Status.InProgress) step.copy(status = TaskProgressStep.Status.Pending) else step

    /**
     * Extracts task progress strictly from the CURRENT turn (after the latest user message), settling any leftover in-progress
     * items to pending when the turn is no longer active so stopped turns never spin.
     */
    fun extractCurrentTurnTaskProgress(items: List<TranscriptItem>, isTurnActive: Boolean): List<TaskProgressStep> {
        val lastUser = items.indexOfLast { it.role == TranscriptItem.Role.User }
        val slice = if (lastUser >= 0) items.subList(lastUser + 1, items.size) else items
        val raw = extractTaskProgress(slice)
        if (isTurnActive) return raw
        return raw.map(::settle)
    }

    /** The checklist of a single todo/plan tool item, for the inline inspection of a work log entry. */
    fun extractToolSteps(item: TranscriptItem, isTurnActive: Boolean = false): List<TaskProgressStep>? {
        if (item.role != TranscriptItem.Role.Tool) return null
        val name = (item.title ?: "").lowercase()
        if (name !in todoToolNames) return null
        val obj = parseObject(item.rawInput) ?: return null
        val parsed = parseStepsArray(obj)
        if (parsed.isEmpty()) return null
        val allowRunning = isTurnActive || item.status == "running"
        if (allowRunning) return parsed
        return parsed.map(::settle)
    }

    /** The latest task progress checklist across all transcript items. */
    fun extractTaskProgress(items: List<TranscriptItem>): List<TaskProgressStep> {
        var latest: List<TaskProgressStep> = emptyList()
        val tasks = HashMap<String, TaskProgressStep>()
        val order = ArrayList<String>()

        for (item in items) {
            if (item.role != TranscriptItem.Role.Tool) continue
            val name = (item.title ?: "").lowercase()
            val obj = parseObject(item.rawInput) ?: continue

            if (name in todoToolNames) {
                val parsed = parseStepsArray(obj)
                if (parsed.isNotEmpty()) {
                    latest = parsed
                    tasks.clear()
                    order.clear()
                }
            } else if (name in taskCreateNames) {
                val id = (obj["id"] as? String) ?: (obj["taskId"] as? String) ?: "task-${item.id}"
                val subject = (obj["subject"] as? String) ?: (obj["title"] as? String) ?: (obj["content"] as? String) ?: ""
                val activeForm = obj["activeForm"] as? String
                if (subject.isNotEmpty()) {
                    val step = TaskProgressStep(id, subject, activeForm, parseStatus(obj["status"] as? String))
                    if (tasks[id] == null) order.add(id)
                    tasks[id] = step
                    latest = order.mapNotNull { tasks[it] }
                }
            } else if (name in taskUpdateNames) {
                val id = (obj["taskId"] as? String) ?: (obj["id"] as? String) ?: ""
                if (id.isEmpty()) continue
                val statusStr = (obj["status"] as? String)?.lowercase()
                if (statusStr == "deleted") {
                    tasks.remove(id)
                    order.removeAll { it == id }
                    latest = order.mapNotNull { tasks[it] }
                    continue
                }
                val existing = tasks[id]
                if (existing != null) {
                    tasks[id] = TaskProgressStep(
                        id = id,
                        content = (obj["subject"] as? String) ?: (obj["title"] as? String) ?: existing.content,
                        activeForm = (obj["activeForm"] as? String) ?: existing.activeForm,
                        status = if (statusStr != null) parseStatus(statusStr) else existing.status,
                    )
                    latest = order.mapNotNull { tasks[it] }
                }
            }
        }
        return latest
    }

    /** Parses a `TodoWrite` / `update_plan` / `update_steps` JSON payload into ordered steps. */
    fun parseStepsArray(obj: Map<String, Any?>): List<TaskProgressStep> {
        val rawList = JsonMaps.rows(obj["todos"]) ?: JsonMaps.rows(obj["steps"]) ?: JsonMaps.rows(obj["plan"]) ?: emptyList()
        return rawList.mapIndexedNotNull { idx, row ->
            val text = ((row["content"] as? String) ?: (row["title"] as? String) ?: (row["step"] as? String)
                ?: (row["description"] as? String) ?: "").trim()
            if (text.isEmpty()) return@mapIndexedNotNull null
            val activeForm = (row["activeForm"] as? String)?.trim()
            val id = (row["id"] as? String)?.takeIf { it.isNotEmpty() } ?: "step-$idx"
            TaskProgressStep(id, text, if (activeForm.isNullOrEmpty()) null else activeForm, parseStatus(row["status"] as? String))
        }
    }

    /** A proposed plan from an `ExitPlanMode` / `write_plan` tool item or `<proposed_plan>` assistant text. */
    fun extractProposedPlan(item: TranscriptItem): ProposedPlan? {
        if (item.role == TranscriptItem.Role.Tool && (item.title ?: "").lowercase() in planToolNames) {
            val obj = parseObject(item.rawInput)
            if (obj != null) {
                val md = ((obj["plan"] as? String) ?: (obj["content"] as? String) ?: "").trim()
                if (md.isNotEmpty()) return ProposedPlan("plan-${item.id}", extractPlanTitle(md), md, item.timestamp)
            }
            val detail = item.detail?.trim()
            if (detail != null && detail.length > 40) return ProposedPlan("plan-${item.id}", extractPlanTitle(detail), detail, item.timestamp)
        }
        if (item.role == TranscriptItem.Role.Assistant) {
            val start = item.text.indexOf("<proposed_plan>")
            if (start >= 0) {
                val from = start + "<proposed_plan>".length
                val end = item.text.indexOf("</proposed_plan>", from)
                if (end >= 0) {
                    val md = item.text.substring(from, end).trim()
                    if (md.isNotEmpty()) return ProposedPlan("plan-${item.id}", extractPlanTitle(md), md, item.timestamp)
                }
            }
        }
        return null
    }

    fun extractPlanTitle(markdown: String): String {
        for (rawLine in markdown.split(Regex("\\r\\n|\\n|\\r"))) {
            val line = rawLine.trim(' ', '\t')
            if (line.startsWith("#")) {
                val cleaned = line.dropWhile { it == '#' }.trim(' ', '\t')
                if (cleaned.isNotEmpty()) return cleaned
            }
        }
        return AppText.string("Implementation Plan")
    }

    private val headingMarks = Regex("^#{1,6}\\s+")

    /** The latest non-empty paragraph of a thinking trace that is still streaming. */
    fun liveThoughtPreview(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        val paragraphs = trimmed.split("\n\n").map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("```") }
        val latest = paragraphs.lastOrNull() ?: trimmed
        val cleaned = latest.replace(headingMarks, "").replace("**", "").replace("`", "").trim()
        if (cleaned.length <= 340) return cleaned
        return "…" + cleaned.takeLast(340)
    }

    /** Concise single-line summary for a settled `Thought` row. */
    fun settledThoughtSummary(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        Regex("^\\*\\*([^*]+)\\*\\*").find(trimmed)?.let { m ->
            val heading = m.value.replace("**", "").trim()
            if (heading.isNotEmpty()) return heading
        }
        val firstLine = trimmed.split(Regex("\\r\\n|\\n|\\r")).map { it.trim() }.firstOrNull { it.isNotEmpty() && !it.startsWith("```") } ?: ""
        return firstLine.replace(headingMarks, "").replace("**", "").replace("`", "")
    }

    private fun parseStatus(raw: String?): TaskProgressStep.Status = when ((raw ?: "").lowercase()) {
        "completed", "done", "finished", "checked" -> TaskProgressStep.Status.Completed
        "in_progress", "inprogress", "running", "active" -> TaskProgressStep.Status.InProgress
        else -> TaskProgressStep.Status.Pending
    }
}
