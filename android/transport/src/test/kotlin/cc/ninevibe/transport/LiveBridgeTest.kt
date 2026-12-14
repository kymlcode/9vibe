package cc.ninevibe.transport

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.IOException
import java.net.Socket
import java.net.URI
import java.util.UUID
import java.util.concurrent.Executor

/**
 * The bridge and the socket library against a REAL host in a sandbox (the same setup as [LiveHostTest]). The bytes go to the host
 * over a plain TCP connection standing in for a data channel; a real direct link carries them over WebRTC instead (that part
 * runs only on a phone). Proves: the library connects through the bridge with the secret header, the host admits it as it
 * would any other, and `serverInfo` says what the computer can do.
 */
class LiveBridgeTest {
    /** A TCP connection as a [ByteStream]. */
    private class TcpStream(host: String, port: Int, private val queue: Executor) : ByteStream {
        override var onData: ((ByteArray) -> Unit)? = null
        override var onWritable: (() -> Unit)? = null
        override var onClose: (() -> Unit)? = null
        private val socket = Socket(host, port)
        init {
            Thread {
                val buffer = ByteArray(16 * 1024)
                try {
                    while (true) { val n = socket.getInputStream().read(buffer); if (n < 0) break; val data = buffer.copyOf(n); queue.execute { onData?.invoke(data) } }
                } catch (_: IOException) {}
                queue.execute { onClose?.invoke() }
            }.apply { isDaemon = true }.start()
        }
        override fun send(data: ByteArray): Boolean { socket.getOutputStream().write(data); socket.getOutputStream().flush(); return true }
        override fun close() { onClose = null; try { socket.close() } catch (_: IOException) {} }
    }

    private val http = OkHttpClient()

    private suspend fun api(base: String, method: String, path: String, body: JSONObject? = null): JSONObject? = withContext(Dispatchers.IO) {
        val req = Request.Builder().url(base.trimEnd('/') + "/" + path)
            .method(method, (body ?: if (method == "POST") JSONObject() else null)?.toString()?.toRequestBody("application/json".toMediaType())).build()
        runCatching { http.newCall(req).execute().use { JSONObject(it.body!!.string()) } }.getOrNull()
    }

    private suspend fun approve(deviceId: String, base: String): Boolean {
        val end = System.currentTimeMillis() + 15_000
        while (System.currentTimeMillis() < end) {
            val list = api(base, "GET", "api/device/pending")?.optJSONArray("pending")
            for (i in 0 until (list?.length() ?: 0)) {
                val entry = list!!.getJSONObject(i)
                if (entry.optString("deviceId") == deviceId)
                    return api(base, "POST", "api/device/approve", JSONObject().put("socketId", entry.getString("socketId")))?.optBoolean("ok") == true
            }
            delay(150)
        }
        return false
    }

    @Test fun theSocketLibraryReachesTheHostThroughTheBridge() = runBlocking {
        val e = System.getenv()
        val url = e["VIBE_HOST_URL"]; val head = e["VIBE_HEAD"]; val tail = e["VIBE_TAIL"]; val x = e["VIBE_HOST_X25519"]
        assumeTrue("needs a sandboxed host: run through shared/tools/run-with-host.mjs", url != null && head != null && tail != null && x != null)
        val host = URI(url!!)
        val queue = LocalBridge.newQueue("live-bridge")
        val bridge = LocalBridge(queue) { TcpStream(host.host, host.port, queue) }
        val port = bridge.start()
        try {
            val id = DeviceIdentity.fresh("junit-${UUID.randomUUID().toString().take(8)}", "direct")
            val endpoint = HostEndpoint(URI("http://127.0.0.1:$port"), extraHeaders = mapOf(LocalBridge.HEADER to bridge.token))
            val c = HostConnection(endpoint, id, Credentials(head!!, tail!!, x))
            val approver = async(Dispatchers.IO) { approve(id.deviceId, url) }
            c.open(30_000)
            assertTrue("the host asked its user", approver.await())
            assertEquals(HostConnection.State.Admitted, c.state)
            val info = c.lastServerInfo
            assertTrue("serverInfo came with the handshake", info != null)
            assertTrue("this host knows the direct connection", info!!.supportsDirect)
            // Requests and acknowledgements both ways.
            val made = TerminalSession.create(c, "bridge")
            assertTrue(TerminalSession.list(c).any { it.id == made.id })
            TerminalSession.attach(made.id, c).destroy()
            c.close()
        } finally { bridge.stop(); queue.shutdown() }
    }

    @Test fun aClientWithoutTheSecretNeverReachesTheHost() = runBlocking {
        val url = System.getenv("VIBE_HOST_URL")
        assumeTrue("needs a sandboxed host", url != null)
        val host = URI(url!!)
        val queue = LocalBridge.newQueue("live-bridge")
        var opened = 0
        val bridge = LocalBridge(queue) { opened++; TcpStream(host.host, host.port, queue) }
        val port = bridge.start()
        try {
            val c = HostConnection(HostEndpoint(URI("http://127.0.0.1:$port")), DeviceIdentity.fresh("junit-x"), Credentials("sk-abcdefgh-abcdefgh", "zzzzzzzz"))
            val result = runCatching { c.open(4_000) }.exceptionOrNull()
            assertTrue("refused: $result", result is HostError)
            assertEquals(0, opened)
        } finally { bridge.stop(); queue.shutdown() }
    }
}
