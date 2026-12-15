package cc.ninevibe.android.store

import org.json.JSONArray
import org.json.JSONObject

/** A paired computer as kept on this phone. The secret half of its key is not here: it is in [SecretStore]. */
data class Computer(
    val id: String,
    val name: String,
    /** Where it answered last; re-resolved through [backendUrl] on every connect. */
    val serverUrl: String,
    val apiKeyHead: String,
    /** Pinned at pairing after the code's check passed. */
    val hostX25519: String,
    val hostEd25519: String,
    val backendUrl: String?,
    /** The one-time code's 6-character part, until the computer hands over the long-term key. */
    val pendingTempKey: String?,
    val addedAt: Long,
    /** When the name was last changed, in milliseconds rounded down to a second (0 = never: [addedAt] counts). Cloud sync keeps the newer name. */
    val nameUpdatedAt: Long = 0,
) {
    /** The last time the person touched this entry on this phone (its name, else when it was added). */
    val touchedAt: Long get() = if (nameUpdatedAt > 0) nameUpdatedAt else addedAt

    /** Where the TAIL of this computer's key is kept. */
    val secretAccount: String get() = "tail.${id.lowercase()}"

    fun toJson(): JSONObject = JSONObject()
        .put("id", id).put("name", name).put("serverUrl", serverUrl).put("apiKeyHead", apiKeyHead)
        .put("hostX25519", hostX25519).put("hostEd25519", hostEd25519)
        .put("backendUrl", backendUrl ?: JSONObject.NULL).put("pendingTempKey", pendingTempKey ?: JSONObject.NULL)
        .put("addedAt", addedAt).also { if (nameUpdatedAt > 0) it.put("nameUpdatedAt", nameUpdatedAt) }

    companion object {
        fun fromJson(o: JSONObject): Computer? {
            fun str(k: String) = (o.opt(k) as? String)?.takeIf { it.isNotEmpty() }
            return Computer(
                id = str("id") ?: return null,
                name = str("name") ?: "",
                serverUrl = str("serverUrl") ?: return null,
                apiKeyHead = str("apiKeyHead") ?: return null,
                hostX25519 = str("hostX25519") ?: return null,
                hostEd25519 = str("hostEd25519") ?: return null,
                backendUrl = str("backendUrl"),
                pendingTempKey = str("pendingTempKey"),
                addedAt = (o.opt("addedAt") as? Number)?.toLong() ?: 0L,
                nameUpdatedAt = (o.opt("nameUpdatedAt") as? Number)?.toLong() ?: 0L,
            )
        }

        fun listToJson(list: List<Computer>): String = JSONArray().apply { list.forEach { put(it.toJson()) } }.toString(2)

        fun listFromJson(text: String): List<Computer> {
            val rows = try { JSONArray(text) } catch (_: Exception) { return emptyList() }
            return (0 until rows.length()).mapNotNull { rows.optJSONObject(it)?.let(::fromJson) }
        }
    }
}
