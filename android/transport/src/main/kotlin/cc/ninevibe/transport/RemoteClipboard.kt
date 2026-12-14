package cc.ninevibe.transport

/** Text clipboard sync over `host/features/clipboard/clipboardSocket.js` (`clipboard:sync` from the host, `clipboard:set` to it). */
object RemoteClipboard {
    /** The most text sent to the computer's clipboard (512 KB of UTF-8). */
    const val MAX_TEXT_BYTES = 512 * 1024

    sealed class ClipboardError(message: String) : Exception(message) {
        object EmptyText : ClipboardError("Clipboard is empty.")
        class TooLarge(val maxBytes: Int) : ClipboardError("Clipboard text exceeds the ${maxBytes / 1024} KB limit.")
    }

    /** Reads a `clipboard:sync` payload (`{ text, origin }`) from the host; the wire delivers a JSONObject, the tests a Map. */
    fun parseSync(items: List<Any?>): String? = JsonMaps.mapOf(items.firstOrNull())?.get("text") as? String

    /** Sends text to the computer's clipboard (`clipboard:set`). */
    fun push(text: String, connection: HostConnection) {
        if (text.isEmpty()) throw ClipboardError.EmptyText
        if (text.toByteArray(Charsets.UTF_8).size > MAX_TEXT_BYTES) throw ClipboardError.TooLarge(MAX_TEXT_BYTES)
        connection.send("clipboard:set", mapOf("text" to text))
    }
}

/**
 * The echo-loop guard of the automatic clipboard sync: text that came from the computer is not sent back, and text
 * the phone sent is not written again when the computer reports it. Single-threaded (the caller's).
 */
class ClipboardSyncGate {
    var lastSyncedText: String? = null
        private set

    /** True when text from the computer is new and should be written to the phone's clipboard. */
    fun acceptFromHost(text: String): Boolean {
        if (text.isEmpty() || text == lastSyncedText) return false
        lastSyncedText = text
        return true
    }

    /** True when text from the phone's clipboard is new and small enough to be sent to the computer. */
    fun shouldPushToHost(text: String): Boolean {
        if (text.isEmpty() || text.toByteArray(Charsets.UTF_8).size > RemoteClipboard.MAX_TEXT_BYTES || text == lastSyncedText) return false
        lastSyncedText = text
        return true
    }

    fun reset() { lastSyncedText = null }
}
