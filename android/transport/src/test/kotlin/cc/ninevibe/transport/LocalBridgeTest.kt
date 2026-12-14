package cc.ninevibe.transport

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit

/** The door on this device's loopback: who gets in, and that bytes arrive whole. Without WebRTC. */
class LocalBridgeTest {
    /** Gives back what it gets, and asks for a pause after every piece. */
    private class Echo(private val queue: java.util.concurrent.ScheduledExecutorService) : ByteStream {
        override var onData: ((ByteArray) -> Unit)? = null
        override var onWritable: (() -> Unit)? = null
        override var onClose: (() -> Unit)? = null
        @Volatile var closed = false
        override fun send(data: ByteArray): Boolean {
            onData?.invoke(data)
            queue.schedule({ if (!closed) onWritable?.invoke() }, 500, TimeUnit.MICROSECONDS)
            return false
        }
        override fun close() { closed = true }
    }

    private val queue = LocalBridge.newQueue("test-bridge")
    private val streams = java.util.Collections.synchronizedList(mutableListOf<Echo>())

    private fun bridge() = LocalBridge(queue, "secret") { Echo(queue).also { streams += it } }

    /** Sends the pieces and reads until `count` bytes came or the connection ended. */
    private fun talk(port: Int, pieces: List<ByteArray>, expecting: Int): ByteArray {
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 3000
            val writer = Thread {
                try { for (p in pieces) { s.getOutputStream().write(p); s.getOutputStream().flush(); Thread.sleep(10) } } catch (_: IOException) {}
            }.apply { start() }
            val all = ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            try {
                while (all.size() < expecting) {
                    val n = s.getInputStream().read(buffer)
                    if (n < 0) break
                    all.write(buffer, 0, n)
                }
            } catch (_: SocketTimeoutException) {} catch (_: IOException) {}
            writer.join(5000)
            return all.toByteArray()
        }
    }

    private fun text(vararg parts: String) = parts.map { it.toByteArray() }

    @Test fun aRequestWithTheSecretGetsThroughWithoutIt() {
        val bridge = bridge(); val port = bridge.start()
        try {
            val pieces = text("GET /socket.io HTTP/1.1\r\nHost: 127.0.0.1\r\nX-9Vibe-Dir", "ect: secret\r\nUpgrade: websocket\r\n", "\r\nafter")
            val expected = "GET /socket.io HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n\r\nafter"
            assertEquals(expected, String(talk(port, pieces, expected.length)))
        } finally { bridge.stop() }
    }

    @Test fun nobodyElseGetsIn() {
        val bridge = bridge(); val port = bridge.start()
        try {
            for (request in listOf("GET / HTTP/1.1\r\nHost: x\r\n\r\n", "GET / HTTP/1.1\r\nx-9vibe-direct: guess\r\n\r\n", "GET / HTTP/1.1\r\nx-other: secret\r\n\r\n",
                "GET / HTTP/1.1\r\nHost: x\r\n\r\nx-9vibe-direct: secret\r\n\r\n", "a".repeat(40_000))) {
                assertEquals(request.take(60), 0, talk(port, text(request), 1).size)
            }
            assertTrue("no stream to the computer was opened", streams.isEmpty())
        } finally { bridge.stop() }
    }

    @Test fun aHeadThatDripsIsNotWaitedForForever() {
        val bridge = bridge(); val port = bridge.start()
        try {
            Socket("127.0.0.1", port).use { s ->
                s.soTimeout = 9000
                s.getOutputStream().write("GET / HTTP/1.1\r\n".toByteArray())
                val began = System.nanoTime()
                // Nothing more comes: the door closes after its time (5 s).
                assertEquals(-1, s.getInputStream().read())
                assertTrue((System.nanoTime() - began) / 1e9 in 4.0..7.5)
            }
        } finally { bridge.stop() }
    }

    @Test fun megabytesArriveWholeThroughAStreamThatOftenPauses() {
        val bridge = bridge(); val port = bridge.start()
        try {
            val head = "GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n".toByteArray()
            val body = ByteArray(3_000_000) { (it * 31 xor (it shr 8)).toByte() }
            val back = talk(port, listOf(head, body), 18 + body.size)
            assertArrayEquals("GET / HTTP/1.1\r\n\r\n".toByteArray() + body, back)
        } finally { bridge.stop() }
    }

    @Test fun theEndOfOneSideEndsTheOther() {
        val bridge = bridge(); val port = bridge.start()
        try {
            talk(port, text("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n"), 5)         // then the client goes away
            Thread.sleep(300)
            assertTrue(streams[0].closed)
            val ended = java.util.concurrent.Executors.newSingleThreadExecutor().submit<ByteArray> {
                talk(port, text("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n"), Int.MAX_VALUE)
            }
            Thread.sleep(300)
            queue.submit { streams[1].onClose?.invoke() }.get()                              // the computer closes
            assertTrue(ended.get(5, TimeUnit.SECONDS).isNotEmpty())
        } finally { bridge.stop() }
    }

    @Test fun onlyFourAtATimeAndStoppingLetsGoOfThemAll() {
        val bridge = bridge(); val port = bridge.start()
        val sockets = (1..4).map { Socket("127.0.0.1", port).also { s -> s.getOutputStream().write("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n".toByteArray()) } }
        try {
            Thread.sleep(300)
            assertEquals(4, streams.size)
            val fifth = Socket("127.0.0.1", port)
            fifth.soTimeout = 2000
            assertEquals("the fifth is turned away", -1, fifth.getInputStream().read())
            fifth.close()
            bridge.stop()
            Thread.sleep(300)
            assertTrue(streams.all { it.closed })
            for (s in sockets) { s.soTimeout = 2000; var n: Int; do { n = s.getInputStream().read() } while (n >= 0); assertEquals(-1, n) }
            assertFalse(try { Socket("127.0.0.1", port).close(); true } catch (_: IOException) { false })
        } finally { bridge.stop(); sockets.forEach { it.close() } }
    }

    @Test fun theSecretIsRemovedOnlyFromTheHeadAndOnlyOnce() {
        fun strip(request: String) = LocalBridge.withoutToken(request.toByteArray(), "secret")?.let { String(it) }
        assertEquals("GET / HTTP/1.1\r\nHost: x\r\n\r\n", strip("GET / HTTP/1.1\r\nx-9vibe-direct:   secret \r\nHost: x\r\n\r\n"))
        assertEquals("twice is not allowed", null, strip("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\nX-9Vibe-Direct: secret\r\n\r\n"))
        assertEquals("incomplete", null, strip("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n"))
        assertEquals(null, LocalBridge.withoutToken(byteArrayOf(0xff.toByte(), 13, 10, 13, 10), "secret"))
        assertEquals(64, LocalBridge.newToken().length)
    }
}
