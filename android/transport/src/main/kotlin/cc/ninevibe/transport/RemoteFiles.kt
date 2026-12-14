package cc.ninevibe.transport

/**
 * Browsing, editing and project-wide search over the computer's files (shared/protocol.md section 10): the port of the
 * iPhone's `RemoteFiles`. It holds a way to FIND the connection, not a connection: the app replaces its [HostConnection] on
 * every reconnect, so an object bound to one would go stale after the first drop. Every call asks for the current one and fails
 * with [FileError.NotConnected] when there is none. Names and contents are host strings: the UI shows them as plain text.
 *
 * The host's numbers come as `org.json` values; they are read through [JsonMaps] (a number that is not finite or does not fit is
 * "no number", never a crash).
 */
class RemoteFiles(internal val connection: () -> HostConnection?) {
    enum class Kind { Folder, File, Binary }

    data class Entry(val name: String, val path: String, val kind: Kind, val size: Long?, val modified: Double?) {
        /**
         * A regular text file the host will return in one reply. [size] is null for everything that is not a regular file (the
         * host sends `null` for pipes, sockets and devices, not only for folders): such an entry must never be read, because a
         * read of a pipe or /dev/random does not end and blocks the host.
         */
        val canPreview: Boolean get() = kind == Kind.File && size != null && size <= PREVIEW_LIMIT

        /** A regular file the phone is willing to download: it has a size, and the size is within [DOWNLOAD_LIMIT]. */
        val canDownload: Boolean get() = kind == Kind.File && size != null && size <= DOWNLOAD_LIMIT

        /** By extension, which is all the host's listing gives (it calls a .png a plain file). SVG is text and is not here on purpose. */
        val isImage: Boolean get() = name.lastIndexOf('.').let { dot -> dot > 0 && name.substring(dot + 1).lowercase() in IMAGE_EXTENSIONS }
    }

    data class Listing(val path: String, val parent: String, val entries: List<Entry>, val truncated: Boolean) {
        /** At the top there is no parent: the host answers with the folder itself. */
        val isTop: Boolean get() = parent == path
    }

    data class TextFile(val path: String, val content: String)

    /** A whole file held in memory. [fileName] is the host's name for it (the last path component). */
    class Download(val path: String, val fileName: String, val data: ByteArray) {
        override fun equals(other: Any?) = other is Download && path == other.path && fileName == other.fileName && data.contentEquals(other.data)
        override fun hashCode() = 31 * (31 * path.hashCode() + fileName.hashCode()) + data.contentHashCode()
    }

    data class FileSearchHit(val name: String, val path: String, val relativePath: String, val kind: Kind = Kind.File, val size: Long? = null) {
        val asEntry: Entry get() = Entry(name, path, kind, size, null)
    }

    data class ContentMatch(val line: Int, val column: Int, val lineText: String, val matchLength: Int) {
        val id: String get() = "$line:$column"
    }

    data class ContentSearchResult(val path: String, val relativePath: String, val matches: List<ContentMatch>) {
        val asEntry: Entry get() = Entry(path.substringAfterLast('/').ifEmpty { path }, path, Kind.File, 1, null)
    }

    sealed class FileError(message: String) : Exception(message) {
        object NotConnected : FileError("Not connected to the computer.")
        object AccessDenied : FileError("Access denied")
        object NotFound : FileError("Not found")
        object Binary : FileError("Cannot open binary file")
        /** A pipe, socket or device: the host refuses to read it. */
        object NotAFile : FileError("Not a regular file")
        /** Over what one reply can carry (64 KiB), the host's limit or the phone's own ([DOWNLOAD_LIMIT]); [bytes] is null when not said. */
        class TooLarge(val bytes: Long?) : FileError("File too large")
        /** The computer stopped sending in the middle of a download. */
        object Stalled : FileError("The computer stopped sending the file.")
        /** The computer said it was done but bytes are missing. */
        object Incomplete : FileError("The file arrived incomplete.")
        /** A download frame broke the rules (more bytes than declared, absurd fragmentation). The text is for logs. */
        class BadTransfer(val text: String) : FileError("Bad transfer: $text")
        /** The bytes are not a picture this system can decode. */
        object BadImage : FileError("Not a picture")
        object AlreadyExists : FileError("Item already exists")
        /** The supplied file or folder name is empty or contains path separators. */
        object InvalidName : FileError("Invalid name")
        /** Any other host message, verbatim. */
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
        if (dict["streamInstead"] == true) throw FileError.TooLarge(JsonMaps.exactLong(dict["size"]))
        val content = dict["content"] as? String ?: throw HostError.BadReply("readFile: $dict")
        // The host tells binary files apart by extension only; a NUL byte or many replacement characters means it is not text.
        if (looksBinary(content)) throw FileError.Binary
        return TextFile(path, content)
    }

    /** Writes UTF-8 text back to an existing or newly created regular file (guarded by the host's `isSensitivePath`). */
    suspend fun writeText(path: String, content: String, timeoutMillis: Long = 15_000) {
        val bytes = content.toByteArray(Charsets.UTF_8).size.toLong()
        if (bytes > WRITE_LIMIT) throw FileError.TooLarge(bytes)
        ask("writeFile", mapOf("filePath" to path, "content" to content), timeoutMillis)
    }

    /** Creates a new empty file or folder at [path]. */
    suspend fun createItem(path: String, isFolder: Boolean, timeoutMillis: Long = 15_000) {
        ask("createItem", mapOf("itemPath" to path, "type" to if (isFolder) "folder" else "file"), timeoutMillis)
    }

    /** Renames or moves a file or folder on the host. */
    suspend fun renameItem(oldPath: String, newPath: String, timeoutMillis: Long = 15_000) {
        ask("renameItem", mapOf("oldPath" to oldPath, "newPath" to newPath), timeoutMillis)
    }

    /** Deletes a file or folder (recursively for folders) on the host. */
    suspend fun deleteItem(path: String, timeoutMillis: Long = 15_000) {
        ask("deleteItem", mapOf("itemPath" to path), timeoutMillis)
    }

    /** Recursively searches file names under [workspace] (guarded by `isSensitivePath` and symlink checks on the host). */
    suspend fun searchFiles(workspace: String, query: String, timeoutMillis: Long = 15_000): List<FileSearchHit> {
        val trimmed = query.trim()
        if (trimmed.codePointCount(0, trimmed.length) < 2) return emptyList()
        val dict = ask("searchFiles", mapOf("workspace" to workspace, "query" to trimmed), timeoutMillis)
        val rows = JsonMaps.rows(dict["files"]) ?: throw HostError.BadReply("searchFiles: $dict")
        return rows.mapNotNull { row ->
            val name = row["name"] as? String ?: return@mapNotNull null
            val path = row["path"] as? String ?: return@mapNotNull null
            val kind = if (row["type"] == "binary") Kind.Binary else Kind.File
            val size = JsonMaps.exactLong(row["size"])?.takeIf { it >= 0 }
            FileSearchHit(name, path, relativePath(path, workspace), kind, size)
        }
    }

    /** Searches text contents across files under [workspace] (ripgrep when the computer has it, guarded by `isSensitivePath`). */
    suspend fun searchInFiles(workspace: String, query: String, caseSensitive: Boolean = false, timeoutMillis: Long = 20_000): List<ContentSearchResult> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()
        val dict = ask("searchInFiles", mapOf("workspace" to workspace, "query" to trimmed, "caseSensitive" to caseSensitive), timeoutMillis)
        val rows = JsonMaps.rows(dict["results"]) ?: throw HostError.BadReply("searchInFiles: $dict")
        return rows.mapNotNull { row ->
            val path = (row["path"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val rawMatches = JsonMaps.rows(row["matches"]) ?: return@mapNotNull null
            val matches = rawMatches.mapNotNull { m ->
                val line = JsonMaps.exactInt(m["line"])?.takeIf { it > 0 } ?: return@mapNotNull null
                ContentMatch(line, JsonMaps.exactInt(m["column"]) ?: 1, m["lineText"] as? String ?: "", JsonMaps.exactInt(m["matchLength"]) ?: 0)
            }
            if (matches.isEmpty()) null else ContentSearchResult(path, relativePath(path, workspace), matches)
        }
    }

    internal suspend fun ask(event: String, payload: Map<String, Any?>, timeoutMillis: Long): Map<String, Any?> {
        val conn = connection() ?: throw FileError.NotConnected
        val dict = JsonMaps.mapOf(conn.request(event, payload, timeoutMillis)) ?: throw HostError.BadReply("$event: bad reply")
        if (dict["success"] != true) throw error(dict["error"] as? String ?: "")
        return dict
    }

    companion object {
        /** The largest text file the host sends in one reply (`CONTROL_RTC_MAX_BYTES`); above it the host answers with an empty body and `streamInstead`. */
        const val PREVIEW_LIMIT = 65_536L
        /** Maximum UTF-8 byte count written through [writeText]. */
        const val WRITE_LIMIT = 524_288L
        /** The most the phone will hold for one download, whatever the host declares (the host itself allows 50 MiB). */
        const val DOWNLOAD_LIMIT = 25L * 1024 * 1024
        /** Maximum size streamed straight to a file by `streamMedia:start` (the host's 500 MiB media cap). */
        const val MEDIA_STREAM_LIMIT = 500L * 1024 * 1024
        /** How much of a big text file is shown: more than this makes a plain text view slow and a phone screen is no place for it. */
        const val TEXT_PREVIEW_LIMIT = 512 * 1024

        val IMAGE_EXTENSIONS = setOf("png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif")

        fun relativePath(path: String, root: String): String {
            val trimmedRoot = if (root.endsWith("/") || root.endsWith("\\")) root.dropLast(1) else root
            if (path.startsWith("$trimmedRoot/") || path.startsWith("$trimmedRoot\\")) return path.substring(trimmedRoot.length + 1)
            return path
        }

        /** Safely joins a single child name onto [parentDir], refusing path separators, `.`/`..` and NUL bytes. */
        fun childPath(parentDir: String, rawName: String): String? {
            val name = rawName.trim()
            if (name.isEmpty() || name == "." || name == ".." || name.contains('/') || name.contains('\\') || name.contains('\u0000')) return null
            val sep = if (parentDir.contains('\\') && !parentDir.startsWith("/")) "\\" else "/"
            return if (parentDir.endsWith(sep)) parentDir + name else parentDir + sep + name
        }

        /** Parent directory of an entry path (for sibling rename targets). */
        fun parentPath(path: String): String? {
            val sep = if (path.contains('\\') && !path.startsWith("/")) '\\' else '/'
            val trimmed = if (path.length > 1 && path.last() == sep) path.dropLast(1) else path
            val idx = trimmed.lastIndexOf(sep)
            if (idx < 0) return null
            if (idx == 0) return sep.toString()
            return trimmed.substring(0, idx)
        }

        /** The host reports failures as text; these are the strings its handlers use, anything else is passed on as is. */
        fun error(message: String): FileError = when (message) {
            "Access denied" -> FileError.AccessDenied
            // `download:start` words its refusals differently from `readFile`: "Not found", "Not a file".
            "Directory not found", "File not found", "Not found", "Item not found" -> FileError.NotFound
            "Item already exists", "Target already exists" -> FileError.AlreadyExists
            "Cannot open binary file" -> FileError.Binary
            "Not a regular file", "Not a file" -> FileError.NotAFile
            else -> when {
                // Privacy protection (macOS Desktop, Documents, Downloads) and plain permissions come back as raw errno text.
                message.startsWith("EACCES") || message.startsWith("EPERM") -> FileError.AccessDenied
                message.startsWith("File too large") -> FileError.TooLarge(null)
                else -> FileError.Host(message)
            }
        }

        internal fun entry(row: Map<String, Any?>): Entry? {
            val name = row["name"] as? String ?: return null
            val path = row["path"] as? String ?: return null
            val kind = when (row["type"]) { "folder" -> Kind.Folder; "binary" -> Kind.Binary; else -> Kind.File }
            // A negative size is nonsense: treat it like "no size" (never read). A modified time outside +-1e14 ms (about 3000
            // years) is dropped rather than shown.
            val size = JsonMaps.exactLong(row["size"])?.takeIf { it >= 0 }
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
            return scalars > 0 && replaced * 20 > scalars       // more than 5 %
        }
    }
}
