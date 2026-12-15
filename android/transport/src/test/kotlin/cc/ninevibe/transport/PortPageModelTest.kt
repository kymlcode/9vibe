package cc.ninevibe.transport

import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The state of the port page against a scripted host (feeds JSONObject like the real wire). */
class PortPageModelTest {
    private class Rig(val model: PortPageModel, val wire: FakeWire, val picks: MutableList<Pair<Int?, String?>>, val changes: IntArray)

    private fun listReply(vararg ports: Pair<Int, Boolean>, hostPort: Int = 2308) =
        listOf(JSONObject().put("ok", true).put("ports", JSONArray(ports.map { it.first })).put("hostPort", hostPort)
            .put("statuses", JSONArray(ports.map { JSONObject().put("port", it.first).put("listening", it.second) })))

    private fun sitesReply(vararg ports: Int) = listOf(JSONObject().put("sites", JSONArray(ports.map { JSONObject().put("port", it).put("name", "app$it") })))

    /** A host that keeps an allow-list, with the sites it detects. */
    private suspend fun rig(port: Int? = null, path: String? = null, allowed: MutableList<Int> = mutableListOf(), sites: List<Int> = emptyList(), failList: String? = null, failSites: Boolean = false, failAllow: String? = null): Rig {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items ->
            val body = items.firstOrNull() as? Map<*, *>
            when (event) {
                "port:list" -> failList?.let { listOf(JSONObject().put("ok", false).put("error", it)) } ?: listReply(*allowed.map { it to (it == 3000) }.toTypedArray())
                "getLocalSites" -> if (failSites) listOf(JSONObject().put("error", "scan failed")) else sitesReply(*sites.toIntArray())
                "port:allow" -> failAllow?.let { listOf(JSONObject().put("ok", false).put("error", it)) }
                    ?: run { (body?.get("port") as? Int)?.let { if (it !in allowed) { allowed += it; allowed.sort() } }; listOf(JSONObject().put("ok", true).put("ports", JSONArray(allowed))) }
                "port:disallow" -> { (body?.get("port") as? Int)?.let { allowed.remove(it) }; listOf(JSONObject().put("ok", true).put("ports", JSONArray(allowed))) }
                else -> null
            }
        }
        val picks = mutableListOf<Pair<Int?, String?>>()
        val changes = IntArray(1)
        val model = PortPageModel(RemotePort { conn }, port, path) { p, q -> picks += p to q }
        model.onChange = { changes[0]++ }
        return Rig(model, wire, picks, changes)
    }

    @Test fun theBlockStartsWithItsSavedPortAndAGoodPath() = runBlocking {
        val r = rig(3000, " api/x ")
        assertEquals(3000, r.model.activePort); assertEquals("/api/x", r.model.pathText)
        assertFalse("not allowed until the computer says so", r.model.showsPage)
        assertEquals("/", rig(null, null).model.pathText)
    }

    @Test fun refreshShowsTheAllowListTheListeningDotsAndTheDetectedServers() = runBlocking {
        val r = rig(3000, allowed = mutableListOf(3000, 5173), sites = listOf(5173, 8000))
        r.model.refreshPorts()
        assertEquals(listOf(RemotePort.PortStatus(3000, true), RemotePort.PortStatus(5173, false)), r.model.allowedStatuses)
        assertEquals(2308, r.model.hostPort)
        assertEquals(listOf(5173, 8000), r.model.discoveredSites.map { it.port })
        assertEquals("only the servers that are not allowed yet are offered", listOf(8000), r.model.extraSites.map { it.port })
        assertTrue(r.model.showsPage)
        assertFalse(r.model.loadingList); assertFalse(r.model.scanningSites); assertNull(r.model.errorMessage)
    }

    @Test fun aFailedListShowsTheErrorButTheDetectedServersStillCome() = runBlocking {
        val r = rig(sites = listOf(5173), failList = "Nothing here")
        r.model.refreshPorts()
        assertEquals("Nothing here", r.model.errorMessage)
        assertEquals(listOf(5173), r.model.discoveredSites.map { it.port })
        assertFalse(r.model.loadingList)
    }

    @Test fun aFailedScanIsNotAnError() = runBlocking {
        val r = rig(allowed = mutableListOf(3000), failSites = true)
        r.model.refreshPorts()
        assertNull(r.model.errorMessage); assertTrue(r.model.discoveredSites.isEmpty()); assertEquals(1, r.model.allowedStatuses.size)
    }

    @Test fun withoutAConnectionTheErrorSaysSo() = runBlocking {
        val model = PortPageModel(RemotePort { null }, null, null) { _, _ -> }
        model.refreshPorts()
        assertEquals("Not connected to the computer.", model.errorMessage)
        assertFalse(model.loadingList)
    }

    @Test fun choosingAPortTellsTheBlockLoadsAndClearsTheNotes() = runBlocking {
        val r = rig(allowed = mutableListOf(3000, 5173))
        r.model.refreshPorts()
        r.model.blocked("a banner")
        r.model.editPath("dash")
        val before = r.model.reloadToken
        r.model.selectPort(5173)
        assertEquals(5173, r.model.activePort); assertEquals("/dash", r.model.pathText)
        assertEquals(listOf<Pair<Int?, String?>>(5173 to "/dash"), r.picks)
        assertEquals(before + 1, r.model.reloadToken); assertNull(r.model.blockedBanner); assertNull(r.model.errorMessage)
        assertTrue(r.model.showsPage)
    }

    @Test fun theSetupPageShowsAgainForAPortThatIsNoLongerAllowed() = runBlocking {
        val r = rig(9999, allowed = mutableListOf(3000))
        r.model.refreshPorts()
        assertFalse(r.model.showsPage)
    }

    @Test fun typingInThePathBarDoesNotMoveThePage() = runBlocking {
        val r = rig(3000, "/a")
        r.model.editPath("/a/b"); r.model.editPath("/a/bc")
        assertEquals("/a/bc", r.model.pathText); assertEquals("the web view still has the old path", "/a", r.model.loadPath)
        assertEquals(0, r.model.reloadToken); assertTrue(r.picks.isEmpty())
        r.model.submitPath()
        assertEquals("/a/bc", r.model.loadPath)
        // The page's own navigation moves both.
        r.model.pathChanged(3000, "/z?q=1")
        assertEquals("/z?q=1", r.model.loadPath); assertEquals("/z?q=1", r.model.pathText)
        // Choosing a port loads the cleaned path that is in the bar.
        r.model.editPath("dash"); r.model.selectPort(3000)
        assertEquals("/dash", r.model.loadPath)
    }

    @Test fun submittingThePathCleansItAndReloads() = runBlocking {
        val r = rig(3000, "/")
        r.model.editPath("  //evil.com/x ")
        val before = r.model.reloadToken
        r.model.submitPath()
        assertEquals("/evil.com/x", r.model.pathText); assertEquals(before + 1, r.model.reloadToken)
        assertEquals(listOf<Pair<Int?, String?>>(3000 to "/evil.com/x"), r.picks)
    }

    @Test fun theReloadButtonReloadsThePageOrAsksForPortsWhenThereIsNone() = runBlocking {
        val r = rig(3000)
        val t = r.model.reloadToken
        assertTrue(r.model.reloadPage()); assertEquals(t + 1, r.model.reloadToken)
        val none = rig(null)
        assertFalse(none.model.reloadPage()); assertEquals(0, none.model.reloadToken)
    }

    @Test fun aLinkInThePageMovesThePathBarAndTheBlockOnlyWhenItChanged() = runBlocking {
        val r = rig(3000, "/a")
        r.model.pathChanged(3000, "/a")
        assertTrue(r.picks.isEmpty())
        r.model.pathChanged(3000, "/b?x=1")
        assertEquals("/b?x=1", r.model.pathText); assertEquals(listOf<Pair<Int?, String?>>(3000 to "/b?x=1"), r.picks)
    }

    @Test fun managePortsLeavesThePage() = runBlocking {
        val r = rig(3000, allowed = mutableListOf(3000))
        r.model.refreshPorts(); r.model.managePorts()
        assertNull(r.model.activePort); assertFalse(r.model.showsPage)
        assertEquals(listOf<Pair<Int?, String?>>(null to null), r.picks)
    }

    @Test fun allowAndOpenAsksTheComputerRefreshesAndOpens() = runBlocking {
        val r = rig(allowed = mutableListOf())
        r.model.allowAndOpen(5173)
        assertEquals(mapOf("port" to 5173), r.wire.emitted("port:allow").single().first())
        assertEquals(5173, r.model.activePort); assertTrue(r.model.showsPage)
        assertEquals(listOf<Pair<Int?, String?>>(5173 to "/"), r.picks)
        assertNull(r.model.errorMessage)
    }

    @Test fun aRefusedAllowShowsTheTextAndOpensNothing() = runBlocking {
        val r = rig(failAllow = "At most 32 forwarded ports allowed")
        r.model.allowAndOpen(5173)
        assertEquals("At most 32 forwarded ports allowed", r.model.errorMessage)
        assertNull(r.model.activePort); assertTrue(r.picks.isEmpty())
    }

    @Test fun theNumberFieldRejectsWhatTheComputerWouldWithoutAsking() = runBlocking {
        val r = rig()
        for (text in listOf("", "abc", "80", "70000", "3000.5", " ")) {
            r.model.newPortInput = text
            r.model.allowAndOpenInput()
            assertEquals(text, "Port must be between 1024 and 65535.", r.model.errorMessage)
        }
        assertTrue(r.wire.emitted("port:allow").isEmpty())
        r.model.newPortInput = " 8080 "
        r.model.allowAndOpenInput()
        assertEquals("", r.model.newPortInput); assertEquals(8080, r.model.activePort); assertNull(r.model.errorMessage)
    }

    @Test fun takingTheOpenPortOffTheListClosesThePageAnotherOneDoesNot() = runBlocking {
        val r = rig(3000, allowed = mutableListOf(3000, 5173))
        r.model.refreshPorts()
        r.model.disallowPort(5173)
        assertEquals(3000, r.model.activePort); assertTrue(r.picks.isEmpty())
        assertEquals(listOf(3000), r.model.allowedStatuses.map { it.port })
        r.model.disallowPort(3000)
        assertNull(r.model.activePort); assertEquals(listOf<Pair<Int?, String?>>(null to null), r.picks)
        assertTrue(r.model.allowedStatuses.isEmpty())
    }

    @Test fun onlyTheNewestRefreshIsShownWhateverOrderTheAnswersComeIn() = runBlocking {
        val wire = FakeWire(); val conn = admittedOn(wire)   // no scripted answers: they wait in wire.acks
        val model = PortPageModel(RemotePort { conn }, null, null) { _, _ -> }
        val first = launch { model.refreshPorts() }; repeat(5) { yield() }
        val second = launch { model.refreshPorts() }; repeat(5) { yield() }
        val lists = wire.acks.filter { it.first == "port:list" }
        val scans = wire.acks.filter { it.first == "getLocalSites" }
        assertEquals(2, lists.size); assertEquals(2, scans.size)
        assertTrue(model.loadingList)
        // The newer ask answers first, then the older one arrives late with other data.
        lists[1].third(listReply(5173 to true)); scans[1].third(sitesReply(8000))
        repeat(5) { yield() }
        lists[0].third(listReply(3000 to true)); scans[0].third(sitesReply(4000))
        first.join(); second.join()
        assertEquals(listOf(5173), model.allowedStatuses.map { it.port })
        assertEquals(listOf(8000), model.discoveredSites.map { it.port })
        assertFalse(model.loadingList); assertFalse(model.scanningSites)
    }

    @Test fun everyChangeIsAnnounced() = runBlocking {
        val r = rig(allowed = mutableListOf(3000))
        val start = r.changes[0]
        r.model.refreshPorts(); r.model.selectPort(3000); r.model.blocked("x"); r.model.dismissBanner(); r.model.editPath("/z")
        assertTrue(r.changes[0] - start >= 8)
        assertNull(r.model.blockedBanner)
    }

    @Test fun theQuickPortsAreTheIphonesFive() {
        assertEquals(listOf(3000, 5173, 8000, 8080, 8888), PortPageModel.QUICK_PORTS)
    }
}
