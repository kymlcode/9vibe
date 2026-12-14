package cc.ninevibe.direct

import cc.ninevibe.transport.ChannelStream
import cc.ninevibe.transport.DataChannelPort
import org.webrtc.DataChannel
import java.nio.ByteBuffer

/** A library data channel as a [DataChannelPort]; what the library says goes to the stream, which moves it to its own thread. */
internal class RtcChannel(private val channel: DataChannel) : DataChannelPort, DataChannel.Observer {
    @Volatile private var stream: ChannelStream? = null

    override val state: DataChannelPort.State
        get() = try {
            when (channel.state()) {
                DataChannel.State.CONNECTING -> DataChannelPort.State.Connecting
                DataChannel.State.OPEN -> DataChannelPort.State.Open
                DataChannel.State.CLOSING -> DataChannelPort.State.Closing
                else -> DataChannelPort.State.Closed
            }
        } catch (_: IllegalStateException) { DataChannelPort.State.Closed }          // disposed

    override val bufferedAmount: Long get() = try { channel.bufferedAmount() } catch (_: IllegalStateException) { 0 }

    override fun send(data: ByteArray) = try { channel.send(DataChannel.Buffer(ByteBuffer.wrap(data), true)) } catch (_: IllegalStateException) { false }

    override fun close() {
        stream = null
        try {
            channel.unregisterObserver()
            channel.close()
            channel.dispose()
        } catch (_: IllegalStateException) {}
    }

    /** From now on the stream hears the channel. Its first state is read by the stream itself. */
    fun attach(to: ChannelStream) {
        stream = to
        channel.registerObserver(this)
    }

    override fun onBufferedAmountChange(previousAmount: Long) { stream?.bufferedAmountChanged() }
    override fun onStateChange() { stream?.stateChanged() }
    override fun onMessage(buffer: DataChannel.Buffer) {
        // The library reuses the buffer after this returns.
        val bytes = ByteArray(buffer.data.remaining())
        buffer.data.get(bytes)
        stream?.received(bytes)
    }
}
