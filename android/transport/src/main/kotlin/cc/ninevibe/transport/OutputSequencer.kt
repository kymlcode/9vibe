package cc.ninevibe.transport

/** One `output` event from the host, decoded (shared/protocol.md section 9). */
class OutputChunk(
    val seq: Int?,
    val data: ByteArray,
    /** Scrollback replayed after a join; `seq` is then the live position, not a chunk number. */
    val replay: Boolean = false,
    /** Re-sent in answer to `requestGap`; may cover several chunks (`fromSeq`..`seq`). */
    val gap: Boolean = false,
    val fromSeq: Int? = null,
)

/**
 * Puts terminal output back in order, drops duplicates and notices holes; a port of the iOS `OutputSequencer`.
 * Live chunks are numbered +1. A hole becomes a `requestGap` and the later chunks wait; if it cannot be filled the
 * owner joins again (the terminal is reset and the scrollback replayed).
 */
class OutputSequencer(lastSeq: Int? = null) {
    sealed class Action {
        class Deliver(val data: ByteArray) : Action()
        /** Old output replayed after a join: what the terminal answers to it must not reach the host. */
        class DeliverReplay(val data: ByteArray) : Action()
        data class RequestGap(val from: Int, val to: Int) : Action()
        object NeedRejoin : Action()
    }

    companion object { const val MAX_STASHED = 256 }

    var lastSeq: Int? = lastSeq
        private set
    private val stash = HashMap<Int, ByteArray>()
    private val mergedGapStash = HashMap<Int, Pair<Int, ByteArray>>()   // fromSeq -> (toSeq, data)
    private var requestedThrough: Int? = null
    private var overlapRetrySeq: Int? = null

    val stashedCount: Int get() = stash.size + mergedGapStash.size

    /** Before every join: forget everything. */
    fun reset() {
        lastSeq = null; stash.clear(); mergedGapStash.clear(); requestedThrough = null; overlapRetrySeq = null
    }

    /** After a join the host's live position covers what the replay already showed. */
    fun baseline(seq: Int) { if (lastSeq == null || seq > lastSeq!!) lastSeq = seq }

    fun noteGapRequested(through: Int) { requestedThrough = maxOf(requestedThrough ?: through, through) }

    fun accept(chunk: OutputChunk): List<Action> {
        if (chunk.replay) {
            stash.clear(); mergedGapStash.clear(); requestedThrough = null; overlapRetrySeq = null
            chunk.seq?.let { lastSeq = it }
            return listOf(Action.DeliverReplay(chunk.data))
        }
        val seq = chunk.seq ?: return listOf(Action.Deliver(chunk.data))
        val last = lastSeq ?: run { lastSeq = seq; return listOf(Action.Deliver(chunk.data)) }
        if (seq <= last) return emptyList()

        if (chunk.gap) {
            val from = chunk.fromSeq ?: run { overlapRetrySeq = null; return deliverRun(seq, chunk.data) }
            if (from == last + 1) { overlapRetrySeq = null; return deliverRun(seq, chunk.data) }
            if (from <= last) {
                // Overlaps what was delivered: never feed those bytes twice. Ask once for the exact rest, else rejoin.
                if (overlapRetrySeq == seq) return listOf(Action.NeedRejoin)
                overlapRetrySeq = seq
                noteGapRequested(seq)
                return listOf(Action.RequestGap(last + 1, seq))
            }
            if (stashedCount >= MAX_STASHED) return listOf(Action.NeedRejoin)
            if (from == seq) stash[seq] = chunk.data else mergedGapStash[from] = seq to chunk.data
            return requestMissingRange(last, from)
        }

        if (seq == last + 1) { overlapRetrySeq = null; return deliverRun(seq, chunk.data) }
        if (stashedCount >= MAX_STASHED) return listOf(Action.NeedRejoin)
        stash[seq] = chunk.data
        return requestMissingRange(last, seq)
    }

    private fun requestMissingRange(last: Int, before: Int): List<Action> {
        var needFrom = maxOf(last + 1, (requestedThrough ?: last) + 1)
        while (needFrom < before && stash.containsKey(needFrom)) needFrom++
        val needTo = before - 1
        if (needFrom > needTo) return emptyList()
        requestedThrough = needTo
        return listOf(Action.RequestGap(needFrom, needTo))
    }

    private fun deliverRun(endSeq: Int, data: ByteArray): List<Action> {
        val out = mutableListOf<Action>(Action.Deliver(data))
        var cursor = endSeq
        stash.keys.removeAll { it <= cursor }
        mergedGapStash.entries.removeAll { it.value.first <= cursor }
        while (true) {
            val next = stash.remove(cursor + 1)
            if (next != null) { out += Action.Deliver(next); cursor++; continue }
            val merged = mergedGapStash.remove(cursor + 1) ?: break
            out += Action.Deliver(merged.second)
            cursor = merged.first
            stash.keys.removeAll { it <= cursor }
        }
        lastSeq = cursor
        requestedThrough?.let { if (it <= cursor) requestedThrough = null }
        return out
    }
}
