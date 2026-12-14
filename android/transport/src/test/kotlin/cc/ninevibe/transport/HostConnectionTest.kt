package cc.ninevibe.transport

import cc.ninevibe.protocol.B64
import cc.ninevibe.protocol.TailSeal
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.URI
import java.security.SecureRandom

/** The iOS `HostConnectionTests` that matter for the Android client, on a hand-driven wire. */
class HostConnectionTest {
    private val hostPriv = ByteArray(32).also(SecureRandom()::nextBytes)
    private val hostPub = B64.encode(TailSeal.publicKeyOf(hostPriv))
    private val id = DeviceIdentity("dev-1", "dev-1:android-x")
    private val head = "sk-abcd1234-qrstuvwx"

    private fun connection(wire: FakeWire, creds: Credentials = Credentials(head, "mnpqrstu", hostPub)) =
        HostConnection(HostEndpoint(URI("http://127.0.0.1:1")), id, creds, wire)

    @Suppress("UNCHECKED_CAST")
    @Test fun theTailIsSealedToThePinnedKeyAndFreshEveryAttempt() {
        val a = Credentials(head, "mnpqrstu", hostPub).handshakeAuth(id)
        val b = Credentials(head, "mnpqrstu", hostPub).handshakeAuth(id)
        assertEquals(setOf("deviceId", "peerId", "apiKey", "keyTailSealed"), a.keys)
        val sealed = a["keyTailSealed"] as Map<String, String>
        assertEquals("mnpqrstu", TailSeal.open(TailSeal.Sealed(sealed["epk"]!!, sealed["iv"]!!, sealed["ct"]!!), hostPriv))
        assertTrue(a.toString().indexOf("mnpqrstu") < 0)
        assertFalse(a["keyTailSealed"] == b["keyTailSealed"])
    }

    @Test fun withoutAPinOrWithAnUnusableOneThePlainTailIsSent() {
        assertEquals("mnpqrstu", Credentials(head, "mnpqrstu").handshakeAuth(id)["keyTail"])
        assertEquals("mnpqrstu", Credentials(head, "mnpqrstu", "AAAA").handshakeAuth(id)["keyTail"])
        val pairing = Credentials(head, null, hostPub, tempKey = "ABCDEF").handshakeAuth(id)
        assertEquals("ABCDEF", pairing["tempKey"]); assertNull(pairing["keyTail"]); assertNull(pairing["keyTailSealed"])
    }

    @Test fun capsAndReadyGoOutOnlyOnceTheLinkIsUp() = runBlocking {
        val wire = FakeWire(); val c = connection(wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.open() } }
        assertEquals(1, wire.auths.size); assertTrue(wire.emitted.isEmpty())
        wire.up()
        assertEquals(listOf("caps", "device:clientReady"), wire.emitted.map { it.first })
        assertEquals(mapOf("binOut" to true), wire.emitted[0].second[0])
        c.close(); open.await(); Unit
    }

    @Test fun admissionNeedsBothEventsInEitherOrderAndWaitsForTheHostsUser() = runBlocking {
        for (order in listOf(listOf("device:approved", "terminal:ready"), listOf("terminal:ready", "device:approved"))) {
            val wire = FakeWire(); val c = connection(wire)
            val states = mutableListOf<String>(); c.onStateChange = { states += it.toString() }
            val open = async(start = CoroutineStart.UNDISPATCHED) { c.open() }
            wire.up(); wire.host("device:pendingApproval")
            wire.host(order[0]); yield()
            assertFalse(open.isCompleted)
            wire.host(order[1]); open.await()
            assertEquals(listOf("Connecting", "AwaitingHostApproval", "Admitted"), states)
        }
    }

    @Test fun everyRejectionReasonIsMappedAndKeptWhenTheHostThenHangsUp() = runBlocking {
        val cases = listOf("mismatch" to RejectReason.Mismatch, "seal-unreadable" to RejectReason.SealUnreadable,
            "proof-timeout" to RejectReason.ProofTimeout, "odd" to RejectReason.Other("odd"))
        for ((wireReason, expected) in cases) {
            val wire = FakeWire(); val c = connection(wire)
            val open = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.open() } }
            wire.up(); wire.host("device:tailRejected", JSONObject().put("reason", wireReason)); wire.drop("io server disconnect")
            val e = open.await().exceptionOrNull() as HostError.Rejected
            assertEquals(expected, e.reason); assertEquals(HostConnection.State.Rejected(expected), c.state)
        }
        val wire = FakeWire(); val c = connection(wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.open() } }
        wire.up(); wire.host("device:rejected")
        assertEquals(RejectReason.DeviceRejected, (open.await().exceptionOrNull() as HostError.Rejected).reason)
    }

    @Test fun theIssuedKeyIsHandedToTheOwner() = runBlocking {
        val wire = FakeWire(); val c = connection(wire, Credentials(head, "XY", hostPub, tempKey = "ABCDEF"))
        var issued: String? = null; c.onKeyIssued = { issued = it }
        val open = async(start = CoroutineStart.UNDISPATCHED) { c.open() }
        wire.up(); wire.host("device:keyIssued", JSONObject().put("tail", "mnpqrstu"))
        wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        assertEquals("mnpqrstu", issued)
    }

    @Test fun openTimesOutAndCannotBeCalledTwice() = runBlocking {
        val wire = FakeWire(); val c = connection(wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.open(5_000) } }
        try { c.open(); fail() } catch (e: HostError) { assertEquals(HostError.NotAdmitted, e) }
        var closedWith: String? = null; c.onClosed { closedWith = it }
        wire.elapse()
        assertEquals(HostError.Timeout, open.await().exceptionOrNull())
        assertTrue("no half-open socket left", wire.disconnects > 0)
        assertTrue("the state says so: ${c.state}", c.state is HostConnection.State.Closed)
        assertEquals("io client disconnect", closedWith)
    }

    @Test fun closingWhileOpeningFailsTheOpenWithOurReason() = runBlocking {
        val wire = FakeWire(); val c = connection(wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.open() } }
        c.close(); wire.drop("io client disconnect")
        assertEquals("closed by client", (open.await().exceptionOrNull() as HostError.ConnectionLost).reason)
        assertEquals(HostConnection.State.Closed("closed by client"), c.state)
    }

    private suspend fun admitted(wire: FakeWire): HostConnection = kotlinx.coroutines.coroutineScope {
        val c = connection(wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { c.open() }
        wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        c
    }

    @Test fun requestsAreRefusedBeforeAdmissionAndAnsweredAfter() = runBlocking {
        val c0 = connection(FakeWire())
        try { c0.send("input", mapOf("x" to 1)); fail() } catch (e: HostError) { assertEquals(HostError.NotAdmitted, e) }
        val wire = FakeWire(); val c = admitted(wire)
        val reply = async(start = CoroutineStart.UNDISPATCHED) { c.request("peekSeq", mapOf("sessionId" to "s")) }
        val (event, items, answer) = wire.acks.single()
        assertEquals("peekSeq", event); assertEquals(mapOf("sessionId" to "s"), items[0])
        answer(listOf(JSONObject().put("seq", 7), "ignored"))
        assertEquals(7, (reply.await() as JSONObject).getInt("seq"))
        assertEquals(0, c.pendingRequestCount)
    }

    @Test fun aMissingAckIsATimeoutAndALostLinkFailsWhatIsWaiting() = runBlocking {
        val wire = FakeWire(); val c = admitted(wire)
        val slow = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.request("a") } }
        wire.elapse()
        assertEquals(HostError.Timeout, slow.await().exceptionOrNull())
        val waiting = async(start = CoroutineStart.UNDISPATCHED) { runCatching { c.request("b") } }
        var closedWith: String? = null; c.onClosed { closedWith = it }
        wire.drop("transport close")
        assertEquals("transport close", (waiting.await().exceptionOrNull() as HostError.ConnectionLost).reason)
        assertEquals("transport close", closedWith); assertEquals(0, c.pendingRequestCount)
        assertEquals(HostConnection.State.Closed("transport close"), c.state)
    }

    @Test fun listenersReceiveEventsUntilCancelled() = runBlocking {
        val wire = FakeWire(); val c = admitted(wire)
        val got = mutableListOf<Any?>()
        val sub = c.on("statusChange") { got += it.firstOrNull() }
        wire.host("statusChange", "a"); sub.cancel(); wire.host("statusChange", "b")
        assertEquals(listOf<Any?>("a"), got)
        val errors = mutableListOf<List<Any?>>(); c.onWireError = { errors += it }
        wire.host("wire:error", "boom")
        assertEquals(listOf(listOf<Any?>("boom")), errors)
    }
}
