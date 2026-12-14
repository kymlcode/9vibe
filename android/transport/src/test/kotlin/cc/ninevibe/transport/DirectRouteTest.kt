package cc.ninevibe.transport

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

/** A wire that lets a device in at once; the host's `serverInfo` says whether it knows the direct connection. */
class AdmittingWire(private val direct: Boolean = true, private val diesAfterAdmission: Boolean = false) : WireSocket {
    val emitted = mutableListOf<Pair<String, List<Any?>>>()
    /** Answers an acknowledged event; null leaves it unanswered. */
    var ackReply: ((String, List<Any?>) -> List<Any?>?)? = null
    override var onConnect: (() -> Unit)? = null
    override var onDisconnect: ((String) -> Unit)? = null
    override var onEvent: ((String, List<Any?>) -> Unit)? = null
    var isConnected = false
        private set
    override fun connect(auth: Map<String, Any>) { isConnected = true; onConnect?.invoke() }
    override fun disconnect() { if (isConnected) { isConnected = false; onDisconnect?.invoke("io client disconnect") } }
    override fun emit(event: String, items: List<Any?>) {
        emitted += event to items
        if (event != "device:clientReady") return
        host("serverInfo", info(direct))
        host("terminal:ready")
        host("device:approved")
        if (diesAfterAdmission) drop()
    }
    override fun emitWithAck(event: String, items: List<Any?>, timeoutMillis: Long, completion: (List<Any?>?) -> Unit) {
        emitted += event to items
        ackReply?.invoke(event, items)?.let(completion)
    }
    override fun post(block: () -> Unit) = block()
    override fun postDelayed(delayMillis: Long, block: () -> Unit): () -> Unit = {}
    fun host(event: String, vararg items: Any?) = onEvent?.invoke(event, items.toList())
    fun drop() { isConnected = false; onDisconnect?.invoke("transport close") }

    companion object {
        fun info(direct: Boolean, punch: Boolean = false) = JSONObject("""{"version":"1","caps":{${if (direct) "\"direct\":1" else ""}${if (direct && punch) "," else ""}${if (punch) "\"punch\":1" else ""}}}""")
    }
}

/** When the direct connection is made, dropped and tried again. The links are scripted; the real one is tested on the phone. */
@OptIn(ExperimentalCoroutinesApi::class)
class DirectRouteTest {
    class FakeLink : DirectLink {
        override var path: DirectPath? = DirectPath.SameNetwork
        override val isUsable: Boolean get() = !closed
        override var onClosed: (() -> Unit)? = null
        var closed = false
        private var waiting: CompletableDeferred<HostEndpoint>? = null
        override suspend fun open(): HostEndpoint = CompletableDeferred<HostEndpoint>().also { waiting = it }.await()
        fun succeed() { waiting?.complete(HostEndpoint(URI("http://127.0.0.1:1"))); waiting = null }
        fun fail(error: Throwable = HostError.Timeout) { waiting?.completeExceptionally(error); waiting = null }
        override fun close() { closed = true; fail() }
    }

    /** Sleeps that end when the test says so. */
    class Sleeper {
        private val waits = mutableListOf<CompletableDeferred<Unit>>()
        val asked = mutableListOf<Double>()
        suspend fun sleep(t: Double) { val d = CompletableDeferred<Unit>(); waits += d; asked += t; d.await() }
        fun wakeAll() { val all = waits.toList(); waits.clear(); all.forEach { it.complete(Unit) } }
        val last get() = asked.last()
        val count get() = asked.size
    }

    private val identity = DeviceIdentity("d", "d:p")
    private val credentials = Credentials("sk-abcdefgh-abcdefgh", "x")
    private val endpoint = HostEndpoint(URI("http://127.0.0.1:1"))
    private var relay: HostConnection? = null
    private val relayWires = mutableListOf<AdmittingWire>()
    private val links = mutableListOf<FakeLink>()
    private val wires = mutableListOf<AdmittingWire>()
    private var now = 1000.0
    private var changes = 0
    private val sleeper = Sleeper()
    private var inUse: HostConnection? = null

    private suspend fun connectRelay(direct: Boolean = true) {
        val wire = AdmittingWire(direct)
        relayWires += wire
        val conn = HostConnection(endpoint, identity, credentials, wire)
        conn.open(2000)
        relay = conn
    }

    private fun TestScope.makeRoute(connection: suspend (HostEndpoint) -> HostConnection = { e ->
        wires += AdmittingWire(); HostConnection(e, identity, credentials, wires.last())
    }) = DirectRoute(backgroundScope, relay = { relay }, makeLink = { links += FakeLink(); links.last() }, makeConnection = connection,
        clock = { now }, sleep = { sleeper.sleep(it) }).also { it.onChange = { changes++ } }

    private suspend fun TestScope.connected(): DirectRoute {
        connectRelay()
        val route = makeRoute()
        route.isWanted = true
        runCurrent()
        assertEquals(1, links.size)
        links[0].succeed()
        runCurrent()
        assertNotNull(route.connection)
        return route
    }

    @Test fun nothingHappensUntilItIsWanted() = runTest {
        connectRelay()
        val route = makeRoute()
        route.relayReady()
        route.networkChanged()
        runCurrent()
        assertTrue(links.isEmpty())
        assertNull(route.connection)
    }

    @Test fun connectsAndLetsGo() = runTest {
        val route = connected()
        assertEquals(HostConnection.State.Admitted, route.connection?.state)
        assertEquals(DirectPath.SameNetwork, route.path)
        assertEquals(1, changes)
        route.isWanted = false
        assertNull(route.connection)
        assertNull(route.path)
        assertTrue(links[0].closed)
        assertFalse(wires[0].isConnected)
        runCurrent()
        assertEquals("nobody wants another one", 1, links.size)
    }

    @Test fun aHostThatDoesNotKnowItIsNotAsked() = runTest {
        connectRelay(direct = false)
        val route = makeRoute()
        route.isWanted = true
        route.relayReady()
        runCurrent()
        assertTrue(links.isEmpty())
        relayWires[0].host("serverInfo", AdmittingWire.info(true))       // it was updated and says so
        route.relayReady()
        runCurrent()
        assertEquals(1, links.size)
    }

    @Test fun wantedBeforeTheRelayIsThere() = runTest {
        val route = makeRoute()
        route.isWanted = true
        runCurrent()
        assertTrue(links.isEmpty())
        connectRelay()
        route.relayReady()
        runCurrent()
        assertEquals(1, links.size)
    }

    @Test fun failuresWaitLongerAndLonger() = runTest {
        connectRelay()
        val route = makeRoute()
        route.isWanted = true
        for ((index, pause) in listOf(5.0, 15.0, 60.0, 900.0, 900.0).withIndex()) {
            runCurrent()
            assertEquals("attempt $index", index + 1, links.size)
            links[index].fail()
            runCurrent()
            assertEquals("pause $index", index + 1, sleeper.count)
            assertEquals(pause, sleeper.last, 0.0)
            route.relayReady()                                                // the same relay: no reason to hurry
            runCurrent()
            assertEquals(index + 1, links.size)
            sleeper.wakeAll()
        }
        assertNull(route.connection)
        assertEquals(0, changes)
    }

    @Test fun whenEveryWayWasTriedItIsTriedOnceMoreAndThenRarely() = runTest {
        connectRelay()
        val route = makeRoute()
        route.isWanted = true
        for ((index, pause) in listOf(60.0, 900.0, 900.0).withIndex()) {
            runCurrent()
            assertEquals(index + 1, links.size)
            links[index].fail(DirectLinkUnlikely())
            runCurrent()
            assertEquals(index + 1, sleeper.count)
            assertEquals(pause, sleeper.last, 0.0)
            sleeper.wakeAll()
        }
    }

    @Test fun aChangeOfNetworkStartsTheWaitingOver() = runTest {
        connectRelay()
        val route = makeRoute()
        route.isWanted = true
        for (pause in listOf(5.0, 15.0)) {
            runCurrent()
            links.last().fail()
            runCurrent()
            assertEquals(pause, sleeper.last, 0.0)
            sleeper.wakeAll()
        }
        runCurrent()
        assertEquals(3, links.size)
        route.networkChanged()
        runCurrent()
        assertEquals("a moment for the new network to settle", 0.7, sleeper.last, 0.0)
        sleeper.wakeAll()
        runCurrent()
        assertEquals(4, links.size)
        links.last().fail()
        runCurrent()
        assertEquals("the failures before the change are forgotten", 5.0, sleeper.last, 0.0)
    }

    @Test fun aNewRelayConnectionEndsThePause() = runTest {
        connectRelay()
        val route = makeRoute()
        route.isWanted = true
        runCurrent()
        links[0].fail()
        runCurrent()
        assertEquals(1, sleeper.count)
        connectRelay()
        route.relayReady()
        runCurrent()
        assertEquals("at once", 2, links.size)
        sleeper.wakeAll()                                                     // the old pause ends: it must not start a third
        runCurrent()
        assertEquals(2, links.size)
    }

    @Test fun aBrokenLinkGoesBackToTheRelayAndTriesAgain() = runTest {
        val route = connected()
        now += 40
        links[0].onClosed?.invoke()
        runCurrent()
        assertNull(route.connection)
        assertEquals(2, changes)
        assertEquals(1, sleeper.count)
        assertEquals(5.0, sleeper.last, 0.0)
        sleeper.wakeAll()
        runCurrent()
        assertEquals(2, links.size)
        links[1].succeed()
        runCurrent()
        assertNotNull(route.connection)
        wires[1].drop()                                                       // the connection itself ends at once this time
        runCurrent()
        assertNull(route.connection)
        assertEquals(2, sleeper.count)
        assertEquals("it did not last, so it counts as a failure", 15.0, sleeper.last, 0.0)
        assertTrue(links[1].closed)
    }

    @Test fun theRelayMayDropWhileTheDirectConnectionGoesOn() = runTest {
        val route = connected()
        relayWires[0].drop()
        relay = null
        runCurrent()
        assertEquals(HostConnection.State.Admitted, route.connection?.state)
        connectRelay()
        route.relayReady()
        runCurrent()
        assertEquals(1, links.size)
        assertEquals(1, changes)
    }

    @Test fun aChangeOfNetworkMakesANewLinkBesideTheOldOne() = runTest {
        val route = connected()
        val first = route.connection
        route.networkChanged()
        route.networkChanged()
        runCurrent()
        assertEquals("the first of the two never began", 1, sleeper.count)
        assertEquals(0.7, sleeper.last, 0.0)
        sleeper.wakeAll()
        runCurrent()
        assertEquals("one new link", 2, links.size)
        assertSame("the old one is used until the new one is there", first, route.connection)
        assertFalse(links[0].closed)
        var seen: HostConnection.State? = null
        route.onChange = { seen = first?.state }
        links[1].succeed()
        runCurrent()
        assertNotEquals(first, route.connection)
        assertEquals("the old one could still be told goodbye", HostConnection.State.Admitted, seen)
        assertTrue(links[0].closed)
        assertNotEquals(HostConnection.State.Admitted, first?.state)
    }

    @Test fun theOldLinkBreaksWhileTheNewOneIsMade() = runTest {
        val route = connected()
        route.networkChanged()
        runCurrent()
        sleeper.wakeAll()
        runCurrent()
        assertEquals(2, links.size)
        links[0].onClosed?.invoke()
        runCurrent()
        assertNull(route.connection)
        links[1].succeed()
        runCurrent()
        assertNotNull(route.connection)
        assertEquals(2, links.size)
    }

    @Test fun aConnectionThatEndsInTheMomentItIsAdmittedIsNotTaken() = runTest {
        connectRelay()
        var first = true
        val route = makeRoute { e ->
            val wire = AdmittingWire(diesAfterAdmission = first)
            first = false
            wires += wire
            HostConnection(e, identity, credentials, wire)
        }
        route.isWanted = true
        runCurrent()
        links[0].succeed()
        runCurrent()
        assertEquals("counts as a failure", 1, sleeper.count)
        assertNull(route.connection)
        sleeper.wakeAll()
        runCurrent()
        assertEquals(2, links.size)
        links[1].succeed()
        runCurrent()
        assertNotNull(route.connection)
    }

    /** Returns with a second link that is ready while the owner still works over the first. */
    private suspend fun TestScope.replacedWhileInUse(): Pair<DirectRoute, HostConnection> {
        val route = connected()
        val first = route.connection!!
        inUse = first
        route.isInUse = { inUse === it }
        route.networkChanged()
        runCurrent()
        sleeper.wakeAll()
        runCurrent()
        assertEquals(2, links.size)
        links[1].succeed()
        runCurrent()
        assertNotEquals(first, route.connection)
        assertEquals("the owner is in the middle of something", HostConnection.State.Admitted, first.state)
        assertFalse(links[0].closed)
        return route to first
    }

    @Test fun aReplacedConnectionIsClosedWhenItsOwnerHasMoved() = runTest {
        val (route, first) = replacedWhileInUse()
        val before = changes
        inUse = route.connection
        runCurrent()
        assertEquals(2, sleeper.count)
        sleeper.wakeAll()
        runCurrent()
        assertTrue(links[0].closed)
        assertNotEquals(HostConnection.State.Admitted, first.state)
        assertEquals(before, changes)
    }

    @Test fun aReplacedConnectionThatBreaksTellsItsOwner() = runTest {
        val (route, first) = replacedWhileInUse()
        val before = changes
        links[0].onClosed?.invoke()
        assertNotEquals(HostConnection.State.Admitted, first.state)
        runCurrent()
        assertEquals(2, sleeper.count)
        sleeper.wakeAll()
        runCurrent()
        assertEquals(before + 1, changes)
        assertEquals(HostConnection.State.Admitted, route.connection?.state)
    }

    @Test fun lettingGoClosesAReplacedConnectionToo() = runTest {
        val (route, first) = replacedWhileInUse()
        route.isWanted = false
        assertNotEquals(HostConnection.State.Admitted, first.state)
        assertTrue(links[0].closed && links[1].closed)
    }

    @Test fun lettingGoDuringAnAttempt() = runTest {
        connectRelay()
        val route = makeRoute()
        route.isWanted = true
        runCurrent()
        assertEquals(1, links.size)
        route.isWanted = false
        runCurrent()
        assertTrue(links[0].closed)
        assertNull(route.connection)
        assertEquals(0, changes)
        assertEquals(0, sleeper.count)
        route.isWanted = true
        runCurrent()
        assertEquals("a fresh one", 2, links.size)
        links[1].succeed()
        runCurrent()
        assertNotNull(route.connection)
    }
}
