package cc.ninevibe.transport

import org.json.JSONArray
import org.json.JSONObject

/**
 * `org.json` values as plain Kotlin maps and lists (`JSONObject.NULL` becomes null). The platform's `org.json` has no
 * `toMap`, and the conversation code reads host events as dictionaries, as the iPhone does.
 */
object JsonMaps {
    fun map(o: JSONObject): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>(o.length())
        val keys = o.keys()
        while (keys.hasNext()) { val k = keys.next(); out[k] = value(o.opt(k)) }
        return out
    }

    fun list(a: JSONArray): List<Any?> = (0 until a.length()).map { value(a.opt(it)) }

    fun value(v: Any?): Any? = when (v) {
        null, JSONObject.NULL -> null
        is JSONObject -> map(v)
        is JSONArray -> list(v)
        else -> v
    }

    /** Back to `org.json`, for what is sent. */
    fun toJson(v: Any?): Any? = when (v) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject().also { o -> v.forEach { (k, x) -> o.put(k.toString(), toJson(x)) } }
        is List<*> -> JSONArray().also { a -> v.forEach { a.put(toJson(it)) } }
        else -> v
    }

    /** The integer a JSON number stands for (the host sends whole numbers as Int, Long or Double). */
    fun int(v: Any?): Int? = (v as? Number)?.toInt()

    @Suppress("UNCHECKED_CAST")
    fun mapOf(v: Any?): Map<String, Any?>? = when (v) {
        is Map<*, *> -> v as Map<String, Any?>
        is JSONObject -> map(v)
        else -> null
    }

    @Suppress("UNCHECKED_CAST")
    fun rows(v: Any?): List<Map<String, Any?>>? = when (v) {
        is List<*> -> v.map { it as? Map<String, Any?> ?: return null }
        is JSONArray -> list(v).map { it as? Map<String, Any?> ?: return null }
        else -> null
    }

    fun strings(v: Any?): List<String>? = when (v) {
        is List<*> -> v.map { it as? String ?: return null }
        is JSONArray -> list(v).map { it as? String ?: return null }
        else -> null
    }
}
