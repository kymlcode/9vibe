package cc.ninevibe.conversation

import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.JsonMaps
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import java.util.UUID

// The host's live `ai:event` stream, turned into timeline items.

/**
 * Makes the items again from all events there are. [keepingVisibleIfEmpty]: a session that is still being made answers with
 * nothing, and the conversation on screen must not go blank for that.
 */
internal fun ConversationModel.rebuildFromStructuredEvents(keepingVisibleIfEmpty: Boolean = false) {
    val visibleItems = itemList.toList()
    val visibleTools = HashMap(toolItemIndexByCallID)
    itemList.clear()
    itemsRevision += 1
    toolItemIndexByCallID.clear()
    nextItemID = ConversationModel.FIRST_UNNUMBERED_ID
    for (event in structuredEvents.toList()) applyStructuredEvent(event, isReplay = true)
    if (keepingVisibleIfEmpty && itemList.isEmpty() && visibleItems.isNotEmpty()) {
        itemList.addAll(visibleItems)
        toolItemIndexByCallID.clear()
        toolItemIndexByCallID.putAll(visibleTools)
    } else {
        totalCount = itemList.size
        truncated = structuredHasMore
    }
    rebuildTimelineEntries()
}

/**
 * Stable ID namespace for structured AI events (`1_000_000 + seq`), so prepending older `aiHistory` chunks never shifts IDs of
 * already-rendered timeline rows and never collides with transcript IDs (`0 until totalCount`).
 */
private fun ConversationModel.allocateStructuredItemID(wire: RemoteAI.WireEvent): Int {
    val seq = wire.seq
    if (seq != null && seq > 0 && seq < 900_000) return 1_000_000 + seq
    nextItemID += 1
    return nextItemID
}

private fun num(v: Any?): Double? = (v as? Number)?.toDouble()

internal fun ConversationModel.applyStructuredEvent(wire: RemoteAI.WireEvent, isReplay: Boolean = false) {
    val data = wire.data
    val eventTs: Double? = wire.timestamp ?: num(data["timestamp"]) ?: if (isReplay) null else now().toDouble()
    if (!isReplay && wire.event != "conversation_reset") {
        val seq = wire.seq
        if (seq != null) {
            // Told already (it is in the log that was read, or came twice): shown once, not added to the answer again.
            val through = structuredEvents.lastOrNull()?.let { EventCompaction.throughSeq(it) } ?: 0
            if (seq <= through) return
            structuredEvents.add(wire)
            if (oldestLoadedSeq == 0) oldestLoadedSeq = seq
        } else {
            structuredEvents.add(wire)
        }
    }
    // Told again by the host after it read its log anew. What runs, waits or failed now is said elsewhere, not by old events.
    val isHistory = isReplay || data["replay"] == true
    var itemsChanged = false
    when (wire.event) {
        "conversation_reset" -> {
            if (!isReplay) {
                itemList.clear()
                itemsRevision += 1
                structuredEvents.clear()
                toolItemIndexByCallID.clear()
                taskSteps = emptyList()
                logEpoch = (data["epoch"] as? Number)?.toInt() ?: wire.epoch ?: logEpoch
                val queue = data["queue"]
                if (queue is List<*>) {
                    // The host read its log anew, for any device, also during a turn. What waits goes on waiting.
                    if (queue.isEmpty() && data["isTurnRunning"] != true) pending = pending.filter { !it.isAccepted }
                } else {
                    // A new conversation.
                    localItems.clear()
                    pending = emptyList()
                }
                structuredHasMore = data["hasMore"] == true
                oldestLoadedSeq = (data["fromSeq"] as? Number)?.toInt() ?: 0
                truncated = structuredHasMore
                isTurnAssumed = false
                isTurnRunning = data["isTurnRunning"] == true
                val elapsedMs = num(data["elapsedMs"]) ?: 0.0
                turnStartedAt = if (isTurnRunning) now() - maxOf(0.0, elapsedMs).toLong() else null
                activePermission = null
                lastError = null
                itemsChanged = true
            }
        }

        "init" -> {
            val initEngine = RemoteAI.normalizedEngine(data["engine"] as? String)
            val override = RemoteAI.normalizedEngine(activeEngineOverride)
            if (!isReplay && override != null && initEngine != null && initEngine != override) return
            data["modelOptions"]?.let { opts ->
                if (!isHistory || modelOptions.isEmpty()) {
                    val parsed = RemoteAI.parseModelOptions(opts)
                    if (parsed.isNotEmpty()) modelOptions = parsed
                }
            }
            if (!(isHistory || hasExplicitModelSelection) || activeModel.isEmpty()) {
                (data["model"] as? String)?.takeIf { it.isNotEmpty() }?.let { activeModel = it }
            }
            if (!(isHistory || hasExplicitModelSelection) || activeEffort.isEmpty()) {
                (data["effort"] as? String)?.takeIf { it.isNotEmpty() }?.let { activeEffort = it }
            }
            if (!isHistory || permissionMode == null) {
                (data["permissionMode"] as? String)?.takeIf { it.isNotEmpty() }?.let { permissionMode = it }
            }
            if (!isHistory && (activeEngineOverride == null || !hasExplicitModelSelection)) {
                (data["engine"] as? String)?.takeIf { it.isNotEmpty() }?.let {
                    transcriptAgent = it
                    activeEngineOverride = it
                }
            }
            if (!isHistory) JsonMaps.strings(data["agentsUsed"])?.takeIf { it.isNotEmpty() }?.let { agentsUsed = it }
        }

        "provider_switched" -> {
            if (!isHistory) {
                (data["toEngine"] as? String)?.takeIf { it.isNotEmpty() }?.let {
                    transcriptAgent = it
                    activeEngineOverride = it
                }
                (data["model"] as? String)?.takeIf { it.isNotEmpty() }?.let { activeModel = it }
            }
        }

        "options_changed" -> {
            if (!isHistory) {
                (data["model"] as? String)?.takeIf { it.isNotEmpty() }?.let { activeModel = it }
                (data["effort"] as? String)?.takeIf { it.isNotEmpty() }?.let { activeEffort = it }
                (data["mode"] as? String)?.takeIf { it.isNotEmpty() }?.let { permissionMode = it }
            }
        }

        "user_message" -> {
            val text = (data["text"] as? String) ?: ""
            if (text.isNotEmpty()) {
                itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.User, text = text, timestamp = eventTs))
                confirmPending()
                itemsChanged = true
            }
            if (!isHistory) {
                isTurnAssumed = false
                isTurnRunning = true
                turnStartedAt = now()
            }
        }

        "thinking" -> {
            val chunk = (data["text"] as? String) ?: ""
            if (chunk.isEmpty()) return
            val last = itemList.lastOrNull()
            if (last != null && last.role == TranscriptItem.Role.Thinking) {
                itemList[itemList.size - 1] = TranscriptItem(last.id, TranscriptItem.Role.Thinking, title = last.title, text = last.text + chunk, timestamp = last.timestamp ?: eventTs)
            } else {
                itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.Thinking, text = chunk, timestamp = eventTs))
            }
            itemsChanged = true
            if (!isHistory) noteActivity()
        }

        "delta" -> {
            val chunk = (data["text"] as? String) ?: ""
            if (chunk.isEmpty()) return
            val last = itemList.lastOrNull()
            if (last != null && last.role == TranscriptItem.Role.Assistant) {
                itemList[itemList.size - 1] = TranscriptItem(last.id, TranscriptItem.Role.Assistant, title = last.title, text = last.text + chunk, timestamp = last.timestamp ?: eventTs)
            } else {
                itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.Assistant, text = chunk, timestamp = eventTs))
            }
            itemsChanged = true
            if (!isHistory) noteActivity()
        }

        "tool_start", "tool_use", "tool_child" -> {
            val callId = (data["id"] as? String) ?: UUID.randomUUID().toString()
            val name = (data["name"] as? String) ?: "tool"
            val summary = summarizeToolInput(data["input"])
            val rawInputJson = encodeStructuredToolInput(name, data["input"])
            val initialStatus = if (isHistory) "done" else "running"
            val existingIdx = toolItemIndexByCallID[callId]
            if (existingIdx != null && existingIdx < itemList.size) {
                val prev = itemList[existingIdx]
                noteChange(existingIdx)
                itemList[existingIdx] = TranscriptItem(
                    prev.id, TranscriptItem.Role.Tool, title = name, text = if (summary.isEmpty()) prev.text else summary,
                    detail = prev.detail, timestamp = prev.timestamp ?: eventTs, status = prev.status ?: initialStatus,
                    rawInput = rawInputJson ?: prev.rawInput,
                )
            } else {
                val itemID = allocateStructuredItemID(wire)
                toolItemIndexByCallID[callId] = itemList.size
                itemList.add(TranscriptItem(itemID, TranscriptItem.Role.Tool, title = name, text = summary, timestamp = eventTs, status = initialStatus, rawInput = rawInputJson))
            }
            itemsChanged = true
            if (!isHistory) noteActivity()
        }

        "tool_result", "tool_result_child" -> {
            val callId = (data["id"] as? String) ?: ""
            val errText = (data["error"] as? String) ?: ""
            val output = if (errText.isNotEmpty()) errText else ((data["output"] as? String) ?: "")
            val statusStr = run {
                val s = data["status"] as? String
                if (errText.isNotEmpty() || s == "error") "error" else if (!s.isNullOrEmpty()) s else "done"
            }
            val idx = if (callId.isNotEmpty()) toolItemIndexByCallID[callId] else null
            if (idx != null && idx < itemList.size) {
                val prev = itemList[idx]
                noteChange(idx)
                val mergedDetail = if (output.isEmpty()) prev.detail else output
                itemList[idx] = TranscriptItem(
                    prev.id, TranscriptItem.Role.Tool, title = prev.title, text = prev.text, detail = mergedDetail,
                    timestamp = prev.timestamp ?: eventTs, status = statusStr, rawInput = prev.rawInput,
                )
                itemsChanged = true
            } else if (output.isNotEmpty()) {
                val name = (data["name"] as? String) ?: "tool"
                itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.Tool, title = name, text = name, detail = output, timestamp = eventTs, status = statusStr))
                itemsChanged = true
            }
        }

        "diff" -> {
            val patch = (data["patch"] as? String) ?: ""
            val content = (data["content"] as? String) ?: ""
            val diffBody = (if (patch.isNotEmpty()) patch else content).trim()
            if (diffBody.isNotEmpty()) {
                val file = (data["file"] as? String) ?: ""
                val last = itemList.lastOrNull()
                if (last != null && last.role == TranscriptItem.Role.Tool) {
                    val combined = if (!last.detail.isNullOrEmpty()) "${last.detail}\n\n$diffBody" else diffBody
                    itemList[itemList.size - 1] = TranscriptItem(
                        last.id, TranscriptItem.Role.Tool, title = last.title, text = last.text, detail = combined.take(4000),
                        timestamp = last.timestamp ?: eventTs, status = last.status ?: "done", rawInput = last.rawInput,
                    )
                } else {
                    itemList.add(TranscriptItem(
                        allocateStructuredItemID(wire), TranscriptItem.Role.Tool, title = AppText.string("Diff"),
                        text = if (file.isEmpty()) AppText.string("File change") else file, detail = diffBody.take(4000),
                        timestamp = eventTs, status = "done",
                    ))
                }
                itemsChanged = true
            }
        }

        "permission_request" -> if (!isHistory) activePermission = RemoteAI.parsePermission(data)

        "permission_resolved" -> if (!isHistory) activePermission = null

        "ansi" -> {
            val chunk = (data["chunk"] as? String) ?: ""
            val cleaned = stripAnsi(chunk).trim()
            if (cleaned.isNotEmpty()) {
                val last = itemList.lastOrNull()
                val outputTitle = AppText.string("Output")
                if (last != null && last.role == TranscriptItem.Role.Terminal && last.title == outputTitle) {
                    itemList[itemList.size - 1] = TranscriptItem(last.id, TranscriptItem.Role.Terminal, title = outputTitle, text = last.text + "\n" + cleaned, timestamp = last.timestamp ?: eventTs)
                } else {
                    itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.Terminal, title = outputTitle, text = cleaned, timestamp = eventTs))
                }
                itemsChanged = true
            }
        }

        "cli_event" -> {
            val text = extractCliEventText(data)
            if (!text.isNullOrEmpty()) {
                val title = (data["subtype"] as? String)?.takeIf { it.isNotEmpty() } ?: "CLI"
                itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.Terminal, title = title, text = text, timestamp = eventTs))
                itemsChanged = true
            }
        }

        "error", "prompt_refused" -> {
            val msg = (data["message"] as? String) ?: (data["reason"] as? String) ?: AppText.string("An error occurred.")
            if (msg.isNotEmpty()) {
                itemList.add(TranscriptItem(allocateStructuredItemID(wire), TranscriptItem.Role.Terminal, title = AppText.string("Error"), text = msg, timestamp = eventTs))
                itemsChanged = true
            }
            if (!isHistory) {
                if (msg.isNotEmpty()) lastError = msg
                val refusedText = data["text"] as? String
                if (wire.event == "prompt_refused" && refusedText != null) {
                    val refused = ConversationModel.normalize(refusedText)
                    pending = pending.filter { ConversationModel.normalize(it.sent) != refused }
                }
                isTurnAssumed = false
                isTurnRunning = false
                turnStartedAt = null
                settleRunningToolItems()
                itemsChanged = true
            }
        }

        "stopped", "turn_complete" -> {
            val turnMs = num(data["turnMs"])
            val started = turnStartedAt
            if (turnMs != null && turnMs > 0) {
                lastTurnDurationSeconds = turnMs / 1000
            } else if (!isHistory && started != null) {
                lastTurnDurationSeconds = (now() - started) / 1000.0
            }
            if (!isHistory) {
                if (isTurnRunning || taskSteps.isNotEmpty()) itemsChanged = true
                isTurnAssumed = false
                isTurnRunning = false
                turnStartedAt = null
                activePermission = null
                pending = emptyList()
                val result = data["result"] as? String
                if (data["isError"] == true && !result.isNullOrEmpty()) lastError = result
                settleRunningToolItems()
                compactFinishedTurn()
            }
        }

        else -> {}
    }
    if (!isReplay && itemsChanged) rebuildTimelineEntries()
    if (itemsChanged) {
        totalCount = itemList.size
        lastUpdated = now()
        touchItems()
    }
}

/** The pieces of the turn that just ended are put together ([EventCompaction]); turns before were, when they ended. */
private fun ConversationModel.compactFinishedTurn() {
    val end = structuredEvents.size
    var start = end - 1
    while (start > 0 && structuredEvents[start - 1].event !in setOf("stopped", "turn_complete")) start -= 1
    if (start < 0 || end - start <= 1) return
    val compacted = EventCompaction.compact(structuredEvents.subList(start, end).toList())
    val head = structuredEvents.subList(0, start).toList()
    structuredEvents = ArrayList(head + compacted)
}

/** An item is changed in place: the settled part of the timeline is looked at again when it is before the last question. */
private fun ConversationModel.noteChange(index: Int) {
    val question = itemList.indexOfLast { it.role == TranscriptItem.Role.User }
    if (question >= 0 && index < question) itemsRevision += 1
}

private fun ConversationModel.noteActivity() {
    isTurnAssumed = false
    isTurnRunning = true
    if (turnStartedAt == null) turnStartedAt = now()
}

private val structuredProgressTools = setOf(
    "todowrite", "todo_write", "todo_list", "todo",
    "taskcreate", "task_create", "taskupdate", "task_update",
    "update_plan", "update_steps", "exitplanmode", "write_plan",
)

private fun encodeStructuredToolInput(name: String, raw: Any?): String? {
    if (name.lowercase() !in structuredProgressTools) return null
    val dict = raw as? Map<*, *> ?: return null
    val json = JsonMaps.toJson(dict).toString()
    if (json.toByteArray(Charsets.UTF_8).size > 16_384) return null
    return json
}

private fun summarizeToolInput(raw: Any?): String {
    val dict = raw as? Map<*, *> ?: return ""
    for (key in listOf("command", "CommandLine", "file_path", "AbsolutePath", "TargetFile", "path", "Path", "query", "Query", "pattern")) {
        val s = dict[key] as? String
        if (s != null && s.trim().isNotEmpty()) return s.trim().take(200)
    }
    return JsonMaps.toJson(dict).toString().take(180)
}

private fun extractCliEventText(data: Map<String, Any?>): String? {
    val rec = JsonMaps.mapOf(data["record"]) ?: return null
    (rec["message"] as? String)?.takeIf { it.isNotEmpty() }?.let { return it }
    (rec["stdout"] as? String)?.takeIf { it.isNotEmpty() }?.let { return stripAnsi(it) }
    val content = rec["content"] as? String
    if (!content.isNullOrEmpty() && content.contains("<local-command-stdout>")) {
        // Claude Code wraps local command outputs like /cost or /context in <local-command-stdout>
        val stripped = content.replace("<local-command-stdout>", "").replace("</local-command-stdout>", "").trim()
        return if (stripped.isEmpty()) null else stripAnsi(stripped)
    }
    return null
}

private val ansiSequence = Regex("\u001B\\[[0-9;]*[A-Za-z]")

private fun stripAnsi(raw: String): String = raw.replace(ansiSequence, "")

internal fun ConversationModel.settleRunningToolItems() {
    for (idx in itemList.indices) {
        val prev = itemList[idx]
        if (prev.role != TranscriptItem.Role.Tool || prev.status != "running") continue
        noteChange(idx)
        itemList[idx] = TranscriptItem(prev.id, TranscriptItem.Role.Tool, title = prev.title, text = prev.text, detail = prev.detail, timestamp = prev.timestamp, status = "done", rawInput = prev.rawInput)
    }
}
