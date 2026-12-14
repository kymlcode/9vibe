package cc.ninevibe.transport

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The data channel as a byte stream: held until open, cut into messages, paused while the library's buffer is full. */
class ChannelStreamTest {
    private class FakeChannel : DataChannelPort {
        override var state = DataChannelPort.State.Connecting
        override var bufferedAmount = 0L
        val sent = mutableListOf<ByteArray>()
        var refuses = false
        var closes = 0
        override fun send(data: ByteArray): Boolean { if (refuses) return false; sent += data; return true }
        override fun close() { closes++ }
    }

    private val now = java.util.concurrent.Executor { it.run() }

    @Test fun whatIsSentBeforeTheChannelIsOpenWaitsAndGoesOutInMessages() {
        val channel = FakeChannel()
        var opened = 0; var writable = 0
        val stream = ChannelStream(channel, now) { opened++ }.also { it.onWritable = { writable++ } }
        assertFalse("asks for a pause", stream.send(ByteArray(10) { 1 }))
        assertFalse(stream.send(ByteArray(40_000) { 2 }))
        assertTrue(channel.sent.isEmpty())
        channel.state = DataChannelPort.State.Open
        stream.stateChanged()
        assertEquals(1, opened)
        assertEquals(1, writable)
        assertEquals(listOf(16384, 16384, 7242), channel.sent.map { it.size })
        assertEquals(1, channel.sent[0][0].toInt()); assertEquals(2, channel.sent[0][10].toInt())
        stream.stateChanged()
        assertEquals("told once", 1, opened)
    }

    @Test fun aFullBufferPausesTheSenderUntilItHasDrained() {
        val channel = FakeChannel().also { it.state = DataChannelPort.State.Open }
        var writable = 0
        val stream = ChannelStream(channel, now).also { it.onWritable = { writable++ } }
        assertTrue(stream.send(ByteArray(100)))
        channel.bufferedAmount = 2_000_000
        assertFalse(stream.send(ByteArray(100)))
        channel.bufferedAmount = 500_000
        stream.bufferedAmountChanged()
        assertEquals("still above the low mark", 0, writable)
        channel.bufferedAmount = 100_000
        stream.bufferedAmountChanged()
        assertEquals(1, writable)
        stream.bufferedAmountChanged()
        assertEquals("only after a pause", 1, writable)
    }

    @Test fun dataComesOutAndAnEndIsToldOnceFromWhicheverSide() {
        val channel = FakeChannel().also { it.state = DataChannelPort.State.Open }
        val got = mutableListOf<String>(); var closed = 0
        val stream = ChannelStream(channel, now).also { it.onData = { d -> got += String(d) }; it.onClose = { closed++ } }
        stream.received("abc".toByteArray())
        assertEquals(listOf("abc"), got)
        channel.state = DataChannelPort.State.Closed
        stream.stateChanged()
        stream.stateChanged()
        assertEquals(1, closed)
        assertEquals(1, channel.closes)
        stream.received("late".toByteArray())
        assertEquals("nothing after the end", listOf("abc"), got)
        assertFalse(stream.send(ByteArray(1)))
    }

    @Test fun closingYourselfDoesNotCallYourOwnHandlerAndARefusedSendEndsTheStream() {
        val channel = FakeChannel().also { it.state = DataChannelPort.State.Open }
        var closed = 0
        val stream = ChannelStream(channel, now).also { it.onClose = { closed++ } }
        stream.close()
        assertEquals(0, closed)
        assertEquals(1, channel.closes)
        val other = FakeChannel().also { it.state = DataChannelPort.State.Open; it.refuses = true }
        val refused = ChannelStream(other, now).also { it.onClose = { closed++ } }
        assertFalse(refused.send(ByteArray(5)))
        assertEquals(1, closed)
        assertEquals(1, other.closes)
    }

    @Test fun aChannelThatIsOpenAlreadyIsNoticedAtOnce() {
        val channel = FakeChannel().also { it.state = DataChannelPort.State.Open }
        var opened = 0
        ChannelStream(channel, now) { opened++ }
        assertEquals(1, opened)
    }
}
