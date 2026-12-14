package cc.ninevibe.protocol

import org.json.JSONObject
import java.io.File

/** The golden vectors in `shared/vectors/<set>/<name>.json`, which the host, web and iOS tests read too. */
object Vectors {
    fun load(set: String, name: String): JSONObject {
        val root = System.getProperty("vectors") ?: error("run through Gradle: the vectors path is a system property")
        return JSONObject(File(root, "$set/$name.json").readText())
    }
}

fun JSONObject.stringOrNull(key: String): String? = if (isNull(key)) null else getString(key)
