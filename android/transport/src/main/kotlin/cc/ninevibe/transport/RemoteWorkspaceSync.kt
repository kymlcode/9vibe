package cc.ninevibe.transport

import org.json.JSONObject

/**
 * The client side of host-held workspace layout and note sync (`workspace:get`, `workspace:set`, `workspace:updated`;
 * shared/protocol.md 229-231). Carries the document as opaque JSON so this module knows nothing of the layout rules.
 */
class RemoteWorkspaceSync(private val connection: () -> HostConnection?) {
    data class FetchResult(val exists: Boolean, val revision: Int, val doc: JSONObject?)
    data class PushResult(val changed: Boolean, val merged: Boolean, val revision: Int, val doc: JSONObject)
    data class LiveUpdate(val revision: Int, val originDeviceId: String?, val doc: JSONObject)

    sealed class SyncError(message: String) : Exception(message) {
        object NotConnected : SyncError("Not connected to the computer.")
        object InvalidPayload : SyncError("Malformed workspace sync payload.")
        class HostRefused(message: String) : SyncError(message)
    }

    private fun live(): HostConnection = connection()?.takeIf { it.state == HostConnection.State.Admitted } ?: throw SyncError.NotConnected

    /** The latest document the host holds. */
    suspend fun fetch(timeoutMillis: Long = 5_000): FetchResult {
        val reply = live().request("workspace:get", emptyMap<String, Any>(), timeoutMillis) as? JSONObject
        if (reply?.optBoolean("ok") != true) throw SyncError.HostRefused(reply?.opt("error") as? String ?: "workspace:get failed")
        val exists = reply.optBoolean("exists", false)
        return FetchResult(exists, intOf(reply, "revision") ?: 0, if (exists) reply.optJSONObject("doc") else null)
    }

    /** Sends our document; the reply is the canonical merged one and its revision. */
    suspend fun push(doc: JSONObject, baseRevision: Int, timeoutMillis: Long = 8_000): PushResult {
        val payload = mapOf("baseRevision" to baseRevision, "doc" to doc)
        val reply = live().request("workspace:set", payload, timeoutMillis) as? JSONObject
        if (reply?.optBoolean("ok") != true) throw SyncError.HostRefused(reply?.opt("error") as? String ?: "workspace:set failed")
        val next = reply.optJSONObject("doc") ?: throw SyncError.InvalidPayload
        return PushResult(reply.optBoolean("changed", true), reply.optBoolean("merged", false), intOf(reply, "revision") ?: baseRevision, next)
    }

    companion object {
        /** An incoming `workspace:updated` event (the socket's argument list). */
        fun parseUpdate(items: List<Any?>): LiveUpdate? {
            val o = items.firstOrNull() as? JSONObject ?: return null
            val doc = o.optJSONObject("doc") ?: return null
            return LiveUpdate(intOf(o, "revision") ?: 0, o.opt("originDeviceId") as? String, doc)
        }

        private fun intOf(o: JSONObject, key: String): Int? = (o.opt(key) as? Number)?.toInt()
    }
}
