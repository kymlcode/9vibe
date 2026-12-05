import Foundation
import VibeTransport

/// Pure rewind ("Edit from here") rules, mirroring T3 Code's `useTimelineRewind.ts` + `chatViewSend.ts#rewindToMessage`:
/// - Reverting to a user message rewinds the chat to *before* that message: the message and every entry after it
///   leave the timeline; earlier turns stay untouched.
/// - The message text returns to the composer. An existing draft is kept and the recalled prompt is appended after
///   a blank line (`${currentPrompt}\n\n${restoredPrompt}`); an empty recalled prompt leaves the draft as it is.
public enum ConversationRewind {
    /// Timeline entry id of a transcript item (`TimelineEntry.message` uses `"m<id>"`).
    public static func entryID(for item: TerminalSession.TranscriptItem) -> String { "m\(item.id)" }

    /// Number of user turns in the transcript.
    public static func userTurnCount(_ items: [TerminalSession.TranscriptItem]) -> Int {
        items.reduce(0) { $0 + ($1.role == .user ? 1 : 0) }
    }

    /// 0-based oldest-first index of the user turn shown as `entryID`, or nil if it is not a user message.
    public static func forwardUserIndex(forEntryID entryID: String, in items: [TerminalSession.TranscriptItem]) -> Int? {
        var index = 0
        for item in items where item.role == .user {
            if Self.entryID(for: item) == entryID { return index }
            index += 1
        }
        return nil
    }

    /// 0-based newest-first index expected by the host's `ai:rewind` (`0` = newest user turn).
    public static func reverseUserIndex(forEntryID entryID: String, in items: [TerminalSession.TranscriptItem]) -> Int? {
        guard let forward = forwardUserIndex(forEntryID: entryID, in: items) else { return nil }
        return userTurnCount(items) - 1 - forward
    }

    /// User turns that survive rewinding to the user turn at `reverseIndex` (the turns strictly before it).
    public static func keptUserTurns(rewindingToReverseIndex reverseIndex: Int, in items: [TerminalSession.TranscriptItem]) -> Int {
        max(0, min(userTurnCount(items), userTurnCount(items) - 1 - reverseIndex))
    }

    /// The transcript strictly before the user turn number `keptUserTurns` (0-based, oldest first): that user message
    /// and everything after it are removed. Returns the input unchanged when there are not more turns than that.
    public static func itemsBefore(keptUserTurns: Int, in items: [TerminalSession.TranscriptItem]) -> [TerminalSession.TranscriptItem] {
        let keep = max(0, keptUserTurns)
        var seen = 0
        for (offset, item) in items.enumerated() where item.role == .user {
            if seen == keep { return Array(items[..<offset]) }
            seen += 1
        }
        return items
    }

    /// True when a transcript still shows turns a rewind keeping `keptUserTurns` turns removed (e.g. a stale reload).
    public static func showsRemovedTurns(_ items: [TerminalSession.TranscriptItem], keptUserTurns: Int) -> Bool {
        userTurnCount(items) > max(0, keptUserTurns)
    }

    /// The transcript strictly before the exact entry `entryID`: that message and everything after it are removed.
    /// Window-safe: works identically whether `items` holds the entire session or a tail window.
    public static func itemsBefore(entryID: String, in items: [TerminalSession.TranscriptItem]) -> [TerminalSession.TranscriptItem] {
        guard let cutIndex = items.firstIndex(where: { Self.entryID(for: $0) == entryID }) else {
            return items
        }
        return Array(items[..<cutIndex])
    }

    /// Resolves a timeline user message against host `ai:rewind` points, preferring exact index + text match and
    /// falling back to nearest matching preview if synthetic/filtered turns shifted indices.
    public static func matchRewindPoint(
        reverseIndex: Int,
        timelineText: String,
        in points: [RemoteAI.RewindPoint]
    ) -> (point: RemoteAI.RewindPoint, forwardIndex: Int, reverseIndex: Int)? {
        guard !points.isEmpty else { return nil }
        let expectedForward = points.count - 1 - reverseIndex
        if expectedForward >= 0 && expectedForward < points.count {
            let candidate = points[expectedForward]
            if previewMatches(timelineText: timelineText, pointPreview: candidate.preview) {
                return (candidate, expectedForward, reverseIndex)
            }
        }
        let normalizedTarget = normalizeForMatch(timelineText)
        if !normalizedTarget.isEmpty {
            let ranked = points.enumerated().filter { _, p in
                previewMatches(timelineText: timelineText, pointPreview: p.preview)
            }.sorted { lhs, rhs in
                abs(lhs.offset - expectedForward) < abs(rhs.offset - expectedForward)
            }
            if let best = ranked.first {
                return (best.element, best.offset, points.count - 1 - best.offset)
            }
        }
        guard expectedForward >= 0 && expectedForward < points.count else { return nil }
        return (points[expectedForward], expectedForward, reverseIndex)
    }

    /// Window-safe post-reload guard:
    /// - When `remainingTurns == 0`, the conversation was rewound before its very first turn (`[]`).
    /// - When `!hasMoreOlderTurns`, `items` holds the complete conversation so `remainingTurns` is exact.
    /// - When `hasMoreOlderTurns` is true (`items` is a tail window of an older multi-turn chat), NEVER slice `items`
    ///   using a window-local turn count — doing so previously scrambled or blanked long sessions!
    public static func trimToRemainingTurns(
        _ items: [TerminalSession.TranscriptItem],
        remainingTurns: Int?,
        hasMoreOlderTurns: Bool
    ) -> [TerminalSession.TranscriptItem] {
        guard let remaining = remainingTurns else { return items }
        if remaining <= 0 {
            return itemsBefore(keptUserTurns: 0, in: items)
        }
        guard !hasMoreOlderTurns else { return items }
        if showsRemovedTurns(items, keptUserTurns: remaining) {
            return itemsBefore(keptUserTurns: remaining, in: items)
        }
        return items
    }

    private static func previewMatches(timelineText: String, pointPreview: String) -> Bool {
        let a = normalizeForMatch(timelineText)
        let b = normalizeForMatch(pointPreview)
        guard !a.isEmpty, !b.isEmpty else { return true }
        let prefixLen = min(48, min(a.count, b.count))
        return a.prefix(prefixLen) == b.prefix(prefixLen)
    }

    private static func normalizeForMatch(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The prompt recalled from the reverted message: the timeline's own text (T3 `recallComposerMessage(message)`),
    /// falling back to the CLI's copy from the host when the timeline has none.
    public static func recalledPrompt(timelineText: String, hostPrefill: String) -> String {
        timelineText.isEmpty ? hostPrefill : timelineText
    }

    /// The composer text after a rewind (T3 `rewindToMessage`): keep the current draft, append the recalled prompt.
    public static func composerPrompt(currentDraft: String, recalled: String) -> String {
        if recalled.isEmpty { return currentDraft }
        if currentDraft.isEmpty { return recalled }
        return "\(currentDraft)\n\n\(recalled)"
    }
}
