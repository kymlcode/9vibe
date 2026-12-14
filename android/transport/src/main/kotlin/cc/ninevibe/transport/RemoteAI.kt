package cc.ninevibe.transport

import cc.ninevibe.protocol.B64
import org.json.JSONObject

/**
 * Structured AI chat session client speaking the host's `ai:*` protocol (`host/features/ai/aiSocket.js`), the port of the
 * iPhone `RemoteAI`:
 * - `ai:models` / `ai:allModels`: the live model catalog of every engine, without starting a turn.
 * - `ai:create`: attach to or start a structured AI session.
 * - `ai:options`: model, reasoning effort or permission mode, without sending a prompt.
 * - `ai:prompt`: prompts, slash commands, skills and staged attachments.
 * - `ai:stop`: interrupt the running turn.
 * - `ai:event`: streaming deltas, thinking, tool calls and results, permissions and the end of the turn.
 */
class RemoteAI(private val connection: () -> HostConnection?) {
    data class ModelOption(
        val id: String, val label: String, val short: String = "", val desc: String = "", val provider: String? = null,
        val efforts: List<String> = emptyList(), val defaultEffort: String = "", val contextWindow: Int = 0,
    ) {
        /** What a person reads: the short name, or the label when the host gave none. */
        val shortName: String get() = short.ifEmpty { label }
    }

    data class ModelsCatalog(
        val engine: String, val modelOptions: List<ModelOption>, val defaultModel: String, val defaultEffort: String,
        val sessionModel: String = "", val sessionEffort: String = "",
    )

    data class ProviderCatalog(
        val engine: String, val label: String, val short: String = "", val installed: Boolean = true, val available: Boolean = true,
        val status: String = "ready", val authStatus: String = "unknown", val authLabel: String = "",
        val unavailableReason: String? = null, val version: String? = null, val checkedAt: Double? = null,
        val defaultModel: String = "", val defaultEffort: String = "", val modelOptions: List<ModelOption> = emptyList(),
    ) {
        val id: String get() = engine
    }

    class FavoriteModel(engine: String, model: String) {
        val engine: String
        val model: String

        init {
            val normEng = normalizedEngine(engine) ?: engine.trim().lowercase()
            val cleanModel = model.split("\t").first().trim()
            this.engine = normEng
            this.model = if (normEng == "antigravity") normalizeLegacyModelSelection(normEng, cleanModel, "").first else cleanModel
        }

        val compositeKey: String get() = "${engine.lowercase()}::${model.lowercase()}"
        override fun equals(other: Any?) = other is FavoriteModel && other.engine == engine && other.model == model
        override fun hashCode() = engine.hashCode() * 31 + model.hashCode()
        override fun toString() = "FavoriteModel($engine, $model)"
    }

    data class AllModelsCatalog(
        val activeEngine: String = "", val activeModel: String = "", val activeEffort: String = "",
        val agentsUsed: List<String> = emptyList(), val favoriteModels: List<FavoriteModel> = emptyList(),
        val providers: List<ProviderCatalog> = emptyList(),
    )

    class Attachment(val filename: String, val mimeType: String, val data: ByteArray) {
        fun toWire(): Map<String, Any?> = mapOf("filename" to filename, "type" to mimeType, "content" to B64.encode(data))
    }

    data class PermissionRequest(val requestId: String, val tool: String, val summary: String)

    class WireEvent(
        val sessionId: String, val event: String, val data: Map<String, Any?>,
        val seq: Int? = null, val epoch: Int? = null, val timestamp: Double? = null,
    )

    class CreateResult(
        val sessionId: String, val engine: String, val cwd: String?, val model: String, val effort: String,
        val permissionMode: String?, val isTurnRunning: Boolean, val elapsedMs: Double, val lastTurnMs: Double?,
        val modelOptions: List<ModelOption>, val events: List<WireEvent>, val hasMore: Boolean, val fromSeq: Int,
        /** Which generation of the host's log the events' numbers belong to. A later one is larger. */
        val epoch: Int?, val activePermission: PermissionRequest?, val agentsUsed: List<String>,
        val switched: Boolean, val lazy: Boolean, val hasPendingHandoff: Boolean,
    )

    class HistoryChunk(val events: List<WireEvent>, val hasMore: Boolean)

    data class RewindSupport(val conversation: Boolean, val files: Boolean, val how: String = "")
    data class RewindPoint(val messageId: String, val preview: String = "", val hasFileCheckpoint: Boolean = false)
    data class RewindApplyResult(val prefillText: String, val filesRestored: Boolean, val support: RewindSupport, val remainingTurns: Int? = null)

    sealed class AIError(message: String) : Exception(message) {
        object NotConnected : AIError("Not connected to the computer.") {
            override val message: String get() = AppText.string("Not connected to the computer.")
        }
        class HostRefused(message: String) : AIError(message)
    }

    private fun conn(): HostConnection = connection() ?: throw AIError.NotConnected

    private suspend fun ask(event: String, payload: Map<String, Any?>, timeoutMillis: Long): Map<String, Any?>? =
        JsonMaps.mapOf(conn().request(event, payload, timeoutMillis))

    private fun refused(reply: Map<String, Any?>?, fallback: String): AIError.HostRefused =
        AIError.HostRefused((reply?.get("error") as? String) ?: fallback)

    suspend fun models(engine: String, sessionId: String? = null, cwd: String? = null, force: Boolean = false, timeoutMillis: Long = 15_000): ModelsCatalog {
        val payload = linkedMapOf<String, Any?>("engine" to engine, "force" to force)
        if (!sessionId.isNullOrEmpty()) payload["sessionId"] = sessionId
        if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
        val reply = ask("ai:models", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:models failed")
        return ModelsCatalog(
            engine = (reply["engine"] as? String) ?: engine,
            modelOptions = parseModelOptions(reply["modelOptions"]),
            defaultModel = (reply["defaultModel"] as? String) ?: "",
            defaultEffort = (reply["defaultEffort"] as? String) ?: "",
            sessionModel = (reply["sessionModel"] as? String) ?: "",
            sessionEffort = (reply["sessionEffort"] as? String) ?: "",
        )
    }

    /** Every locally installed and configured AI provider with its models (`ai:allModels`). */
    suspend fun allModels(sessionId: String? = null, cwd: String? = null, force: Boolean = false, timeoutMillis: Long = 20_000): AllModelsCatalog {
        val payload = linkedMapOf<String, Any?>("force" to force)
        if (!sessionId.isNullOrEmpty()) payload["sessionId"] = sessionId
        if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
        val reply = ask("ai:allModels", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:allModels failed")
        return AllModelsCatalog(
            activeEngine = (reply["activeEngine"] as? String) ?: "",
            activeModel = (reply["activeModel"] as? String) ?: "",
            activeEffort = (reply["activeEffort"] as? String) ?: "",
            agentsUsed = JsonMaps.strings(reply["agentsUsed"]) ?: emptyList(),
            favoriteModels = parseFavoriteModels(reply["favoriteModels"]),
            providers = parseProviderCatalogs(reply["providers"]),
        )
    }

    /** Persists and broadcasts a favourite toggle (`ai:favorites`) to every device. */
    suspend fun setFavoriteModel(engine: String, model: String, favorite: Boolean, timeoutMillis: Long = 10_000): List<FavoriteModel> {
        val norm = FavoriteModel(engine, model)
        val reply = ask("ai:favorites", mapOf("engine" to norm.engine, "model" to norm.model, "favorite" to favorite), timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:favorites failed")
        return parseFavoriteModels(reply["favoriteModels"])
    }

    /** Switches a session to another locally configured provider and model (`ai:switchProvider`). */
    suspend fun switchProvider(
        sessionId: String, engine: String, model: String? = null, effort: String? = null, cwd: String? = null, timeoutMillis: Long = 25_000,
    ): CreateResult {
        val payload = linkedMapOf<String, Any?>("sessionId" to sessionId, "engine" to engine)
        if (!model.isNullOrEmpty()) payload["model"] = model
        if (!effort.isNullOrEmpty()) payload["effort"] = effort
        if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
        val reply = ask("ai:switchProvider", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:switchProvider failed")
        return parseCreateResult(reply, sessionId, engine)
    }

    suspend fun create(sessionId: String, engine: String, cwd: String? = null, options: Map<String, Any?> = emptyMap(), timeoutMillis: Long = 25_000): CreateResult {
        val payload = linkedMapOf<String, Any?>("sessionId" to sessionId, "engine" to engine, "options" to options)
        if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
        val reply = ask("ai:create", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:create failed")
        return parseCreateResult(reply, sessionId, engine)
    }

    /** Older structured events before `before` (`aiHistory`). */
    suspend fun history(sessionId: String, before: Int, maxBytes: Int = 96 * 1024, timeoutMillis: Long = 15_000): HistoryChunk {
        if (before <= 1) return HistoryChunk(emptyList(), false)
        val reply = ask("aiHistory", mapOf("sessionId" to sessionId, "before" to before, "maxBytes" to maxBytes), timeoutMillis)
        if (reply?.get("success") != true && reply?.get("ok") != true) throw refused(reply, "aiHistory failed")
        val epoch = JsonMaps.int(reply["epoch"])
        return HistoryChunk(parseWireEvents(JsonMaps.rows(reply["events"]) ?: emptyList(), sessionId, epoch), reply["hasMore"] == true)
    }

    /** @return whether the host queued the prompt behind a running turn */
    suspend fun sendPrompt(
        sessionId: String, message: String, cwd: String? = null, attachments: List<Attachment> = emptyList(),
        engine: String? = null, model: String? = null, effort: String? = null, timeoutMillis: Long = 35_000,
    ): Boolean {
        val payload = linkedMapOf<String, Any?>("sessionId" to sessionId, "message" to message)
        if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
        if (!engine.isNullOrEmpty()) payload["engine"] = engine
        if (!model.isNullOrEmpty()) payload["model"] = model
        if (!effort.isNullOrEmpty()) payload["effort"] = effort
        if (attachments.isNotEmpty()) payload["attachments"] = attachments.map { it.toWire() }
        val reply = ask("ai:prompt", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:prompt failed")
        return reply["queued"] == true
    }

    suspend fun setOptions(
        sessionId: String, engine: String? = null, model: String? = null, effort: String? = null, mode: String? = null, timeoutMillis: Long = 12_000,
    ) {
        val opts = linkedMapOf<String, Any?>()
        if (!model.isNullOrEmpty()) opts["model"] = model
        if (effort != null) opts["effort"] = effort
        if (!mode.isNullOrEmpty()) opts["mode"] = mode
        if (opts.isEmpty()) return
        val payload = linkedMapOf<String, Any?>("sessionId" to sessionId, "options" to opts)
        if (!engine.isNullOrEmpty()) payload["engine"] = engine
        val reply = ask("ai:options", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:options failed")
    }

    suspend fun stop(sessionId: String, timeoutMillis: Long = 8_000) {
        val reply = ask("ai:stop", mapOf("sessionId" to sessionId), timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:stop failed")
    }

    suspend fun resolvePermission(sessionId: String, requestId: String, behavior: String, message: String? = null, timeoutMillis: Long = 10_000) {
        val payload = linkedMapOf<String, Any?>("sessionId" to sessionId, "requestId" to requestId, "behavior" to behavior)
        if (message != null) payload["message"] = message
        val reply = ask("ai:permission", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:permission failed")
    }

    suspend fun rewindList(sessionId: String, timeoutMillis: Long = 12_000): Pair<RewindSupport, List<RewindPoint>> {
        val reply = ask("ai:rewind", mapOf("sessionId" to sessionId, "action" to "list"), timeoutMillis)
            ?: throw AIError.HostRefused("ai:rewind list failed")
        val support = parseRewindSupport(reply["support"])
        val points = (JsonMaps.rows(reply["points"]) ?: emptyList()).mapNotNull { row ->
            val mid = (row["messageId"] as? String) ?: (row["id"] as? String) ?: ""
            if (mid.isEmpty()) return@mapNotNull null
            RewindPoint(mid, (row["preview"] as? String) ?: (row["text"] as? String) ?: "", row["hasFileCheckpoint"] as? Boolean ?: support.files)
        }
        return support to points
    }

    suspend fun rewindApply(
        sessionId: String, index: Int, messageId: String? = null, expectedText: String? = null, files: Boolean, timeoutMillis: Long = 25_000,
    ): RewindApplyResult {
        val payload = linkedMapOf<String, Any?>("sessionId" to sessionId, "action" to "apply", "index" to index, "files" to files)
        if (!messageId.isNullOrEmpty()) payload["messageId"] = messageId
        if (!expectedText.isNullOrEmpty()) payload["expectedText"] = expectedText
        val reply = ask("ai:rewind", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "Could not rewind this turn.")
        val support = parseRewindSupport(reply["support"])
        return RewindApplyResult(
            prefillText = (reply["prefillText"] as? String) ?: "",
            filesRestored = (reply["filesRestored"] as? Boolean) ?: (files && support.files),
            support = support,
            remainingTurns = JsonMaps.int(reply["remainingTurns"]),
        )
    }

    suspend fun doctor(engine: String, cwd: String?, timeoutMillis: Long = 30_000): String {
        val payload = linkedMapOf<String, Any?>("engine" to engine)
        if (!cwd.isNullOrEmpty()) payload["cwd"] = cwd
        val reply = ask("ai:doctor", payload, timeoutMillis)
        if (reply?.get("ok") != true) throw refused(reply, "ai:doctor failed")
        return (reply["output"] as? String) ?: ""
    }

    /** Live `ai:event`s; the handler runs on the connection's wire thread. Null when there is no connection. */
    fun subscribe(onEvent: (WireEvent) -> Unit): HostConnection.Subscription? = connection()?.on("ai:event") { items ->
        val dict = JsonMaps.mapOf(items.firstOrNull()) ?: return@on
        val sid = dict["sessionId"] as? String ?: return@on
        val ev = dict["event"] as? String ?: return@on
        val data = JsonMaps.mapOf(dict["data"]) ?: emptyMap()
        val ts = (dict["timestamp"] as? Number)?.toDouble() ?: (data["timestamp"] as? Number)?.toDouble()
        onEvent(WireEvent(sid, ev, data, JsonMaps.int(dict["seq"]), JsonMaps.int(dict["epoch"]), ts))
    }

    fun subscribeProvidersUpdated(onUpdate: (List<ProviderCatalog>) -> Unit): HostConnection.Subscription? =
        connection()?.on("ai:providersUpdated") { items ->
            val dict = JsonMaps.mapOf(items.firstOrNull()) ?: return@on
            val providers = parseProviderCatalogs(dict["providers"])
            if (providers.isNotEmpty()) onUpdate(providers)
        }

    fun subscribeFavoritesUpdated(onUpdate: (List<FavoriteModel>) -> Unit): HostConnection.Subscription? =
        connection()?.on("ai:favoritesUpdated") { items ->
            val dict = JsonMaps.mapOf(items.firstOrNull()) ?: return@on
            onUpdate(parseFavoriteModels(dict["favoriteModels"]))
        }

    companion object {
        /** Engines the host's structured chat protocol supports (`host/features/terminal/sessionMode.js`). */
        val supportedEngines: Set<String> = setOf("claude", "codex", "antigravity", "opencode", "omp", "pi", "devin", "hermes")

        fun normalizedEngine(agent: String?): String? {
            val raw = agent?.lowercase()?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val stripped = if (raw.endsWith("-ui")) raw.dropLast(3) else raw
            if (stripped == "agy") return "antigravity"
            if (stripped == "claude-code" || stripped == "claudecode") return "claude"
            return stripped.takeIf { it in supportedEngines }
        }

        fun parseCreateResult(dict: Map<String, Any?>, fallbackSessionId: String, fallbackEngine: String): CreateResult {
            val sessionObj = JsonMaps.mapOf(dict["session"]) ?: emptyMap()
            val modelOptions = parseModelOptions(dict["modelOptions"])
            val epoch = JsonMaps.int(sessionObj["epoch"])
            val events = parseWireEvents(JsonMaps.rows(sessionObj["events"]) ?: emptyList(), fallbackSessionId, epoch)
            return CreateResult(
                sessionId = (dict["sessionId"] as? String) ?: fallbackSessionId,
                engine = (dict["engine"] as? String) ?: fallbackEngine,
                cwd = dict["cwd"] as? String,
                model = (sessionObj["model"] as? String)?.takeIf { it.isNotEmpty() } ?: (dict["model"] as? String) ?: "",
                effort = (sessionObj["effort"] as? String)?.takeIf { it.isNotEmpty() } ?: (dict["effort"] as? String) ?: "",
                permissionMode = sessionObj["permissionMode"] as? String,
                isTurnRunning = sessionObj["isTurnRunning"] == true,
                elapsedMs = (sessionObj["elapsedMs"] as? Number)?.toDouble() ?: 0.0,
                lastTurnMs = (sessionObj["lastTurnMs"] as? Number)?.toDouble(),
                modelOptions = modelOptions,
                events = events,
                hasMore = sessionObj["hasMore"] == true,
                fromSeq = JsonMaps.int(sessionObj["fromSeq"]) ?: events.firstOrNull()?.seq ?: 0,
                epoch = epoch,
                activePermission = parsePermission(sessionObj["activePermission"]),
                agentsUsed = JsonMaps.strings(dict["agentsUsed"]) ?: JsonMaps.strings(sessionObj["agentsUsed"]) ?: emptyList(),
                switched = dict["switched"] == true,
                lazy = dict["lazy"] == true,
                hasPendingHandoff = dict["hasPendingHandoff"] == true,
            )
        }

        fun parseWireEvents(rows: List<Map<String, Any?>>, sessionId: String, epoch: Int?): List<WireEvent> = rows.mapNotNull { row ->
            val ev = row["event"] as? String ?: return@mapNotNull null
            val data = JsonMaps.mapOf(row["data"]) ?: emptyMap()
            val ts = (row["timestamp"] as? Number)?.toDouble() ?: (data["timestamp"] as? Number)?.toDouble()
            WireEvent(sessionId, ev, data, JsonMaps.int(row["seq"]), epoch, ts)
        }

        fun parseFavoriteModels(raw: Any?): List<FavoriteModel> {
            val rows = JsonMaps.rows(raw) ?: return emptyList()
            val out = mutableListOf<FavoriteModel>()
            val seen = mutableSetOf<String>()
            for (row in rows) {
                val eng = (row["engine"] as? String) ?: (row["provider"] as? String) ?: continue
                val mod = (row["model"] as? String) ?: (row["id"] as? String) ?: continue
                if (eng.isEmpty() || mod.isEmpty()) continue
                val item = FavoriteModel(eng, mod)
                if (item.engine.isEmpty() || item.model.isEmpty()) continue
                if (seen.add(item.compositeKey)) out += item
            }
            return out
        }

        fun parseProviderCatalogs(raw: Any?): List<ProviderCatalog> {
            val rows = JsonMaps.rows(raw) ?: return emptyList()
            return rows.mapNotNull { row ->
                val engine = (row["engine"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                val label = (row["label"] as? String)?.takeIf { it.isNotEmpty() } ?: engine.replaceFirstChar { it.uppercase() }
                val short = (row["short"] as? String) ?: label
                val installed = (row["installed"] as? Boolean) ?: true
                val status = (row["status"] as? String) ?: (if (installed) "ready" else "error")
                val authStatus = (row["authStatus"] as? String) ?: "unknown"
                val authLabel = (row["authLabel"] as? String) ?: ""
                val available = (row["available"] as? Boolean) ?: (installed && status != "error" && authStatus != "unauthenticated")
                val message = (row["message"] as? String)?.trim()
                val reason = if (available) null else (if (!message.isNullOrEmpty()) message else AppText.string("%s is currently unavailable.", label))
                ProviderCatalog(
                    engine = engine, label = label, short = short.ifEmpty { label }, installed = installed, available = available,
                    status = status, authStatus = authStatus, authLabel = authLabel, unavailableReason = reason,
                    version = (row["version"] as? String)?.takeIf { it.isNotEmpty() },
                    checkedAt = (row["checkedAt"] as? Number)?.toDouble(),
                    defaultModel = (row["defaultModel"] as? String) ?: "",
                    defaultEffort = (row["defaultEffort"] as? String) ?: "",
                    modelOptions = parseModelOptions(row["modelOptions"]),
                )
            }
        }

        fun parseRewindSupport(raw: Any?): RewindSupport {
            val dict = JsonMaps.mapOf(raw) ?: return RewindSupport(conversation = false, files = false, how = "")
            return RewindSupport(dict["conversation"] == true, dict["files"] == true, (dict["how"] as? String) ?: "")
        }

        fun parseModelOptions(raw: Any?): List<ModelOption> {
            val rows = JsonMaps.rows(raw) ?: return emptyList()
            return rows.mapNotNull { row ->
                val id = (row["id"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                val label = (row["label"] as? String)?.takeIf { it.isNotEmpty() } ?: id
                ModelOption(
                    id = id, label = label,
                    short = (row["short"] as? String)?.takeIf { it.isNotEmpty() } ?: label,
                    desc = (row["desc"] as? String) ?: "",
                    provider = (row["provider"] as? String)?.takeIf { it.isNotEmpty() },
                    efforts = JsonMaps.strings(row["efforts"]) ?: emptyList(),
                    defaultEffort = (row["defaultEffort"] as? String) ?: "",
                    contextWindow = JsonMaps.int(row["contextWindow"]) ?: 0,
                )
            }
        }

        fun parsePermission(raw: Any?): PermissionRequest? {
            val dict = JsonMaps.mapOf(raw) ?: return null
            val reqId = when (val r = dict["requestId"]) {
                is String -> r.takeIf { it.isNotEmpty() }
                is Number -> (if (r.toDouble() == r.toLong().toDouble()) r.toLong().toString() else r.toString())
                else -> null
            } ?: return null
            val tool = (dict["tool"] as? String) ?: (dict["toolName"] as? String) ?: "Tool"
            val input = JsonMaps.mapOf(dict["input"]) ?: emptyMap()
            val detail = (input["command"] as? String) ?: (input["file_path"] as? String) ?: (input["path"] as? String) ?: ""
            val summary = if (detail.isEmpty()) "Allow $tool?" else "$tool: $detail"
            return PermissionRequest(reqId, tool, summary)
        }

        /**
         * Orders provider entries so the selected provider is first, then the other available ones (in their order), and the
         * unavailable ones last, so an unauthenticated CLI never pushes a usable model off the screen.
         */
        fun <T> prioritizeProviders(items: List<T>, activeEngine: String, engineOf: (T) -> String, isAvailable: (T) -> Boolean): List<T> {
            val normActive = normalizedEngine(activeEngine) ?: activeEngine.trim().lowercase()
            fun eng(t: T) = normalizedEngine(engineOf(t)) ?: engineOf(t).lowercase()
            return items.withIndex().sortedWith { l, r ->
                val lActive = normActive.isNotEmpty() && eng(l.value) == normActive
                val rActive = normActive.isNotEmpty() && eng(r.value) == normActive
                when {
                    lActive != rActive -> if (lActive) -1 else 1
                    isAvailable(l.value) != isAvailable(r.value) -> if (isAvailable(l.value)) -1 else 1
                    else -> l.index.compareTo(r.index)
                }
            }.map { it.value }
        }

        /** Puts the selected model first in the active provider's list, the rest in their order. */
        fun <T> prioritizeSelectedModel(models: List<T>, selectedModelID: String?, idOf: (T) -> String): List<T> {
            val selected = selectedModelID?.trim()?.takeIf { it.isNotEmpty() } ?: return models
            return models.withIndex().sortedWith { l, r ->
                val lSel = idOf(l.value).equals(selected, ignoreCase = true)
                val rSel = idOf(r.value).equals(selected, ignoreCase = true)
                if (lSel != rSel) (if (lSel) -1 else 1) else l.index.compareTo(r.index)
            }.map { it.value }
        }

        /** Favourite models float to the top of a provider's list; the others keep the catalog order. */
        fun <T> prioritizeModelsWithFavorites(models: List<T>, isFavorite: (T) -> Boolean): List<T> =
            models.withIndex().sortedWith { l, r ->
                val lFav = isFavorite(l.value); val rFav = isFavorite(r.value)
                if (lFav != rFav) (if (lFav) -1 else 1) else l.index.compareTo(r.index)
            }.map { it.value }

        /** Splits a legacy Antigravity id with a tier suffix (`gemini-4-neon-low`) into the base model and the effort. */
        fun normalizeLegacyModelSelection(engine: String, model: String, effort: String): Pair<String, String> {
            val cleanModel = model.split("\t").first().trim()
            val cleanEffort = effort.trim().lowercase()
            val normEng = normalizedEngine(engine) ?: engine.lowercase()
            if (normEng != "antigravity") return cleanModel to cleanEffort
            for (suffix in listOf("-xhigh", "-medium", "-high", "-low", "-max")) {
                if (cleanModel.lowercase().endsWith(suffix)) {
                    val base = cleanModel.dropLast(suffix.length)
                    val tier = suffix.drop(1)
                    return base to cleanEffort.ifEmpty { tier }
                }
            }
            return cleanModel to cleanEffort
        }

        /** Strips a family prefix (`Gemini `, `Claude `, `GPT-`, `GPT `) for the compact name in the composer (`Opus 5.5`). */
        fun shortModelName(label: String): String {
            val trimmed = label.trim()
            if (trimmed.isEmpty()) return trimmed
            for (prefix in listOf("Gemini ", "Claude ", "GPT-", "GPT ")) {
                if (trimmed.length > prefix.length && trimmed.lowercase().startsWith(prefix.lowercase())) {
                    val stripped = trimmed.drop(prefix.length).trim()
                    if (stripped.isNotEmpty()) return stripped
                }
            }
            return trimmed
        }

        /** The title of the reasoning column in the model picker. */
        fun effortColumnTitle(engine: String): String = when (normalizedEngine(engine) ?: engine.lowercase()) {
            "antigravity" -> "Thinking Level"
            "codex", "claude" -> "Reasoning"
            "pi", "omp" -> "Thinking"
            else -> "Effort"
        }

        /** A reasoning level as a person reads it (`Extra` for Antigravity `xhigh`, `Extra High` for Codex and Claude). */
        fun effortDisplayLabel(effort: String, engine: String = ""): String {
            val low = effort.trim().lowercase()
            val normEng = normalizedEngine(engine) ?: engine.lowercase()
            return when (low) {
                "none" -> "None"
                "minimal" -> "Minimal"
                "low" -> "Low"
                "medium" -> "Medium"
                "high" -> "High"
                "xhigh", "extra", "extra_high" -> if (normEng == "antigravity") "Extra" else "Extra High"
                "max" -> "Max"
                "ultra" -> "Ultra"
                else -> if (low.isEmpty()) "" else low.replaceFirstChar { it.uppercase() }
            }
        }
    }
}
