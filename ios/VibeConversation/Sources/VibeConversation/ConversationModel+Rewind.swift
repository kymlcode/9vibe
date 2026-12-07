import Foundation
import VibeTransport

// Going back to before an earlier message, also with the files as they were then.
extension ConversationModel {
    /// All 8 AI chat engines support conversation rewind (native CLI cut for claude/codex/opencode/omp,
    /// plus host transcript/history rollback & Git file restore across antigravity/pi/devin/hermes).
    private static let rewindableEngines: Set<String> = [
        "claude", "codex", "opencode", "antigravity", "omp", "pi", "devin", "hermes"
    ]

    public var supportsConversationRewind: Bool {
        if let cached = rewindSupport, cached.conversation { return true }
        if let eng = engineId { return Self.rewindableEngines.contains(eng) }
        return source == .transcript
    }

    /// Computes the 0-based reverse turn index expected by host `ai:rewind` (`0` = newest user turn).
    public func reverseUserIndex(forEntryID entryID: String) -> Int? {
        ConversationRewind.reverseUserIndex(forEntryID: entryID, in: items)
    }

    public func refreshRewindSupport() async {
        guard let session, session.isConnected, isStructuredAI else { return }
        if let res = try? await session.ai.rewindList(sessionId: terminalID) {
            rewindSupport = res.support
        }
    }

    public struct RewindCapability: Equatable, Sendable {
        public let canRevertConversation: Bool
        public let canRevertFiles: Bool
        public let targetMessageId: String?
        public let resolvedReverseIndex: Int
        public let reason: String?

        public init(
            canRevertConversation: Bool,
            canRevertFiles: Bool,
            targetMessageId: String? = nil,
            resolvedReverseIndex: Int,
            reason: String? = nil
        ) {
            self.canRevertConversation = canRevertConversation
            self.canRevertFiles = canRevertFiles
            self.targetMessageId = targetMessageId
            self.resolvedReverseIndex = resolvedReverseIndex
            self.reason = reason
        }
    }

    /// Queries the host non-destructively for exact rewind + file-checkpoint availability for a specific user turn.
    /// IMPORTANT: Never calls `setSessionMode("ui")` or `ai:create` before confirmation, so opening and cancelling
    /// `"Edit from here?"` leaves a running PTY session completely untouched.
    public func inspectRewindCapability(
        reverseIndex: Int,
        timelineText: String = ""
    ) async -> RewindCapability {
        guard let session, session.isConnected else {
            return RewindCapability(
                canRevertConversation: false,
                canRevertFiles: false,
                resolvedReverseIndex: reverseIndex,
                reason: AppText.string("Not connected to the computer.")
            )
        }
        guard let eng = engineId, Self.rewindableEngines.contains(eng) else {
            return RewindCapability(
                canRevertConversation: false,
                canRevertFiles: false,
                resolvedReverseIndex: reverseIndex,
                reason: AppText.string("This agent does not support rewinding conversation turns yet.")
            )
        }
        do {
            let (support, points) = try await session.ai.rewindList(sessionId: terminalID)
            rewindSupport = support
            guard support.conversation else {
                return RewindCapability(
                    canRevertConversation: false,
                    canRevertFiles: false,
                    resolvedReverseIndex: reverseIndex,
                    reason: support.how.isEmpty ? AppText.string("Conversation rewind is not supported.") : support.how
                )
            }
            if let matched = ConversationRewind.matchRewindPoint(
                reverseIndex: reverseIndex,
                timelineText: timelineText,
                in: points
            ) {
                let realMsgID = matched.point.messageId.hasPrefix("disk-") ? nil : matched.point.messageId
                return RewindCapability(
                    canRevertConversation: true,
                    canRevertFiles: matched.point.hasFileCheckpoint,
                    targetMessageId: realMsgID,
                    resolvedReverseIndex: matched.reverseIndex,
                    reason: nil
                )
            }
            return RewindCapability(
                canRevertConversation: true,
                canRevertFiles: support.files,
                targetMessageId: nil,
                resolvedReverseIndex: reverseIndex,
                reason: nil
            )
        } catch {
            return RewindCapability(
                canRevertConversation: supportsConversationRewind,
                canRevertFiles: rewindSupport?.files ?? false,
                targetMessageId: nil,
                resolvedReverseIndex: reverseIndex,
                reason: nil
            )
        }
    }

    /// Rewinds the conversation (and optionally reverts files via CLI checkpoint or isolated Git checkpoint)
    /// to before the targeted user message, returning the restored prompt text for the composer.
    public func revertToUserMessage(
        entryID: String = "",
        reverseIndex: Int,
        targetMessageId: String? = nil,
        fallbackText: String,
        restoreFiles: Bool
    ) async throws -> String {
        guard let session, session.isConnected else { throw RemoteAI.AIError.notConnected }
        isReverting = true
        defer { isReverting = false }

        if !isStructuredAI && engineId != nil {
            let attached = await attachStructuredAI(forceModeSwitch: true)
            if !attached {
                throw RemoteAI.AIError.hostRefused(AppText.string("Could not attach structured AI session to rewind."))
            }
        }
        if isTurnRunning {
            try? await stopTurn()
            try? await Task.sleep(nanoseconds: 180_000_000)
        }

        // Resolve exact CLI messageId against the live attached session when available so index drift can never hit the wrong turn.
        var effectiveReverseIndex = reverseIndex
        var resolvedMessageId = targetMessageId
        if resolvedMessageId == nil,
           let (_, points) = try? await session.ai.rewindList(sessionId: terminalID),
           let matched = ConversationRewind.matchRewindPoint(
               reverseIndex: reverseIndex,
               timelineText: fallbackText,
               in: points
           ) {
            effectiveReverseIndex = matched.reverseIndex
            if !matched.point.messageId.hasPrefix("disk-") {
                resolvedMessageId = matched.point.messageId
            }
        }

        // Cut the pre-rewind local window right before the targeted turn for immediate T3 Code visual feedback.
        let preCutItems: [TerminalSession.TranscriptItem]
        if !entryID.isEmpty, items.contains(where: { ConversationRewind.entryID(for: $0) == entryID }) {
            preCutItems = ConversationRewind.itemsBefore(entryID: entryID, in: items)
        } else {
            let windowKept = ConversationRewind.keptUserTurns(rewindingToReverseIndex: effectiveReverseIndex, in: items)
            preCutItems = ConversationRewind.itemsBefore(keptUserTurns: windowKept, in: items)
        }

        let result = try await session.ai.rewindApply(
            sessionId: terminalID,
            index: effectiveReverseIndex,
            messageId: resolvedMessageId,
            expectedText: fallbackText,
            files: restoreFiles
        )
        rewindSupport = result.support
        pending.removeAll()
        turnStartedAt = nil
        isTurnRunning = false
        lastError = nil

        // T3 Code: the reverted message and everything after it leave the timeline at once.
        let expectZeroTurns = (result.remainingTurns == 0) || (preCutItems.isEmpty && !structuredHasMore)
        applyLocalItemsCut(preCutItems)
        // Reset cached structured events so the fresh post-rewind window from the host is authoritative.
        structuredEvents.removeAll()
        oldestLoadedSeq = 0
        await attachStructuredAI(forceModeSwitch: false, allowEmpty: expectZeroTurns)

        // Window-safe stale-reload guard: only trims against absolute `remainingTurns` when `!structuredHasMore`
        // (or when `remainingTurns == 0`), NEVER slicing valid earlier turns out of a paginated tail window!
        let trimmed = ConversationRewind.trimToRemainingTurns(
            items,
            remainingTurns: result.remainingTurns,
            hasMoreOlderTurns: structuredHasMore
        )
        if trimmed.count != items.count {
            applyLocalItemsCut(trimmed)
        }
        return ConversationRewind.recalledPrompt(timelineText: fallbackText, hostPrefill: result.prefillText)
    }

    private func applyLocalItemsCut(_ remainingItems: [TerminalSession.TranscriptItem]) {
        items = remainingItems
        itemsRevision &+= 1
        localItems.removeAll()
        let count = items.count
        toolItemIndexByCallID = toolItemIndexByCallID.filter { $0.value < count }
        activePermission = nil
        totalCount = items.count
        if remainingItems.isEmpty && !structuredHasMore {
            truncated = false
        }
        rebuildTimelineEntries()
        lastUpdated = Date()
    }
}
