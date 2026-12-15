package cc.ninevibe.transport.auth

import cc.ninevibe.protocol.Hex
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.security.MessageDigest

/**
 * Avatar pictures by URL: 64 in memory, the rest on disk, at most 1 MiB each, only http(s). A fetch of the same URL that is
 * already running is shared, so the hub button and the account page ask once.
 */
class AvatarCache(private val client: AuthClient, private val directory: File? = null) {
    private val memory = object : LinkedHashMap<String, ByteArray>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?) = size > MAX_ENTRIES
    }
    private val inFlight = HashMap<String, CompletableDeferred<ByteArray?>>()
    private val lock = Mutex()

    /** The picture, read from disk and fetched off the calling thread (a screen asks from the main thread). */
    suspend fun data(url: String): ByteArray? = withContext(Dispatchers.IO) { load(url) }

    private suspend fun load(url: String): ByteArray? {
        val key = url.trim()
        if (key.isEmpty()) return null
        val lower = key.lowercase()
        if (!lower.startsWith("https://") && !lower.startsWith("http://")) return null
        var mine: CompletableDeferred<ByteArray?>? = null
        var shared: CompletableDeferred<ByteArray?>? = null
        lock.withLock {
            memory[key]?.let { return it }
            readDisk(key)?.let { memory[key] = it; return it }
            shared = inFlight[key]
            if (shared == null) { mine = CompletableDeferred<ByteArray?>().also { inFlight[key] = it } }
        }
        shared?.let { return it.await() }
        val fetched = try { client.fetchBytes(key, MAX_BYTES)?.takeIf { it.isNotEmpty() } } catch (e: Throwable) { null }
        lock.withLock {
            if (fetched != null) { memory[key] = fetched; writeDisk(key, fetched) }
            inFlight.remove(key)
        }
        mine!!.complete(fetched)
        return fetched
    }

    suspend fun clear() = withContext(Dispatchers.IO) {
        lock.withLock { memory.clear(); directory?.deleteRecursively() }
    }

    private fun file(key: String): File? =
        directory?.let { File(it, Hex.encode(MessageDigest.getInstance("SHA-256").digest(key.toByteArray())) + ".img") }

    private fun readDisk(key: String): ByteArray? {
        val f = file(key)?.takeIf { it.isFile && it.length() in 1..MAX_BYTES.toLong() } ?: return null
        return try { f.readBytes() } catch (_: java.io.IOException) { null }
    }

    private fun writeDisk(key: String, data: ByteArray) {
        val f = file(key) ?: return
        try { f.parentFile?.mkdirs(); f.writeBytes(data) } catch (_: java.io.IOException) {}
    }

    private companion object {
        const val MAX_ENTRIES = 64
        const val MAX_BYTES = 1_048_576
    }
}
