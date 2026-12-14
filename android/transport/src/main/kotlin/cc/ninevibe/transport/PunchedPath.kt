package cc.ninevibe.transport

import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.StandardSocketOptions
import java.nio.ByteBuffer
import java.nio.channels.DatagramChannel
import java.nio.channels.SelectionKey
import java.nio.channels.Selector

/**
 * Lets the WebRTC library, which opens its own sockets, use the channel that met the computer: it is told that the computer is at a
 * port of this device, and what it sends there goes on through that channel, and back.
 *
 * That port is on the loopback address, never on the device's address on the network: on a phone network (a point-to-point
 * interface) a packet to one's own address goes out to the network and is lost.
 */
class PunchedPath private constructor(private val outside: DatagramChannel, private val inside: DatagramChannel, val port: Int) {
    private val selector = Selector.open()
    private val records = RecordCounter()
    private val lock = Any()
    @Volatile private var closed = false
    private var library: InetSocketAddress? = null
    private val buffer = ByteBuffer.allocate(65536)
    private val thread = Thread(::pump, "vibe-punched-path").apply { isDaemon = true }

    private fun start() {
        outside.configureBlocking(false)
        outside.register(selector, SelectionKey.OP_READ)
        inside.register(selector, SelectionKey.OP_READ)
        thread.start()
    }

    /** Packets of the computer that arrived and that did not, since the last call. */
    fun takeCounts(): RecordCounter.Counts? = synchronized(lock) { records.take() }

    fun close() {
        closed = true
        selector.wakeup()
    }

    private fun pump() {
        try {
            while (!closed) {
                selector.select()
                if (closed) break
                val ready = selector.selectedKeys().toList()
                selector.selectedKeys().clear()
                for (key in ready) if (key.isValid) pass(key.channel() as DatagramChannel)
            }
        } catch (_: IOException) {
        } finally {
            closed = true
            for (c in listOf(outside, inside)) try { c.close() } catch (_: IOException) {}
            try { selector.close() } catch (_: IOException) {}
        }
    }

    /** What has arrived, but not for ever: the other direction runs on this thread too. */
    private fun pass(channel: DatagramChannel) {
        repeat(64) {
            buffer.clear()
            if (channel === outside) {
                val count = try { outside.read(buffer) } catch (_: IOException) { return }      // an earlier packet met a closed port
                if (count < 0) return
                val to = library
                if (count == 0) return
                if (to == null || HolePunch.isPunch(buffer.array(), count)) return@repeat
                synchronized(lock) { records.add(buffer.array(), count) }
                buffer.flip()
                try { inside.send(buffer, to) } catch (_: IOException) {}
            } else {
                val received = try { inside.receive(buffer) } catch (_: IOException) { return }
                val from = received as? InetSocketAddress ?: return
                // The library has one port, on the loopback address. Nobody else on the device gets in between.
                if (!from.address.isLoopbackAddress || library.let { it != null && it.port != from.port }) return@repeat
                library = from
                buffer.flip()
                try { outside.write(buffer) } catch (_: IOException) {}
            }
        }
    }

    companion object {
        /** Where the library finds "the computer". */
        const val ADDRESS = "127.0.0.1"

        /** Takes over `socket` (connected, from [HolePunch.meet]) and closes it with the path; null when the loopback door cannot be made. */
        fun open(socket: DatagramChannel): PunchedPath? {
            val inside = try {
                DatagramChannel.open().also {
                    try {
                        it.configureBlocking(false)
                        it.bind(InetSocketAddress(InetAddress.getByName(ADDRESS), 0))
                    } catch (e: IOException) { it.close(); throw e }
                }
            } catch (_: IOException) { try { socket.close() } catch (_: IOException) {}; return null }
            val port = (inside.localAddress as InetSocketAddress).port
            for (c in listOf(socket, inside)) try { c.setOption(StandardSocketOptions.SO_RCVBUF, 1 shl 20) } catch (_: Exception) {}
            return try { PunchedPath(socket, inside, port).also { it.start() } } catch (_: IOException) {
                for (c in listOf(socket, inside)) try { c.close() } catch (_: IOException) {}
                null
            }
        }
    }
}
