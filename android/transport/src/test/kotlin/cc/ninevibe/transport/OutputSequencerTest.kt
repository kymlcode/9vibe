package cc.ninevibe.transport

import cc.ninevibe.transport.OutputSequencer.Action
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The iOS `OutputSequencerTests`, case for case. */
class OutputSequencerTest {
    private fun d(s: String) = s.toByteArray()
    private fun live(seq: Int, s: String? = null) = OutputChunk(seq, d(s ?: "c$seq"))
    private fun gap(seq: Int, s: String? = null, from: Int? = null) = OutputChunk(seq, d(s ?: "c$seq"), gap = true, fromSeq = from)
    private fun delivered(a: List<Action>) = a.filterIsInstance<Action.Deliver>().map { String(it.data) }
    private fun replayed(a: List<Action>) = a.filterIsInstance<Action.DeliverReplay>().map { String(it.data) }

    @Test fun inOrderChunksAreDeliveredOnce() {
        val s = OutputSequencer()
        assertEquals(listOf("c1"), delivered(s.accept(live(1))))
        assertEquals(listOf("c2"), delivered(s.accept(live(2))))
        assertEquals(2, s.lastSeq)
    }

    @Test fun firstChunkOfAFreshStreamIsAcceptedWhateverItsNumber() {
        val s = OutputSequencer()
        assertEquals(listOf("c41"), delivered(s.accept(live(41))))
        assertEquals(listOf("c42"), delivered(s.accept(live(42))))
    }

    @Test fun duplicatesAndOldChunksAreDropped() {
        val s = OutputSequencer(); s.accept(live(1)); s.accept(live(2))
        assertEquals(emptyList<Action>(), s.accept(live(2)))
        assertEquals(emptyList<Action>(), s.accept(live(1)))
        assertEquals(2, s.lastSeq)
    }

    @Test fun aHoleIsRequestedAndLaterChunksWaitForIt() {
        val s = OutputSequencer(); s.accept(live(1))
        assertEquals(listOf(Action.RequestGap(2, 2)), s.accept(live(3)))
        assertEquals(1, s.stashedCount); assertEquals(1, s.lastSeq)
        assertEquals(listOf("c2", "c3"), delivered(s.accept(gap(2))))
        assertEquals(3, s.lastSeq); assertEquals(0, s.stashedCount)
    }

    @Test fun aWiderHoleIsAskedForOnceEvenWhenMoreChunksKeepArriving() {
        val s = OutputSequencer(); s.accept(live(1))
        assertEquals(listOf(Action.RequestGap(2, 4)), s.accept(live(5)))
        assertEquals(emptyList<Action>(), s.accept(live(6)))
        assertEquals(listOf(Action.RequestGap(7, 8)), s.accept(live(9)))
        val out = mutableListOf<String>()
        for (n in 2..4) out += delivered(s.accept(gap(n)))
        assertEquals(listOf("c2", "c3", "c4", "c5", "c6"), out)
        assertEquals(6, s.lastSeq)
        for (n in 7..8) out += delivered(s.accept(gap(n)))
        assertEquals(listOf("c7", "c8", "c9"), out.takeLast(3))
        assertEquals(9, s.lastSeq)
    }

    @Test fun anotherHoleCanBeRequestedAfterTheFirstWasFilled() {
        val s = OutputSequencer(); s.accept(live(1)); s.accept(live(3)); s.accept(gap(2))
        assertEquals(listOf(Action.RequestGap(4, 5)), s.accept(live(6)))
    }

    @Test fun replayDeliversAsIsAndItsSeqIsTheNewBaseline() {
        val s = OutputSequencer()
        val a = s.accept(OutputChunk(4, d("scrollback"), replay = true))
        assertEquals(listOf("scrollback"), replayed(a)); assertEquals(emptyList<String>(), delivered(a))
        assertEquals(4, s.lastSeq)
        assertEquals(emptyList<Action>(), s.accept(live(4)))
        assertEquals(listOf("c5"), delivered(s.accept(live(5))))
        assertEquals(emptyList<String>(), replayed(s.accept(live(6))))
    }

    @Test fun replayDiscardsAnythingHeldFromBefore() {
        val s = OutputSequencer(); s.accept(live(1)); s.accept(live(5))
        assertEquals(1, s.stashedCount)
        s.accept(OutputChunk(9, d("replay"), replay = true))
        assertEquals(0, s.stashedCount); assertEquals(9, s.lastSeq)
    }

    @Test fun baselineAfterJoinCoversWhatTheReplayAlreadyHas() {
        val s = OutputSequencer(); s.baseline(10)
        assertEquals(emptyList<Action>(), s.accept(live(10)))
        assertEquals(listOf("c11"), delivered(s.accept(live(11))))
        s.baseline(5)
        assertEquals("a baseline never moves backwards", 11, s.lastSeq)
    }

    @Test fun unsequencedChunksPassStraightThrough() {
        val s = OutputSequencer()
        assertEquals(listOf("error text"), delivered(s.accept(OutputChunk(null, d("error text")))))
        assertNull(s.lastSeq)
    }

    @Test fun resetForgetsEverything() {
        val s = OutputSequencer(); s.accept(live(1)); s.accept(live(4))
        s.reset()
        assertNull(s.lastSeq); assertEquals(0, s.stashedCount)
        assertEquals(listOf("c1"), delivered(s.accept(live(1))))
    }

    @Test fun tooManyHeldChunksMeansRejoin() {
        val s = OutputSequencer(); s.accept(live(1))
        var last = emptyList<Action>()
        for (n in 3 until 3 + OutputSequencer.MAX_STASHED + 1) last = s.accept(live(n))
        assertEquals(listOf(Action.NeedRejoin), last)
        assertTrue(s.stashedCount <= OutputSequencer.MAX_STASHED)
    }

    @Test fun bytesPassThroughUntouched() {
        val raw = byteArrayOf(0x1B, 0x5B, 0x32, 0x4A, 0xFF.toByte(), 0x00, 0xC3.toByte())
        val out = (OutputSequencer().accept(OutputChunk(1, raw)).first() as Action.Deliver).data
        assertArrayEquals(raw, out)
    }

    @Test fun bytesOfDecodesBothEncodings() {
        assertArrayEquals(byteArrayOf(1, 2, 3), TerminalSession.bytesOf(JSONObject().put("enc", "bin").put("data", byteArrayOf(1, 2, 3))))
        assertArrayEquals(byteArrayOf(1, 2, 3), TerminalSession.bytesOf(JSONObject().put("enc", "b64").put("data", "AQID")))
        assertNull(TerminalSession.bytesOf(JSONObject().put("enc", "bin")))
    }

    @Test fun coalescedHostGapPacketsDeliverOnceAdvanceSeqAndDrainStash() {
        val s = OutputSequencer()
        assertEquals(listOf("c1"), delivered(s.accept(live(1))))
        assertEquals(listOf(Action.RequestGap(2, 4)), s.accept(live(5)))
        assertEquals(emptyList<Action>(), s.accept(live(6)))
        assertEquals(listOf("c2c3c4", "c5", "c6"), delivered(s.accept(gap(4, "c2c3c4", from = 2))))
        assertEquals(6, s.lastSeq); assertEquals(0, s.stashedCount)
        assertEquals(listOf(Action.RequestGap(7, 9)), s.accept(live(10)))
        assertEquals(listOf("c7c8c9", "c10"), delivered(s.accept(gap(9, "c7c8c9"))))
        assertEquals(10, s.lastSeq); assertEquals(0, s.stashedCount)
    }

    @Test fun partiallyOverlappingGapPacketRequestsExactRemainingTailWithoutDuplication() {
        val s = OutputSequencer(); s.accept(live(10)); s.accept(live(11))
        assertEquals(listOf(Action.RequestGap(12, 14)), s.accept(gap(14, "c11c12c13c14", from = 11)))
        assertEquals(11, s.lastSeq)
        assertEquals(listOf("c12c13c14"), delivered(s.accept(gap(14, "c12c13c14", from = 12))))
        assertEquals(14, s.lastSeq)
    }
}
