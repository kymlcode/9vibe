package cc.ninevibe.conversation

import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import cc.ninevibe.transport.TerminalSession.TranscriptItem.Role
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** "Edit from here" semantics. */
class ConversationRewindTest {
    private fun item(id: Int, role: Role, text: String, title: String? = null) = TranscriptItem(id, role, title = title, text = text)

    /** u1 a1 t1 u2 th2 a2 u3 a3 */
    private val transcript = listOf(
        item(1, Role.User, "first"),
        item(2, Role.Assistant, "answer 1"),
        item(3, Role.Tool, "a.swift", title = "Edit"),
        item(4, Role.User, "second"),
        item(5, Role.Thinking, "hmm"),
        item(6, Role.Assistant, "answer 2"),
        item(7, Role.User, "third"),
        item(8, Role.Assistant, "answer 3"),
    )

    @Test fun userIndexesMatchHostRewindConvention() {
        assertEquals(3, ConversationRewind.userTurnCount(transcript))
        assertEquals(0, ConversationRewind.forwardUserIndex("m1", transcript))
        assertEquals(2, ConversationRewind.forwardUserIndex("m7", transcript))
        // ai:rewind index 0 = newest user turn.
        assertEquals(0, ConversationRewind.reverseUserIndex("m7", transcript))
        assertEquals(1, ConversationRewind.reverseUserIndex("m4", transcript))
        assertEquals(2, ConversationRewind.reverseUserIndex("m1", transcript))
        // Not a user message / unknown entry.
        assertNull(ConversationRewind.reverseUserIndex("m2", transcript))
        assertNull(ConversationRewind.reverseUserIndex("m99", transcript))
    }

    @Test fun rewindDropsTheEditedMessageAndEverythingAfterIt() {
        val kept = ConversationRewind.keptUserTurns(1, transcript)
        assertEquals(1, kept)
        assertEquals(listOf(1, 2, 3), ConversationRewind.itemsBefore(kept, transcript).map { it.id })
        val keptNewest = ConversationRewind.keptUserTurns(0, transcript)
        assertEquals(listOf(1, 2, 3, 4, 5, 6), ConversationRewind.itemsBefore(keptNewest, transcript).map { it.id })
        val keptFirst = ConversationRewind.keptUserTurns(2, transcript)
        assertEquals(0, keptFirst)
        assertTrue(ConversationRewind.itemsBefore(keptFirst, transcript).isEmpty())
    }

    @Test fun leadingNonUserItemsSurviveRewindToFirstTurn() {
        val withPreamble = listOf(item(0, Role.Terminal, "/status")) + transcript
        assertEquals(listOf(0), ConversationRewind.itemsBefore(0, withPreamble).map { it.id })
    }

    @Test fun staleReloadDetectionAndIdempotentTruncation() {
        val rewound = transcript.take(3)
        assertFalse(ConversationRewind.showsRemovedTurns(rewound, 1))
        assertEquals(listOf(1, 2, 3), ConversationRewind.itemsBefore(1, rewound).map { it.id })
        assertTrue(ConversationRewind.showsRemovedTurns(transcript, 1))
        assertEquals(0, ConversationRewind.keptUserTurns(10, transcript))
        assertEquals(3, ConversationRewind.keptUserTurns(-5, transcript))
    }

    @Test fun recalledPromptPrefersTimelineTextThenHostCopy() {
        assertEquals("second", ConversationRewind.recalledPrompt("second", "second (cli)"))
        assertEquals("from cli", ConversationRewind.recalledPrompt("", "from cli"))
    }

    @Test fun composerPromptKeepsDraftAndAppendsRecalledPrompt() {
        assertEquals("second", ConversationRewind.composerPrompt("", "second"))
        assertEquals("wip\n\nsecond", ConversationRewind.composerPrompt("wip", "second"))
        assertEquals("wip", ConversationRewind.composerPrompt("wip", ""))
    }

    @Test fun windowedTailRewindNeverScramblesOrBlanksSurvivingTurns() {
        val window = listOf(
            item(1000080, Role.User, "u22"), item(1000081, Role.Assistant, "a22"),
            item(1000082, Role.User, "u23"), item(1000083, Role.Assistant, "a23"),
            item(1000084, Role.User, "u24"), item(1000085, Role.Assistant, "a24"),
            item(1000086, Role.User, "u25"), item(1000087, Role.Assistant, "a25"),
        )
        assertEquals(window, ConversationRewind.trimToRemainingTurns(window, 26, true))
        assertEquals(listOf("u22", "a22", "u23", "a23"), ConversationRewind.itemsBefore("m1000084", window).map { it.text })
        assertTrue(ConversationRewind.trimToRemainingTurns(window, 0, false).isEmpty())
    }

    @Test fun matchRewindPointHandlesExactAndShiftedIndices() {
        val points = listOf(
            RemoteAI.RewindPoint("uuid-0", "init project", true),
            RemoteAI.RewindPoint("uuid-1", "synthetic injected turn", false),
            RemoteAI.RewindPoint("uuid-2", "fix timeline bug", true),
            RemoteAI.RewindPoint("uuid-3", "add unit tests", false),
        )
        // Three visible turns; "init project" (reverseIndex 2) would naively land on uuid-1, but the text resolves uuid-0.
        val matched = ConversationRewind.matchRewindPoint(2, "init project", points)
        assertEquals("uuid-0", matched?.point?.messageId)
        assertEquals(3, matched?.reverseIndex)
        assertEquals(true, matched?.point?.hasFileCheckpoint)
    }
}
