package cc.ninevibe.transport

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

internal const val TEST_SCOPE = "testscope1"

/** What the port page's web view gets back for each request, against a scripted host (feeds JSONObject like the real wire). */
class PortProxyTest {
    private class Rig(val proxy: PortProxy, val wire: FakeWire, val blocked: MutableList<String>, val bodies: BodyStore) {
        fun fetches() = wire.emitted("port:fetch").map { it.first() as Map<*, *> }
    }

    private fun b64(s: String) = Base64.getEncoder().encodeToString(s.toByteArray())
    private fun page(status: Int = 200, headers: JSONObject = JSONObject(), body: String = "", redirect: String? = null, contentType: String? = null) =
        listOf(JSONObject().put("ok", true).put("status", status).put("statusText", "").put("headers", headers).put("bodyBase64", b64(body))
            .also { o -> redirect?.let { o.put("redirectPath", it) }; contentType?.let { o.put("contentType", it) } })

    private suspend fun rig(active: Int = 3000, bodies: BodyStore = BodyStore(), reply: (Map<*, *>) -> List<Any?>): Rig {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items -> if (event == "port:fetch") reply(items.first() as Map<*, *>) else null }
        val blocked = mutableListOf<String>()
        return Rig(PortProxy(RemotePort { conn }, { TEST_SCOPE }, { active }, { blocked += it }, bodies), wire, blocked, bodies)
    }

    private fun get(path: String, main: Boolean = false, method: String = "GET", headers: Map<String, String> = emptyMap(), port: Int = 3000) =
        PortRequest("https://port-$port.testscope1.9vibe.invalid$path", method, headers, main)

    @Test fun aPageComesBackWithItsTypeCharsetAndHeaders() = runBlocking {
        val r = rig { page(200, JSONObject().put("content-type", "text/html; charset=UTF-8").put("content-length", "5").put("cache-control", "no-cache").put("x-a", "b"), "<p>x</p>") }
        val res = r.proxy.handle(get("/index.html?a=1", main = true))
        assertEquals(200, res.status); assertEquals("OK", res.reason)
        assertEquals("text/html", res.mimeType); assertEquals("UTF-8", res.encoding)
        assertEquals(mapOf("cache-control" to "no-cache", "x-a" to "b"), res.headers)     // content-length and content-type are the platform's job
        assertTrue(String(res.body).contains("<p>x</p>"))
        assertEquals(mapOf("port" to 3000, "method" to "GET", "path" to "/index.html?a=1"), r.fetches().single())
        assertTrue(r.blocked.isEmpty())
    }

    @Test fun noPolicyIsAddedToAPage() = runBlocking {
        val plain = rig { page(200, JSONObject().put("content-type", "text/html"), "<p>x</p>") }.proxy.handle(get("/", main = true))
        assertNull(plain.headers["content-security-policy"])
        val own = rig { page(200, JSONObject().put("content-type", "text/html").put("content-security-policy", "default-src 'self'"), "x") }.proxy.handle(get("/", main = true))
        assertEquals("default-src 'self'", own.headers["content-security-policy"])
    }

    @Test fun aMissingTypeUsesTheHostsContentTypeField() = runBlocking {
        val r = rig { page(200, JSONObject(), "x", contentType = "image/svg+xml") }
        val res = r.proxy.handle(get("/a.svg"))
        assertEquals("image/svg+xml", res.mimeType); assertNull(res.encoding)
    }

    @Test fun anErrorStatusKeepsItsBodyAndTheHostsReason() = runBlocking {
        val r = rig { listOf(JSONObject().put("ok", true).put("status", 404).put("statusText", "Nope").put("headers", JSONObject()).put("bodyBase64", b64("gone"))) }
        val res = r.proxy.handle(get("/x"))
        assertEquals(404, res.status); assertEquals("Nope", res.reason); assertEquals("gone", String(res.body))
    }

    @Test fun theBrowsersOwnHeadersGoAlongButConditionalOnesAndTheAppNameDoNot() = runBlocking {
        val r = rig { page() }
        r.proxy.handle(get("/a.js", headers = mapOf("Accept" to "*/*", "If-None-Match" to "\"x\"", "If-Modified-Since" to "Mon", "If-Range" to "y", "X-Requested-With" to "cc.ninevibe.android", "Range" to "bytes=0-9")))
        assertEquals(mapOf("Accept" to "*/*", "Range" to "bytes=0-9"), r.fetches().single()["headers"])
    }

    @Test fun anotherOriginIsRefusedAndNeverReachesTheComputer() = runBlocking {
        val r = rig { page() }
        for (url in listOf("https://example.com/x.js", "http://127.0.0.1:3000/", "https://port-3000.testscope1.9vibe.invalid@evil.com/", "https://port-8080.testscope1.9vibe.invalid/x", "vibe-port://port-3000/", "https://port-3000.testscope1.9vibe.invalid:8443/")) {
            val res = r.proxy.handle(PortRequest(url, "GET", emptyMap(), false))
            assertEquals(url, 403, res.status)
        }
        assertTrue(r.fetches().isEmpty())
        assertEquals(6, r.blocked.size); assertEquals("Blocked request outside allowed port", r.blocked.first())
    }

    @Test fun theOpenPortDecidesWhatCounts() = runBlocking {
        var open = 3000
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = { _, _ -> page() }
        val proxy = PortProxy(RemotePort { conn }, { TEST_SCOPE }, { open }, { })
        assertEquals(200, proxy.handle(get("/", port = 3000)).status)
        open = 5173
        assertEquals(403, proxy.handle(get("/", port = 3000)).status)
        assertEquals(200, proxy.handle(get("/", port = 5173)).status)
    }

    @Test fun aRequestWithABodyIsRefusedNotSentWithoutOne() = runBlocking {
        val r = rig { page() }
        for (m in listOf("POST", "put", "Patch")) {
            val res = r.proxy.handle(get("/api", method = m))
            assertEquals(501, res.status)
            assertTrue(String(res.body).contains(m.uppercase()))
        }
        assertTrue(r.fetches().isEmpty())
        assertEquals(3, r.blocked.size)
        // Methods without a body go through.
        for (m in listOf("GET", "HEAD", "OPTIONS", "DELETE")) assertEquals(200, r.proxy.handle(get("/api", method = m)).status)
        assertEquals(listOf("GET", "HEAD", "OPTIONS", "DELETE"), r.fetches().map { it["method"] })
    }

    @Test fun aRedirectedPageNavigationMovesOnToTheNewAddress() = runBlocking {
        val r = rig { page(302, JSONObject().put("location", "/login/"), redirect = "/login/") }
        val res = r.proxy.handle(get("/login", main = true))
        assertEquals(200, res.status); assertEquals("text/html", res.mimeType)
        val html = String(res.body)
        assertTrue(html, html.contains("content=\"0;url=https://port-3000.testscope1.9vibe.invalid/login/\""))
        assertTrue(html, html.contains("location.replace(\"https://port-3000.testscope1.9vibe.invalid/login/\")"))
        assertEquals(1, r.fetches().size)
    }

    @Test fun theRedirectPageCannotBeBrokenOutOf() {
        val res = PortProxy.redirectPage("https://port-3000.testscope1.9vibe.invalid/a\"><script>alert(1)</script>?x='1'&y=2")
        val html = String(res.body)
        assertFalse(html, html.contains("<script>alert"))
        assertFalse(html, html.substringAfter("location.replace(").contains("</script>alert"))
        assertEquals("\"\\u003cscript\\u003e\"", PortProxy.jsString("<script>"))
        assertEquals("\"a\\u2028b\\u000a\"", PortProxy.jsString("a b\n"))
    }

    @Test fun aRedirectedSubresourceIsFollowedHere() = runBlocking {
        val r = rig { req ->
            when (req["path"]) {
                "/a.js" -> page(301, JSONObject().put("location", "/b.js"), redirect = "/b.js")
                "/b.js" -> page(302, redirect = "/c.js")
                else -> page(200, JSONObject().put("content-type", "text/javascript"), "ok()")
            }
        }
        val res = r.proxy.handle(get("/a.js"))
        assertEquals(200, res.status); assertEquals("ok()", String(res.body))
        assertEquals(listOf("/a.js", "/b.js", "/c.js"), r.fetches().map { it["path"] })
    }

    @Test fun aSeeOtherTurnsTheFollowUpIntoAGetAndRedirectsHaveALimit() = runBlocking {
        val r = rig { req -> if (req["path"] == "/o") page(303, redirect = "/p") else page() }
        r.proxy.handle(get("/o", method = "DELETE"))
        assertEquals(listOf("DELETE", "GET"), r.fetches().map { it["method"] })
        val loop = rig { page(302, redirect = "/again") }
        val res = loop.proxy.handle(get("/again"))
        assertEquals(502, res.status); assertTrue(String(res.body).contains("Too many redirects"))
        assertEquals(PortProxy.MAX_REDIRECTS + 1, loop.fetches().size)
    }

    @Test fun aRedirectTheHostRefusedIsReportedOnTheBannerAndInTheCard() = runBlocking {
        val r = rig { listOf(JSONObject().put("ok", false).put("blocked", true).put("error", "Off-machine redirect <blocked>")) }
        val res = r.proxy.handle(get("/x", main = true))
        assertEquals(502, res.status)
        assertEquals(listOf("Off-machine redirect <blocked>"), r.blocked)
        val html = String(res.body)
        assertTrue(html, html.contains("<h3>Port :3000</h3>")); assertTrue(html, html.contains("Off-machine redirect &lt;blocked&gt;"))
    }

    @Test fun aFailureIsACardNeverAnOpenDoorToTheNetwork() = runBlocking {
        val r = rig { listOf(JSONObject().put("ok", false).put("error", "Nothing is listening on port 3000")) }
        val res = r.proxy.handle(get("/x"))
        assertEquals(502, res.status); assertEquals("Bad Gateway", res.reason); assertEquals("text/html", res.mimeType)
        assertTrue(String(res.body).contains("Nothing is listening on port 3000"))
        assertTrue(r.blocked.isEmpty())          // not a security refusal: no banner
        // No connection at all.
        val offline = PortProxy(RemotePort { null }, { TEST_SCOPE }, { 3000 }, { })
        val res2 = offline.handle(get("/x"))
        assertEquals(502, res2.status); assertTrue(String(res2.body).contains("Not connected to the computer."))
    }

    @Test fun anAnswerTheViewCannotCarryBecomesACard() = runBlocking {
        for (status in listOf(304, 300, 600, 100)) {
            val r = rig { page(status) }
            val res = r.proxy.handle(get("/x"))
            assertEquals("status $status", 502, res.status)
            assertTrue(String(res.body).contains("Unexpected response ($status)"))
        }
    }

    @Test fun everyStatusTheProxyReturnsIsOneAWebViewResponseAccepts() = runBlocking {
        for (status in listOf(200, 204, 206, 301, 303, 404, 500, 304)) {
            val r = rig { page(status, redirect = if (status in 301..303) "/n" else null) }
            val res = r.proxy.handle(get("/x", main = status % 2 == 0))
            assertTrue("status $status gave ${res.status}", res.status in 100..299 || res.status in 400..599)
            assertTrue(res.reason.isNotBlank() && res.mimeType.isNotBlank())
        }
    }

    @Test fun theErrorCardEscapesTheMessage() {
        val html = String(PortProxy.errorPage(3000, "<img src=x onerror=alert(1)> & \"q\"").body)
        assertFalse(html, html.contains("<img"))
        assertTrue(html, html.contains("&lt;img src=x onerror=alert(1)&gt; &amp; \"q\""))
    }

    @Test fun contentTypesSplit() {
        assertEquals("text/html" to "utf-8", PortProxy.splitContentType("text/html; charset=utf-8"))
        assertEquals("text/html" to "UTF-8", PortProxy.splitContentType("text/html;charset=\"UTF-8\""))
        assertEquals("application/json" to null, PortProxy.splitContentType("application/json"))
        assertEquals("multipart/form-data" to null, PortProxy.splitContentType("multipart/form-data; boundary=x"))
        assertEquals("application/octet-stream" to null, PortProxy.splitContentType(""))
    }

    @Test fun navigationsStayOnTheOpenPort() {
        assertNull(PortProxy.navigationBlocked("https://port-3000.testscope1.9vibe.invalid/next", TEST_SCOPE, 3000))
        assertNull(PortProxy.navigationBlocked("about:blank", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: example.com", PortProxy.navigationBlocked("https://example.com/path?x=1", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: evil.com", PortProxy.navigationBlocked("https://port-3000.testscope1.9vibe.invalid@evil.com/", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: 127.0.0.1", PortProxy.navigationBlocked("http://127.0.0.1:3000/", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: port-5173.testscope1.9vibe.invalid", PortProxy.navigationBlocked("https://port-5173.testscope1.9vibe.invalid/", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: javascript:alert(1)", PortProxy.navigationBlocked("javascript:alert(1)", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: [::1]", PortProxy.navigationBlocked("http://[::1]:3000/", TEST_SCOPE, 3000))
        assertEquals("External navigation blocked: file:///etc/passwd", PortProxy.navigationBlocked("file:///etc/passwd", TEST_SCOPE, 3000))
    }

    // --- bodies recorded by the page's script ---

    private val id = "k3j2h1g4f5d6s7a8"
    private fun body(r: Rig, text: String, type: String = "application/json", useId: String = id) = r.bodies.put(useId, type, b64(text))
    private fun bodyOf(call: Map<*, *>) = (call["bodyBase64"] as String?)?.let { String(Base64.getDecoder().decode(it)) }

    @Test fun aRecordedBodyIsSentAndTheIdNeverLeavesThePhone() = runBlocking {
        val r = rig { page(201, JSONObject().put("content-type", "application/json"), "{}") }
        assertTrue(body(r, "{\"a\":1}"))
        val res = r.proxy.handle(get("/api", method = "POST", headers = mapOf("Content-Type" to "text/plain", "x-9vibe-body" to id, "Accept" to "*/*")))
        assertEquals(201, res.status)
        val call = r.fetches().single()
        assertEquals("{\"a\":1}", bodyOf(call)); assertEquals("POST", call["method"])
        // The recorded type wins over the request's, and the id header is gone.
        assertEquals(mapOf("Accept" to "*/*", "content-type" to "application/json"), call["headers"])
        assertTrue(r.blocked.isEmpty()); assertEquals(0, r.bodies.size)
    }

    @Test fun aFormBodyComesByTheQueryParameterWhichIsStripped() = runBlocking {
        val r = rig { page() }
        body(r, "a=1&b=2", "application/x-www-form-urlencoded")
        r.proxy.handle(get("/login?next=%2Fhome&__9vibe_body=$id", main = true, method = "POST"))
        val call = r.fetches().single()
        assertEquals("/login?next=%2Fhome", call["path"]); assertEquals("a=1&b=2", bodyOf(call))
        val r2 = rig { page() }
        body(r2, "x", "text/plain")
        r2.proxy.handle(get("/save?__9vibe_body=$id", method = "PUT"))
        assertEquals("/save", r2.fetches().single()["path"])
    }

    @Test fun anEmptyRecordedBodySendsNoBody() = runBlocking {
        val r = rig { page() }
        r.bodies.put(id, "", "")
        val res = r.proxy.handle(get("/ping", method = "POST", headers = mapOf("x-9vibe-body" to id)))
        assertEquals(200, res.status)
        assertNull(r.fetches().single()["bodyBase64"]); assertTrue(r.blocked.isEmpty())
    }

    @Test fun anIdOfNothingIsRefusedLikeAMissingBody() = runBlocking {
        val r = rig { page() }
        for (h in listOf(mapOf("x-9vibe-body" to "unknownunknown1234"), emptyMap())) {
            val res = r.proxy.handle(get("/api", method = "POST", headers = h))
            assertEquals(501, res.status)
        }
        // A spent id cannot be used a second time.
        body(r, "x")
        assertEquals(200, r.proxy.handle(get("/api", method = "POST", headers = mapOf("x-9vibe-body" to id))).status)
        assertEquals(501, r.proxy.handle(get("/api", method = "POST", headers = mapOf("x-9vibe-body" to id))).status)
        assertEquals(1, r.fetches().size); assertEquals(3, r.blocked.size)
    }

    @Test fun anExpiredBodyIsNotSent() = runBlocking {
        var t = 0L
        val r = rig(bodies = BodyStore({ t }, ttlMillis = 10)) { page() }
        body(r, "x"); t = 10
        assertEquals(501, r.proxy.handle(get("/api", method = "POST", headers = mapOf("x-9vibe-body" to id))).status)
        assertTrue(r.fetches().isEmpty())
    }

    @Test fun aDeleteWithABodyCarriesIt() = runBlocking {
        val r = rig { page() }
        body(r, "[1,2]")
        r.proxy.handle(get("/items", method = "DELETE", headers = mapOf("x-9vibe-body" to id)))
        assertEquals("[1,2]", bodyOf(r.fetches().single()))
        // A GET never takes a body, whatever id it carries (the id stays, spent only by its own request).
        val g = rig { page() }
        body(g, "x")
        g.proxy.handle(get("/a", headers = mapOf("x-9vibe-body" to id)))
        assertNull(g.fetches().single()["bodyBase64"]); assertEquals(1, g.bodies.size)
        assertNull(g.fetches().single()["headers"])
    }

    @Test fun aRedirectKeepsOrDropsTheBodyAsABrowserDoes() = runBlocking {
        fun run(status: Int, method: String): List<Map<*, *>> = runBlocking {
            val r = rig { req -> if (req["path"] == "/a") page(status, redirect = "/b") else page() }
            body(r, "payload")
            r.proxy.handle(get("/a", method = method, headers = mapOf("x-9vibe-body" to id)))
            r.fetches()
        }
        val c307 = run(307, "POST"); assertEquals(listOf("POST", "POST"), c307.map { it["method"] }); assertEquals("payload", bodyOf(c307[1]))
        val c308 = run(308, "PUT"); assertEquals("payload", bodyOf(c308[1]))
        val c302 = run(302, "POST"); assertEquals(listOf("POST", "GET"), c302.map { it["method"] }); assertNull(bodyOf(c302[1]))
        assertNull(c302[1]["headers"])
        val c303 = run(303, "PUT"); assertEquals("GET", c303[1]["method"]); assertNull(bodyOf(c303[1]))
        val c302put = run(302, "PUT"); assertEquals("PUT", c302put[1]["method"]); assertEquals("payload", bodyOf(c302put[1]))
    }

    @Test fun theShimScriptIsServedHereAndNeverForwarded() = runBlocking {
        val r = rig { page() }
        val res = r.proxy.handle(get("/__9vibe/body.js"))
        assertEquals(200, res.status); assertEquals("application/javascript", res.mimeType)
        assertEquals(PortBodyShim.script(), String(res.body))
        assertTrue(r.fetches().isEmpty())
        // Not even with an id or query, and not on another port.
        assertEquals(200, r.proxy.handle(get("/__9vibe/body.js?v=1")).status)
        assertTrue(r.fetches().isEmpty())
        assertEquals(403, r.proxy.handle(get("/__9vibe/body.js", port = 8080)).status)
    }

    @Test fun everyPageOfThePortGetsTheScriptFirst() = runBlocking {
        val r = rig { page(200, JSONObject().put("content-type", "text/html"), "<html><head><title>t</title></head><body></body></html>") }
        val html = String(r.proxy.handle(get("/", main = true)).body)
        assertTrue(html, html.startsWith("<html><head><script src=\"https://port-3000.testscope1.9vibe.invalid/__9vibe/body.js\"></script><title>"))
        // A picture or a script is not touched.
        val js = rig { page(200, JSONObject().put("content-type", "text/javascript"), "<head>") }
        assertEquals("<head>", String(js.proxy.handle(get("/a.js")).body))
    }

    @Test fun theScriptTagGoesWhereTheParserStillReadsIt() {
        val url = "https://port-3000.testscope1.9vibe.invalid/__9vibe/body.js"
        val tag = "<script src=\"$url\"></script>"
        fun inject(s: String) = String(PortProxy.injectShim(s.toByteArray(), url))
        assertEquals("<!doctype html><html><head>$tag", inject("<!doctype html><html><head>"))
        assertEquals("<HTML lang=en>$tag<body>", inject("<HTML lang=en><body>"))
        assertEquals("<HEAD data-x=\"1\">$tag<meta>", inject("<HEAD data-x=\"1\"><meta>"))
        assertEquals("<!DOCTYPE html>$tag<p>x</p>", inject("<!DOCTYPE html><p>x</p>"))
        assertEquals("${tag}hello", inject("hello"))
        assertEquals(tag, inject(""))
        // <header> is not <head>.
        assertEquals("<html>$tag<header></header>", inject("<html><header></header>"))
    }

    @Test fun aUtf16PageIsNotCut() {
        val bom = byteArrayOf(0xFF.toByte(), 0xFE.toByte(), '<'.code.toByte(), 0)
        assertTrue(bom.contentEquals(PortProxy.injectShim(bom, "https://x")))
        val be = byteArrayOf(0xFE.toByte(), 0xFF.toByte(), 0, '<'.code.toByte())
        assertTrue(be.contentEquals(PortProxy.injectShim(be, "https://x")))
    }

    @Test fun bytesOfAPageAreKeptExactly() {
        val page = byteArrayOf(0x3C, 0x68, 0x65, 0x61, 0x64, 0x3E, 0xC3.toByte(), 0xA9.toByte(), 0x80.toByte(), 0xFF.toByte())   // <head> é ..
        val out = PortProxy.injectShim(page, "https://x/y.js")
        val tag = "<script src=\"https://x/y.js\"></script>".toByteArray()
        assertTrue((page.copyOfRange(0, 6) + tag + page.copyOfRange(6, page.size)).contentEquals(out))
    }

    // --- which requests go where ---

    private fun req(url: String, main: Boolean = false, headers: Map<String, String> = emptyMap()) = PortRequest(url, "GET", headers, main)

    @Test fun theOpenPortIsProxiedWhateverTheRequest() {
        val p = PortProxy(RemotePort { null }, { TEST_SCOPE }, { 3000 }, { })
        assertEquals(PortProxy.Route.Proxy, p.route(req("https://port-3000.testscope1.9vibe.invalid/x.png")))
        assertEquals(PortProxy.Route.Proxy, p.route(req("https://port-3000.testscope1.9vibe.invalid/", main = true, headers = mapOf("Accept" to "text/html"))))
    }

    @Test fun aSubresourceFromOutsideLoadsDirectlyButANavigationDoesNot() {
        val p = PortProxy(RemotePort { null }, { TEST_SCOPE }, { 3000 }, { })
        for (url in listOf("https://cdn.example.com/lib.js", "http://127.0.0.1:9000/api", "https://fonts.example.org/f.woff2", "https://example.com/p.png")) {
            assertEquals(url, PortProxy.Route.Direct, p.route(req(url, headers = mapOf("Accept" to "image/avif,image/webp,*/*"))))
            assertEquals(url, PortProxy.Route.Direct, p.route(req(url)))
            assertEquals(url, PortProxy.Route.Direct, p.route(req(url, headers = mapOf("sec-fetch-dest" to "script", "Origin" to "https://port-3000.testscope1.9vibe.invalid"))))
        }
    }

    @Test fun anythingThatLooksLikeANavigationOutsideIsBlocked() {
        val p = PortProxy(RemotePort { null }, { TEST_SCOPE }, { 3000 }, { })
        val url = "https://example.com/page"
        assertEquals(PortProxy.Route.Block, p.route(req(url, main = true)))
        assertEquals(PortProxy.Route.Block, p.route(req(url, headers = mapOf("Accept" to "text/html,application/xhtml+xml;q=0.9"))))
        assertEquals(PortProxy.Route.Block, p.route(req(url, headers = mapOf("accept" to " TEXT/HTML"))))
        for (dest in listOf("document", "iframe", "frame", "embed", "object")) assertEquals(dest, PortProxy.Route.Block, p.route(req(url, headers = mapOf("Sec-Fetch-Dest" to dest))))
        assertEquals(PortProxy.Route.Block, p.route(req(url, headers = mapOf("Upgrade-Insecure-Requests" to "1"))))
    }

    @Test fun anotherOfOurOriginsIsNeverLetOut() {
        val p = PortProxy(RemotePort { null }, { TEST_SCOPE }, { 3000 }, { })
        for (url in listOf("https://port-8080.testscope1.9vibe.invalid/x", "http://port-3000.testscope1.9vibe.invalid/x", "https://port-3000.testscope1.9vibe.invalid:8443/x", "https://other.9vibe.invalid/", "https://PORT-8080.9VIBE.INVALID/x", "https://x.9vibe.invalid:80/")) {
            assertEquals(url, PortProxy.Route.Block, p.route(req(url, headers = mapOf("Accept" to "*/*"))))
        }
        // The look-alike with user info or a longer name is an outside address, not ours: it is only a subresource then.
        assertEquals(PortProxy.Route.Direct, p.route(req("https://port-3000.testscope1.9vibe.invalid.evil.com/x")))
        assertEquals(PortProxy.Route.Block, p.route(req("https://port-3000.testscope1.9vibe.invalid@evil.com/", main = true)))
    }

    @Test fun whenTheOpenPortChangesSoDoesTheRoute() {
        var open = 3000
        val p = PortProxy(RemotePort { null }, { TEST_SCOPE }, { open }, { })
        assertEquals(PortProxy.Route.Proxy, p.route(req("https://port-3000.testscope1.9vibe.invalid/a")))
        open = 5173
        assertEquals(PortProxy.Route.Block, p.route(req("https://port-3000.testscope1.9vibe.invalid/a")))
    }

    // --- a page that was left, and the history of a form post ---

    @Test fun aPageThatWasLeftIsRefusedWithoutABannerButAnotherPortOfThisPageIsReported() = runBlocking {
        var scope = TEST_SCOPE
        val wire = FakeWire(); val conn = admittedOn(wire); wire.ackReply = { _, _ -> page() }
        val blocked = mutableListOf<String>()
        val proxy = PortProxy(RemotePort { conn }, { scope }, { 3000 }, { blocked += it })
        assertEquals(200, proxy.handle(get("/a")).status)
        // Another port was opened: the web view now has a new scope. What the old page still asks for is refused quietly.
        scope = "freshscope0123456"
        val late = proxy.handle(get("/late.js"))
        assertEquals(403, late.status); assertTrue(blocked.isEmpty())
        assertEquals(PortProxy.Route.Block, proxy.route(req("https://port-3000.$TEST_SCOPE.9vibe.invalid/late.js", headers = mapOf("Accept" to "*/*"))))
        assertEquals(200, proxy.handle(PortRequest("https://port-3000.freshscope0123456.9vibe.invalid/", "GET", emptyMap(), true)).status)
        // The same scope but another port is still a refusal worth telling about; so is anything that is not one of our addresses.
        assertEquals(403, proxy.handle(PortRequest("https://port-8080.freshscope0123456.9vibe.invalid/", "GET", emptyMap(), false)).status)
        assertEquals(listOf("Blocked request outside allowed port"), blocked)
        assertEquals(403, proxy.handle(PortRequest("https://port-3000.9vibe.invalid/", "GET", emptyMap(), false)).status)
        assertEquals(2, blocked.size)
        assertEquals("only the first request and the page of the new scope reached the computer", 2, wire.emitted("port:fetch").size)
    }

    @Test fun anAddressOfAnEarlierScopeIsRecognisedAsALeftPage() {
        assertTrue(PortProxy.isLeftPage("https://port-3000.otherscope0123.9vibe.invalid/x", TEST_SCOPE))
        assertFalse(PortProxy.isLeftPage("https://port-3000.$TEST_SCOPE.9vibe.invalid/x", TEST_SCOPE))
        for (u in listOf("https://example.com/", "about:blank", "https://port-3000.9vibe.invalid/", "https://port-3000.x.9vibe.invalid/")) assertFalse(u, PortProxy.isLeftPage(u, TEST_SCOPE))
        assertEquals("External navigation blocked: port-3000.otherscope0123.9vibe.invalid", PortProxy.navigationBlocked("https://port-3000.otherscope0123.9vibe.invalid/x", TEST_SCOPE, 3000))
    }

    @Test fun theHistoryOfAFormPostShowsAClearPageNotAnErrorCard() = runBlocking {
        val r = rig { page() }
        body(r, "a=1", "application/x-www-form-urlencoded")
        // First time: the post goes through (as a page navigation).
        assertEquals(200, r.proxy.handle(get("/login?__9vibe_body=$id", main = true, method = "POST")).status)
        assertEquals(1, r.fetches().size)
        // Back, forward or reload asks again with the same address: a POST (or a GET) with no body left.
        for (m in listOf("POST", "GET")) {
            val res = r.proxy.handle(get("/login?__9vibe_body=$id", main = true, method = m))
            assertEquals(m, 200, res.status)
            val html = String(res.body)
            assertTrue(html, html.contains("answer to a form"))
            assertFalse(html, html.contains("could not be captured"))
        }
        assertEquals(1, r.fetches().size); assertTrue("no banner for it", r.blocked.isEmpty())
        // A post with no id at all (the script could not record it) is still the visible refusal.
        assertEquals(501, r.proxy.handle(get("/login", main = true, method = "POST")).status)
        // Only a page navigation gets the page: a script's request with a spent id is refused as before.
        assertEquals(501, r.proxy.handle(get("/api?__9vibe_body=$id", method = "POST")).status)
    }
}
