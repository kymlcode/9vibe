package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.channels.DatagramChannel
import java.nio.channels.SelectionKey
import java.nio.channels.Selector
import kotlin.coroutines.coroutineContext

/**
 * Finds a way to the computer from a network that gives every destination another port (most phone networks), so that nobody can
 * tell this device's port in advance. The device opens many ports towards the one port of the computer, and the computer sends to
 * many ports of this device's public address (host/transport/holePunch.js, shared/protocol.md 1b). The pair that meets stays open.
 *
 * The packets carry a one-time token and nothing else; who the other side is, is checked by the link that runs over the pair.
 */
class HolePunch {
    enum class Kind(val code: Int) { Hello(1), Heard(2) }

    sealed class Failure(message: String) : Exception(message) {
        object BadAddress : Failure("bad address")
        object NoSockets : Failure("no sockets")
        object NotMet : Failure("not met")
    }

    @Volatile private var cancelled = false
    fun cancel() { cancelled = true }

    /** The connected channel of the pair that met (non-blocking). The caller closes it. */
    suspend fun meet(address: String, port: Int, token: ByteArray, timeoutSeconds: Double, socketCount: Int = SOCKET_COUNT): DatagramChannel {
        var met: DatagramChannel? = null
        try {
            return withContext(Dispatchers.IO) {
                val job = coroutineContext[Job]!!
                run(address, port, token, timeoutSeconds, socketCount) { cancelled || !job.isActive }.also { met = it }
            }
        } catch (e: CancellationException) {
            // Cancelled in the moment it was found: nobody is left to close it.
            try { met?.close() } catch (_: IOException) {}
            throw e
        }
    }

    private fun run(address: String, port: Int, token: ByteArray, timeoutSeconds: Double, socketCount: Int, isCancelled: () -> Boolean): DatagramChannel {
        if (!IPV4.matches(address) || port !in 1..65535 || token.size != TOKEN_BYTES) throw Failure.BadAddress
        val target = InetSocketAddress(address, port)
        val selector = Selector.open()
        val channels = ArrayList<DatagramChannel>(socketCount)
        var met: DatagramChannel? = null
        try {
            for (i in 0 until socketCount) {
                // Connected: packets from anybody else do not reach it.
                val channel = try {
                    DatagramChannel.open().also { c -> try { c.configureBlocking(false); c.connect(target) } catch (e: IOException) { c.close(); throw e } }
                } catch (_: IOException) { break }
                channels += channel
                channel.register(selector, SelectionKey.OP_READ)
            }
            if (channels.isEmpty()) throw Failure.NoSockets

            val hello = packet(Kind.Hello, token)
            val deadline = System.nanoTime() + (timeoutSeconds * 1e9).toLong()
            var nextRound = 0L
            val buffer = ByteBuffer.allocate(64)
            while (!isCancelled()) {
                val now = System.nanoTime()
                if (now >= deadline) break
                if (now >= nextRound) {
                    nextRound = now + (ROUND_INTERVAL * 1e9).toLong()
                    for ((index, channel) in channels.withIndex()) {
                        if (index % BURST == BURST - 1) Thread.sleep(BURST_PAUSE_MS)
                        send(hello, channel)
                    }
                }
                if (selector.select(20) == 0) continue
                val ready = selector.selectedKeys().toList()
                selector.selectedKeys().clear()
                for (key in ready) {
                    val channel = key.channel() as DatagramChannel
                    buffer.clear()
                    val count = try { channel.read(buffer) } catch (_: IOException) { continue }     // also an error that an earlier packet met
                    if (count <= 0) continue
                    when (kind(buffer.array(), count, token)) {
                        Kind.Heard -> { met = channel; return channel }
                        Kind.Hello -> send(hello, channel)
                        null -> {}
                    }
                }
            }
            if (isCancelled()) throw CancellationException("hole punch cancelled")
            throw Failure.NotMet
        } finally {
            selector.close()
            for (c in channels) if (c !== met) try { c.close() } catch (_: IOException) {}
        }
    }

    private fun send(packet: ByteArray, channel: DatagramChannel) {
        try { channel.write(ByteBuffer.wrap(packet)) } catch (_: IOException) {}
    }

    companion object {
        const val SOCKET_COUNT = 256
        const val TOKEN_BYTES = 16
        private val MAGIC = byteArrayOf(0xf9.toByte(), 0x56, 0x48, 0x50)
        /** Open ports say hello this often: the computer's router lets a packet in only after the computer has sent to that very port. */
        private const val ROUND_INTERVAL = 0.5
        /** A phone network may take a burst of new connections badly. */
        private const val BURST = 16
        private const val BURST_PAUSE_MS = 5L
        private val IPV4 = Regex("^(25[0-5]|2[0-4]\\d|1?\\d?\\d)(\\.(25[0-5]|2[0-4]\\d|1?\\d?\\d)){3}$")

        fun packet(kind: Kind, token: ByteArray): ByteArray = MAGIC + byteArrayOf(kind.code.toByte()) + token

        fun kind(packet: ByteArray, length: Int = packet.size, token: ByteArray): Kind? {
            if (token.size != TOKEN_BYTES || length != MAGIC.size + 1 + token.size) return null
            for (i in MAGIC.indices) if (packet[i] != MAGIC[i]) return null
            for (i in token.indices) if (packet[MAGIC.size + 1 + i] != token[i]) return null
            return Kind.entries.firstOrNull { it.code == (packet[MAGIC.size].toInt() and 0xff) }
        }

        /** One of ours, with whatever token. */
        fun isPunch(bytes: ByteArray, length: Int = bytes.size): Boolean {
            if (length < MAGIC.size) return false
            for (i in MAGIC.indices) if (bytes[i] != MAGIC[i]) return false
            return true
        }
    }
}
