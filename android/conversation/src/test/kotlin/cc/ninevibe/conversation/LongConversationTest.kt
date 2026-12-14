package cc.ninevibe.conversation

import cc.ninevibe.transport.RemoteAI.WireEvent
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.TerminalSession.TranscriptItem.Role
import kotlinx.coroutines.CoroutineScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a long conversation costs, and that the cached timeline is always what building it all gives. */
object LongConversation {
    /** One turn as an agent streams it: the question, thinking, a few tools, the answer in small pieces. */
    fun turn(n: Int, seq: IntArray, deltas: Int = 120): List<WireEvent> {
        val out = ArrayList<WireEvent>()
        fun add(name: String, data: Map<String, Any?>) {
            seq[0] += 1
            out.add(WireEvent("t", name, data, seq[0], 1, seq[0] * 1000.0))
        }
        add("user_message", mapOf("text" to "Question $n: please change the settings page so that the save button is blue"))
        for (i in 0 until 20) add("thinking", mapOf("text" to "thinking $i about it. "))
        for (t in 0 until 6) {
            add("tool_use", mapOf("id" to "c$n-$t", "name" to if (t % 2 == 0) "Read" else "Bash", "input" to mapOf("file_path" to "/repo/src/file$t.swift", "command" to "ls -la")))
            add("tool_result", mapOf("id" to "c$n-$t", "output" to "line of output $t\n".repeat(40)))
        }
        for (i in 0 until deltas) add("delta", mapOf("text" to "word$i "))
        add("turn_complete", mapOf("turnMs" to 4000))
        return out
    }
}

class LongConversationTest {
    private fun full(model: ConversationModel): List<TimelineEntry> = when (model.style.timeline) {
        ConversationStyle.Timeline.ActivityFeed -> TimelineEntry.buildActivityFeed(model.allItems, model.isTurnEffectivelyActive)
        ConversationStyle.Timeline.ToolGroups -> TimelineEntry.build(model.allItems)
    }

    private fun wire(seq: IntArray, name: String, data: Map<String, Any?>): WireEvent {
        seq[0] += 1
        return WireEvent("t", name, data, seq[0], 1, seq[0] * 1000.0)
    }

    /** Only the turn being answered is built again on each event; the timeline must be exactly what building all of it gives. */
    @Test fun theTimelineIsTheSameAsBuildingItAllAfterEveryEvent() = modelTest { scope ->
        for (style in listOf(ConversationStyle.desktop, ConversationStyle.phone)) {
            val model = ConversationModel(OfflineComputer(), "t", style, scope)
            val seq = intArrayOf(0)
            fun check(what: String) = assertEquals("${style.timeline}: $what", full(model), model.timelineEntries)
            for (n in 1..6) {
                for (e in LongConversation.turn(n, seq, deltas = 5)) {
                    model.applyStructuredEvent(e)
                    check("turn $n ${e.event}")
                }
            }
            // A result for a call of an earlier turn changes what came before the last question.
            model.applyStructuredEvent(wire(seq, "tool_result", mapOf("id" to "c2-1", "output" to "late output", "status" to "error")))
            check("a late result of an older call")
            // A plan in an earlier answer, then the turn after it.
            model.applyStructuredEvent(wire(seq, "user_message", mapOf("text" to "plan it")))
            model.applyStructuredEvent(wire(seq, "delta", mapOf("text" to "<proposed_plan>\n# Plan\n- one\n</proposed_plan>")))
            model.applyStructuredEvent(wire(seq, "turn_complete", emptyMap()))
            for (e in LongConversation.turn(7, seq, deltas = 3)) model.applyStructuredEvent(e)
            check("a plan before the last question")
            // Earlier messages loaded in front, then everything made again from the events.
            val older = intArrayOf(0)
            val front = listOf(wire(older, "user_message", mapOf("text" to "very first")), wire(older, "tool_use", mapOf("id" to "x", "name" to "Read", "input" to emptyMap<String, Any?>())))
            model.structuredEvents.addAll(0, front.map { WireEvent("t", it.event, it.data, -100 + (it.seq ?: 0), 1, 1.0) })
            model.rebuildFromStructuredEvents()
            check("earlier messages in front")
            assertEquals("very first", model.items.first().text)
            // A turn that is stopped: its work log is not running any more.
            model.applyStructuredEvent(wire(seq, "user_message", mapOf("text" to "again")))
            model.applyStructuredEvent(wire(seq, "thinking", mapOf("text" to "hm")))
            check("running")
            model.applyStructuredEvent(wire(seq, "stopped", emptyMap()))
            check("stopped")
            // A tool of an earlier turn still runs when the next question comes; stopping settles it.
            model.applyStructuredEvent(wire(seq, "user_message", mapOf("text" to "one more")))
            model.applyStructuredEvent(wire(seq, "tool_use", mapOf("id" to "slow", "name" to "Bash", "input" to mapOf("command" to "sleep 9"))))
            model.applyStructuredEvent(wire(seq, "user_message", mapOf("text" to "while it runs")))
            check("a running tool before the question")
            model.applyStructuredEvent(wire(seq, "stopped", emptyMap()))
            check("the older running tool settled")
            // The same call told again after a newer question.
            model.applyStructuredEvent(wire(seq, "tool_use", mapOf("id" to "slow", "name" to "Bash", "input" to mapOf("command" to "sleep 1"))))
            check("an older call told again")
            // A conversation that starts over.
            model.applyStructuredEvent(WireEvent("t", "conversation_reset", emptyMap(), null, 2))
            check("reset")
            for (e in LongConversation.turn(1, seq, deltas = 2)) model.applyStructuredEvent(e)
            check("after the reset")
            assertEquals(1, model.items.count { it.role == Role.User })
        }
    }

    /**
     * The polled transcript (the agent's own log): a read can change what came before the question without changing how many
     * items there are, and the question itself can come back with another time.
     */
    @Test fun aTranscriptReadThatChangesEarlierItemsIsShown() = modelTest { scope ->
        val host = OfflineComputer()
        host.agent = "claude"
        val model = ConversationModel(host, "t", ConversationStyle.desktop, scope)
        fun item(id: Int, role: Role, text: String, at: Double, status: String? = null) =
            TerminalSession.TranscriptItem(id, role, title = if (role == Role.Tool) "Bash" else null, text = text, timestamp = at, status = status)
        suspend fun read(items: List<TerminalSession.TranscriptItem>) {
            host.transcript = TerminalSession.SessionTranscript(TerminalSession.SessionTranscript.Source.Transcript, "claude", emptyList(), "Task", items.size, 0, false, false, items)
            model.refresh()
        }
        val first = listOf(
            item(0, Role.User, "q1", 1000.0), item(1, Role.Thinking, "hm", 2000.0), item(2, Role.Tool, "ls", 3000.0, "running"),
            item(3, Role.User, "q2", 5000.0), item(4, Role.Assistant, "a2", 6000.0),
        )
        read(first)
        assertEquals(full(model), model.timelineEntries)
        assertEquals(5, model.items.size)
        val second = first.toMutableList()
        second[2] = item(2, Role.Tool, "ls", 3000.0, "done")
        read(second)
        assertEquals("an earlier tool finished", full(model), model.timelineEntries)
        val third = second.toMutableList()
        third[3] = item(3, Role.User, "q2 again", 900_000.0)
        read(third)
        assertEquals("the question with another time ends the work log before it then", full(model), model.timelineEntries)
        val log = (model.timelineEntries[1] as TimelineEntry.WorkLog).group
        assertEquals(900_000.0, log.endedAt!!, 0.0)
    }

    /** What a long conversation costs per streamed piece: about the same after 300 turns as after 10. */
    @Test fun aStreamedPieceDoesNotCostMoreInALongConversation() = modelTest { scope ->
        val model = ConversationModel(OfflineComputer(), "t", ConversationStyle.desktop, scope)
        val seq = intArrayOf(0)
        var early = 0L
        var late = 0L
        for (n in 1..300) {
            val events = LongConversation.turn(n, seq)
            val start = System.nanoTime()
            for (e in events) model.applyStructuredEvent(e)
            val took = System.nanoTime() - start
            if (n in 6..25) early += took
            if (n in 281..300) late += took
        }
        assertEquals(900, model.timelineEntries.size)
        // Building it all made the late turns about 50 times slower than the early ones; the bound leaves room for a busy machine.
        assertTrue("early $early ns, late $late ns", late < early * 12)
    }
}
