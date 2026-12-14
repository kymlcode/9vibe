package cc.ninevibe.transport

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

class EndpointTest {
    private val head = "sk-abcd1234-qrstuvwx"
    private val backend = URI("https://9vibe.cc")

    @Test fun theBackendsOwnAddressIsARelayAndGetsTheHead() {
        val e = HostEndpoint.resolved(URI("https://9vibe.cc"), backend, head)
        assertEquals(mapOf("x-9vibe-head" to head), e.extraHeaders); assertEquals("/socket.io", e.path)
        assertEquals(head, HostEndpoint.resolved(URI("https://9VIBE.cc:443"), backend, head).extraHeaders["x-9vibe-head"])
    }

    @Test fun aTunnelOrLanAddressGetsNoHeader() {
        for (other in listOf("https://abc.trycloudflare.com", "http://192.168.1.5:2308", "https://9vibe.cc:8443", "http://9vibe.cc", "https://evil.9vibe.cc")) {
            assertTrue(other, HostEndpoint.resolved(URI(other), backend, head).extraHeaders.isEmpty())
        }
        assertTrue(HostEndpoint.resolved(backend, null, head).extraHeaders.isEmpty())
    }

    @Test fun onlyAKeyHeadIsEverSent() {
        for (bad in listOf("$head-mnpqrstu", "$head\n", " $head", "garbage", "", "sk-ABCD1234-qrstuvwx", "sk-abcd1234-qrstuvw0", "sk-abcd1234-qrstuvwxy")) {
            assertTrue(bad, HostEndpoint.resolved(backend, backend, bad).extraHeaders.isEmpty())
        }
    }

    @Test fun theOriginIsTheWebSocketSchemeHostAndPort() {
        // As the iOS socket library sends it; an http:// Origin on port 2308 would match the host's own UI origins.
        assertEquals("ws://127.0.0.1:2308", HostEndpoint(URI("http://127.0.0.1:2308")).origin)
        assertEquals("wss://a.example", HostEndpoint(URI("HTTPS://A.Example")).origin)
    }
}
