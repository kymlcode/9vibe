package cc.ninevibe.conversation

import cc.ninevibe.transport.TerminalSession.TranscriptItem

/** Consecutive activity items folded into work logs and proposed plans so long agent turns stay scannable. */
sealed class TimelineEntry {
    abstract val id: String

    data class Message(val item: TranscriptItem) : TimelineEntry() { override val id: String get() = "m${item.id}" }
    data class Tools(val items: List<TranscriptItem>) : TimelineEntry() {
        override val id: String get() = "t${items.firstOrNull()?.id ?: 0}-${items.size}"
    }
    data class WorkLog(val group: WorkLogGroup) : TimelineEntry() { override val id: String get() = group.id }
    data class Plan(val plan: ProposedPlan) : TimelineEntry() { override val id: String get() = plan.id }

    companion object {
        /** Only consecutive tool steps are folded (the phone's timeline). */
        fun build(items: List<TranscriptItem>): List<TimelineEntry> {
            val out = ArrayList<TimelineEntry>()
            var run = ArrayList<TranscriptItem>()
            fun flush() { if (run.isNotEmpty()) { out.add(Tools(run)); run = ArrayList() } }
            for (item in items) {
                if (item.role == TranscriptItem.Role.Tool) {
                    run.add(item)
                } else {
                    flush()
                    out.add(Message(item))
                }
            }
            flush()
            return out
        }

        private val planBlock = Regex("<proposed_plan>[\\s\\S]*?</proposed_plan>")

        /**
         * Groups consecutive reasoning and tool activity into collapsible work logs with start/end timestamps, marks the active
         * trailing work log as live while [isTurnRunning], and promotes `ExitPlanMode` / `<proposed_plan>` blocks into plan cards.
         */
        fun buildActivityFeed(items: List<TranscriptItem>, isTurnRunning: Boolean = false): List<TimelineEntry> {
            val out = ArrayList<TimelineEntry>()
            var workRun = ArrayList<TranscriptItem>()
            val pendingPlans = ArrayList<ProposedPlan>()
            var lastUserTs: Double? = null

            fun flushWork(nextTs: Double?, isTailRunning: Boolean) {
                if (workRun.isEmpty()) return
                val startTs = workRun.mapNotNull { it.timestamp }.minOrNull() ?: lastUserTs
                val endTs = nextTs ?: workRun.mapNotNull { it.timestamp }.maxOrNull()
                out.add(WorkLog(WorkLogGroup(
                    id = "w${workRun.first().id}", items = workRun.toList(), startedAt = startTs,
                    endedAt = if (isTailRunning) null else endTs, isRunning = isTailRunning,
                )))
                workRun = ArrayList()
                for (plan in pendingPlans) out.add(Plan(plan))
                pendingPlans.clear()
            }

            for (item in items) {
                when (item.role) {
                    TranscriptItem.Role.Thinking, TranscriptItem.Role.Tool -> {
                        workRun.add(item)
                        ActivityFeedParser.extractProposedPlan(item)?.let { pendingPlans.add(it) }
                    }
                    TranscriptItem.Role.User -> {
                        flushWork(item.timestamp, false)
                        lastUserTs = item.timestamp
                        out.add(Message(item))
                    }
                    TranscriptItem.Role.Assistant -> {
                        flushWork(item.timestamp, false)
                        val plan = ActivityFeedParser.extractProposedPlan(item)
                        if (plan != null) {
                            val stripped = item.text.replace(planBlock, "").trim()
                            if (stripped.isNotEmpty()) out.add(Message(item.copy(text = stripped)))
                            out.add(Plan(plan))
                        } else {
                            out.add(Message(item))
                        }
                    }
                    TranscriptItem.Role.Terminal -> {
                        flushWork(item.timestamp, false)
                        out.add(Message(item))
                    }
                }
            }
            flushWork(null, isTurnRunning)
            return out
        }
    }
}
