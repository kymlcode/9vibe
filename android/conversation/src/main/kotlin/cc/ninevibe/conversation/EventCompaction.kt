package cc.ninevibe.conversation

import cc.ninevibe.transport.RemoteAI.WireEvent

/**
 * The live events are kept so the timeline can be made again from them (older messages put in front, a rewind, a reset),
 * but an answer comes as many small pieces, each its own event. Once the pieces are complete they are put together, one event
 * for a run of `delta` (or of `thinking`) pieces, which makes exactly the same items when it is applied.
 */
object EventCompaction {
    /** The last `seq` a put-together event stands for; its own `seq` is the first one's, which the item's id comes from. */
    const val THROUGH_KEY = "__throughSeq"
    private val mergeable = setOf("delta", "thinking")

    /** Only the turns that ended. The one still running stays as it came. */
    fun compactFinished(events: List<WireEvent>): List<WireEvent> {
        val end = events.indexOfLast { it.event == "stopped" || it.event == "turn_complete" }
        if (end < 0) return events
        return compact(events.subList(0, end + 1)) + events.subList(end + 1, events.size)
    }

    private class Run(val first: WireEvent, var text: StringBuilder, var through: Int, var count: Int)

    /** Runs of pieces put together. Events without `seq` are left as they are. */
    fun compact(events: List<WireEvent>): List<WireEvent> {
        val out = ArrayList<WireEvent>(events.size)
        var run: Run? = null

        fun flush() {
            val r = run ?: return
            run = null
            if (r.count <= 1) { out.add(r.first); return }
            val data = LinkedHashMap(r.first.data)
            data["text"] = r.text.toString()
            data[THROUGH_KEY] = r.through
            out.add(WireEvent(r.first.sessionId, r.first.event, data, r.first.seq, r.first.epoch, r.first.timestamp))
        }

        for (event in events) {
            val text = event.data["text"] as? String ?: ""
            if (event.event !in mergeable || event.seq == null) {
                flush()
                out.add(event)
                continue
            }
            val current = run
            if (current != null && current.first.event == event.event) {
                current.text.append(text)
                current.through = throughSeq(event) ?: current.through
                current.count += 1
            } else if (text.isEmpty()) {
                // Not the start of a run: an empty first piece would give the item another id than the original does.
                flush()
                out.add(event)
            } else {
                flush()
                run = Run(event, StringBuilder(text), throughSeq(event) ?: event.seq!!, 1)
            }
        }
        flush()
        return out
    }

    /** The newest `seq` this event stands for (more than its own `seq` once pieces were put together). */
    fun throughSeq(event: WireEvent): Int? = (event.data[THROUGH_KEY] as? Int) ?: event.seq
}
