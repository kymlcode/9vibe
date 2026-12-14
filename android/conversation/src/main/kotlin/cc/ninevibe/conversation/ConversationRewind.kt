package cc.ninevibe.conversation

import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.TerminalSession.TranscriptItem

/**
 * Pure rewind ("Edit from here") rules:
 * - Reverting to a user message rewinds the chat to *before* that message: the message and every entry after it
 *   leave the timeline; earlier turns stay untouched.
 * - The message text returns to the composer. An existing draft is kept and the recalled prompt is appended after
 *   a blank line; an empty recalled prompt leaves the draft as it is.
 */
object ConversationRewind {
    /** Timeline entry id of a transcript item (`TimelineEntry.Message` uses `"m<id>"`). */
    fun entryID(item: TranscriptItem): String = "m${item.id}"

    fun userTurnCount(items: List<TranscriptItem>): Int = items.count { it.role == TranscriptItem.Role.User }

    /** 0-based oldest-first index of the user turn shown as [entryID], or null if it is not a user message. */
    fun forwardUserIndex(entryID: String, items: List<TranscriptItem>): Int? {
        var index = 0
        for (item in items) {
            if (item.role != TranscriptItem.Role.User) continue
            if (entryID(item) == entryID) return index
            index += 1
        }
        return null
    }

    /** 0-based newest-first index expected by the host's `ai:rewind` (0 = newest user turn). */
    fun reverseUserIndex(entryID: String, items: List<TranscriptItem>): Int? {
        val forward = forwardUserIndex(entryID, items) ?: return null
        return userTurnCount(items) - 1 - forward
    }

    /** User turns that survive rewinding to the user turn at [reverseIndex] (the turns strictly before it). */
    fun keptUserTurns(reverseIndex: Int, items: List<TranscriptItem>): Int =
        maxOf(0, minOf(userTurnCount(items), userTurnCount(items) - 1 - reverseIndex))

    /** The transcript strictly before the user turn number [keptUserTurns]; unchanged when there are not more turns than that. */
    fun itemsBefore(keptUserTurns: Int, items: List<TranscriptItem>): List<TranscriptItem> {
        val keep = maxOf(0, keptUserTurns)
        var seen = 0
        for ((offset, item) in items.withIndex()) {
            if (item.role != TranscriptItem.Role.User) continue
            if (seen == keep) return items.subList(0, offset).toList()
            seen += 1
        }
        return items
    }

    /** True when a transcript still shows turns a rewind keeping [keptUserTurns] turns removed (e.g. a stale reload). */
    fun showsRemovedTurns(items: List<TranscriptItem>, keptUserTurns: Int): Boolean =
        userTurnCount(items) > maxOf(0, keptUserTurns)

    /** The transcript strictly before the exact entry [entryID]; the same whether [items] is everything or a tail window. */
    fun itemsBefore(entryID: String, items: List<TranscriptItem>): List<TranscriptItem> {
        val cut = items.indexOfFirst { entryID(it) == entryID }
        if (cut < 0) return items
        return items.subList(0, cut).toList()
    }

    data class RewindMatch(val point: RemoteAI.RewindPoint, val forwardIndex: Int, val reverseIndex: Int)

    /** Resolves a timeline user message against host `ai:rewind` points: exact index + text first, nearest preview next. */
    fun matchRewindPoint(reverseIndex: Int, timelineText: String, points: List<RemoteAI.RewindPoint>): RewindMatch? {
        if (points.isEmpty()) return null
        val expectedForward = points.size - 1 - reverseIndex
        if (expectedForward in points.indices) {
            val candidate = points[expectedForward]
            if (previewMatches(timelineText, candidate.preview)) return RewindMatch(candidate, expectedForward, reverseIndex)
        }
        if (normalizeForMatch(timelineText).isNotEmpty()) {
            val best = points.withIndex()
                .filter { previewMatches(timelineText, it.value.preview) }
                .sortedBy { kotlin.math.abs(it.index - expectedForward) }
                .firstOrNull()
            if (best != null) return RewindMatch(best.value, best.index, points.size - 1 - best.index)
        }
        if (expectedForward !in points.indices) return null
        return RewindMatch(points[expectedForward], expectedForward, reverseIndex)
    }

    /**
     * Window-safe post-reload guard: remaining 0 means the conversation was rewound before its first turn; with older turns
     * not loaded the window is never sliced by a window-local turn count.
     */
    fun trimToRemainingTurns(items: List<TranscriptItem>, remainingTurns: Int?, hasMoreOlderTurns: Boolean): List<TranscriptItem> {
        val remaining = remainingTurns ?: return items
        if (remaining <= 0) return itemsBefore(0, items)
        if (hasMoreOlderTurns) return items
        if (showsRemovedTurns(items, remaining)) return itemsBefore(remaining, items)
        return items
    }

    private fun previewMatches(timelineText: String, pointPreview: String): Boolean {
        val a = normalizeForMatch(timelineText)
        val b = normalizeForMatch(pointPreview)
        if (a.isEmpty() || b.isEmpty()) return true
        val prefixLen = minOf(48, minOf(a.length, b.length))
        return a.take(prefixLen) == b.take(prefixLen)
    }

    private fun normalizeForMatch(s: String): String = s.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")

    /** The prompt recalled from the reverted message: the timeline's own text, else the CLI's copy from the host. */
    fun recalledPrompt(timelineText: String, hostPrefill: String): String = if (timelineText.isEmpty()) hostPrefill else timelineText

    /** The composer text after a rewind: keep the current draft, append the recalled prompt. */
    fun composerPrompt(currentDraft: String, recalled: String): String {
        if (recalled.isEmpty()) return currentDraft
        if (currentDraft.isEmpty()) return recalled
        return "$currentDraft\n\n$recalled"
    }
}
