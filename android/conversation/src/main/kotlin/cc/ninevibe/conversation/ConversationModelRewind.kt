package cc.ninevibe.conversation

import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.TerminalSession.SessionTranscript.Source
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

// Going back to before an earlier message, also with the files as they were then.

/** All 8 AI chat engines support conversation rewind (native CLI cut, or host transcript rollback and Git file restore). */
private val rewindableEngines = setOf("claude", "codex", "opencode", "antigravity", "omp", "pi", "devin", "hermes")

val ConversationModel.supportsConversationRewind: Boolean
    get() {
        val cached = rewindSupport
        if (cached != null && cached.conversation) return true
        val eng = engineId
        if (eng != null) return eng in rewindableEngines
        return source == Source.Transcript
    }

/** The 0-based reverse turn index expected by host `ai:rewind` (0 = newest user turn). */
fun ConversationModel.reverseUserIndex(entryID: String): Int? = ConversationRewind.reverseUserIndex(entryID, itemList)

suspend fun ConversationModel.refreshRewindSupport() {
    if (!session.isConnected || !isStructuredAI) return
    try {
        rewindSupport = session.ai.rewindList(terminalId).first
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
    }
}

data class RewindCapability(
    val canRevertConversation: Boolean,
    val canRevertFiles: Boolean,
    val targetMessageId: String? = null,
    val resolvedReverseIndex: Int,
    val reason: String? = null,
)

/**
 * Asks the host without changing anything for exact rewind and file-checkpoint availability of a specific user turn. It never
 * switches the session mode or calls `ai:create` before confirmation, so opening and cancelling "Edit from here?" leaves a
 * running terminal session untouched.
 */
suspend fun ConversationModel.inspectRewindCapability(reverseIndex: Int, timelineText: String = ""): RewindCapability {
    if (!session.isConnected) {
        return RewindCapability(false, false, resolvedReverseIndex = reverseIndex, reason = AppText.string("Not connected to the computer."))
    }
    val eng = engineId
    if (eng == null || eng !in rewindableEngines) {
        return RewindCapability(false, false, resolvedReverseIndex = reverseIndex, reason = AppText.string("This agent does not support rewinding conversation turns yet."))
    }
    try {
        val (support, points) = session.ai.rewindList(terminalId)
        rewindSupport = support
        if (!support.conversation) {
            return RewindCapability(
                false, false, resolvedReverseIndex = reverseIndex,
                reason = support.how.ifEmpty { AppText.string("Conversation rewind is not supported.") },
            )
        }
        val matched = ConversationRewind.matchRewindPoint(reverseIndex, timelineText, points)
        if (matched != null) {
            val realMsgId = if (matched.point.messageId.startsWith("disk-")) null else matched.point.messageId
            return RewindCapability(true, matched.point.hasFileCheckpoint, realMsgId, matched.reverseIndex)
        }
        return RewindCapability(true, support.files, null, reverseIndex)
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        return RewindCapability(supportsConversationRewind, rewindSupport?.files ?: false, null, reverseIndex)
    }
}

/**
 * Rewinds the conversation (and optionally reverts files via CLI checkpoint or an isolated Git checkpoint) to before the
 * targeted user message, returning the restored prompt text for the composer.
 */
suspend fun ConversationModel.revertToUserMessage(
    entryID: String = "",
    reverseIndex: Int,
    targetMessageId: String? = null,
    fallbackText: String,
    restoreFiles: Boolean,
): String {
    if (!session.isConnected) throw RemoteAI.AIError.NotConnected
    isReverting = true
    try {
        if (!isStructuredAI && engineId != null) {
            val attached = attachStructuredAI(forceModeSwitch = true)
            if (!attached) throw RemoteAI.AIError.HostRefused(AppText.string("Could not attach structured AI session to rewind."))
        }
        if (isTurnRunning) {
            try { stopTurn() } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            delay(180)
        }

        // Resolve the exact CLI messageId against the live attached session when available so index drift can never hit the wrong turn.
        var effectiveReverseIndex = reverseIndex
        var resolvedMessageId = targetMessageId
        if (resolvedMessageId == null) {
            val points = try { session.ai.rewindList(terminalId).second } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            val matched = points?.let { ConversationRewind.matchRewindPoint(reverseIndex, fallbackText, it) }
            if (matched != null) {
                effectiveReverseIndex = matched.reverseIndex
                if (!matched.point.messageId.startsWith("disk-")) resolvedMessageId = matched.point.messageId
            }
        }

        // Cut the pre-rewind local window right before the targeted turn for immediate visual feedback.
        val current = itemList.toList()
        val preCutItems = if (entryID.isNotEmpty() && current.any { ConversationRewind.entryID(it) == entryID }) {
            ConversationRewind.itemsBefore(entryID, current)
        } else {
            val windowKept = ConversationRewind.keptUserTurns(effectiveReverseIndex, current)
            ConversationRewind.itemsBefore(windowKept, current)
        }

        val result = session.ai.rewindApply(terminalId, effectiveReverseIndex, resolvedMessageId, fallbackText, restoreFiles)
        rewindSupport = result.support
        pending = emptyList()
        turnStartedAt = null
        isTurnRunning = false
        lastError = null

        // The reverted message and everything after it leave the timeline at once.
        val expectZeroTurns = result.remainingTurns == 0 || (preCutItems.isEmpty() && !structuredHasMore)
        applyLocalItemsCut(preCutItems)
        // Reset cached structured events so the fresh post-rewind window from the host is authoritative.
        structuredEvents.clear()
        oldestLoadedSeq = 0
        attachStructuredAI(forceModeSwitch = false, allowEmpty = expectZeroTurns)

        // Window-safe stale-reload guard: only trims against absolute `remainingTurns` when there are no older turns not loaded
        // (or when `remainingTurns == 0`), never slicing valid earlier turns out of a paginated tail window.
        val trimmed = ConversationRewind.trimToRemainingTurns(itemList.toList(), result.remainingTurns, structuredHasMore)
        if (trimmed.size != itemList.size) applyLocalItemsCut(trimmed)
        return ConversationRewind.recalledPrompt(fallbackText, result.prefillText)
    } finally {
        isReverting = false
    }
}

private fun ConversationModel.applyLocalItemsCut(remaining: List<TranscriptItem>) {
    setItems(remaining)
    itemsRevision += 1
    localItems.clear()
    val count = itemList.size
    toolItemIndexByCallID.entries.removeAll { it.value >= count }
    activePermission = null
    totalCount = itemList.size
    if (remaining.isEmpty() && !structuredHasMore) truncated = false
    rebuildTimelineEntries()
    lastUpdated = now()
}
