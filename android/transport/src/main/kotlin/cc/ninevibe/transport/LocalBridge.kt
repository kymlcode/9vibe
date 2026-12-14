package cc.ninevibe.transport

import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/** One byte stream to the computer. Every call and callback is on the bridge's queue. */
interface ByteStream {
    var onData: ((ByteArray) -> Unit)?
    /** The stream can take more again after [send] returned false. */
    var onWritable: (() -> Unit)?
    var onClose: (() -> Unit)?
    /** False: taken, but hold back the next one until [onWritable]. */
    fun send(data: ByteArray): Boolean
    fun close()
}

/**
 * A door on this device's loopback through which the Socket.IO library, which only speaks to an address, reaches a [ByteStream].
 * Other apps on the device can knock on it too, so only a request that carries the secret header gets through, and the header
 * stays here. Port of the iOS `LocalBridge`.
 *
 * `openStream` and every stream call run on [queue], which must be a single thread.
 */
class LocalBridge(
    private val queue: ExecutorService,
    val token: String = newToken(),
    private val openStream: () -> ByteStream?,
) {
    /** The listener broke (the app was suspended, for example). */
    @Volatile var onFailed: (() -> Unit)? = null

    private var server: ServerSocket? = null
    @Volatile private var stopped = false
    private val pipes = java.util.Collections.synchronizedSet(mutableSetOf<Pipe>())

    /** The port it listens on (127.0.0.1 only). */
    fun start(): Int {
        val s = ServerSocket(0, BACKLOG, InetAddress.getByName("127.0.0.1"))
        server = s
        Thread({ acceptLoop(s) }, "vibe-bridge-accept").apply { isDaemon = true }.start()
        return s.localPort
    }

    fun stop() {
        stopped = true
        onFailed = null
        try { server?.close() } catch (_: IOException) {}
        server = null
        for (p in pipes.toList()) p.close()
    }

    private fun acceptLoop(s: ServerSocket) {
        while (!stopped) {
            val socket = try { s.accept() } catch (_: IOException) {
                if (!stopped) onFailed?.invoke()
                return
            }
            if (pipes.size >= MAX_CONNECTIONS) { try { socket.close() } catch (_: IOException) {}; continue }
            socket.tcpNoDelay = true
            val pipe = Pipe(socket)
            pipes += pipe
            Thread({ pipe.serve() }, "vibe-bridge-pipe").apply { isDaemon = true }.start()
        }
    }

    /** One connection of the library and its stream. */
    private inner class Pipe(private val socket: Socket) {
        @Volatile private var stream: ByteStream? = null
        @Volatile private var closed = false
        private val outgoing = LinkedBlockingQueue<ByteArray>()
        private val writable = Semaphore(0)
        private val END = ByteArray(0)

        fun serve() {
            val input = socket.getInputStream()
            val first = readHead(input) ?: return close()
            val opened = try { queue.submit(Callable { openStream()?.also { attach(it) } }).get() } catch (_: Exception) { null }
            val s = opened ?: return close()
            if (closed) {          // let go while the stream was being opened
                try { queue.execute { s.onClose = null; s.close() } } catch (_: Exception) {}
                try { socket.close() } catch (_: IOException) {}
                return
            }
            Thread({ writeLoop() }, "vibe-bridge-write").apply { isDaemon = true }.start()
            val buffer = ByteArray(CHUNK_BYTES)
            var carry: ByteArray? = first
            while (!closed) {
                val data = carry ?: run {
                    val n = try { input.read(buffer) } catch (_: IOException) { -1 }
                    if (n <= 0) return close()
                    buffer.copyOf(n)
                }
                carry = null
                writable.drainPermits()
                val goOn = try { queue.submit(Callable { closed || s.send(data) }).get() } catch (_: Exception) { return close() }
                if (!goOn) waitWritable()
            }
        }

        /** Waits until the stream says it can take more; in short turns, so an end of the pipe is noticed. */
        private fun waitWritable() {
            while (!closed && !writable.tryAcquire(200, TimeUnit.MILLISECONDS)) { /* keep waiting */ }
        }

        private fun attach(s: ByteStream) {
            stream = s
            s.onData = { data -> outgoing.add(data) }
            s.onClose = { close() }
            s.onWritable = { writable.release() }
        }

        private fun writeLoop() {
            try {
                val out = socket.getOutputStream()
                while (true) {
                    val data = outgoing.take()
                    if (data === END) break
                    out.write(data)
                    out.flush()
                }
            } catch (_: IOException) {
                close()
            } catch (_: InterruptedException) {
            }
            // What has been handed over is delivered; then the connection ends.
            try { socket.shutdownOutput() } catch (_: IOException) {}
            try { socket.close() } catch (_: IOException) {}
        }

        /** Reads the request head; the request without the secret header, or null when it does not carry it. */
        private fun readHead(input: InputStream): ByteArray? {
            val deadline = System.nanoTime() + (HEAD_TIMEOUT_SECONDS * 1e9).toLong()
            var head = ByteArray(0)
            val buffer = ByteArray(MAX_HEAD_BYTES)
            try {
                while (true) {
                    // The whole head in this time, not each piece: a client that drips bytes does not hold the door.
                    val left = (deadline - System.nanoTime()) / 1_000_000
                    if (left <= 0) return null
                    socket.soTimeout = left.toInt()
                    val n = input.read(buffer, 0, MAX_HEAD_BYTES - head.size)
                    if (n <= 0) return null
                    head += buffer.copyOf(n)
                    withoutToken(head, token)?.let { socket.soTimeout = 0; return it }
                    if (head.size >= MAX_HEAD_BYTES || indexOf(head, CRLF2) >= 0) return null
                }
            } catch (_: IOException) {
                return null
            }
        }

        fun close() {
            if (closed) return
            closed = true
            pipes.remove(this)
            val s = stream
            // The stream is told on the bridge's queue, like every other call.
            if (s != null) try { queue.execute { s.onClose = null; s.close() } } catch (_: Exception) {}
            outgoing.add(END)
            writable.release()
            // A pipe that never got to start its writer ends here.
            if (s == null) try { socket.close() } catch (_: IOException) {}
        }
    }

    companion object {
        const val HEADER = "x-9vibe-direct"
        private const val MAX_HEAD_BYTES = 16 * 1024
        private const val HEAD_TIMEOUT_SECONDS = 5.0
        private const val MAX_CONNECTIONS = 4
        private const val CHUNK_BYTES = 64 * 1024
        private const val BACKLOG = 8
        private val CRLF2 = byteArrayOf(13, 10, 13, 10)

        fun newToken(): String = ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }

        /** A single thread to run a bridge's queue on. */
        fun newQueue(name: String = "vibe-direct"): ScheduledExecutorService =
            Executors.newSingleThreadScheduledExecutor { r -> Thread(r, name).apply { isDaemon = true } }

        private fun indexOf(data: ByteArray, pattern: ByteArray): Int {
            outer@ for (i in 0..data.size - pattern.size) {
                for (j in pattern.indices) if (data[i + j] != pattern[j]) continue@outer
                return i
            }
            return -1
        }

        /** The request without the secret header, or null when it is incomplete or does not carry it. */
        fun withoutToken(request: ByteArray, token: String): ByteArray? {
            val end = indexOf(request, CRLF2)
            if (end < 0) return null
            val head = try {
                Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(request, 0, end)).toString()
            } catch (_: java.nio.charset.CharacterCodingException) { return null }
            val lines = head.split("\r\n")
            val others = lines.filter { line ->
                val colon = line.indexOf(':')
                colon < 0 || line.substring(0, colon).lowercase() != HEADER || line.substring(colon + 1).trim() != token
            }
            if (others.size != lines.size - 1) return null
            return others.joinToString("\r\n").toByteArray(Charsets.UTF_8) + request.copyOfRange(end, request.size)
        }
    }
}
