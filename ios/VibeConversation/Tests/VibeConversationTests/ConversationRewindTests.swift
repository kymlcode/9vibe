import XCTest
import VibeTransport
@testable import VibeConversation

/// T3 Code "Edit from here" semantics (`useTimelineRewind.ts`, `chatViewSend.ts#rewindToMessage`).
final class ConversationRewindTests: XCTestCase {
    private typealias Item = TerminalSession.TranscriptItem

    /// u1 a1 t1 u2 th2 a2 u3 a3
    private let transcript: [Item] = [
        Item(id: 1, role: .user, text: "first"),
        Item(id: 2, role: .assistant, text: "answer 1"),
        Item(id: 3, role: .tool, title: "Edit", text: "a.swift"),
        Item(id: 4, role: .user, text: "second"),
        Item(id: 5, role: .thinking, text: "hmm"),
        Item(id: 6, role: .assistant, text: "answer 2"),
        Item(id: 7, role: .user, text: "third"),
        Item(id: 8, role: .assistant, text: "answer 3"),
    ]

    func testUserIndexesMatchHostRewindConvention() {
        XCTAssertEqual(ConversationRewind.userTurnCount(transcript), 3)
        XCTAssertEqual(ConversationRewind.forwardUserIndex(forEntryID: "m1", in: transcript), 0)
        XCTAssertEqual(ConversationRewind.forwardUserIndex(forEntryID: "m7", in: transcript), 2)
        // ai:rewind index 0 = newest user turn.
        XCTAssertEqual(ConversationRewind.reverseUserIndex(forEntryID: "m7", in: transcript), 0)
        XCTAssertEqual(ConversationRewind.reverseUserIndex(forEntryID: "m4", in: transcript), 1)
        XCTAssertEqual(ConversationRewind.reverseUserIndex(forEntryID: "m1", in: transcript), 2)
        // Not a user message / unknown entry.
        XCTAssertNil(ConversationRewind.reverseUserIndex(forEntryID: "m2", in: transcript))
        XCTAssertNil(ConversationRewind.reverseUserIndex(forEntryID: "m99", in: transcript))
    }

    func testRewindDropsTheEditedMessageAndEverythingAfterIt() {
        // Edit "second" (reverse index 1): only turn 1 survives, including its tool step.
        let kept = ConversationRewind.keptUserTurns(rewindingToReverseIndex: 1, in: transcript)
        XCTAssertEqual(kept, 1)
        let after = ConversationRewind.itemsBefore(keptUserTurns: kept, in: transcript)
        XCTAssertEqual(after.map(\.id), [1, 2, 3])

        // Edit the newest message: everything before it stays.
        let keptNewest = ConversationRewind.keptUserTurns(rewindingToReverseIndex: 0, in: transcript)
        XCTAssertEqual(ConversationRewind.itemsBefore(keptUserTurns: keptNewest, in: transcript).map(\.id), [1, 2, 3, 4, 5, 6])

        // Edit the very first message: the chat becomes empty.
        let keptFirst = ConversationRewind.keptUserTurns(rewindingToReverseIndex: 2, in: transcript)
        XCTAssertEqual(keptFirst, 0)
        XCTAssertTrue(ConversationRewind.itemsBefore(keptUserTurns: keptFirst, in: transcript).isEmpty)
    }

    func testLeadingNonUserItemsSurviveRewindToFirstTurn() {
        let withPreamble = [Item(id: 0, role: .terminal, text: "/status")] + transcript
        XCTAssertEqual(ConversationRewind.itemsBefore(keptUserTurns: 0, in: withPreamble).map(\.id), [0])
    }

    func testStaleReloadDetectionAndIdempotentTruncation() {
        // Host log already rewound to 1 turn: nothing to fix.
        let rewound = Array(transcript.prefix(3))
        XCTAssertFalse(ConversationRewind.showsRemovedTurns(rewound, keptUserTurns: 1))
        XCTAssertEqual(ConversationRewind.itemsBefore(keptUserTurns: 1, in: rewound).map(\.id), [1, 2, 3])
        // Host log still shows the cut turns: re-apply the cut.
        XCTAssertTrue(ConversationRewind.showsRemovedTurns(transcript, keptUserTurns: 1))
        // Out-of-range reverse index never keeps negative or extra turns.
        XCTAssertEqual(ConversationRewind.keptUserTurns(rewindingToReverseIndex: 10, in: transcript), 0)
        XCTAssertEqual(ConversationRewind.keptUserTurns(rewindingToReverseIndex: -5, in: transcript), 3)
    }

    func testRecalledPromptPrefersTimelineTextThenHostCopy() {
        XCTAssertEqual(ConversationRewind.recalledPrompt(timelineText: "second", hostPrefill: "second (cli)"), "second")
        XCTAssertEqual(ConversationRewind.recalledPrompt(timelineText: "", hostPrefill: "from cli"), "from cli")
    }

    func testComposerPromptKeepsDraftAndAppendsRecalledPrompt() {
        XCTAssertEqual(ConversationRewind.composerPrompt(currentDraft: "", recalled: "second"), "second")
        XCTAssertEqual(ConversationRewind.composerPrompt(currentDraft: "wip", recalled: "second"), "wip\n\nsecond")
        XCTAssertEqual(ConversationRewind.composerPrompt(currentDraft: "wip", recalled: ""), "wip")
    }

    func testWindowedTailRewindNeverScramblesOrBlanksSurvivingTurns() {
        // Simulate a 30-turn conversation where the reloaded tail window holds u22..u25 (4 turns),
        // after rewinding u26 (so 26 turns survive on disk, `hasMoreOlderTurns = true`).
        let reloadedWindow: [Item] = [
            Item(id: 1000080, role: .user, text: "u22"),
            Item(id: 1000081, role: .assistant, text: "a22"),
            Item(id: 1000082, role: .user, text: "u23"),
            Item(id: 1000083, role: .assistant, text: "a23"),
            Item(id: 1000084, role: .user, text: "u24"),
            Item(id: 1000085, role: .assistant, text: "a24"),
            Item(id: 1000086, role: .user, text: "u25"),
            Item(id: 1000087, role: .assistant, text: "a25"),
        ]
        // Previously, window-local `keptTurns` (e.g. 0 or 1) wiped `reloadedWindow` to `[]` or `[u22]`.
        let preserved = ConversationRewind.trimToRemainingTurns(
            reloadedWindow,
            remainingTurns: 26,
            hasMoreOlderTurns: true
        )
        XCTAssertEqual(preserved, reloadedWindow)

        // Exact entryID cut slices strictly at the clicked bubble regardless of window offset.
        XCTAssertEqual(
            ConversationRewind.itemsBefore(entryID: "m1000084", in: reloadedWindow).map(\.text),
            ["u22", "a22", "u23", "a23"]
        )

        // Rewinding the very first turn of the entire conversation (`remainingTurns == 0`) empties cleanly.
        XCTAssertTrue(
            ConversationRewind.trimToRemainingTurns(reloadedWindow, remainingTurns: 0, hasMoreOlderTurns: false).isEmpty
        )
    }

    func testMatchRewindPointHandlesExactAndShiftedIndices() {
        let points: [RemoteAI.RewindPoint] = [
            .init(messageId: "uuid-0", preview: "init project", hasFileCheckpoint: true),
            .init(messageId: "uuid-1", preview: "synthetic injected turn", hasFileCheckpoint: false),
            .init(messageId: "uuid-2", preview: "fix timeline bug", hasFileCheckpoint: true),
            .init(messageId: "uuid-3", preview: "add unit tests", hasFileCheckpoint: false),
        ]
        // Client saw 3 visible turns (`init project`, `fix timeline bug`, `add unit tests`) and clicked `init project` (reverseIndex = 2),
        // which would naively land on `uuid-1` (`4 - 1 - 2 = 1`), but text matching resolves `uuid-0` (`reverseIndex = 3`)!
        let matched = ConversationRewind.matchRewindPoint(
            reverseIndex: 2,
            timelineText: "init project",
            in: points
        )
        XCTAssertEqual(matched?.point.messageId, "uuid-0")
        XCTAssertEqual(matched?.reverseIndex, 3)
        XCTAssertEqual(matched?.point.hasFileCheckpoint, true)
    }
}
