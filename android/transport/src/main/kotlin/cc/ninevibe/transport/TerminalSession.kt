package cc.ninevibe.transport

import cc.ninevibe.protocol.B64
import org.json.JSONArray
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * One terminal on the host (shared/protocol.md section 9): created or attached, joined (the host replays the scrollback,
 * then live output), typed into, resized. The PTY keeps running on the host when the connection goes.
 *
 * State lives on the connection's wire thread; [onReset] and [onData] are called there.
 */
class TerminalSession private constructor(val id: String, private val connection: HostConnection) {
    data class Summary(
        val id: String, val name: String, val cwd: String?, val agent: String?, val companionOf: String?,
        /** The workspace folder it belongs to (the host's `workspaceId`, or the older `groupId`). */
        val workspaceId: String? = null, val workspacePath: String? = null, val createdAt: Double? = null,
    )
    /** A workspace folder of the computer: a named group of terminals, usually tied to a project folder. */
    data class HostWorkspace(val id: String, val name: String, val path: String?, val createdAt: Double? = null)
    data class JoinInfo(val name: String, val cwd: String?, val total: Int, val replaySize: Int)

    /** The terminal is about to be redrawn from the replay: clear it. */
    var onReset: (() -> Unit)? = null
    /** Bytes for the terminal, in order. */
    var onData: ((ByteArray) -> Unit)? = null
    /** Replayed scrollback; when unset it goes to [onData]. What the terminal answers to it must not be sent. */
    var onReplayData: ((ByteArray) -> Unit)? = null

    private val sequencer = OutputSequencer()
    private var subscription: HostConnection.Subscription? = null
    private var joinGeneration = 0
    private var joinInFlight = false
    private var joined = false
    private var acceptingReplay = false
    private var replayBytesReceived = 0
    private var replayExpectedBytes: Int? = null
    private var bufferedReplay = java.io.ByteArrayOutputStream()
    private var bufferedReplaySeq: Int? = null
    private val queuedLive = mutableListOf<OutputChunk>()
    private var expectedLiveSeq: Int? = null
    private var cancelReplayWindow: (() -> Unit)? = null
    private var rejoining = false
    private var lastSize = 80 to 24

    companion object {
        suspend fun list(connection: HostConnection): List<Summary> {
            val reply = connection.request("getSessions")
            val rows = reply as? JSONArray ?: throw HostError.BadReply("getSessions: $reply")
            return (0 until rows.length()).mapNotNull { i ->
                val r = rows.optJSONObject(i) ?: return@mapNotNull null
                val id = r.opt("id") as? String ?: return@mapNotNull null
                val agent = (r.opt("agent") as? String) ?: r.optJSONObject("agent")?.opt("id") as? String
                Summary(
                    id, r.opt("name") as? String ?: id, r.opt("cwd") as? String, agent,
                    (r.opt("companionOf") as? String)?.ifEmpty { null },
                    workspaceId = (r.opt("workspaceId") as? String) ?: (r.opt("groupId") as? String),
                    workspacePath = r.opt("workspacePath") as? String,
                    createdAt = (r.opt("createdAt") as? Number)?.toDouble(),
                )
            }
        }

        suspend fun listWorkspaces(connection: HostConnection): List<HostWorkspace> {
            val rows = connection.request("getWorkspaces") as? JSONArray ?: throw HostError.BadReply("getWorkspaces")
            return (0 until rows.length()).mapNotNull { i ->
                val r = rows.optJSONObject(i) ?: return@mapNotNull null
                val id = r.opt("id") as? String ?: return@mapNotNull null
                HostWorkspace(id, r.opt("name") as? String ?: id, r.opt("path") as? String, (r.opt("createdAt") as? Number)?.toDouble())
            }
        }

        /** Persists a new terminal order on the host (`reorderSession`); it tells every connected client. */
        suspend fun reorder(connection: HostConnection, orderedIds: List<String>) {
            if (orderedIds.isEmpty()) return
            val reply = connection.request("reorderSession", mapOf("orderedIds" to orderedIds)) as? JSONObject
            if (reply?.optBoolean("success") != true) throw HostError.BadReply("reorderSession: $reply")
        }

        /** A new workspace folder (`createWorkspace`); a path that is already one is returned as it is. */
        suspend fun createWorkspace(connection: HostConnection, name: String, path: String? = null): HostWorkspace {
            val payload = linkedMapOf<String, Any>("name" to name)
            if (!path.isNullOrEmpty()) payload["path"] = path
            val reply = connection.request("createWorkspace", payload) as? JSONObject
            val ws = reply?.takeIf { it.optBoolean("success") }?.let { it.optJSONObject("workspace") ?: it.optJSONObject("group") }
            val id = ws?.opt("id") as? String ?: throw HostError.BadReply((reply?.opt("error") as? String) ?: "createWorkspace")
            return HostWorkspace(id, ws.opt("name") as? String ?: name, ws.opt("path") as? String, (ws.opt("createdAt") as? Number)?.toDouble())
        }

        suspend fun renameWorkspace(connection: HostConnection, id: String, name: String) =
            expectSuccess("renameWorkspace", connection.request("renameWorkspace", mapOf("workspaceId" to id, "name" to name)))

        /** Deletes the folder and ends every terminal in it (the host does that). */
        suspend fun deleteWorkspace(connection: HostConnection, id: String) =
            expectSuccess("deleteWorkspace", connection.request("deleteWorkspace", mapOf("workspaceId" to id)))

        suspend fun renameSession(connection: HostConnection, id: String, name: String) =
            expectSuccess("renameSession", connection.request("renameSession", mapOf("sessionId" to id, "name" to name)))

        /** Moves a terminal into a folder, or out of every folder when `workspaceId` is null. */
        suspend fun moveSession(connection: HostConnection, sessionId: String, workspaceId: String?) {
            val payload = JSONObject().put("sessionId", sessionId).put("workspaceId", workspaceId ?: JSONObject.NULL)
            expectSuccess("moveSession", connection.request("moveSession", payload))
        }

        private fun expectSuccess(event: String, reply: Any?) {
            if ((reply as? JSONObject)?.optBoolean("success") != true) throw HostError.BadReply("$event: $reply")
        }

        suspend fun create(connection: HostConnection, name: String, cwd: String? = null, workspaceId: String? = null): TerminalSession {
            val payload = linkedMapOf<String, Any>("name" to name)
            cwd?.let { payload["cwd"] = it }
            workspaceId?.let { payload["workspaceId"] = it }
            val reply = connection.request("createSession", payload) as? JSONObject
            val id = reply?.takeIf { it.optBoolean("success") }?.opt("sessionId") as? String
                ?: throw HostError.BadReply("createSession: $reply")
            return TerminalSession(id, connection)
        }

        /** An existing session (from [list]). */
        fun attach(id: String, connection: HostConnection) = TerminalSession(id, connection)

        /** `enc:"bin"` arrives as bytes, `enc:"b64"` as a base64 string (shared/protocol.md section 2). */
        internal fun bytesOf(o: JSONObject): ByteArray? = when (val d = o.opt("data")) {
            is ByteArray -> d
            is String -> B64.decode(d).takeIf { it.isNotEmpty() || d.isEmpty() } ?: d.toByteArray()
            else -> null
        }

        private fun intOf(o: JSONObject, key: String): Int? = (o.opt(key) as? Number)?.toInt()
    }

    /**
     * Starts receiving output. The host replays the scrollback first; [onReset] fires right before it is delivered as
     * one piece, then live output follows. Live output racing the join is held and deduplicated against the replay.
     */
    suspend fun join(cols: Int, rows: Int): JoinInfo {
        val gen = connection.onWireThread {
            lastSize = cols to rows
            joinGeneration++
            cancelReplayWindow?.invoke(); cancelReplayWindow = null
            subscription?.cancel()
            sequencer.reset()
            expectedLiveSeq = null
            joined = false; joinInFlight = true; acceptingReplay = true
            replayBytesReceived = 0; replayExpectedBytes = null
            bufferedReplay = java.io.ByteArrayOutputStream(); bufferedReplaySeq = null
            queuedLive.clear()
            // Listen before asking, or the replay that precedes the ack races past.
            subscription = connection.on("output", ::handleOutput)
            joinGeneration
        }
        val reply = try {
            connection.request("joinSession", mapOf("sessionId" to id, "cols" to cols, "rows" to rows))
        } catch (e: Exception) {
            connection.onWireThread { if (gen == joinGeneration) { joinInFlight = false; acceptingReplay = false; queuedLive.clear() } }
            throw e
        }
        val dict = reply as? JSONObject
        if (dict == null || !dict.optBoolean("success")) {
            connection.onWireThread { if (gen == joinGeneration) { joinInFlight = false; acceptingReplay = false; queuedLive.clear() } }
            throw HostError.BadReply("joinSession: $reply")
        }
        val total = intOf(dict, "total") ?: 0
        val replaySize = intOf(dict, "replaySize") ?: 0
        // Daemon mode has no seq in the ack: the live position comes from peekSeq.
        val liveSeq = intOf(dict, "seq") ?: runCatching { livePosition() }.getOrNull()
        connection.onWireThread {
            if (gen != joinGeneration) return@onWireThread
            replayExpectedBytes = replaySize
            joinInFlight = false
            onReset?.invoke()
            val replay = bufferedReplay.toByteArray()
            bufferedReplay = java.io.ByteArrayOutputStream()
            if (replay.isNotEmpty()) apply(sequencer.accept(OutputChunk(bufferedReplaySeq, replay, replay = true)))
            bufferedReplaySeq = null
            val queued = queuedLive.toList(); queuedLive.clear()
            queued.forEach { apply(sequencer.accept(it)) }
            if (replaySize > 0 && replayBytesReceived >= replaySize) acceptingReplay = false
            else cancelReplayWindow = connection.postLater(2_500) { if (joinGeneration == gen) acceptingReplay = false }
            if (liveSeq != null) {
                val current = sequencer.lastSeq
                if (current != null) { if (liveSeq > current) requestGapOrRejoin(current + 1, liveSeq) }
                else { if (replaySize > 0) expectedLiveSeq = liveSeq; sequencer.baseline(liveSeq) }
            }
            joined = true
        }
        return JoinInfo(dict.opt("name") as? String ?: id, dict.opt("cwd") as? String, total, replaySize)
    }

    fun input(text: String) = connection.send("input", mapOf("sessionId" to id, "data" to text))

    fun resize(cols: Int, rows: Int) {
        connection.post { lastSize = cols to rows }
        connection.send("resize", mapOf("sessionId" to id, "cols" to cols, "rows" to rows))
    }

    /** Where the live output stands on the host. */
    suspend fun livePosition(timeoutMillis: Long = 10_000): Int {
        val reply = connection.request("peekSeq", mapOf("sessionId" to id), timeoutMillis) as? JSONObject
        return (reply?.opt("seq") as? Number)?.toInt() ?: throw HostError.BadReply("peekSeq: $reply")
    }

    /** After the app comes back: fetch what was missed (or join again if the host restarted). Returns how many chunks. */
    suspend fun catchUp(): Int {
        val position = livePosition()
        // Read and request in one wire-thread step, so live output arriving between them cannot make the range overlap.
        var rejoinAt: Pair<Int, Int>? = null
        val missed = connection.onWireThread {
            val last = sequencer.lastSeq
            when {
                !joined -> 0
                last != null && position < last -> { rejoinAt = lastSize; maxOf(1, position) }   // the host restarted
                last != null -> { if (position > last) requestGapOrRejoin(last + 1, position); maxOf(0, position - last) }
                position > 0 -> { sequencer.baseline(0); requestGapOrRejoin(1, position); position }
                else -> 0
            }
        }
        rejoinAt?.let { (cols, rows) -> join(cols, rows) }
        return missed
    }

    /** Stops listening; the PTY keeps running on the host. */
    fun detach() = connection.post {
        joinGeneration++
        cancelReplayWindow?.invoke(); cancelReplayWindow = null
        subscription?.cancel(); subscription = null
        joined = false; joinInFlight = false; acceptingReplay = false; expectedLiveSeq = null
        queuedLive.clear()
    }

    /** Ends the session on the host. */
    suspend fun destroy() {
        detach()
        connection.request("deleteSession", id)
    }

    private fun handleOutput(items: List<Any?>) {
        val o = items.firstOrNull() as? JSONObject ?: return
        if (o.opt("sessionId") != id) return
        val data = bytesOf(o) ?: return
        if (o.optBoolean("isHistoryPrefix")) return         // only sent in answer to requestHistory, which this client does not use
        val isReplay = o.optBoolean("replay")
        val isModeRestore = o.optBoolean("modeRestore")
        val seq = intOf(o, "seq")
        val chunk = OutputChunk(seq, data, isReplay, o.optBoolean("gap"), intOf(o, "fromSeq"))
        if (joinInFlight) {
            if (isReplay) {
                if (!acceptingReplay) return
                bufferedReplay.write(data)
                if (!isModeRestore) replayBytesReceived += data.size
                seq?.let { bufferedReplaySeq = it }
            } else queuedLive += chunk
            return
        }
        if (isReplay) {
            if (!acceptingReplay) return     // a replay for another device's join
            if (!isModeRestore) {
                replayBytesReceived += data.size
                val expected = replayExpectedBytes
                if (expected != null && expected > 0 && replayBytesReceived >= expected) {
                    acceptingReplay = false; cancelReplayWindow?.invoke(); cancelReplayWindow = null
                }
            }
        } else if (acceptingReplay) {
            acceptingReplay = false; cancelReplayWindow?.invoke(); cancelReplayWindow = null
        }
        val pendingExpected = if (isReplay) expectedLiveSeq else null
        if (isReplay) expectedLiveSeq = null
        apply(sequencer.accept(chunk))
        if (isReplay && pendingExpected != null && seq != null && pendingExpected > seq) requestGapOrRejoin(seq + 1, pendingExpected)
    }

    private fun requestGapOrRejoin(from: Int, to: Int) {
        sequencer.noteGapRequested(to)
        try {
            connection.requestAsync("requestGap", mapOf("sessionId" to id, "fromSeq" to from, "toSeq" to to)) { reply ->
                if ((reply as? JSONObject)?.opt("hit") == false) triggerRejoin()
            }
        } catch (_: HostError) {}       // the link is gone: the next join starts over anyway
    }

    private fun triggerRejoin() {
        if (rejoining) return
        rejoining = true
        val (cols, rows) = lastSize
        @OptIn(DelicateCoroutinesApi::class)
        GlobalScope.launch {
            try { join(cols, rows) } catch (_: Exception) {} finally { connection.post { rejoining = false } }
        }
    }

    private fun apply(actions: List<OutputSequencer.Action>) {
        for (a in actions) when (a) {
            is OutputSequencer.Action.Deliver -> onData?.invoke(a.data)
            is OutputSequencer.Action.DeliverReplay -> (onReplayData ?: onData)?.invoke(a.data)
            is OutputSequencer.Action.RequestGap -> requestGapOrRejoin(a.from, a.to)
            OutputSequencer.Action.NeedRejoin -> triggerRejoin()
        }
    }
}
