package cc.ninevibe.transport

import cc.ninevibe.protocol.Hex
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.nio.channels.DatagramChannel

/** The packets and the meeting of ports (host/transport/holePunch.js), with a plain socket as the computer. */
class HolePunchTest {
    /** The computer's port, played by a plain socket. */
    private class Computer : AutoCloseable {
        val socket = DatagramSocket(0, InetAddress.getByName("127.0.0.1"))
        val port = socket.localPort
        fun next(withinMs: Int = 2000): DatagramPacket? {
            socket.soTimeout = withinMs
            val packet = DatagramPacket(ByteArray(2048), 2048)
            return try { socket.receive(packet); DatagramPacket(packet.data.copyOf(packet.length), packet.length, packet.socketAddress) } catch (_: SocketTimeoutException) { null }
        }
        fun send(data: ByteArray, to: java.net.SocketAddress) = socket.send(DatagramPacket(data, data.size, to))
        override fun close() = socket.close()
    }

    private val token = ByteArray(16) { it.toByte() }

    @Test fun thePacketsAreTheOnesOfTheHost() {
        // The same bytes are in host/test/directLink.test.mjs.
        assertEquals("f956485001000102030405060708090a0b0c0d0e0f", Hex.encode(HolePunch.packet(HolePunch.Kind.Hello, token)))
        assertEquals(HolePunch.Kind.Heard, HolePunch.kind(HolePunch.packet(HolePunch.Kind.Heard, token), token = token))
        assertNull(HolePunch.kind(HolePunch.packet(HolePunch.Kind.Heard, token), token = ByteArray(16) { (it + 1).toByte() }))
        assertNull(HolePunch.kind(byteArrayOf(0xf9.toByte()), token = token))
        assertNull(HolePunch.kind(HolePunch.packet(HolePunch.Kind.Hello, token) + byteArrayOf(0), token = token))
        assertTrue(HolePunch.isPunch(HolePunch.packet(HolePunch.Kind.Hello, ByteArray(16))))
        assertFalse(HolePunch.isPunch(byteArrayOf(23, 0xfe.toByte(), 0xfd.toByte(), 0, 0)))
    }

    @Test fun theSocketThatWasHeardIsTheOneThatIsKept() = runBlocking {
        Computer().use { computer ->
            val wrong = HolePunch.packet(HolePunch.Kind.Heard, ByteArray(16) { 9 })
            val met = async(kotlinx.coroutines.Dispatchers.Default) { HolePunch().meet("127.0.0.1", computer.port, token, 5.0, socketCount = 20) }
            val ports = mutableSetOf<Int>()
            repeat(20) {
                val got = assertNotNull(computer.next())
                assertEquals(HolePunch.Kind.Hello, HolePunch.kind(got.data, got.length, token))
                ports += (got.socketAddress as InetSocketAddress).port
                computer.send(wrong, got.socketAddress)                // without the token it says nothing
            }
            assertEquals("each from a port of its own", 20, ports.size)
            val chosen = assertNotNull(computer.next())               // the next round
            computer.send(HolePunch.packet(HolePunch.Kind.Heard, token), chosen.socketAddress)
            val channel = met.await()
            try { assertEquals((chosen.socketAddress as InetSocketAddress).port, (channel.localAddress as InetSocketAddress).port) } finally { channel.close() }
        }
    }

    private fun assertNotNull(p: DatagramPacket?): DatagramPacket = org.junit.Assert.assertNotNull("nothing arrived", p).let { p!! }

    @Test fun aHelloIsAnsweredWithAHelloAndNobodyAnsweringIsGivingUp() = runBlocking {
        Computer().use { computer ->
            try { HolePunch().meet("127.0.0.1", computer.port, token, 0.3, socketCount = 4); fail("met nobody") } catch (e: HolePunch.Failure.NotMet) {}
            val punch = HolePunch()
            val began = System.nanoTime()
            launch(kotlinx.coroutines.Dispatchers.Default) { delay(100); punch.cancel() }
            try { punch.meet("127.0.0.1", computer.port, token, 10.0, socketCount = 4); fail("met nobody") } catch (e: CancellationException) {}
            assertTrue((System.nanoTime() - began) / 1e9 < 1.5)
        }
    }

    @Test fun aHelloFromTheComputerIsAnsweredByTheSameSocket() = runBlocking {
        Computer().use { computer ->
            val met = async(kotlinx.coroutines.Dispatchers.Default) { HolePunch().meet("127.0.0.1", computer.port, token, 5.0, socketCount = 3) }
            val first = assertNotNull(computer.next())
            computer.send(HolePunch.packet(HolePunch.Kind.Hello, token), first.socketAddress)
            // The reply is a hello from that very port (besides its own rounds), and then the heard ends it.
            var answered = false
            for (i in 0 until 10) {
                val got = assertNotNull(computer.next())
                if (got.socketAddress == first.socketAddress && HolePunch.kind(got.data, got.length, token) == HolePunch.Kind.Hello) { answered = true; break }
            }
            assertTrue(answered)
            computer.send(HolePunch.packet(HolePunch.Kind.Heard, token), first.socketAddress)
            met.await().close()
        }
    }

    @Test fun anAddressThatIsNotAnIpv4LiteralIsRefusedWithoutAskingAResolver() = runBlocking {
        for (bad in listOf("example.com", "::1", "256.0.0.1", "")) {
            try { HolePunch().meet(bad, 1234, token, 0.1); fail(bad) } catch (e: HolePunch.Failure.BadAddress) {}
        }
        try { HolePunch().meet("127.0.0.1", 1234, ByteArray(3), 0.1); fail("token") } catch (e: HolePunch.Failure.BadAddress) {}
    }

    @Test fun whatTheLibrarySendsGoesOutOfThePairAndBack() {
        Computer().use { computer ->
            val outside = DatagramChannel.open().connect(InetSocketAddress("127.0.0.1", computer.port))
            val path = PunchedPath.open(outside)!!
            try {
                val library = Computer()
                val stranger = Computer()
                val door = InetSocketAddress("127.0.0.1", path.port)
                library.send("question".toByteArray(), door)
                val question = assertNotNull(computer.next())
                assertEquals("question", String(question.data))
                stranger.send("me too".toByteArray(), door)           // another app on this device
                assertNull(computer.next(1000))
                computer.send(HolePunch.packet(HolePunch.Kind.Hello, token), question.socketAddress)     // late: not for the library
                computer.send("answer".toByteArray(), question.socketAddress)
                assertEquals("answer", library.next()?.let { String(it.data) })
                assertNull("the late hello never reached the library", library.next(500))
                library.close(); stranger.close()
            } finally { path.close() }
        }
    }

    @Test fun theNumbersOfTheComputersRecordsAreCountedOnTheWay() {
        Computer().use { computer ->
            val outside = DatagramChannel.open().connect(InetSocketAddress("127.0.0.1", computer.port))
            val path = PunchedPath.open(outside)!!
            try {
                Computer().use { library ->
                    library.send("hi".toByteArray(), InetSocketAddress("127.0.0.1", path.port))
                    val hi = assertNotNull(computer.next())
                    fun record(number: Long): ByteArray {
                        val value = (1L shl 48) or number
                        return byteArrayOf(23, 0xfe.toByte(), 0xfd.toByte()) + ByteArray(8) { (value shr ((7 - it) * 8)).toByte() } + byteArrayOf(0, 1, 7)
                    }
                    for (n in listOf(1L, 2L, 5L)) computer.send(record(n), hi.socketAddress)
                    repeat(3) { assertNotNull(library.next()) }
                    assertEquals(RecordCounter.Counts(3, 2), path.takeCounts())
                }
            } finally { path.close() }
        }
    }
}
