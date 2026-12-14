package cc.ninevibe.transport

/**
 * Browsing and project-wide file name search over the computer's files (shared/protocol.md section 10): the part of the
 * iPhone's `RemoteFiles` the conversation needs (`@` mentions and skills). It holds a way to FIND the connection, not a
 * connection: the app replaces its [HostConnection] on every reconnect.
 */
class RemoteFiles(private val connection: () -> HostConnection?) {
    enum class Kind { Folder, File, Binary }

    data class Entry(val name: String, val path: String, val kind: Kind, val size: Int?, val modified: Double?) {
        /** A regular text file the host will return in one reply. */
        val canPreview: Boolean get() = kind == Kind.File && size != null && size <= PREVIEW_LIMIT
    }

    data class Listing(val path: String, val parent: String, val entries: List<Entry>, val truncated: Boolean) {
        val isTop: Boolean get() = parent == path
    }

    data class TextFile(val path: String, val content: String)

    data class FileSearchHit(val name: String, val path: String, val relativePath: String, val kind: Kind = Kind.File, val size: Int? = null) {
        val asEntry: Entry get() = Entry(name, path, kind, size, null)
    }

    sealed class FileError(message: String) : Exception(message) {
        object NotConnected : FileError("Not connected to the computer.")
        object AccessDenied : FileError("Access denied")
        object NotFound : FileError("Not found")
        object Binary : FileError("Cannot open binary file")
        object NotAFile : FileError("Not a regular file")
        class TooLarge(val bytes: Int?) : FileError("File too large")
        class Host(message: String) : FileError(message)
    }

    /** `path == null` lists the home folder. The host wants an OBJECT: a bare string is read as "no path". */
    suspend fun list(path: String? = null, showHidden: Boolean = false, timeoutMillis: Long = 15_000): Listing {
        val payload = linkedMapOf<String, Any?>("showHidden" to showHidden)
        if (path != null) payload["dirPath"] = path
        val dict = ask("getFiles", payload, timeoutMillis)
        val current = dict["currentPath"] as? String
        val parent = dict["parentPath"] as? String
        val rows = JsonMaps.rows(dict["files"])
        if (current == null || parent == null || rows == null) throw HostError.BadReply("getFiles: $dict")
        return Listing(current, parent, rows.mapNotNull(::entry), dict["truncated"] == true)
    }

    /** Reads one text file. Check [Entry.canPreview] first to avoid a round trip that can only fail. */
    suspend fun readText(path: String, timeoutMillis: Long = 15_000): TextFile {
        val dict = ask("readFile", mapOf("filePath" to path), timeoutMillis)
        if (dict["streamInstead"] == true) throw FileError.TooLarge(JsonMaps.int(dict["size"]))
        val content = dict["content"] as? String ?: throw HostError.BadReply("readFile: $dict")
        // The host tells binary files apart by extension only; a NUL byte or many replacement characters means it is not text.
        if (looksBinary(content)) throw FileError.Binary
        return TextFile(path, content)
    }

    /** Recursively searches file names under [workspace]. */
    suspend fun searchFiles(workspace: String, query: String, timeoutMillis: Long = 15_000): List<FileSearchHit> {
        val trimmed = query.trim()
        if (trimmed.codePointCount(0, trimmed.length) < 2) return emptyList()
        val dict = ask("searchFiles", mapOf("workspace" to workspace, "query" to trimmed), timeoutMillis)
        val rows = JsonMaps.rows(dict["files"]) ?: throw HostError.BadReply("searchFiles: $dict")
        return rows.mapNotNull { row ->
            val name = row["name"] as? String ?: return@mapNotNull null
            val path = row["path"] as? String ?: return@mapNotNull null
            val kind = if (row["type"] == "binary") Kind.Binary else Kind.File
            val size = JsonMaps.int(row["size"])?.takeIf { it >= 0 }
            FileSearchHit(name, path, relativePath(path, workspace), kind, size)
        }
    }

    private suspend fun ask(event: String, payload: Map<String, Any?>, timeoutMillis: Long): Map<String, Any?> {
        val conn = connection() ?: throw FileError.NotConnected
        val dict = JsonMaps.mapOf(conn.request(event, payload, timeoutMillis)) ?: throw HostError.BadReply("$event: bad reply")
        if (dict["success"] != true) throw error(dict["error"] as? String ?: "")
        return dict
    }

    companion object {
        /** The largest text file the host sends in one reply (`CONTROL_RTC_MAX_BYTES`). */
        const val PREVIEW_LIMIT = 65_536

        fun relativePath(path: String, root: String): String {
            val trimmedRoot = if (root.endsWith("/") || root.endsWith("\\")) root.dropLast(1) else root
            if (path.startsWith("$trimmedRoot/") || path.startsWith("$trimmedRoot\\")) return path.substring(trimmedRoot.length + 1)
            return path
        }

        /** The host reports failures as text; these are the strings its handlers use. */
        fun error(message: String): FileError = when (message) {
            "Access denied" -> FileError.AccessDenied
            "Directory not found", "File not found", "Not found", "Item not found" -> FileError.NotFound
            "Cannot open binary file" -> FileError.Binary
            "Not a regular file", "Not a file" -> FileError.NotAFile
            else -> when {
                message.startsWith("EACCES") || message.startsWith("EPERM") -> FileError.AccessDenied
                message.startsWith("File too large") -> FileError.TooLarge(null)
                else -> FileError.Host(message)
            }
        }

        internal fun entry(row: Map<String, Any?>): Entry? {
            val name = row["name"] as? String ?: return null
            val path = row["path"] as? String ?: return null
            val kind = when (row["type"]) { "folder" -> Kind.Folder; "binary" -> Kind.Binary; else -> Kind.File }
            val size = JsonMaps.int(row["size"])?.takeIf { it >= 0 }
            val modified = (row["modified"] as? Number)?.toDouble()?.takeIf { it.isFinite() && Math.abs(it) <= 1e14 }
            return Entry(name, path, kind, size, modified)
        }

        internal fun looksBinary(text: String): Boolean {
            var scalars = 0
            var replaced = 0
            var i = 0
            while (i < text.length) {
                val cp = text.codePointAt(i)
                if (cp == 0) return true
                scalars += 1
                if (cp == 0xFFFD) replaced += 1
                i += Character.charCount(cp)
            }
            return scalars > 0 && replaced * 20 > scalars
        }
    }
}
