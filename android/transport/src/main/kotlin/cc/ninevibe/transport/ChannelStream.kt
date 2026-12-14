package cc.ninevibe.transport

import java.util.concurrent.Executor

/** A WebRTC data channel as the stream sees it; the `direct` module adapts the library's class to this. */
interface DataChannelPort {
    enum class State { Connecting, Open, Closing, Closed }
    val state: State
    /** Bytes handed to the channel that have not left yet. */
    val bufferedAmount: Long
    /** False when the channel refused it. */
    fun send(data: ByteArray): Boolean
    fun close()
}

/**
 * A WebRTC data channel as a [ByteStream]. The library calls from its own threads: its callbacks ([stateChanged], [received],
 * [bufferedAmountChanged]) may come from any thread and are moved to `queue`; [send] and [close] are called on it.
 */
class ChannelStream(private val channel: DataChannelPort, private val queue: Executor, onOpen: (() -> Unit)? = null) : ByteStream {
    override var onData: ((ByteArray) -> Unit)? = null
    override var onWritable: (() -> Unit)? = null
    override var onClose: (() -> Unit)? = null
    /** Told once, when the channel opens. */
    var onOpen: (() -> Unit)? = onOpen

    private var isOpen = false
    private var isClosed = false
    private var isFull = false
    /** Sent before the channel was open. */
    private var early = ByteArray(0)

    init {
        queue.execute { applyState() }          // it may be open already
    }

    override fun send(data: ByteArray): Boolean {
        if (isClosed) return false
        if (!isOpen) {
            early += data
            isFull = true
            return false
        }
        var at = 0
        while (at < data.size) {
            val end = minOf(at + MESSAGE_BYTES, data.size)
            if (!channel.send(data.copyOfRange(at, end))) {
                finish()
                return false
            }
            at = end
        }
        isFull = channel.bufferedAmount > HIGH_BYTES
        return !isFull
    }

    override fun close() {
        onClose = null
        finish()
    }

    private fun finish() {
        if (isClosed) return
        isClosed = true
        channel.close()
        val tell = onClose
        onData = null; onWritable = null; onClose = null; onOpen = null
        tell?.invoke()
    }

    private fun applyState() {
        when (channel.state) {
            DataChannelPort.State.Open -> {
                if (isOpen || isClosed) return
                isOpen = true
                onOpen?.invoke()
                onOpen = null
                val waiting = early
                early = ByteArray(0)
                if (waiting.isNotEmpty() && send(waiting)) onWritable?.invoke()
            }
            DataChannelPort.State.Closing, DataChannelPort.State.Closed -> finish()
            else -> {}
        }
    }

    private fun drained() {
        if (!isFull || !isOpen || isClosed || channel.bufferedAmount > LOW_BYTES) return
        isFull = false
        onWritable?.invoke()
    }

    // The library's callbacks, from any thread.

    fun stateChanged() = queue.execute { applyState() }
    fun received(data: ByteArray) = queue.execute { if (!isClosed) onData?.invoke(data) }
    fun bufferedAmountChanged() = queue.execute { drained() }

    private companion object {
        const val MESSAGE_BYTES = 16 * 1024
        const val HIGH_BYTES = 1024L * 1024
        const val LOW_BYTES = 256L * 1024
    }
}
