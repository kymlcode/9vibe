package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import org.json.JSONObject
import java.net.URI

/** A host connection on a scripted wire, admitted; the test plays the host. */
internal suspend fun admittedOn(wire: FakeWire): HostConnection = coroutineScope {
    val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
    val open = async(start = CoroutineStart.UNDISPATCHED) { conn.open() }
    wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
    conn
}

/** `[id u32 LE][offset u32 LE][payload]`, a frame of `file-bin`. */
internal fun frame(id: Long, offset: Long, payload: ByteArray): ByteArray {
    val out = ByteArray(8 + payload.size)
    for (i in 0 until 4) { out[i] = (id shr (8 * i)).toByte(); out[4 + i] = (offset shr (8 * i)).toByte() }
    payload.copyInto(out, 8)
    return out
}

/** The host's acknowledgement of a download. */
internal fun downloadAck(size: Long?, id: Long = 41, name: String = "f.bin", flow: Boolean? = null): List<Any?> =
    listOf(JSONObject().put("success", true).put("downloadId", id).put("size", size ?: JSONObject.NULL).put("fileName", name).also { if (flow != null) it.put("flow", flow) })

internal fun refused(text: String, code: String? = null): List<Any?> =
    listOf(JSONObject().put("success", false).put("error", text).also { if (code != null) it.put("code", code) })

internal fun ok(vararg pairs: Pair<String, Any?>): List<Any?> = listOf(JSONObject().put("success", true).also { o -> pairs.forEach { (k, v) -> o.put(k, v) } })
