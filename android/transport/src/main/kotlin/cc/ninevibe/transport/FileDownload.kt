package cc.ninevibe.transport

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import java.io.File
import java.io.RandomAccessFile

/**
 * Sorted, disjoint, non-adjacent ranges `[start, end)` that hold real bytes. The bookkeeping of a transfer whose frames may
 * arrive in any order and more than once.
 */
internal class ByteRanges {
    private val list = ArrayList<Range>()

    class Range(val start: Long, val end: Long)

    val count: Int get() = list.size

    /** How many bytes from the start are there with no gap. */
    val contiguousPrefix: Long get() = list.firstOrNull()?.takeIf { it.start == 0L }?.end ?: 0L

    /** The parts of `[start, end)` not held yet, in order. */
    fun gaps(start: Long, end: Long): List<Range> {
        val gaps = ArrayList<Range>()
        var cursor = start
        for (r in list) {
            if (r.end <= cursor) continue
            if (r.start >= end) break
            if (r.start > cursor) gaps += Range(cursor, r.start)
            cursor = maxOf(cursor, r.end)
            if (cursor >= end) break
        }
        if (cursor < end) gaps += Range(cursor, end)
        return gaps
    }

    /** What the ranges would be after adding `[start, end)`, without changing them. */
    fun merged(start: Long, end: Long): List<Range> {
        val out = ArrayList<Range>()
        var curStart = start
        var curEnd = end
        var placed = false
        for (r in list) {
            if (r.end < curStart) out += r
            else if (r.start > curEnd) { if (!placed) { out += Range(curStart, curEnd); placed = true }; out += r }
            else { curStart = minOf(r.start, curStart); curEnd = maxOf(r.end, curEnd) }
        }
        if (!placed) out += Range(curStart, curEnd)
        return out
    }

    fun add(start: Long, end: Long) { val m = merged(start, end); list.clear(); list.addAll(m) }
}

/**
 * Reassembly of one file the host streams as `file-bin` frames (shared/protocol.md section 10): `[downloadId u32 LE][offset u32
 * LE][payload]`. Everything that arrives here is untrusted bytes. The rules, each pinned by a test:
 * - the size is fixed up front and checked against the phone's own limit BEFORE anything is allocated;
 * - a frame for another id, or too short to carry a header, or with no payload, is ignored;
 * - bytes past the declared size are never kept: a frame that starts inside the file but ends past it (the file grew while it was
 *   being sent) is cut at `size`, and a frame that starts at or past `size` is ignored (not counted as activity);
 * - frames may arrive in any order and more than once: the first bytes written at a position win;
 * - the buffer is never written outside `0 until size`, and the bookkeeping is bounded ([MAX_RANGES]).
 */
class DownloadAssembler(val id: Long, val size: Int, limit: Long) {
    sealed class Violation(message: String) : Exception(message) {
        /** The declared size is negative or over the limit. */
        class BadSize(val size: Long) : Violation("bad size $size")
        /** So many separate pieces that the bookkeeping would grow without bound. */
        object TooFragmented : Violation("too fragmented")
    }

    sealed class Outcome {
        /** Not ours, malformed, empty, or bytes already held. */
        object Ignored : Outcome()
        data class Accepted(val newBytes: Int) : Outcome()
    }

    class Frame(val id: Long, val offset: Long, val payload: ByteArray)

    var received = 0
        private set
    private val buffer: ByteArray
    private val covered = ByteRanges()

    init {
        if (size < 0 || size > limit) throw Violation.BadSize(size.toLong())
        buffer = ByteArray(size)
    }

    val isComplete: Boolean get() = received == size

    /** How many bytes from the start have arrived with no gap. This is what the host is told (`download:ack`). */
    val contiguousPrefix: Int get() = covered.contiguousPrefix.toInt()

    /** The file. Only meaningful once [isComplete]. */
    val bytes: ByteArray get() = buffer

    fun accept(frame: ByteArray): Outcome {
        val f = parse(frame) ?: return Outcome.Ignored
        if (f.id != id || f.payload.isEmpty() || f.offset >= size) return Outcome.Ignored
        val end = minOf(f.offset + f.payload.size, size.toLong())
        val gaps = covered.gaps(f.offset, end)
        if (gaps.isEmpty()) return Outcome.Ignored
        if (covered.merged(f.offset, end).size > MAX_RANGES) throw Violation.TooFragmented
        var added = 0
        for (gap in gaps) {
            System.arraycopy(f.payload, (gap.start - f.offset).toInt(), buffer, gap.start.toInt(), (gap.end - gap.start).toInt())
            added += (gap.end - gap.start).toInt()
        }
        covered.add(f.offset, end)
        received += added
        return Outcome.Accepted(added)
    }

    companion object {
        const val HEADER_SIZE = 8
        /** Most separate gaps tracked at once. The host sends ~64 KiB chunks in order, so one or two is normal. */
        const val MAX_RANGES = 4096

        /** Splits a frame into its header fields and payload; null when it is too short to hold a header. */
        fun parse(frame: ByteArray): Frame? {
            if (frame.size < HEADER_SIZE) return null
            fun word(at: Int): Long =
                (frame[at].toLong() and 0xFF) or ((frame[at + 1].toLong() and 0xFF) shl 8) or ((frame[at + 2].toLong() and 0xFF) shl 16) or ((frame[at + 3].toLong() and 0xFF) shl 24)
            return Frame(word(0), word(4), frame.copyOfRange(HEADER_SIZE, frame.size))
        }
    }
}

/**
 * One `download:start` transfer, from the request to the last byte. Everything runs on the connection's wire thread (event
 * handlers, the answer, the timer); only [run] is called from a coroutine.
 *
 * Why it is built this way (the iPhone's `FileDownloadSession`):
 * - Frames and `download:done` can arrive before the task that asked has seen the acknowledgement (they are separate events on
 *   one socket), so everything is listened for BEFORE asking and early events are held (bounded) until the id is known.
 * - It finishes when every byte is present, not when the host says done: the done event is only used to give up sooner when
 *   bytes are missing after it.
 * - The connection dropping, the task being cancelled, a silence longer than the stall timeout and a host error each end it at
 *   once; the host is told to stop (`download:cancel`) whenever it is still sending and we are the ones leaving.
 */
internal class FileDownloadSession(
    private val connection: HostConnection,
    private val path: String,
    private val limit: Long,
    private val stallTimeoutMillis: Long,
    private val onProgress: ((received: Long, total: Long) -> Unit)?,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val result = CompletableDeferred<RemoteFiles.Download>()
    private var subscriptions = listOf<HostConnection.Subscription>()
    private var cancelTimer: (() -> Unit)? = null

    private var assembler: DownloadAssembler? = null
    private var id: Long? = null
    private var fileName = ""
    private var finished = false
    private var cancelled = false
    private var lastActivity = clock()
    private var giveUpAt: Long? = null
    private var lastReported = 0L
    /** The host has said it is finished with our id (nothing left to stop). */
    private var hostDone = false

    // Held until the acknowledgement names the id.
    private val earlyFrames = ArrayList<ByteArray>()
    private var earlyBytes = 0
    /** The host agreed to hold back after one window of unacknowledged bytes (`flow` in its answer); older hosts ignore the request. */
    private var flowControlled = false
    private var lastAckedOffset = 0
    private val earlyDone = HashSet<Long>()
    private val earlyErrors = HashMap<Long, String>()

    suspend fun run(): RemoteFiles.Download {
        connection.post { start() }
        try {
            return result.await()
        } catch (e: CancellationException) {
            connection.post { cancel() }
            throw e
        }
    }

    private fun start() {
        if (cancelled) { finish(Result.failure(CancellationException())); return }
        if (connection.state != HostConnection.State.Admitted) { finish(Result.failure(HostError.NotAdmitted)); return }
        subscriptions = listOf(
            connection.on("file-bin") { frame(it) },
            connection.on("download:done") { done(it) },
            connection.on("download:error") { error(it) },
            connection.onClosed { finish(Result.failure(HostError.ConnectionLost(it))) },
        )
        try {
            connection.requestAsync("download:start", mapOf("filePath" to path, "flow" to true), 15_000) { acknowledged(it) }
        } catch (e: HostError) {
            finish(Result.failure(e))
        }
    }

    private fun acknowledged(reply: Any?) {
        if (reply == null) {
            val state = connection.state
            finish(Result.failure(if (state is HostConnection.State.Closed) HostError.ConnectionLost(state.reason) else HostError.Timeout))
            return
        }
        val dict = JsonMaps.mapOf(reply) ?: return finish(Result.failure(HostError.BadReply("download:start: $reply")))
        if (dict["success"] != true) { finish(Result.failure(RemoteFiles.error(dict["error"] as? String ?: ""))); return }
        val id = JsonMaps.exactLong(dict["downloadId"])?.takeIf { it in 0..U32_MAX }
            ?: return finish(Result.failure(HostError.BadReply("download:start: $dict")))
        // The user may have left while the host was answering: it has already started sending, so stop it.
        if (finished || cancelled) { sendCancel(id); finish(Result.failure(CancellationException())); return }
        // `size` is null for a folder, which the host starts zipping as soon as it has answered. Never ask for that.
        if (dict["size"] == null) { sendCancel(id); finish(Result.failure(RemoteFiles.FileError.NotAFile)); return }
        // Anything else that is not a whole number that fits (1e300, NaN, "12") is a broken answer, not a folder.
        val size = JsonMaps.exactLong(dict["size"]) ?: run {
            sendCancel(id); finish(Result.failure(HostError.BadReply("download:start: $dict"))); return
        }
        if (size < 0 || size > limit) {
            sendCancel(id)
            finish(Result.failure(if (size < 0) HostError.BadReply("download:start: $dict") else RemoteFiles.FileError.TooLarge(size)))
            return
        }
        val assembler = try { DownloadAssembler(id, size.toInt(), limit) } catch (_: DownloadAssembler.Violation) {
            sendCancel(id); finish(Result.failure(RemoteFiles.FileError.TooLarge(size))); return
        }
        this.id = id
        this.assembler = assembler
        flowControlled = dict["flow"] == true
        fileName = dict["fileName"] as? String ?: ""
        lastActivity = clock()
        hostDone = id in earlyDone
        // A file with no bytes sends no frames: nothing to wait for.
        if (assembler.isComplete) { succeed(); return }
        startWatchdog()
        val frames = ArrayList(earlyFrames)
        earlyFrames.clear()
        for (data in frames) { if (!finished) process(data) }
        if (finished) return
        earlyErrors[id]?.let { finish(Result.failure(RemoteFiles.error(it))); return }
        if (id in earlyDone) hostSaidDone()
    }

    // events

    private fun frame(items: List<Any?>) {
        if (finished) return
        val data = items.firstOrNull() as? ByteArray ?: return
        if (assembler == null) {
            // Before the acknowledgement the id is unknown. Keep only what could be ours: a well-formed frame, not one of a
            // download this connection already told the host to stop, within both bounds (anything beyond is lost, and the
            // watchdog then ends the transfer instead of the buffer growing).
            val f = DownloadAssembler.parse(data) ?: return
            if (f.payload.isEmpty() || f.id in connection.abandonedDownloadIds || earlyFrames.size >= EARLY_FRAME_LIMIT || earlyBytes + f.payload.size > EARLY_BYTE_LIMIT) return
            earlyFrames += data
            earlyBytes += f.payload.size
            return
        }
        process(data)
    }

    private fun process(data: ByteArray) {
        val a = assembler ?: return
        if (finished) return
        try {
            if (a.accept(data) !is DownloadAssembler.Outcome.Accepted) return
        } catch (e: DownloadAssembler.Violation) {
            id?.let { sendCancel(it) }
            finish(Result.failure(RemoteFiles.FileError.BadTransfer(e.toString())))
            return
        }
        lastActivity = clock()
        giveUpAt = giveUpAt?.let { maxOf(it, clock() + DONE_GRACE_MS) }
        if (a.isComplete) { succeed(); return }
        acknowledgeProgress(a)
        if (a.received - lastReported >= maxOf(a.size / 100, 1)) {
            lastReported = a.received.toLong()
            onProgress?.invoke(a.received.toLong(), a.size.toLong())
        }
    }

    private fun acknowledgeProgress(a: DownloadAssembler) {
        val id = id ?: return
        if (!flowControlled || finished) return
        val prefix = a.contiguousPrefix
        if (prefix - lastAckedOffset < ACK_STEP) return
        lastAckedOffset = prefix
        // A link that is down is the watchdog's business: a lost acknowledgement just means the host waits.
        try { connection.send("download:ack", mapOf("downloadId" to id, "offset" to prefix)) } catch (_: HostError) {}
    }

    private fun done(items: List<Any?>) {
        if (finished) return
        val got = JsonMaps.exactLong(JsonMaps.mapOf(items.firstOrNull())?.get("downloadId"))?.takeIf { it in 0..U32_MAX } ?: return
        val id = id
        if (id == null) { if (earlyDone.size < EARLY_ID_LIMIT) earlyDone += got; return }
        if (got == id) hostSaidDone()
    }

    private fun error(items: List<Any?>) {
        if (finished) return
        val dict = JsonMaps.mapOf(items.firstOrNull()) ?: return
        val got = JsonMaps.exactLong(dict["downloadId"])?.takeIf { it in 0..U32_MAX } ?: return
        val text = dict["error"] as? String ?: ""
        val id = id
        if (id == null) { if (earlyErrors.size < EARLY_ID_LIMIT) earlyErrors[got] = text; return }
        if (got == id) finish(Result.failure(RemoteFiles.error(text)))
    }

    private fun hostSaidDone() {
        hostDone = true
        // Every byte present would have ended the transfer already: the host believes it sent everything and some is missing.
        if (giveUpAt == null) giveUpAt = clock() + DONE_GRACE_MS
    }

    // ending

    private fun startWatchdog() {
        val tick = maxOf(minOf(stallTimeoutMillis / 4, 500), 10)
        fun schedule() {
            cancelTimer = connection.postLater(tick) {
                if (finished) return@postLater
                val now = clock()
                val end = giveUpAt
                if (end != null && now >= end) { abandon(RemoteFiles.FileError.Incomplete); return@postLater }
                if (now - lastActivity > stallTimeoutMillis) { abandon(RemoteFiles.FileError.Stalled); return@postLater }
                schedule()
            }
        }
        schedule()
    }

    /** We give up on a transfer the host may still be running. */
    private fun abandon(error: Throwable) {
        id?.let { sendCancel(it) }
        finish(Result.failure(error))
    }

    private fun cancel() {
        cancelled = true
        if (finished) return
        // Before the acknowledgement the id is unknown: `acknowledged` tells the host to stop when it arrives.
        id?.let { sendCancel(it) }
        finish(Result.failure(CancellationException()))
    }

    private fun sendCancel(id: Long) {
        connection.noteAbandoned(id)
        // Best effort: if the link is already gone the host has stopped by itself.
        try { connection.send("download:cancel", mapOf("downloadId" to id)) } catch (_: HostError) {}
    }

    private fun succeed() {
        val a = assembler ?: return
        // The file may still be growing on the computer (or be a pseudo-file that never ends): we have what was declared,
        // so tell the host to stop unless it already said it was done.
        val id = id
        if (id != null && !hostDone) sendCancel(id)
        finish(Result.success(RemoteFiles.Download(path, fileName, a.bytes)))
    }

    private fun finish(outcome: Result<RemoteFiles.Download>) {
        if (finished) return
        finished = true
        subscriptions.forEach { it.cancel() }
        subscriptions = emptyList()
        cancelTimer?.invoke(); cancelTimer = null
        earlyFrames.clear()
        outcome.fold({ result.complete(it) }, { result.completeExceptionally(it) })
    }

    companion object {
        const val U32_MAX = 0xFFFFFFFFL
        /** An acknowledgement per this many new bytes: small next to the host's window, so the host never waits long for one. */
        const val ACK_STEP = 64 * 1024
        /** Both bounds apply: payload bytes held (the normal case is a few 64 KiB frames) and the number of frames. */
        const val EARLY_BYTE_LIMIT = 4 * 1024 * 1024
        const val EARLY_FRAME_LIMIT = 128
        const val EARLY_ID_LIMIT = 64
        /** How long after the host says "done" the missing bytes are waited for. */
        const val DONE_GRACE_MS = 2_000L
    }
}

/**
 * Streams a remote file (`streamMedia:start`, with `download:start` as the fallback) straight into a file on disk, so large
 * videos, audio, PDFs and binaries need no memory (the iPhone's `DiskFileStreamSession`). Same threading as
 * [FileDownloadSession]. The destination is deleted when the transfer fails.
 */
internal class DiskFileStreamSession(
    private val connection: HostConnection,
    private val path: String,
    private val destination: File,
    private val limit: Long,
    private val stallTimeoutMillis: Long,
    private val onProgress: ((received: Long, total: Long) -> Unit)?,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val result = CompletableDeferred<File>()
    private var subscriptions = listOf<HostConnection.Subscription>()
    private var cancelTimer: (() -> Unit)? = null
    private var file: RandomAccessFile? = null

    private var id: Long? = null
    private var declaredSize = 0L
    private val covered = ByteRanges()
    private var received = 0L
    private var flowControlled = false
    private var lastAckedOffset = 0L
    private var lastReported = 0L
    private var finished = false
    private var cancelled = false
    private var hostDone = false
    private var scaledImage = false
    private var lastActivity = clock()
    private var giveUpAt: Long? = null

    private val earlyFrames = ArrayList<ByteArray>()
    private var earlyBytes = 0
    private val earlyDone = HashSet<Long>()
    private val earlyErrors = HashMap<Long, String>()

    suspend fun run(): File {
        connection.post { start() }
        try {
            return result.await()
        } catch (e: CancellationException) {
            connection.post { cancel() }
            throw e
        }
    }

    private fun start() {
        if (cancelled) { finish(Result.failure(CancellationException())); return }
        if (connection.state != HostConnection.State.Admitted) { finish(Result.failure(HostError.NotAdmitted)); return }
        try {
            destination.parentFile?.mkdirs()
            destination.delete()
            file = RandomAccessFile(destination, "rw")
        } catch (e: java.io.IOException) {
            finish(Result.failure(e)); return
        }
        subscriptions = listOf(
            connection.on("file-bin") { onFrame(it) },
            connection.on("download:done") { onDone(it) },
            connection.on("download:error") { onError(it) },
            connection.onClosed { finish(Result.failure(HostError.ConnectionLost(it))) },
        )
        try {
            connection.requestAsync("streamMedia:start", mapOf("filePath" to path, "raw" to true, "flow" to true), 15_000) { first ->
                val dict = JsonMaps.mapOf(first)
                when {
                    first == null -> failedAnswer()
                    dict != null && dict["success"] == true -> acknowledged(dict, "streamId")
                    dict != null && (dict["error"] as? String)?.isNotEmpty() == true -> finish(Result.failure(RemoteFiles.error(dict["error"] as String)))
                    else -> askDownloadInstead()
                }
            }
        } catch (e: HostError) {
            finish(Result.failure(e))
        }
    }

    private fun askDownloadInstead() {
        try {
            connection.requestAsync("download:start", mapOf("filePath" to path, "flow" to true), 15_000) { second ->
                val dict = JsonMaps.mapOf(second)
                when {
                    second == null -> failedAnswer()
                    dict == null -> finish(Result.failure(HostError.BadReply("download:start: $second")))
                    else -> acknowledged(dict, "downloadId")
                }
            }
        } catch (e: HostError) {
            finish(Result.failure(e))
        }
    }

    private fun failedAnswer() {
        val state = connection.state
        finish(Result.failure(if (state is HostConnection.State.Closed) HostError.ConnectionLost(state.reason) else HostError.Timeout))
    }

    private fun acknowledged(dict: Map<String, Any?>, idKey: String) {
        if (dict["success"] != true) { finish(Result.failure(RemoteFiles.error(dict["error"] as? String ?: ""))); return }
        val parsedId = (JsonMaps.exactLong(dict[idKey]) ?: JsonMaps.exactLong(dict["downloadId"]) ?: JsonMaps.exactLong(dict["streamId"]))
            ?.takeIf { it in 0..FileDownloadSession.U32_MAX }
            ?: return finish(Result.failure(HostError.BadReply("stream ack: $dict")))
        if (finished || cancelled) { sendCancel(parsedId); finish(Result.failure(CancellationException())); return }
        if (dict["size"] == null) { sendCancel(parsedId); finish(Result.failure(RemoteFiles.FileError.NotAFile)); return }
        val size = JsonMaps.exactLong(dict["size"])?.takeIf { it >= 0 }
            ?: return run { sendCancel(parsedId); finish(Result.failure(HostError.BadReply("stream size: $dict"))) }
        if (size > limit) { sendCancel(parsedId); finish(Result.failure(RemoteFiles.FileError.TooLarge(size))); return }
        val isScaledImage = dict["scaled"] == true
        scaledImage = isScaledImage
        id = parsedId
        declaredSize = size
        flowControlled = dict["flow"] == true
        lastActivity = clock()
        hostDone = parsedId in earlyDone
        if (size == 0L) { succeed(); return }
        startWatchdog()
        val buffered = ArrayList(earlyFrames)
        earlyFrames.clear()
        for (f in buffered) { if (!finished) processFrame(f) }
        if (finished) return
        earlyErrors[parsedId]?.let { finish(Result.failure(RemoteFiles.error(it))); return }
        if (parsedId in earlyDone) {
            if (isScaledImage && received > 0 && covered.contiguousPrefix == received) succeed() else hostSaidDone()
        }
    }

    private fun onFrame(items: List<Any?>) {
        if (finished) return
        val data = items.firstOrNull() as? ByteArray ?: return
        if (id == null) {
            val f = DownloadAssembler.parse(data) ?: return
            if (f.payload.isEmpty() || f.id in connection.abandonedDownloadIds || earlyFrames.size >= FileDownloadSession.EARLY_FRAME_LIMIT ||
                earlyBytes + f.payload.size > FileDownloadSession.EARLY_BYTE_LIMIT) return
            earlyFrames += data
            earlyBytes += f.payload.size
            return
        }
        processFrame(data)
    }

    private fun processFrame(data: ByteArray) {
        val activeId = id ?: return
        val fh = file ?: return
        if (finished) return
        val f = DownloadAssembler.parse(data) ?: return
        if (f.id != activeId || f.payload.isEmpty() || f.offset >= declaredSize) return
        val end = minOf(f.offset + f.payload.size, declaredSize)
        if (end <= f.offset) return
        val gaps = covered.gaps(f.offset, end)
        if (gaps.isEmpty()) return
        try {
            var added = 0L
            for (gap in gaps) {
                fh.seek(gap.start)
                fh.write(f.payload, (gap.start - f.offset).toInt(), (gap.end - gap.start).toInt())
                added += gap.end - gap.start
            }
            covered.add(f.offset, end)
            received += added
        } catch (e: java.io.IOException) {
            sendCancel(activeId); finish(Result.failure(e)); return
        }
        lastActivity = clock()
        giveUpAt = giveUpAt?.let { maxOf(it, clock() + DONE_GRACE_MS) }
        if (received >= declaredSize) { succeed(); return }
        if (flowControlled) {
            val prefix = covered.contiguousPrefix
            if (prefix - lastAckedOffset >= ACK_STEP) {
                lastAckedOffset = prefix
                try { connection.send("download:ack", mapOf("downloadId" to activeId, "offset" to prefix)) } catch (_: HostError) {}
            }
        }
        if (received - lastReported >= maxOf(declaredSize / 100, 65_536)) {
            lastReported = received
            onProgress?.invoke(received, declaredSize)
        }
    }

    private fun onDone(items: List<Any?>) {
        if (finished) return
        val got = JsonMaps.exactLong(JsonMaps.mapOf(items.firstOrNull())?.get("downloadId"))?.takeIf { it in 0..FileDownloadSession.U32_MAX } ?: return
        val active = id
        if (active == null) { if (earlyDone.size < FileDownloadSession.EARLY_ID_LIMIT) earlyDone += got; return }
        if (got == active) {
            // Only a scaled-image answer streams fewer bytes than the original's stat.size, so only there are the contiguous bytes at "done" the file.
            // A raw file that is short (or has a gap) is not complete: it waits out the grace period for the missing bytes, then fails as incomplete.
            if (scaledImage && received > 0 && covered.contiguousPrefix == received && received <= declaredSize) succeed() else hostSaidDone()
        }
    }

    private fun onError(items: List<Any?>) {
        if (finished) return
        val dict = JsonMaps.mapOf(items.firstOrNull()) ?: return
        val got = JsonMaps.exactLong(dict["downloadId"])?.takeIf { it in 0..FileDownloadSession.U32_MAX } ?: return
        val text = dict["error"] as? String ?: ""
        val active = id
        if (active == null) { if (earlyErrors.size < FileDownloadSession.EARLY_ID_LIMIT) earlyErrors[got] = text; return }
        if (got == active) finish(Result.failure(RemoteFiles.error(text)))
    }

    private fun hostSaidDone() {
        hostDone = true
        if (giveUpAt == null) giveUpAt = clock() + DONE_GRACE_MS
    }

    private fun startWatchdog() {
        val tick = maxOf(minOf(stallTimeoutMillis / 4, 500), 50)
        fun schedule() {
            cancelTimer = connection.postLater(tick) {
                if (finished) return@postLater
                val now = clock()
                val end = giveUpAt
                if (end != null && now >= end) { abandon(RemoteFiles.FileError.Incomplete); return@postLater }
                if (now - lastActivity > stallTimeoutMillis) { abandon(RemoteFiles.FileError.Stalled); return@postLater }
                schedule()
            }
        }
        schedule()
    }

    private fun abandon(error: Throwable) { id?.let { sendCancel(it) }; finish(Result.failure(error)) }

    private fun cancel() {
        cancelled = true
        if (finished) return
        id?.let { sendCancel(it) }
        finish(Result.failure(CancellationException()))
    }

    private fun sendCancel(id: Long) {
        connection.noteAbandoned(id)
        try { connection.send("download:cancel", mapOf("downloadId" to id)) } catch (_: HostError) {}
    }

    private fun succeed() {
        val active = id
        if (active != null && !hostDone) sendCancel(active)
        try { file?.fd?.sync(); file?.close() } catch (_: java.io.IOException) {}
        file = null
        finish(Result.success(destination))
    }

    private fun finish(outcome: Result<File>) {
        if (finished) return
        finished = true
        subscriptions.forEach { it.cancel() }
        subscriptions = emptyList()
        cancelTimer?.invoke(); cancelTimer = null
        earlyFrames.clear()
        try { file?.close() } catch (_: java.io.IOException) {}
        file = null
        if (outcome.isFailure) destination.delete()
        outcome.fold({ result.complete(it) }, { result.completeExceptionally(it) })
    }

    private companion object {
        const val ACK_STEP = 128 * 1024
        const val DONE_GRACE_MS = 2_000L
    }
}

/**
 * Fetches a regular file with `download:start` and returns its bytes. Works for any size up to [RemoteFiles.DOWNLOAD_LIMIT]; the
 * listing's `size` is the only thing known beforehand, the host's own answer (and the phone's limit) decides.
 *
 * Cancelling the calling coroutine stops the transfer and tells the computer to stop sending. A folder is refused
 * ([RemoteFiles.FileError.NotAFile]): the host would zip it, and nothing here wants that. [onProgress] is called on the wire
 * thread, at most about once per percent.
 */
suspend fun RemoteFiles.download(path: String, stallTimeoutMillis: Long = 20_000, onProgress: ((received: Long, total: Long) -> Unit)? = null): RemoteFiles.Download =
    download(path, RemoteFiles.DOWNLOAD_LIMIT, stallTimeoutMillis, onProgress)

/** Same with an explicit limit, for tests (the public one cannot be asked to hold more than the hard cap). */
internal suspend fun RemoteFiles.download(path: String, limit: Long, stallTimeoutMillis: Long, onProgress: ((Long, Long) -> Unit)?, clock: () -> Long = System::currentTimeMillis): RemoteFiles.Download {
    val conn = connection() ?: throw RemoteFiles.FileError.NotConnected
    return FileDownloadSession(conn, path, minOf(limit, RemoteFiles.DOWNLOAD_LIMIT), stallTimeoutMillis, onProgress, clock).run()
}

/**
 * Streams any regular file (video, audio, PDF, archive, large log, or an image up to 500 MiB) straight to [destination]
 * without holding it in memory.
 */
suspend fun RemoteFiles.downloadToFile(
    path: String, destination: File, maxBytes: Long = RemoteFiles.MEDIA_STREAM_LIMIT, stallTimeoutMillis: Long = 30_000,
    onProgress: ((received: Long, total: Long) -> Unit)? = null,
    clock: () -> Long = System::currentTimeMillis,
): File {
    val conn = connection() ?: throw RemoteFiles.FileError.NotConnected
    return DiskFileStreamSession(conn, path, destination, maxOf(1, minOf(maxBytes, RemoteFiles.MEDIA_STREAM_LIMIT)), stallTimeoutMillis, onProgress, clock).run()
}
