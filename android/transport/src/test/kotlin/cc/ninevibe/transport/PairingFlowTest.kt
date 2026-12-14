package cc.ninevibe.transport

import cc.ninevibe.protocol.B64
import cc.ninevibe.protocol.HostFingerprint
import cc.ninevibe.protocol.TailSeal
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.InetSocketAddress
import java.net.URI
import java.security.SecureRandom

/** The iOS `PairingFlowTests`, against a local HTTP server standing in for the backend. */
class PairingFlowTest {
    private val head = "sk-abcd1234-qrstuvwx"
    private var server: HttpServer? = null
    private val bodies = mutableListOf<String>()

    private fun randomKeys(): HostKeys {
        fun key() = B64.encode(TailSeal.publicKeyOf(ByteArray(32).also(SecureRandom()::nextBytes)))
        return HostKeys(key(), key())
    }
    private fun check(k: HostKeys, tail: String = "XY") = HostFingerprint.pairingCheck(tail, k.ed25519, k.x25519)!!
    private fun code(k: HostKeys, tail: String = "XY") = "ABCDEF$tail${check(k, tail)}"

    private fun answer(keys: HostKeys?, url: String? = "http://192.168.1.5:2308", tempKey: String? = "ABCDEF"): String {
        val o = JSONObject().put("tunnelUrl", url ?: JSONObject.NULL).put("apiKey", head).put("localIp", JSONObject.NULL)
        tempKey?.let { o.put("tempKey", it) }
        keys?.let { o.put("hostKeys", JSONObject().put("ed", it.ed25519).put("x", it.x25519)) }
        return o.toString()
    }

    /** A backend that answers every request with `status` and `body`. */
    private fun backend(status: Int, body: String): BackendClient {
        val s = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        s.createContext("/") { ex ->
            bodies += ex.requestURI.path + " " + ex.requestMethod + " " + ex.requestBody.readBytes().toString(Charsets.UTF_8)
            val bytes = body.toByteArray()
            ex.sendResponseHeaders(status, bytes.size.toLong()); ex.responseBody.use { it.write(bytes) }
        }
        s.start(); server = s
        return BackendClient(URI("http://127.0.0.1:${s.address.port}"))
    }

    @After fun stop() { server?.stop(0) }

    @Test fun acceptsTheKeysThatMatchTheCheck() = runBlocking {
        val k = randomKeys()
        val paired = PairingFlow.pair(code(k), backend(200, answer(k)))
        assertEquals(k, paired.hostKeys); assertEquals(head, paired.apiKeyHead)
        assertEquals("ABCDEF", paired.tempKey); assertEquals("XY", paired.codeTail)
        assertEquals(URI("http://192.168.1.5:2308"), paired.address)
    }

    /** The attack the check exists for: a backend that returns its own keys for the code. */
    @Test fun refusesKeysTheBackendSwappedIn() = runBlocking {
        val real = randomKeys(); var attacker = randomKeys()
        while (check(attacker) == check(real)) attacker = randomKeys()
        try { PairingFlow.pair(code(real), backend(200, answer(attacker))); fail("must refuse") }
        catch (e: PairingError) { assertEquals(PairingError.CheckMismatch, e) }
    }

    @Test fun aCodeWithoutCheckIsRefusedBeforeAnyRequest() = runBlocking {
        val k = randomKeys()
        val b = backend(200, answer(k))
        try { PairingFlow.pair("ABCDEFXY", b); fail() } catch (e: PairingError) { assertEquals(PairingError.MissingCheck, e) }
        try { PairingFlow.pair("hello", b); fail() } catch (e: PairingError) { assertEquals(PairingError.NotACode, e) }
        assertTrue("nothing was sent", bodies.isEmpty())
    }

    @Test fun missingOrMalformedKeysAreRefused() = runBlocking {
        val k = randomKeys()
        for (keys in listOf(null, HostKeys("AAAA", k.x25519))) {
            try { PairingFlow.pair(code(k), backend(200, answer(keys))); fail() } catch (e: PairingError) { assertEquals(PairingError.HostKeysMissing, e) }
            stop()
        }
    }

    @Test fun anAnswerForAnotherCodeIsRefused() = runBlocking {
        val k = randomKeys()
        try { PairingFlow.pair(code(k), backend(200, answer(k, tempKey = "ZZZZZZ"))); fail() } catch (e: PairingError) { assertEquals(PairingError.WrongComputer, e) }
    }

    @Test fun theRequestCarriesTheTempKeyAndNothingElse() = runBlocking {
        val k = randomKeys()
        PairingFlow.pair(code(k, "QZ").lowercase(), backend(200, answer(k)))
        assertEquals(1, bodies.size)
        val (path, method, body) = bodies[0].split(" ", limit = 3)
        assertEquals("/api/connect", path); assertEquals("POST", method)
        assertEquals("{\"token\":\"ABCDEF\"}", body)
        assertFalse("the tail never leaves the phone", body.contains("QZ"))
    }

    @Test fun laterLoginsMustPresentTheSamePinnedKeys() {
        val a = randomKeys(); val b = randomKeys()
        fun r(k: HostKeys?) = ResolvedHost(URI("https://x.test"), head, null, k)
        PairingFlow.confirmPinned(r(a), a)
        try { PairingFlow.confirmPinned(r(b), a); fail() } catch (e: PairingError) { assertEquals(PairingError.CheckMismatch, e) }
        try { PairingFlow.confirmPinned(r(null), a); fail() } catch (e: PairingError) { assertEquals(PairingError.HostKeysMissing, e) }
    }

    @Test fun backendStatusCodesMapToErrors() = runBlocking {
        val cases = listOf(
            401 to "x" to BackendError.InvalidCode, 410 to "x" to BackendError.ExpiredCode, 404 to "x" to BackendError.NoSession,
            429 to "x" to BackendError.TooManyAttempts, 503 to "agent-offline" to BackendError.HostOffline, 503 to "Server not ready" to BackendError.NotReady,
        )
        for ((req, expected) in cases) {
            try { backend(req.first, JSONObject().put("error", req.second).toString()).resolve("ABCDEF"); fail() }
            catch (e: BackendError) { assertEquals("$req", expected, e) }
            stop()
        }
        try { backend(500, "{}").resolve("ABCDEF"); fail() } catch (e: BackendError) { assertTrue(e is BackendError.BadReply) }
    }

    @Test fun aRegisteredComputerWithoutAddressIsNotReady() = runBlocking {
        try { backend(200, answer(null, url = null)).resolveHead(head); fail() } catch (e: BackendError) { assertEquals(BackendError.NotReady, e) }
    }

    @Test fun noAnswerIsUnreachable() = runBlocking {
        try { BackendClient(URI("http://127.0.0.1:9")).resolveHead(head); fail() } catch (e: BackendError) { assertTrue("$e", e is BackendError.Unreachable) }
    }

    @Test fun onlySafeAddressesAreAccepted() {
        val ok = listOf("https://abc.trycloudflare.com", "http://192.168.1.5:2308", "http://10.0.0.2:2308", "http://localhost:2308", "http://127.0.0.1:2399",
            "http://mac.local:2308", "https://Relay.Example.com/", "http://172.16.0.9")
        val bad = listOf("http://example.com", "http://8.8.8.8:2308", "http://172.32.0.1", "ftp://192.168.1.5", "file:///etc/passwd", "javascript:alert(1)",
            "https://user:pw@x.test", "https://x.test/path", "https://x.test?x=1", "https://", "", "not a url", "wss://x.test")
        for (s in ok) assertNotNull(s, BackendClient.acceptableAddress(s))
        for (s in bad) assertNull(s, BackendClient.acceptableAddress(s))
        assertEquals("https://relay.example.com", BackendClient.acceptableAddress("https://Relay.Example.com/").toString())
        assertEquals("http://192.168.1.5:2308", BackendClient.acceptableAddress("http://192.168.1.5:2308").toString())
    }

    @Test fun anAddressTheBackendMakesUpIsRefused() = runBlocking {
        val k = randomKeys()
        try { PairingFlow.pair(code(k), backend(200, answer(k, url = "http://evil.example.com"))); fail() }
        catch (e: PairingError.Backend) { assertTrue(e.error is BackendError.BadReply) }
    }
}
