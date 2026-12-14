package cc.ninevibe.conversation

import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.RemoteAI.WireEvent
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.CoroutineScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pieces of an answer are put together once complete; the timeline made from them must be exactly the same. */
class EventCompactionTest {
    private fun ev(seq: Int?, name: String, text: String? = null): WireEvent {
        val data = if (text != null) mapOf<String, Any?>("text" to text) else emptyMap()
        return WireEvent("t", name, data, seq, 1, seq?.let { it * 1000.0 })
    }

    private fun model(scope: CoroutineScope) = ConversationModel(OfflineComputer(), "t", ConversationStyle.desktop, scope)

    private fun items(scope: CoroutineScope, events: List<WireEvent>): List<TranscriptItem> {
        val m = model(scope)
        m.structuredEvents = ArrayList(events)
        m.rebuildFromStructuredEvents()
        return m.items.toList()
    }

    private fun window(events: List<WireEvent>, from: Int) = RemoteAI.CreateResult(
        "t", "claude", null, "", "", null, true, 0.0, null, emptyList(), events, from > 1, from, 1, null, emptyList(), false, false, false,
    )

    @Test fun piecesPutTogetherMakeTheSameItems() = modelTest { scope ->
        val seq = intArrayOf(0)
        val events = ArrayList<WireEvent>()
        for (n in 1..3) events += LongConversation.turn(n, seq)
        events.add(ev(seq[0] + 1, "user_message", "and now?"))
        seq[0] += 1
        for ((name, text) in listOf("delta" to "", "delta" to "a", "delta" to "", "delta" to "b", "thinking" to "t1", "thinking" to "t2")) {
            seq[0] += 1
            events.add(ev(seq[0], name, text))
        }
        events.add(ev(null, "delta", "without a number"))
        for (text in listOf("c", "d")) {
            seq[0] += 1
            events.add(ev(seq[0], "delta", text))
        }

        val compacted = EventCompaction.compact(events)
        assertEquals(items(scope, events), items(scope, compacted))
        assertTrue(compacted.size < events.size / 5)
        assertEquals(seq[0], EventCompaction.throughSeq(compacted.last()))
        assertEquals("a run keeps the first piece's number, which the item's id comes from", seq[0] - 1, compacted.last().seq)
        // Again, and in two halves put together again: the same.
        assertEquals(compacted.size, EventCompaction.compact(compacted).size)
        val half = events.size / 2
        val halves = EventCompaction.compact(events.subList(0, half)) + EventCompaction.compact(events.subList(half, events.size))
        assertEquals(items(scope, events), items(scope, EventCompaction.compact(halves)))
        assertEquals(items(scope, events), items(scope, halves))
    }

    @Test fun aLongConversationKeepsFewEventsAndShowsTheSame() = modelTest { scope ->
        val m = model(scope)
        val seq = intArrayOf(0)
        for (n in 1..50) for (e in LongConversation.turn(n, seq)) m.applyStructuredEvent(e)
        // A turn: the question, its thinking, 12 tool events, its answer, its end (it came as 154 events).
        assertEquals(50 * 16, m.structuredEvents.size)
        val shownItems = m.items.toList()
        val shown = m.timelineEntries
        m.rebuildFromStructuredEvents()
        assertEquals(shownItems, m.items.toList())
        assertEquals(shown, m.timelineEntries)
    }

    @Test fun aWindowFromTheComputerIsPutTogetherAndMeetsTheOlderPart() = modelTest { scope ->
        val seq = intArrayOf(0)
        val log = ArrayList<WireEvent>()
        for (n in 1..2) log += LongConversation.turn(n, seq)
        log.add(ev(seq[0] + 1, "user_message", "third"))
        seq[0] += 1
        for (i in 0 until 30) {
            seq[0] += 1
            log.add(ev(seq[0], "delta", "w$i "))
        }
        val last = seq[0]
        val firstOfSecond = log.first { it.event == "user_message" && it.seq!! > 1 }.seq!!

        // The newest part, in the middle of an answer: the ended turn is put together, the running one stays as it came.
        val m = model(scope)
        m.adoptStructuredWindow(window(log.filter { it.seq!! >= firstOfSecond }, firstOfSecond), keepingOlder = false)
        assertEquals(16 + 1 + 30, m.structuredEvents.size)
        m.rebuildFromStructuredEvents()
        val answer = m.items.last().text
        // A piece told again is neither kept nor added to the answer on screen.
        val count = m.structuredEvents.size
        m.applyStructuredEvent(ev(last - 3, "delta", "w27 "))
        assertEquals(count, m.structuredEvents.size)
        assertEquals("shown once", answer, m.items.last().text)
        m.applyStructuredEvent(ev(last + 1, "delta", "w30 "))
        assertEquals(count + 1, m.structuredEvents.size)
        assertEquals(answer + "w30 ", m.items.last().text)

        // Reconnected while that turn still runs: the new window starts inside it, and the part before meets it.
        val shown = log.filter { it.seq!! >= firstOfSecond }
        val r = model(scope)
        r.adoptStructuredWindow(window(shown, firstOfSecond), keepingOlder = false)
        val again = last - 10
        r.adoptStructuredWindow(window(log.filter { it.seq!! >= again }, again), keepingOlder = true)
        assertEquals("the older part is kept", firstOfSecond, r.structuredEvents.first().seq)
        r.rebuildFromStructuredEvents()
        assertEquals(items(scope, shown), r.items.toList())

        // Older events that end right before the new window are kept with it.
        val older = EventCompaction.compact(log.filter { it.seq!! < firstOfSecond })
        val meets = model(scope)
        meets.structuredEvents = ArrayList(older)
        meets.adoptStructuredWindow(window(log.filter { it.seq!! >= firstOfSecond }, firstOfSecond), keepingOlder = true)
        meets.rebuildFromStructuredEvents()
        assertEquals(items(scope, log), meets.items.toList())

        // A window that starts inside a put-together run: the older part would show those pieces twice, so it is let go.
        val cut = last - 10
        val straddles = model(scope)
        straddles.structuredEvents = ArrayList(EventCompaction.compact(log))
        straddles.adoptStructuredWindow(window(log.filter { it.seq!! >= cut }, cut), keepingOlder = true)
        assertEquals(cut, straddles.structuredEvents.first().seq)
        straddles.rebuildFromStructuredEvents()
        assertEquals((19 until 30).joinToString("") { "w$it " }, straddles.items.last().text)
    }

    /** The run starts right before the new window: the older part ends by its first number but holds pieces of the window. */
    @Test fun aRunRightBeforeTheWindowIsNotShownTwice() = modelTest { scope ->
        val log = listOf(ev(1, "user_message", "q"), ev(2, "delta", "a"), ev(3, "delta", "b"), ev(4, "delta", "c"))
        val m = model(scope)
        m.structuredEvents = ArrayList(EventCompaction.compact(log))
        assertEquals(2, m.structuredEvents.size)
        m.adoptStructuredWindow(window(log.drop(2), 3), keepingOlder = true)
        m.rebuildFromStructuredEvents()
        assertEquals(listOf("bc"), m.items.map { it.text })
    }
}
