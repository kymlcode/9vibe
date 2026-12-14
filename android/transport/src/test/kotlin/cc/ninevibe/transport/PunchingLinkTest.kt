package cc.ninevibe.transport

import cc.ninevibe.protocol.Hex
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.URI

/** When the hole punch is tried, and what its failures say. */
@OptIn(ExperimentalCoroutinesApi::class)
class PunchingLinkTest {
    private class FakeLink(var result: Result<HostEndpoint>, hard: Boolean = true) : OrdinaryLink {
        override val publicSeen = PublicAddresses("10.1.1.1").also { s ->
            for (port in if (hard) listOf(1, 2) else listOf(1)) s.add("candidate:1 1 udp 1 198.51.100.1 ${6000 + port} typ srflx raddr 10.1.1.1 rport 5000")
        }
        override var path: DirectPath? = null
        override val isUsable get() = !closed
        override var onClosed: (() -> Unit)? = null
        var closed = false
        override suspend fun open(): HostEndpoint = result.getOrThrow()
        override fun close() { closed = true }
    }

    private val there = HostEndpoint(URI("http://127.0.0.1:1"))
    private var met = 0
    private val failed = Result.failure<HostEndpoint>(DirectFailure.NotOpened)

    private fun TestScope.link(ordinary: FakeLink, canPunch: Boolean = true, meet: suspend () -> DirectLink) =
        PunchingLink(ordinary, { canPunch }) { met++; meet() }

    private suspend fun errorOf(link: PunchingLink): Throwable? = try { link.open(); null } catch (e: Throwable) { e }

    @Test fun onlyWhereTheOrdinaryLinkCannotWork() = runTest {
        val never: suspend () -> DirectLink = { throw HostError.Timeout }
        errorOf(link(FakeLink(Result.success(there)), meet = never))
        errorOf(link(FakeLink(failed, hard = false), meet = never))
        errorOf(link(FakeLink(failed), canPunch = false, meet = never))
        errorOf(link(FakeLink(Result.failure(DirectFailure.BadSignature)), meet = never))
        assertEquals(0, met)
        val second = FakeLink(Result.success(there)).also { it.path = DirectPath.Internet }
        val works = link(FakeLink(failed)) { second }
        var closed = 0
        works.onClosed = { closed++ }
        assertNull(errorOf(works))
        assertEquals(1, met)
        assertEquals(DirectPath.Internet, works.path)
        second.onClosed?.invoke()
        assertEquals("the owner hears of the link that is used", 1, closed)
        works.close()
        assertTrue(second.closed)
    }

    @Test fun onlyTheNetworksMakeItUnlikely() = runTest {
        for (error in listOf<Exception>(HolePunch.Failure.NotMet, DirectFailure.Refused("hard NAT"))) {
            assertTrue("$error", errorOf(link(FakeLink(failed)) { throw error }) is DirectLinkUnlikely)
        }
        assertTrue(errorOf(link(FakeLink(failed)) { FakeLink(failed) }) is DirectLinkUnlikely)
        for (error in listOf<Exception>(HostError.Timeout, DirectFailure.Refused("too many punches"))) {
            assertFalse("$error", errorOf(link(FakeLink(failed)) { throw error }) is DirectLinkUnlikely)
        }
    }

    @Test fun aSecondTryAtOnceWhenNoPairMet() = runTest {
        val second = FakeLink(Result.success(there))
        val works = link(FakeLink(failed)) { if (met == 1) throw HolePunch.Failure.NotMet else second }
        assertNull(errorOf(works))
        assertEquals(2, met)
        met = 0
        errorOf(link(FakeLink(failed)) { throw HolePunch.Failure.NotMet })
        assertEquals("and not for ever", 2, met)
        met = 0
        errorOf(link(FakeLink(failed)) { throw DirectFailure.Refused("hard NAT") })
        assertEquals("another try gives the same answer", 1, met)
    }

    @Test fun closingWhilePairIsLookedFor() = runTest {
        val late = FakeLink(Result.success(there))
        lateinit var punching: PunchingLink
        punching = link(FakeLink(failed)) { punching.close(); late }
        val error = errorOf(punching)
        assertSame(DirectFailure.Closed, error)
        assertTrue(late.closed)
    }

    @Test fun aCallerCancelledAfterThePairMetLetsTheNewLinkGo() = runTest {
        val late = FakeLink(Result.success(there))
        lateinit var caller: kotlinx.coroutines.Job
        val punching = link(FakeLink(failed)) { caller.cancel(); late }
        caller = launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) { punching.open() }
        caller.join()
        assertTrue("the link made after the cancel is not kept", late.closed)
    }

    @Test fun aCallerCancelledWhileTheNewLinkOpensLetsItGo() = runTest {
        val hang = CompletableDeferred<HostEndpoint>()
        val second = object : DirectLink {
            override val path: DirectPath? = null
            override val isUsable = true
            override var onClosed: (() -> Unit)? = null
            var closed = false
            override suspend fun open(): HostEndpoint = hang.await()
            override fun close() { closed = true }
        }
        val punching = link(FakeLink(failed)) { second }
        val caller = launch { punching.open() }
        runCurrent()
        caller.cancel()
        caller.join()
        assertTrue(second.closed)
    }

    // The request to the computer and the meeting, with the computer played by a socket and a scripted answer.

    private class PunchHost : AutoCloseable {
        val socket = DatagramSocket(0, InetAddress.getByName("127.0.0.1"))
        val token = ByteArray(16) { (it * 3).toByte() }
        @Volatile var heard = false
        private val thread = Thread {
            try {
                while (true) {
                    val p = DatagramPacket(ByteArray(64), 64)
                    socket.receive(p)
                    val kind = HolePunch.kind(p.data, p.length, token)
                    if (kind == HolePunch.Kind.Hello && !heard) {
                        heard = true
                        val reply = HolePunch.packet(HolePunch.Kind.Heard, token)
                        socket.send(DatagramPacket(reply, reply.size, p.socketAddress))
                    }
                }
            } catch (_: Exception) {}
        }.apply { isDaemon = true; start() }
        override fun close() = socket.close()
    }

    private fun admittedRelay(wire: AdmittingWire): HostConnection = runBlocking {
        HostConnection(HostEndpoint(URI("http://127.0.0.1:1")), DeviceIdentity("d", "d:p"), Credentials("sk-abcdefgh-abcdefgh", "x"), wire).also { it.open(1000) }
    }

    @Test fun thePunchIsAskedForAndTheLinkIsMadeOverTheMetPair() = runBlocking {
        PunchHost().use { host ->
            val wire = AdmittingWire()
            wire.ackReply = { event, _ ->
                if (event == "direct:punch") listOf(JSONObject().put("success", true).put("address", "127.0.0.1").put("port", host.socket.localPort).put("token", Hex.encode(host.token)))
                else null
            }
            val relay = admittedRelay(wire)
            val seen = PublicAddresses("10.1.1.1").also { s ->
                for (port in listOf(6001, 6002, 6003)) s.add("candidate:1 1 udp 1 198.51.100.1 $port typ srflx raddr 10.1.1.1 rport 5000")
            }
            var madeWith: String? = null
            var path: PunchedPath? = null
            val made = FakeLink(Result.success(there))
            val link = PunchingLink.meet(relay, seen) { id, punched -> madeWith = id; path = punched; made }
            assertSame(made, link)
            assertTrue(DirectIds.isValid(madeWith!!))
            val (event, items) = wire.emitted.first { it.first == "direct:punch" }
            val request = items[0] as Map<*, *>
            assertEquals(mapOf("v" to 1, "id" to madeWith, "addresses" to listOf("198.51.100.1"), "ports" to listOf(6001, 6002, 6003)), request)
            assertTrue(host.heard)
            assertFalse("nothing is given up when it worked", wire.emitted.any { it.first == "direct:close" })
            path!!.close()
        }
    }

    @Test fun aRefusalIsPassedOnAndTheComputerToldToLetGo() = runBlocking {
        val wire = AdmittingWire()
        wire.ackReply = { event, _ -> if (event == "direct:punch") listOf(JSONObject().put("success", false).put("error", "hard NAT")) else null }
        val relay = admittedRelay(wire)
        try {
            PunchingLink.meet(relay, PublicAddresses("10.1.1.1")) { _, _ -> fail("no link"); throw IllegalStateException() }
            fail("refused")
        } catch (e: DirectFailure.Refused) { assertEquals("hard NAT", e.reason) }
        val asked = (wire.emitted.first { it.first == "direct:punch" }.second[0] as Map<*, *>)["id"]
        val closed = wire.emitted.single { it.first == "direct:close" }.second[0] as Map<*, *>
        assertEquals(asked, closed["id"])
    }

    @Test fun anAnswerWithoutAPortOrTokenIsARefusalToo() = runBlocking {
        val wire = AdmittingWire()
        wire.ackReply = { event, _ -> if (event == "direct:punch") listOf(JSONObject().put("success", true).put("address", "127.0.0.1").put("port", 70000).put("token", "zz")) else null }
        val relay = admittedRelay(wire)
        try { PunchingLink.meet(relay, PublicAddresses("10.1.1.1")) { _, _ -> throw IllegalStateException() }; fail("refused") } catch (_: DirectFailure.Refused) {}
        assertEquals(1, wire.emitted.count { it.first == "direct:close" })
    }
}
