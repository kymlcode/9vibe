package cc.ninevibe.transport

import cc.ninevibe.protocol.B64
import org.json.JSONArray
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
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
        /** The providers that really took a turn in this session, in order. */
        val agentsUsed: List<String> = emptyList(), val shellLabel: String? = null,
        /** Where the folder of the session stands in git (`getSessions` rows' `git`), when the host says. */
        val git: GitCheckout? = null,
    ) {
        /** The branch of a session that has a folder of its own (a working copy of another folder), as a row shows it. */
        val ownBranch: String? get() = if (git?.worktree == null) null else git.shortBranch
        /** The working folder made for this session's task, when it is one of ours. */
        val taskFolder: GitWorktree? get() = git?.worktree?.takeIf { it.isTask }
    }
    /** A workspace folder of the computer: a named group of terminals, usually tied to a project folder. */
    data class HostWorkspace(val id: String, val name: String, val path: String?, val createdAt: Double? = null)
    data class JoinInfo(val name: String, val cwd: String?, val total: Int, val replaySize: Int)

    /** A past or external agent conversation on the computer (`getAgentSessions`, `searchAgentSessions`). */
    data class AgentHistoryItem(
        val agent: String, val sessionId: String, val title: String, val cwd: String? = null, val updatedAt: Double? = null,
        val resume: String? = null, val isLive: Boolean = false, val openSessionId: String? = null,
    ) {
        val id: String get() = "$agent:$sessionId"
    }

    data class AgentSearchResult(val sessions: List<AgentHistoryItem>, val truncated: Boolean = false)

    /** Live agent activity of a terminal (`statusState`, `statusChange`, `statusCleared`). */
    data class AgentStatus(
        val state: State, val tool: String? = null, val conversationId: String? = null, val message: String? = null, val since: Double? = null,
    ) {
        enum class State(val raw: String) {
            Idle("idle"), Working("working"), Blocked("blocked"), Done("done"), Sleep("sleep");
            companion object { fun of(raw: String): State? = values().firstOrNull { it.raw == raw } }
        }
    }

    data class TranscriptItem(
        val id: Int, val role: Role, val title: String? = null, val text: String, val detail: String? = null,
        /** Epoch milliseconds when the item was made (null from a host that does not say). */
        val timestamp: Double? = null,
        /** For tool items: "running", "done" or "error". */
        val status: String? = null,
        /** The raw JSON input of a structured tool (TodoWrite, update_plan, ExitPlanMode). */
        val rawInput: String? = null,
    ) {
        enum class Role(val raw: String) {
            User("user"), Assistant("assistant"), Thinking("thinking"), Tool("tool"), Terminal("terminal");
            companion object { fun of(raw: String): Role? = values().firstOrNull { it.raw == raw } }
        }
    }

    data class SessionTranscript(
        val source: Source, val agent: String?, val agentsUsed: List<String> = emptyList(), val title: String, val totalCount: Int,
        val startIndex: Int = 0, val hasExplicitStartIndex: Boolean = false, val truncated: Boolean, val items: List<TranscriptItem>,
        val model: String? = null, val effort: String? = null,
    ) {
        enum class Source { Transcript, Pty }
    }

    /** The terminal is about to be redrawn from the replay: clear it. */
    var onReset: (() -> Unit)? = null
    /** Bytes for the terminal, in order. */
    var onData: ((ByteArray) -> Unit)? = null
    /** Replayed scrollback; when unset it goes to [onData]. What the terminal answers to it must not be sent. */
    var onReplayData: ((ByteArray) -> Unit)? = null

    /**
     * Called after [requestOlderHistory] spliced older scrollback in front of what the terminal shows: the whole mirrored
     * buffer, to be reset and replayed (what the terminal answers to it must not be sent).
     */
    var onHistoryReplay: ((ByteArray) -> Unit)? = null

    /** Total scrollback bytes the host's PTY daemon holds for this session. */
    @Volatile var historyTotalBytes = 0; private set
    /** Scrollback bytes this client mirrors now (tail replay, live output and fetched older prefixes). */
    @Volatile var historyHaveBytes = 0; private set
    /** True while a [requestOlderHistory] is in flight. */
    @Volatile var isFetchingHistory = false; private set
    /** True when the host still holds older scrollback than the terminal shows. */
    val hasMoreHistory: Boolean get() = historyTotalBytes > historyHaveBytes + 64

    private val sequencer = OutputSequencer()
    private var subscription: HostConnection.Subscription? = null
    private var joinGeneration = 0
    private var joinInFlight = false
    private var joined = false
    private var acceptingReplay = false
    private var replayBytesReceived = 0
    private var replayExpectedBytes: Int? = null
    private var bufferedReplay = java.io.ByteArrayOutputStream()
    private var bufferedReplayHistory = java.io.ByteArrayOutputStream()
    private var bufferedReplaySeq: Int? = null
    private val queuedLive = mutableListOf<OutputChunk>()
    private var expectedLiveSeq: Int? = null
    private var cancelReplayWindow: (() -> Unit)? = null
    private var rejoining = false
    private var lastSize = 80 to 24
    /** The raw bytes of the terminal (bounded), so an older prefix can be spliced in front. */
    private var historyMirror = HistoryMirror(MAX_HISTORY_MIRROR_BYTES)
    private var historyHaveAtEmit = 0
    private var historyPrefixParts: Pair<Int, MutableMap<Int, ByteArray>>? = null
    private var pendingHistoryPrefix: ByteArray? = null
    private var historyPrefixWaiter: CompletableDeferred<ByteArray?>? = null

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
                    agentsUsed = JsonMaps.strings(r.opt("agentsUsed")) ?: emptyList(),
                    shellLabel = r.opt("shellLabel") as? String,
                    git = checkoutFrom(r.opt("git")),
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

        suspend fun renameSession(connection: HostConnection, id: String, name: String, skipConversationSync: Boolean = false) {
            val payload = linkedMapOf<String, Any>("sessionId" to id, "name" to name)
            if (skipConversationSync) payload["skipConversationSync"] = true
            expectSuccess("renameSession", connection.request("renameSession", payload))
        }

        /** Moves a terminal into a folder, or out of every folder when `workspaceId` is null. */
        suspend fun moveSession(connection: HostConnection, sessionId: String, workspaceId: String?) {
            val payload = JSONObject().put("sessionId", sessionId).put("workspaceId", workspaceId ?: JSONObject.NULL)
            expectSuccess("moveSession", connection.request("moveSession", payload))
        }

        private fun expectSuccess(event: String, reply: Any?) {
            if ((reply as? JSONObject)?.optBoolean("success") != true) throw HostError.BadReply("$event: $reply")
        }

        suspend fun create(
            connection: HostConnection, name: String, cwd: String? = null, workspaceId: String? = null, agent: String? = null,
            /** An agent conversation this terminal takes over, so it leaves the history list on every device. */
            claim: Pair<String, String>? = null,
        ): TerminalSession {
            val payload = linkedMapOf<String, Any>("name" to name)
            cwd?.let { payload["cwd"] = it }
            workspaceId?.let { payload["workspaceId"] = it }
            agent?.let { payload["agent"] = it }
            claim?.let { payload["claim"] = mapOf("agent" to it.first, "conversationId" to it.second) }
            val reply = connection.request("createSession", payload) as? JSONObject
            val id = reply?.takeIf { it.optBoolean("success") }?.opt("sessionId") as? String
                ?: throw HostError.BadReply("createSession: $reply")
            return TerminalSession(id, connection)
        }

        /** Past and external agent conversations in a folder (`getAgentSessions`). */
        suspend fun listAgentSessions(connection: HostConnection, cwd: String?, limit: Int = 30, fresh: Boolean = false): List<AgentHistoryItem> {
            val payload = linkedMapOf<String, Any>("limit" to limit)
            if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
            if (fresh) payload["fresh"] = true
            val reply = JsonMaps.mapOf(connection.request("getAgentSessions", payload))
            val rows = JsonMaps.rows(reply?.get("sessions")) ?: throw HostError.BadReply("getAgentSessions: $reply")
            return rows.mapNotNull(::parseAgentHistoryItem)
        }

        /** Searches the conversations of every folder on the computer (`searchAgentSessions`). */
        suspend fun searchAgentSessions(connection: HostConnection, query: String, timeoutMillis: Long = 12_000): AgentSearchResult {
            val trimmed = query.trim()
            if (trimmed.isEmpty()) return AgentSearchResult(emptyList(), false)
            val reply = JsonMaps.mapOf(connection.request("searchAgentSessions", mapOf("query" to trimmed), timeoutMillis))
            val rows = JsonMaps.rows(reply?.get("sessions")) ?: throw HostError.BadReply("searchAgentSessions: $reply")
            return AgentSearchResult(rows.mapNotNull(::parseAgentHistoryItem), reply?.get("truncated") == true)
        }

        private fun parseAgentHistoryItem(row: Map<String, Any?>): AgentHistoryItem? {
            val agent = row["agent"] as? String ?: return null
            val sid = row["sessionId"] as? String ?: return null
            val title = (row["title"] as? String)?.trim()
            val openSid = (row["openSessionId"] as? String)?.takeIf { it.isNotEmpty() }
            return AgentHistoryItem(
                agent, sid, title?.takeIf { it.isNotEmpty() } ?: sid, row["cwd"] as? String, (row["updatedAt"] as? Number)?.toDouble(),
                row["resume"] as? String, isLive = row["live"] == true || row["isLive"] == true || openSid != null, openSessionId = openSid,
            )
        }

        /** Asks the host for the whole map of agent statuses; the answer is a `statusState` event. */
        fun requestStatusState(connection: HostConnection) = connection.send("getStatusState")

        /** Marks a finished agent as seen on the host (it becomes idle there; working and blocked stay). */
        fun clearStatus(connection: HostConnection, sessionId: String) {
            if (sessionId.isNotEmpty()) connection.send("clearStatus", sessionId)
        }

        /** The `statusState` map: `{ sessionId: { state, tool, conversationId, message, since } }`. */
        fun parseStatusState(items: List<Any?>): Map<String, AgentStatus> {
            val map = JsonMaps.mapOf(items.firstOrNull()) ?: return emptyMap()
            val out = LinkedHashMap<String, AgentStatus>()
            for ((sid, raw) in map) {
                if (sid.isEmpty()) continue
                out[sid] = parseAgentStatusEntry(JsonMaps.mapOf(raw) ?: continue)
            }
            return out
        }

        /** One `statusChange`: `{ sessionId, state, tool?, conversationId?, message?, since? }`. */
        fun parseStatusChange(items: List<Any?>): Pair<String, AgentStatus>? {
            val dict = JsonMaps.mapOf(items.firstOrNull()) ?: return null
            val sid = (dict["sessionId"] as? String)?.takeIf { it.isNotEmpty() } ?: return null
            return sid to parseAgentStatusEntry(dict)
        }

        private fun parseAgentStatusEntry(dict: Map<String, Any?>): AgentStatus = AgentStatus(
            state = AgentStatus.State.of((dict["state"] as? String)?.lowercase() ?: "idle") ?: AgentStatus.State.Idle,
            tool = (dict["tool"] as? String)?.takeIf { it.isNotEmpty() },
            conversationId = (dict["conversationId"] as? String)?.takeIf { it.isNotEmpty() },
            message = (dict["message"] as? String)?.takeIf { it.isNotEmpty() },
            since = (dict["since"] as? Number)?.toDouble(),
        )

        suspend fun claimAgentSession(connection: HostConnection, sessionId: String, agent: String, conversationId: String) {
            connection.request("claimAgentSession", mapOf("sessionId" to sessionId, "agent" to agent, "conversationId" to conversationId))
        }

        /** Switches a terminal between the structured chat (`ui`) and the agent's own screen (`terminal`) on the host. */
        suspend fun setSessionMode(connection: HostConnection, sessionId: String, mode: String, timeoutMillis: Long = 12_000) {
            val reply = JsonMaps.mapOf(connection.request("setSessionMode", mapOf("sessionId" to sessionId, "mode" to mode), timeoutMillis))
            if (reply?.get("success") != true) throw HostError.BadReply((reply?.get("error") as? String) ?: "setSessionMode failed")
        }

        /** Switches the host's Artifact MCP integration on or off; returns the state the host reports. */
        suspend fun setArtifactEnabled(connection: HostConnection, enabled: Boolean): Boolean {
            val reply = JsonMaps.mapOf(connection.request("setArtifactEnabled", mapOf("enabled" to enabled)))
            if (reply?.get("success") != true) throw HostError.BadReply("setArtifactEnabled: $reply")
            return reply["enabled"] as? Boolean ?: enabled
        }

        /** Asks for a graceful restart of the host agent (the PTY daemon, and so every terminal, keeps running). */
        fun requestHostRestart(connection: HostConnection) = connection.send("requestRestart")

        /** Largest picture or file the host takes with `clipboard-attach`. */
        const val MAX_ATTACHMENT_BYTES = 10 * 1024 * 1024

        /** An existing session (from [list]). */
        fun attach(id: String, connection: HostConnection) = TerminalSession(id, connection)

        /** `enc:"bin"` arrives as bytes, `enc:"b64"` as a base64 string (shared/protocol.md section 2). */
        internal fun bytesOf(o: JSONObject): ByteArray? = when (val d = o.opt("data")) {
            is ByteArray -> d
            is String -> B64.decode(d).takeIf { it.isNotEmpty() || d.isEmpty() } ?: d.toByteArray()
            else -> null
        }

        private fun intOf(o: JSONObject, key: String): Int? = (o.opt(key) as? Number)?.toInt()

        private const val MAX_HISTORY_MIRROR_BYTES = 16 * 1024 * 1024

        /**
         * Trims the tail of an older prefix that live output already delivered while the request was out, on a clean
         * escape boundary (the same rule as the iPhone and the web client).
         */
        fun dedupeHistoryPrefix(prefix: ByteArray, liveDelta: Int): ByteArray {
            if (liveDelta <= 0) return prefix
            if (liveDelta >= prefix.size) return ByteArray(0)
            var keep = prefix.size - liveDelta
            val scanStart = maxOf(0, keep - 64)
            var idx = keep - 1
            while (idx >= scanStart) {
                val b = prefix[idx].toInt() and 0xFF
                if (b == 0x1B) {
                    val tail = prefix.copyOfRange(idx, keep)
                    if (tail.size <= 2 || !looksCompleteEscape(tail)) keep = idx
                    break
                }
                if (b == 0x0A) break
                idx -= 1
            }
            return if (keep > 0) prefix.copyOfRange(0, keep) else ByteArray(0)
        }

        private fun looksCompleteEscape(slice: ByteArray): Boolean {
            if (slice.size < 2) return false
            val second = slice[1].toInt() and 0xFF
            val last = slice.last().toInt() and 0xFF
            if (second == 0x5B) return last in 0x40..0x7E            // CSI: ESC [ ... (@..~)
            if (second == 0x5D) {                                    // OSC: ends with BEL or ST
                if (last == 0x07) return true
                return slice.size >= 4 && (slice[slice.size - 2].toInt() and 0xFF) == 0x1B && last == 0x5C
            }
            return true
        }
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
            bufferedReplayHistory = java.io.ByteArrayOutputStream()
            queuedLive.clear()
            resetHistoryState()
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
            historyTotalBytes = total
            if (replaySize > 0) historyHaveBytes = maxOf(historyHaveBytes, replaySize)
            joinInFlight = false
            onReset?.invoke()
            val replay = bufferedReplay.toByteArray()
            val historyOnly = bufferedReplayHistory.toByteArray()
            bufferedReplay = java.io.ByteArrayOutputStream(); bufferedReplayHistory = java.io.ByteArrayOutputStream()
            if (replay.isNotEmpty()) {
                apply(sequencer.accept(OutputChunk(bufferedReplaySeq, replay, replay = true)), recordReplayInMirror = false)
                // The mode-restore bytes are not scrollback: only the rest goes into the mirror.
                appendToHistoryMirror(historyOnly, countTowardHave = false)
            }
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

    /**
     * The conversation transcript of this terminal (the agent's own store when there is one, else the daemon's log).
     * `beforeIndex` pages backwards to the first turn.
     */
    suspend fun fetchTranscript(maxItems: Int = 600, beforeIndex: Int? = null, timeoutMillis: Long = 12_000): SessionTranscript {
        val payload = linkedMapOf<String, Any>("sessionId" to id, "maxItems" to maxItems)
        if (beforeIndex != null && beforeIndex >= 0) payload["beforeIndex"] = beforeIndex
        val dict = JsonMaps.mapOf(connection.request("getSessionTranscript", payload, timeoutMillis))
        if (dict?.get("success") != true) throw HostError.BadReply((dict?.get("error") as? String) ?: "getSessionTranscript failed")
        val source = if (dict["source"] == "transcript") SessionTranscript.Source.Transcript else SessionTranscript.Source.Pty
        val totalCount = JsonMaps.int(dict["totalCount"]) ?: 0
        val rawItems = JsonMaps.rows(dict["items"]) ?: emptyList()
        val explicitStart = JsonMaps.int(dict["startIndex"])
        val startIndex = explicitStart ?: maxOf(0, totalCount - rawItems.size)
        val items = rawItems.withIndex().mapNotNull { (idx, row) ->
            val role = TranscriptItem.Role.of(row["role"] as? String ?: "terminal") ?: TranscriptItem.Role.Terminal
            val text = row["text"] as? String ?: ""
            val title = (row["title"] as? String)?.takeIf { it.isNotEmpty() }
            val detail = (row["detail"] as? String)?.takeIf { it.isNotEmpty() }
            val rawInput = (row["rawInput"] as? String)?.takeIf { it.isNotEmpty() }
            if (text.isEmpty() && title == null && detail == null && rawInput == null) return@mapNotNull null
            TranscriptItem(
                startIndex + idx, role, title, text, detail, (row["timestamp"] as? Number)?.toDouble(),
                (row["status"] as? String)?.takeIf { it.isNotEmpty() }, rawInput,
            )
        }
        return SessionTranscript(
            source = source, agent = (dict["agent"] as? String)?.takeIf { it.isNotEmpty() },
            agentsUsed = JsonMaps.strings(dict["agentsUsed"]) ?: emptyList(), title = (dict["title"] as? String) ?: id,
            totalCount = totalCount, startIndex = startIndex, hasExplicitStartIndex = explicitStart != null,
            truncated = dict["truncated"] == true, items = items,
            model = (dict["model"] as? String)?.takeIf { it.isNotEmpty() }, effort = (dict["effort"] as? String)?.takeIf { it.isNotEmpty() },
        )
    }

    /**
     * Uploads a picture or file into the terminal (`clipboard-attach`): a picture goes on the computer's clipboard and the agent
     * is told to paste it, another file is saved on the computer and its path typed.
     */
    suspend fun attachFile(filename: String, mimeType: String, data: ByteArray, timeoutMillis: Long = 20_000) {
        if (data.isEmpty()) throw AttachmentError.EmptyData
        if (data.size > MAX_ATTACHMENT_BYTES) throw AttachmentError.TooLarge(MAX_ATTACHMENT_BYTES)
        val payload = mapOf(
            "sessionId" to id, "filename" to filename.trim().ifEmpty { "attachment.bin" },
            "type" to mimeType.ifEmpty { "application/octet-stream" }, "content" to B64.encode(data),
        )
        val reply = JsonMaps.mapOf(connection.request("clipboard-attach", payload, timeoutMillis))
        if (reply?.get("success") != true) throw AttachmentError.HostRefused((reply?.get("error") as? String) ?: "Attachment failed")
    }

    sealed class AttachmentError(message: String) : Exception(message) {
        object EmptyData : AttachmentError("The selected file is empty.")
        class TooLarge(val maxBytes: Int) : AttachmentError("Attachment exceeds the ${maxBytes / (1024 * 1024)} MB limit.")
        class HostRefused(message: String) : AttachmentError(message)
    }

    /**
     * Restarts the running agent and resumes its conversation at the terminal's current width (`session-resume`): a text screen
     * drawn for a wide window is wrapped wrongly after the window got narrow.
     */
    fun resumeTUI() = connection.send("session-resume", mapOf("sessionId" to id))

    /** Asks the host to check that an idle resumed agent session did not fall behind its transcript on disk. */
    suspend fun syncSessionHistory(force: Boolean = false, timeoutMillis: Long = 5_000): Boolean =
        (JsonMaps.mapOf(connection.request("syncSessionHistory", mapOf("sessionId" to id, "force" to force), timeoutMillis)))?.get("reloaded") == true

    /** Stops listening; the PTY keeps running on the host. */
    fun detach() = connection.post {
        joinGeneration++
        cancelReplayWindow?.invoke(); cancelReplayWindow = null
        subscription?.cancel(); subscription = null
        joined = false; joinInFlight = false; acceptingReplay = false; expectedLiveSeq = null
        queuedLive.clear()
        resetHistoryState()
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
        if (o.optBoolean("isHistoryPrefix")) { handleHistoryPrefixPacket(o, data); return }
        val isReplay = o.optBoolean("replay")
        val isModeRestore = o.optBoolean("modeRestore")
        val seq = intOf(o, "seq")
        val chunk = OutputChunk(seq, data, isReplay, o.optBoolean("gap"), intOf(o, "fromSeq"))
        if (joinInFlight) {
            if (isReplay) {
                if (!acceptingReplay) return
                bufferedReplay.write(data)
                if (!isModeRestore) { replayBytesReceived += data.size; bufferedReplayHistory.write(data) }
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

    private fun apply(actions: List<OutputSequencer.Action>, recordReplayInMirror: Boolean = true) {
        for (a in actions) when (a) {
            is OutputSequencer.Action.Deliver -> { appendToHistoryMirror(a.data, countTowardHave = true); onData?.invoke(a.data) }
            is OutputSequencer.Action.DeliverReplay -> {
                if (recordReplayInMirror) appendToHistoryMirror(a.data, countTowardHave = false)
                (onReplayData ?: onData)?.invoke(a.data)
            }
            is OutputSequencer.Action.RequestGap -> requestGapOrRejoin(a.from, a.to)
            OutputSequencer.Action.NeedRejoin -> triggerRejoin()
        }
    }

    private fun resetHistoryState() {
        historyMirror = HistoryMirror(MAX_HISTORY_MIRROR_BYTES)
        historyTotalBytes = 0; historyHaveBytes = 0; isFetchingHistory = false; historyHaveAtEmit = 0
        historyPrefixParts = null; pendingHistoryPrefix = null
        historyPrefixWaiter?.complete(null); historyPrefixWaiter = null
    }

    private fun appendToHistoryMirror(data: ByteArray, countTowardHave: Boolean) {
        if (data.isEmpty()) return
        historyMirror.append(data)
        if (countTowardHave) {
            historyHaveBytes += data.size
            if (historyTotalBytes > 0) historyTotalBytes += data.size
        }
    }

    private fun handleHistoryPrefixPacket(o: JSONObject, data: ByteArray) {
        if (!isFetchingHistory) return          // not asked for: ignore
        val parts = intOf(o, "parts") ?: 1
        val part = intOf(o, "part") ?: 0
        if (parts > 1) {
            var acc = historyPrefixParts
            if (acc == null || acc.first != parts) { acc = parts to mutableMapOf(); historyPrefixParts = acc }
            acc.second[part] = data
            if (acc.second.size < parts) return
            historyPrefixParts = null
            val whole = java.io.ByteArrayOutputStream()
            for (i in 0 until parts) acc.second[i]?.let { whole.write(it) }
            completeHistoryPrefix(whole.toByteArray())
        } else completeHistoryPrefix(data)
    }

    private fun completeHistoryPrefix(data: ByteArray) {
        pendingHistoryPrefix = data
        historyPrefixWaiter?.complete(data); historyPrefixWaiter = null
    }

    /**
     * Fetches older scrollback from the host, drops what live output already delivered meanwhile, puts it in front of
     * the mirror and hands the whole buffer to [onHistoryReplay] once. With [loadAll] (the default) one call pulls every
     * remaining chunk (at most 64). False when there was nothing to load.
     */
    suspend fun requestOlderHistory(loadAll: Boolean = true, timeoutMillis: Long = 15_000): Boolean {
        val gen = connection.onWireThread {
            if (!joined || isFetchingHistory || !hasMoreHistory) -1 else { isFetchingHistory = true; joinGeneration }
        }
        if (gen < 0) return false
        val collected = mutableListOf<ByteArray>()
        try {
            for (round in 0 until (if (loadAll) 64 else 1)) {
                val have = connection.onWireThread {
                    if (gen != joinGeneration || !hasMoreHistory) -1 else {
                        historyHaveAtEmit = historyHaveBytes
                        pendingHistoryPrefix = null; historyPrefixParts = null
                        historyPrefixWaiter?.complete(null); historyPrefixWaiter = null
                        historyHaveAtEmit
                    }
                }
                if (have < 0) break
                val reply = try {
                    connection.request("requestHistory", mapOf("sessionId" to id, "have" to have), timeoutMillis)
                } catch (e: HostError) {
                    if (collected.isEmpty()) throw e
                    break
                }
                val dict = reply as? JSONObject
                if (dict == null || !dict.optBoolean("success")) break
                val total = intOf(dict, "total")
                val prefixLen = intOf(dict, "prefixLen") ?: 0
                val remaining = intOf(dict, "remaining") ?: 0
                val waiter = connection.onWireThread {
                    if (gen != joinGeneration) return@onWireThread null
                    if (total != null) historyTotalBytes = maxOf(historyTotalBytes, total)
                    if (prefixLen <= 0) { historyHaveBytes = historyTotalBytes; return@onWireThread null }
                    pendingHistoryPrefix?.let { return@onWireThread CompletableDeferred(it) }
                    CompletableDeferred<ByteArray?>().also { historyPrefixWaiter = it }
                }
                val raw = waiter?.let { withTimeoutOrNull(minOf(timeoutMillis, 5_000L)) { it.await() } }
                val deduped = connection.onWireThread {
                    if (gen != joinGeneration) return@onWireThread null
                    if (raw == null || raw.isEmpty()) {
                        if (prefixLen > 0 && remaining <= 0) historyHaveBytes = historyTotalBytes
                        return@onWireThread null
                    }
                    val liveDelta = maxOf(0, historyHaveBytes - historyHaveAtEmit)
                    val d = dedupeHistoryPrefix(raw, liveDelta)
                    // The host covered raw.size - liveDelta bytes beyond what this client already held (live output is counted in
                    // historyHaveBytes); the trimmed escape tail is covered too, so the next chunk must not fetch it again.
                    val covered = maxOf(raw.size - liveDelta, 1)
                    historyHaveBytes = if (remaining <= 0) historyTotalBytes else minOf(historyTotalBytes, historyHaveBytes + covered)
                    d
                }
                if (deduped != null && deduped.isNotEmpty()) collected += deduped
                if (deduped == null || deduped.isEmpty() || remaining <= 0 || !hasMoreHistory) break
            }
        } catch (e: Throwable) {
            connection.post { if (gen == joinGeneration) { isFetchingHistory = false; historyPrefixWaiter = null } }
            throw e
        }
        return finishHistory(collected, gen)
    }

    private suspend fun finishHistory(collected: List<ByteArray>, gen: Int): Boolean = connection.onWireThread {
        if (gen != joinGeneration) return@onWireThread false      // a join reset everything meanwhile
        isFetchingHistory = false; historyHaveAtEmit = 0
        historyPrefixParts = null; pendingHistoryPrefix = null
        historyPrefixWaiter?.complete(null); historyPrefixWaiter = null
        if (collected.isEmpty()) return@onWireThread false
        val combined = java.io.ByteArrayOutputStream()
        for (chunk in collected.asReversed()) combined.write(chunk)
        combined.write(historyMirror.toByteArray())
        var bytes = combined.toByteArray()
        if (bytes.size > MAX_HISTORY_MIRROR_BYTES) bytes = bytes.copyOfRange(bytes.size - MAX_HISTORY_MIRROR_BYTES, bytes.size)
        historyMirror = HistoryMirror(MAX_HISTORY_MIRROR_BYTES).also { it.append(bytes) }
        onHistoryReplay?.invoke(bytes)
        true
    }
}

/**
 * The terminal's raw bytes, bounded. It trims in large steps (only past 1.5 times [cap], back down to [cap], in place),
 * so a long session pays one copy of [cap] bytes per half-cap of output instead of one per chunk.
 */
internal class HistoryMirror(private val cap: Int) {
    private var buf = ByteArray(minOf(cap, 64 * 1024))
    var size = 0; private set
    /** How many times the mirror was trimmed (for tests). */
    var trims = 0; private set

    fun append(data: ByteArray) {
        if (data.isEmpty()) return
        if (size + data.size > buf.size) buf = buf.copyOf(maxOf(size + data.size, minOf(buf.size * 2, cap + cap / 2 + data.size)))
        System.arraycopy(data, 0, buf, size, data.size)
        size += data.size
        if (size > cap + cap / 2) {
            System.arraycopy(buf, size - cap, buf, 0, cap)
            size = cap
            trims++
        }
    }

    fun toByteArray(): ByteArray = buf.copyOf(size)
}
