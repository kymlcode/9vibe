package cc.ninevibe.transport

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.Base64

/** The port forwarding calls and the URL rules, against a scripted host (feeds JSONObject like the real wire). */
class RemotePortTest {
    /** The host's port events answer `ok`, not `success`. */
    internal fun okPort(vararg pairs: Pair<String, Any?>): List<Any?> = listOf(JSONObject().put("ok", true).also { o -> pairs.forEach { (k, v) -> o.put(k, v) } })
    internal fun failPort(text: String?, blocked: Boolean? = null): List<Any?> =
        listOf(JSONObject().put("ok", false).also { o -> text?.let { o.put("error", it) }; blocked?.let { o.put("blocked", it) } })

    private suspend fun host(reply: (String, List<Any?>) -> List<Any?>?): Pair<RemotePort, FakeWire> {
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = reply
        return RemotePort { conn } to wire
    }

    private fun b64(s: String) = Base64.getEncoder().encodeToString(s.toByteArray())

    // --- pure rules (the iPhone's RemotePortTests) ---

    @Test fun portRangeIsTheHostsRange() {
        assertTrue(RemotePort.isValidPort(3000)); assertTrue(RemotePort.isValidPort(1024)); assertTrue(RemotePort.isValidPort(65535))
        assertFalse(RemotePort.isValidPort(80)); assertFalse(RemotePort.isValidPort(1023)); assertFalse(RemotePort.isValidPort(65536)); assertFalse(RemotePort.isValidPort(-1))
    }

    @Test fun pathsAreNormalizedToOneLeadingSlash() {
        assertEquals("/", RemotePort.normalizePath(null))
        assertEquals("/", RemotePort.normalizePath(""))
        assertEquals("/", RemotePort.normalizePath("   \n "))
        assertEquals("/api/v1", RemotePort.normalizePath("api/v1"))
        assertEquals("/evil.com/x", RemotePort.normalizePath("//evil.com/x"))
        assertEquals("/evil.com/x", RemotePort.normalizePath("////evil.com/x"))
        assertEquals("/ab", RemotePort.normalizePath("/a\r\nb"))
        assertEquals("/ab", RemotePort.normalizePath("/a\u0000b"))
        assertEquals("/x", RemotePort.normalizePath("/\\x"))
        assertEquals("/dash?tab=1", RemotePort.normalizePath("  /dash?tab=1 \n"))
    }

    private val scope = "abcdef0123456789"
    private fun url(rest: String) = "https://port-3000.$scope.9vibe.invalid$rest"

    @Test fun aPageUrlRoundTrips() {
        val url = RemotePort.customUrl(scope, 5173, "/dash?tab=1")!!
        assertEquals("https://port-5173.$scope.9vibe.invalid/dash?tab=1", url)
        val parsed = RemotePort.parseCustomUrl(url)!!
        assertEquals(5173, parsed.port); assertEquals("/dash?tab=1", parsed.path); assertEquals(scope, parsed.scope)
        assertEquals("/", RemotePort.parseCustomUrl(url(""))!!.path)
        assertEquals("/a?b=1", RemotePort.parseCustomUrl(url("/a?b=1"))!!.path)
    }

    @Test fun aPortTheHostWouldRefuseHasNoUrl() {
        assertNull(RemotePort.customUrl(scope, 80, "/")); assertNull(RemotePort.customUrl(scope, 70000, "/"))
    }

    @Test fun aScopeIsOneSafeLabelAndAFreshOneEveryTime() {
        for (ok in listOf("abcdef01", "a".repeat(32), "0123456789abcdef", RemotePort.newScope())) assertTrue(ok, RemotePort.isScope(ok))
        for (bad in listOf("", "abc", "a".repeat(33), "ABCDEF0123", "abc.def012", "abc-def012", "abcdef01.", ".abcdef01", "abcdef 01", "abcdef0\u00e9", "port-3000a", "abcdef01\n"))
            assertFalse(bad, RemotePort.isScope(bad))
        assertNull(RemotePort.customUrl("bad.scope", 3000, "/")); assertNull(RemotePort.customUrl("", 3000, "/"))
        val seen = (1..200).map { RemotePort.newScope() }.toSet()
        assertEquals(200, seen.size); assertTrue(seen.all { it.length == 17 && RemotePort.isScope(it) })
    }

    @Test fun anAddressOfAnotherScopeIsNotThisPagesAddress() {
        assertEquals(3000, RemotePort.parseCustomUrl(url("/x"), scope)!!.port)
        assertNull(RemotePort.parseCustomUrl(url("/x"), "abcdef0123456780"))
        assertNull(RemotePort.parseCustomUrl(url("/x"), "ABCDEF0123456789"))     // a scope is compared as written, never loosely
        assertNull(RemotePort.parseCustomUrl("https://port-3000.9vibe.invalid/x", scope))      // the old one-label host is no longer an address
    }

    @Test fun theFragmentIsNotPartOfThePathAndAnEncodedPathStaysEncoded() {
        assertEquals("/p?q=1", RemotePort.parseCustomUrl(url("/p?q=1#top"))!!.path)
        assertEquals("/a%20b/c%2Fd", RemotePort.parseCustomUrl(url("/a%20b/c%2Fd"))!!.path)
    }

    @Test fun anythingThatIsNotOurOriginDoesNotParse() {
        val h = "port-3000.$scope.9vibe.invalid"
        val bad = listOf(
            "https://example.com/", "http://$h/", "vibe-port://port-3000/", "ftp://$h/",
            "https://port-80.$scope.9vibe.invalid/", "https://port-70000.$scope.9vibe.invalid/", "https://port-03000.$scope.9vibe.invalid/", "https://port-.$scope.9vibe.invalid/",
            "https://$h.evil.com/", "https://evil.com/$h/", "https://xport-3000.$scope.9vibe.invalid/",
            "https://$h@evil.com/", "https://$h:8443/", "https://$h./", "https://user@$h/", "https://port-3000.$scope.evil.invalid/",
            // a host with no scope, with a scope that is no label, with two labels, or with the scope where the port belongs
            "https://port-3000.9vibe.invalid/", "https://port-3000.a.b.$scope.9vibe.invalid/", "https://port-3000..9vibe.invalid/", "https://port-3000.short.9vibe.invalid/",
            "https://port-3000.${"a".repeat(33)}.9vibe.invalid/", "https://port-3000.abc_def0123.9vibe.invalid/", "https://$scope.port-3000.9vibe.invalid/", "https://$scope.9vibe.invalid/",
            "https://port-3000.$scope.9vibe.invalid.9vibe.invalid/", "https://port-3000.$scope.9vibe.invalid%2eevil.com/",
            "about:blank", "data:text/html,hi", "javascript:alert(1)",
            "file:///etc/passwd", "", "//$h/", "https://127.0.0.1:3000/", "https://localhost:3000/",
        )
        bad.forEach { assertNull(it, RemotePort.parseCustomUrl(it)) }
    }

    @Test fun theSchemeAndHostAreCaseInsensitiveAndTheStandardHttpsPortIsAccepted() {
        assertEquals(3000, RemotePort.parseCustomUrl("HTTPS://PORT-3000.${scope.uppercase()}.9VIBE.INVALID/x")!!.port)
        assertEquals(3000, RemotePort.parseCustomUrl(url(":443/x"))!!.port)
    }

    @Test fun aPathStartingWithTwoSlashesIsCollapsedNotLeftForTheHostToTrip() {
        assertEquals("/evil.com/x", RemotePort.parseCustomUrl(url("//evil.com/x"))!!.path)
    }

    // --- the calls ---

    @Test fun listAllowFetchBlockedRedirectAndDisallowOverTheWire() = runBlocking {
        var allowed = mutableListOf(3000)
        val (ports, wire) = host { event, items ->
            val body = items.firstOrNull() as? Map<*, *> ?: emptyMap<String, Any?>()
            when (event) {
                "port:list" -> okPort("ports" to JSONArray(allowed), "statuses" to JSONArray(allowed.map { JSONObject().put("port", it).put("listening", it == 3000) }), "hostPort" to 2308)
                "port:allow" -> { (body["port"] as? Int)?.let { if (it !in allowed) { allowed.add(it); allowed.sort() } }; okPort("ports" to JSONArray(allowed)) }
                "port:disallow" -> { (body["port"] as? Int)?.let { allowed.remove(it) }; okPort("ports" to JSONArray(allowed)) }
                "port:fetch" -> if (body["path"] == "/blocked") failPort("Off-machine redirect blocked", blocked = true)
                else okPort("status" to 200, "statusText" to "OK", "headers" to JSONObject().put("content-type", "text/html"), "contentType" to "text/html", "bodyBase64" to b64("<h1>Hi</h1>"))
                else -> okPort()
            }
        }
        val list = ports.list()
        assertEquals(listOf(3000), list.allowed)
        assertEquals(listOf(RemotePort.PortStatus(3000, true)), list.statuses)
        assertEquals(2308, list.hostPort)

        assertEquals(listOf(3000, 5173), ports.allow(5173))
        val res = ports.fetch(3000, "/")
        assertEquals(200, res.status); assertEquals("text/html", res.contentType); assertEquals("<h1>Hi</h1>", String(res.body))
        try { ports.fetch(3000, "/blocked"); fail("expected the blocked redirect") } catch (e: RemotePort.PortError.BlockedRedirect) { assertEquals("Off-machine redirect blocked", e.message) }
        assertEquals(listOf(3000), ports.disallow(5173))
        assertTrue(wire.emitted("port:list").isNotEmpty())
    }

    @Test fun theRequestsCarryWhatTheHostReads() = runBlocking {
        val (ports, wire) = host { event, _ -> if (event == "port:fetch") okPort("status" to 204) else okPort("ports" to JSONArray(), "statuses" to JSONArray()) }
        ports.list(); ports.allow(3000); ports.disallow(3000)
        ports.fetch(3000, "api//x", "post", mapOf("accept" to "*/*"), "hello".toByteArray())
        ports.fetch(3001, "/", "GET")
        assertEquals(emptyMap<String, Any?>(), wire.emitted("port:list").single().first())
        assertEquals(mapOf("port" to 3000), wire.emitted("port:allow").single().first())
        assertEquals(mapOf("port" to 3000), wire.emitted("port:disallow").single().first())
        val fetches = wire.emitted("port:fetch").map { it.first() as Map<*, *> }
        assertEquals(mapOf("port" to 3000, "method" to "POST", "path" to "/api//x", "headers" to mapOf("accept" to "*/*"), "bodyBase64" to b64("hello")), fetches[0])
        // No headers and no body: neither key is sent.
        assertEquals(mapOf("port" to 3001, "method" to "GET", "path" to "/"), fetches[1])
    }

    @Test fun anEmptyBodyIsNotSent() = runBlocking {
        val (ports, wire) = host { _, _ -> okPort("status" to 200) }
        ports.fetch(3000, "/", "GET", body = ByteArray(0))
        assertFalse((wire.emitted("port:fetch").single().first() as Map<*, *>).containsKey("bodyBase64"))
    }

    @Test fun aPortTheHostWouldRefuseIsRefusedBeforeAskingIt() = runBlocking {
        val (ports, wire) = host { _, _ -> okPort() }
        for (call in listOf<suspend () -> Unit>({ ports.allow(80) }, { ports.disallow(70000) }, { ports.fetch(1023, "/") })) {
            try { call(); fail("expected InvalidPort") } catch (e: RemotePort.PortError.InvalidPort) { assertEquals("Port must be between 1024 and 65535.", e.message) }
        }
        assertTrue(wire.emitted("port:allow").isEmpty() && wire.emitted("port:disallow").isEmpty() && wire.emitted("port:fetch").isEmpty())
    }

    @Test fun withoutAConnectionEveryCallSaysSo() = runBlocking {
        val ports = RemotePort { null }
        for (call in listOf<suspend () -> Unit>({ ports.list() }, { ports.allow(3000) }, { ports.disallow(3000) }, { ports.fetch(3000, "/") }, { ports.discoverLocalSites() })) {
            try { call(); fail("expected NotConnected") } catch (e: RemotePort.PortError.NotConnected) { assertEquals("Not connected to the computer.", e.message) }
        }
    }

    @Test fun aRefusalCarriesTheHostsTextOrANamedDefault() = runBlocking {
        val (ports, _) = host { event, _ -> when (event) { "port:list" -> failPort("nope"); "port:allow" -> failPort(null); "port:fetch" -> failPort(null); else -> okPort() } }
        try { ports.list(); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("nope", e.message) }
        try { ports.allow(3000); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("port:allow failed", e.message) }
        try { ports.fetch(3000, "/"); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("Request failed", e.message) }
    }

    @Test fun aBlockedAnswerWithoutTextStillIsABlockedRedirect() = runBlocking {
        val (ports, _) = host { _, _ -> failPort(null, blocked = true) }
        try { ports.fetch(3000, "/x"); fail() } catch (e: RemotePort.PortError.BlockedRedirect) { assertEquals("Request failed", e.message) }
    }

    @Test fun anAnswerThatIsNoObjectIsRefused() = runBlocking {
        val (ports, _) = host { _, _ -> listOf("nope") }
        try { ports.fetch(3000, "/"); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("Malformed reply from host", e.message) }
        try { ports.list(); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("port:list failed", e.message) }
    }

    @Test fun theListToleratesWhatTheHostSendsOddly() = runBlocking {
        val (ports, _) = host { _, _ ->
            okPort(
                "ports" to JSONArray().put(3000).put(5173.0).put("x").put(JSONObject.NULL),
                "statuses" to JSONArray().put(JSONObject().put("port", 3000).put("listening", true)).put(JSONObject().put("port", 5173.0)).put(JSONObject().put("listening", true)),
            )
        }
        val l = ports.list()
        assertEquals(listOf(3000, 5173), l.allowed)
        assertEquals(listOf(RemotePort.PortStatus(3000, true), RemotePort.PortStatus(5173, false)), l.statuses)
        assertNull(l.hostPort)
        // A status list with a row that is no object is no list at all (as on the iPhone).
        val (p2, _) = host { _, _ -> okPort("ports" to JSONArray().put(3000), "statuses" to JSONArray().put("x")) }
        assertEquals(emptyList<RemotePort.PortStatus>(), p2.list().statuses)
    }

    @Test fun theFetchAnswerIsReadLeniently() = runBlocking {
        val (ports, _) = host { _, items ->
            when ((items.first() as Map<*, *>)["path"]) {
                "/bad64" -> okPort("status" to 200, "bodyBase64" to "***not base64***")
                "/num" -> okPort("status" to 404.0, "headers" to JSONObject().put("a", "b").put("n", 5).put("content-type", "image/png"), "bodyBase64" to b64("x"), "redirectPath" to "/r")
                else -> okPort()
            }
        }
        val bad = ports.fetch(3000, "/bad64")
        assertEquals(200, bad.status); assertEquals(0, bad.body.size); assertEquals("application/octet-stream", bad.contentType)
        val num = ports.fetch(3000, "/num")
        assertEquals(404, num.status); assertEquals(mapOf("a" to "b", "content-type" to "image/png"), num.headers)
        assertEquals("image/png", num.contentType)         // from the headers when the host has no contentType field
        assertEquals("/r", num.redirectPath); assertArrayEquals("x".toByteArray(), num.body)
        assertEquals(200, ports.fetch(3000, "/other").status)   // no status: 200
    }

    // --- dev server discovery (the iPhone's Stage7 test) ---

    @Test fun localSitesAreDeduplicatedFilteredAndSorted() {
        val reply = JSONObject().put("sites", JSONArray()
            .put(JSONObject().put("port", 5173).put("protocol", "HTTP").put("url", " http://localhost:5173 ").put("name", "vite-app").put("status", 200))
            .put(JSONObject().put("port", 3000).put("protocol", "http").put("url", "http://localhost:3000").put("name", "next-web").put("status", 200))
            .put(JSONObject().put("port", 3000).put("name", "duplicate"))
            .put(JSONObject().put("port", 80).put("name", "privileged-ignored"))
            .put(JSONObject().put("name", "no port"))
            .put(JSONObject().put("port", 8000).put("protocol", "https").put("name", "  ")))
        val sites = RemotePort.parseLocalSites(reply)
        assertEquals(listOf(3000, 5173, 8000), sites.map { it.port })
        assertEquals("next-web", sites[0].name)
        assertEquals("http", sites[1].protocolName); assertEquals("http://localhost:5173", sites[1].url); assertEquals(200, sites[1].status)
        assertEquals("localhost:8000", sites[2].name); assertEquals("https://localhost:8000", sites[2].url); assertNull(sites[2].status)
    }

    @Test fun aSiteRowThatIsNoObjectMakesTheWholeListUnreadableAsOnTheIphone() {
        val reply = JSONObject().put("sites", JSONArray().put(JSONObject().put("port", 3000).put("name", "a")).put("junk"))
        assertEquals(emptyList<RemotePort.LocalSite>(), RemotePort.parseLocalSites(reply))
    }

    @Test fun localSitesErrorsAreReported() {
        try { RemotePort.parseLocalSites(JSONObject().put("error", "scan failed")); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("scan failed", e.message) }
        try { RemotePort.parseLocalSites("nope"); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("Malformed getLocalSites reply", e.message) }
        assertEquals(emptyList<RemotePort.LocalSite>(), RemotePort.parseLocalSites(JSONObject().put("error", "").put("sites", JSONArray())))
        assertEquals(emptyList<RemotePort.LocalSite>(), RemotePort.parseLocalSites(JSONObject()))
    }

    @Test fun discoveryAsksWithNoPayloadAndTheScannersTimeout() = runBlocking {
        val (ports, wire) = host { _, _ -> listOf(JSONObject().put("sites", JSONArray().put(JSONObject().put("port", 5173).put("name", "vite")))) }
        assertEquals(listOf(5173), ports.discoverLocalSites().map { it.port })
        assertTrue(wire.emitted("getLocalSites").single().isEmpty())
    }

    @Test fun errorsAreDescribedForThePerson() {
        assertEquals("Not connected to the computer.", RemotePort.describe(HostError.NotAdmitted))
        assertEquals("Not connected to the computer.", RemotePort.describe(HostError.ConnectionLost("x")))
        assertEquals("The computer did not answer in time.", RemotePort.describe(HostError.Timeout))
        assertEquals("boom", RemotePort.describe(RuntimeException("boom")))
        assertEquals("Request failed", RemotePort.describe(RuntimeException()))
        assertEquals("host text", RemotePort.describe(RemotePort.PortError.HostRefused("host text")))
    }
}
