package cc.ninevibe.conversation

import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// Messages, commands, files, answers to permission prompts, and stopping.

/**
 * Sends what the composer holds.
 * - `/status`, `/doctor`, `/plan` and `/model x` are answered here.
 * - A supported agent gets it through its structured session (`ai:prompt`), which is made when there is none.
 * - Everything else is typed into the terminal.
 * [displayText]: what the waiting message shows, when the agent gets more than was typed.
 */
suspend fun ConversationModel.sendPrompt(outgoingText: String, displayText: String? = null, attachments: List<RemoteAI.Attachment> = emptyList()) {
    val text = outgoingText.trim()
    if (text.isEmpty() && attachments.isEmpty()) return
    if (attachments.isEmpty() && runLocalCommand(text)) return
    if (!session.isConnected) throw RemoteAI.AIError.NotConnected

    val engine = engineId
    if (engine != null) {
        val shown = (displayText ?: text).trim()
        if (sendStructured(text, shown, attachments, engine)) return
    }
    for (file in attachments) {
        session.attachFile(file.filename, file.mimeType, file.data, terminalId)
        delay(120)
    }
    if (text.isEmpty()) sendKey("\r") else send(text)
    fastPollUntil = now() + 5000
    scope.launch {
        delay(350)
        refresh()
    }
}

/** @return whether it was one */
private suspend fun ConversationModel.runLocalCommand(text: String): Boolean {
    val command = text.lowercase()
    if (command == "/status") {
        val engine = engineId ?: agent?.displayName ?: "shell"
        appendLocalItem("/status", listOf(
            AppText.string("Engine: %s", engine),
            AppText.string("Model: %s", activeModel.ifEmpty { AppText.string("default") }),
            AppText.string("Effort: %s", activeEffort.ifEmpty { AppText.string("default") }),
            AppText.string("Mode: %s", if (isStructuredAI) AppText.string("Structured AI") else "Terminal PTY"),
            AppText.string("Working directory: %s", workingDirectory ?: "-"),
            AppText.string("Session ID: %s", terminalId),
        ).joinToString("\n"))
        return true
    }
    val engine = engineId
    if (command == "/doctor" && engine != null) {
        val running = appendLocalItem("/doctor", AppText.string("Running %s diagnostics…", engine))
        try {
            val output = session.ai.doctor(engine, workingDirectory)
            removeLocalItem(running)
            appendLocalItem("/doctor", output.ifEmpty { AppText.string("Environment OK.") })
        } catch (e: Throwable) {
            removeLocalItem(running)
            throw e
        }
        return true
    }
    if (command == "/plan" && engine != null) {
        switchModel(mode = "plan")
        appendLocalItem("/plan", AppText.string("Switched session to Plan mode."))
        return true
    }
    if (command.startsWith("/model ")) {
        val model = text.drop(7).trim()
        if (model.isEmpty()) return false
        switchModel(model)
        return true
    }
    return false
}

/** @return false when the host does not run this terminal as a structured session; then it is for the terminal */
private suspend fun ConversationModel.sendStructured(text: String, shown: String, attachments: List<RemoteAI.Attachment>, engine: String): Boolean {
    val isClear = text == "/clear"
    val provider = availableProviders.firstOrNull { it.engine.equals(engine, ignoreCase = true) }
    if (!isClear && provider != null && !provider.available) {
        val reason = provider.unavailableReason ?: AppText.string("%s is currently unavailable.", provider.label)
        lastError = reason
        throw RemoteAI.AIError.HostRefused(reason)
    }
    val prompt = ConversationModel.PendingPrompt(shown = shown, sent = text)
    if (!isClear) messagesOnTheirWay += 1
    try {
        fun takeBack() {
            pending = pending.filter { it.id != prompt.id }
            // A turn that the host told of goes on: this was one more message during it.
            if (isTurnAssumed) {
                isTurnAssumed = false
                isTurnRunning = false
                turnStartedAt = null
            }
            rebuildTimelineEntries()
        }
        if (isClear) {
            localItems.clear()
            pending = emptyList()
            taskSteps = emptyList()
        } else {
            // At once, not when the host says that it has it.
            if (shown.isNotEmpty()) pending = pending + prompt
            if (!isTurnRunning) {
                isTurnAssumed = true
                isTurnRunning = true
                turnStartedAt = now()
            }
        }
        rebuildTimelineEntries()

        if (isStructuredAI) {
            followConnection()
        } else if (isHostInUIMode || userLockedUIMode || activeEngineOverride != null) {
            // The host makes the session with this message, or has it already and it is still being read here. In such a terminal
            // there is a bare shell, which must never get a message meant for the agent.
            assumeStructuredAI()
        } else if (attachStructuredAI(forceModeSwitch = true)) {
            // It got the log, and goes on below.
        } else if (isHostInUIMode || userLockedUIMode) {
            assumeStructuredAI()
        } else {
            takeBack()
            return false
        }
        try {
            session.ai.sendPrompt(
                terminalId, text, workingDirectory, attachments,
                engine = engineId ?: engine,
                model = activeModel.ifEmpty { null },
                effort = activeEffort.ifEmpty { null },
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            takeBack()
            throw e
        }
        pending = pending.map { if (it.id == prompt.id) it.copy(isAccepted = true) else it }
        if (!isClear && engine !in agentsUsed) {
            agentsUsed = agentsUsed + engine
            session.applyLocalAgentUpdate(terminalId, "$engine-ui", agentsUsed)
        }
        lastError = null
        return true
    } finally {
        if (!isClear) messagesOnTheirWay -= 1
    }
}

/** Types a message and Enter into the terminal. */
fun ConversationModel.send(rawText: String) {
    val text = rawText.trim()
    if (text.isEmpty()) return
    session.sendInput(if (text.contains("\n")) "\u001b[200~$text\u001b[201~" else text, terminalId)
    fastPollUntil = now() + 4000
    // A separate Enter: some agents treat a CR inside the same write as part of the pasted text.
    scope.launch {
        delay(80)
        try { session.sendInput("\r", terminalId) } catch (_: Exception) {}
    }
    pending = pending + ConversationModel.PendingPrompt(shown = text, sent = text)
}

fun ConversationModel.sendKey(bytes: String) = session.sendInput(bytes, terminalId)

// Permission prompts

/** A structured session asks for this one use only; in a terminal it depends on the agent's menu. */
val ConversationModel.canAllowAlways: Boolean
    get() = activePermission == null && ApprovalKeys.keys(ApprovalDecision.AllowAlways, agent) != null

fun ConversationModel.answer(decision: ApprovalDecision) {
    val permission = activePermission
    if (permission != null) {
        activePermission = null
        scope.launch {
            try {
                session.ai.resolvePermission(terminalId, permission.requestId, if (decision == ApprovalDecision.Deny) "deny" else "allow")
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
            }
        }
        return
    }
    // There the terminal is a bare shell. The question will come with the log.
    if (isStructuredAI || isHostInUIMode) {
        scope.launch { attachStructuredAI(forceModeSwitch = false) }
        return
    }
    val keys = ApprovalKeys.keys(decision, agent) ?: return
    session.sendInput(keys, terminalId)
}

// Stopping

/** Stops the turn and tells when the host did not take it. */
suspend fun ConversationModel.stopTurn() {
    if (!(isStructuredAI || isHostInUIMode)) { interrupt(); return }
    showAsStopped()
    session.ai.stop(terminalId)
}

fun ConversationModel.interrupt() {
    if (isStructuredAI || isHostInUIMode) {
        showAsStopped()
        scope.launch {
            try { session.ai.stop(terminalId) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        }
        return
    }
    pending = emptyList()
    val key = ApprovalKeys.interrupt(agent)
    session.sendInput(key, terminalId)
    if (key != "\u001b") return
    // Some agents only clear their input with a single Esc.
    scope.launch {
        delay(160)
        if (status?.state == TerminalSession.AgentStatus.State.Working) {
            try { session.sendInput("\u0003", terminalId) } catch (_: Exception) {}
        }
    }
}

private fun ConversationModel.showAsStopped() {
    pending = emptyList()
    isTurnAssumed = false
    isTurnRunning = false
    turnStartedAt = null
    activePermission = null
    settleRunningToolItems()
    rebuildTimelineEntries()
}
