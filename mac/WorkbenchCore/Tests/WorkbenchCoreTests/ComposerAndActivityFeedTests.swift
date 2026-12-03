import XCTest
import VibeTransport
@testable import WorkbenchCore

final class ComposerAndActivityFeedTests: XCTestCase {
    // MARK: - ComposerMarkdown (1:1 T3 Code port)

    func testOrderedListContinuationAndSiblingRenumbering() {
        let text = "1. First\n2. Second"
        // Caret right after "First" (index 8) with Shift+Enter (plainEnter: false)
        let edit = ComposerMarkdown.listContinuationForNewline(
            in: text,
            selection: NSRange(location: 8, length: 0),
            plainEnter: false
        )
        XCTAssertNotNil(edit)
        let updated = edit!.applying(to: text)
        XCTAssertEqual(updated, "1. First\n2. \n3. Second")
        XCTAssertEqual(edit!.selectedRange, NSRange(location: 12, length: 0))
    }

    func testEmptyListMarkerExitOnEnter() {
        let text = "- First\n- "
        let edit = ComposerMarkdown.listContinuationForNewline(
            in: text,
            selection: NSRange(location: (text as NSString).length, length: 0),
            plainEnter: true
        )
        XCTAssertNotNil(edit)
        XCTAssertEqual(edit!.applying(to: text), "- First\n")
    }

    func testTaskAndBlockquoteContinuation() {
        let task = "- [x] Done"
        let tEdit = ComposerMarkdown.listContinuationForNewline(
            in: task,
            selection: NSRange(location: (task as NSString).length, length: 0),
            plainEnter: false
        )
        XCTAssertEqual(tEdit?.applying(to: task), "- [x] Done\n- [ ] ")

        let quote = "> Quoted line"
        let qEdit = ComposerMarkdown.listContinuationForNewline(
            in: quote,
            selection: NSRange(location: (quote as NSString).length, length: 0),
            plainEnter: false
        )
        XCTAssertEqual(qEdit?.applying(to: quote), "> Quoted line\n> ")
    }

    func testTabIndentAndShiftTabOutdentInList() {
        let text = "- Parent\n- Child"
        let childEnd = (text as NSString).length
        let indentEdit = ComposerMarkdown.indentForTab(
            in: text,
            selection: NSRange(location: childEnd, length: 0)
        )
        XCTAssertNotNil(indentEdit)
        let indented = indentEdit!.applying(to: text)
        XCTAssertEqual(indented, "- Parent\n  - Child")

        let outdentEdit = ComposerMarkdown.outdentForShiftTab(
            in: indented,
            selection: indentEdit!.selectedRange
        )
        XCTAssertNotNil(outdentEdit)
        XCTAssertEqual(outdentEdit!.applying(to: indented), text)
    }

    func testFencedCodeBlockNewlinePreservesIndent() {
        let text = "```swift\n    let x = 1\n```"
        let pos = ("```swift\n    let x = 1" as NSString).length
        XCTAssertTrue(ComposerMarkdown.isInsideFencedCodeBlock(in: text, cursorUTF16: pos))
        let edit = ComposerMarkdown.listContinuationForNewline(
            in: text,
            selection: NSRange(location: pos, length: 0),
            plainEnter: true
        )
        XCTAssertNotNil(edit)
        XCTAssertEqual(edit!.applying(to: text), "```swift\n    let x = 1\n    \n```")
    }

    func testToggleInlineWrapAndSurroundSelection() {
        let text = "hello world"
        let sel = NSRange(location: 6, length: 5) // "world"
        let boldEdit = ComposerMarkdown.toggleInlineWrap(in: text, selection: sel, marker: "**")
        let bolded = boldEdit.applying(to: text)
        XCTAssertEqual(bolded, "hello **world**")
        XCTAssertEqual(boldEdit.selectedRange, NSRange(location: 8, length: 5))

        // Toggling again unwraps cleanly
        let unwrapEdit = ComposerMarkdown.toggleInlineWrap(in: bolded, selection: boldEdit.selectedRange, marker: "**")
        XCTAssertEqual(unwrapEdit.applying(to: bolded), "hello world")

        // Auto-surround selection with backtick
        let surround = ComposerMarkdown.surroundSelection(in: text, selection: sel, typedCharacter: "`")
        XCTAssertEqual(surround?.applying(to: text), "hello `world`")
    }

    func testStyleSpansFindsHeadingsInlineCodeBoldAndCodeBlocks() {
        let md = "# Title\nUse **bold** and `code` here\n```\nlet a = 1\n```"
        let spans = ComposerMarkdown.styleSpans(in: md)
        XCTAssertTrue(spans.contains { if case .heading(level: 1) = $0.kind { return true } else { return false } })
        XCTAssertTrue(spans.contains { $0.kind == .bold })
        XCTAssertTrue(spans.contains { $0.kind == .inlineCode })
        XCTAssertTrue(spans.contains { $0.kind == .codeBlock })
    }

    // MARK: - ActivityFeedModel & WorkLogGroup (1:1 T3 Code port)

    func testWorkLogFormatElapsed() {
        XCTAssertEqual(WorkLogGroup.formatElapsed(seconds: 0), "0s")
        XCTAssertEqual(WorkLogGroup.formatElapsed(seconds: 42.8), "42s")
        XCTAssertEqual(WorkLogGroup.formatElapsed(seconds: 60), "1m")
        XCTAssertEqual(WorkLogGroup.formatElapsed(seconds: 125), "2m 5s")
        XCTAssertEqual(WorkLogGroup.formatElapsed(seconds: 3660), "1h 1m")
    }

    func testExtractTaskProgressFromTodoWriteAndIncrementalTaskTools() {
        let todoRaw = """
        {"todos":[
          {"id":"1","content":"Read codebase","status":"completed"},
          {"id":"2","content":"Implement feature","activeForm":"Implementing feature","status":"in_progress"},
          {"id":"3","content":"Run tests","status":"pending"}
        ]}
        """
        let items: [TerminalSession.TranscriptItem] = [
            .init(id: 1, role: .tool, title: "TodoWrite", text: "TodoWrite", rawInput: todoRaw)
        ]
        let steps = ActivityFeedParser.extractTaskProgress(from: items)
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[0].status, .completed)
        XCTAssertEqual(steps[1].status, .inProgress)
        XCTAssertEqual(steps[1].displayText, "Implementing feature")
        XCTAssertEqual(steps[2].status, .pending)

        // Incremental TaskCreate + TaskUpdate
        let incItems: [TerminalSession.TranscriptItem] = [
            .init(id: 10, role: .tool, title: "TaskCreate", text: "", rawInput: #"{"id":"t1","subject":"Build app","status":"in_progress"}"#),
            .init(id: 11, role: .tool, title: "TaskUpdate", text: "", rawInput: #"{"taskId":"t1","status":"completed"}"#)
        ]
        let incSteps = ActivityFeedParser.extractTaskProgress(from: incItems)
        XCTAssertEqual(incSteps.count, 1)
        XCTAssertEqual(incSteps[0].status, .completed)

        // Current-turn scoping + settling `.inProgress` when turn stops (`todo_list` Codex tool included)
        let multiTurnItems: [TerminalSession.TranscriptItem] = [
            .init(id: 20, role: .user, text: "Old turn"),
            .init(id: 21, role: .tool, title: "TodoWrite", text: "", rawInput: todoRaw),
            .init(id: 22, role: .assistant, text: "Done old turn"),
            .init(id: 23, role: .user, text: "New turn with no tasks"),
            .init(id: 24, role: .assistant, text: "Plain answer")
        ]
        XCTAssertTrue(ActivityFeedParser.extractCurrentTurnTaskProgress(from: multiTurnItems, isTurnActive: false).isEmpty)

        let stoppedTurnItems: [TerminalSession.TranscriptItem] = [
            .init(id: 30, role: .user, text: "Run task"),
            .init(id: 31, role: .tool, title: "todo_list", text: "", rawInput: todoRaw)
        ]
        let settledSteps = ActivityFeedParser.extractCurrentTurnTaskProgress(from: stoppedTurnItems, isTurnActive: false)
        XCTAssertEqual(settledSteps.map(\.status), [.completed, .pending, .pending])
        let liveSteps = ActivityFeedParser.extractCurrentTurnTaskProgress(from: stoppedTurnItems, isTurnActive: true)
        XCTAssertEqual(liveSteps.map(\.status), [.completed, .inProgress, .pending])
    }

    func testBuildActivityFeedGroupsWorkLogAndExtractsProposedPlan() {
        let items: [TerminalSession.TranscriptItem] = [
            .init(id: 1, role: .user, text: "Design plan", timestamp: 1_000),
            .init(id: 2, role: .thinking, text: "Analyzing architecture", timestamp: 1_500),
            .init(id: 3, role: .tool, title: "Read", text: "Read File.swift", timestamp: 3_000),
            .init(id: 4, role: .assistant, text: "Here is the plan:\n<proposed_plan>\n# Refactor Plan\n1. Step one\n</proposed_plan>", timestamp: 8_000)
        ]
        let entries = TimelineEntry.buildActivityFeed(items, isTurnRunning: false)
        // Expected: .message(user), .workLog([thinking, tool]), .message(assistant stripped), .plan(Refactor Plan)
        XCTAssertEqual(entries.count, 4)
        if case .workLog(let group) = entries[1] {
            XCTAssertEqual(group.items.count, 2)
            XCTAssertEqual(group.thinkingCount, 1)
            XCTAssertEqual(group.toolCount, 1)
            XCTAssertFalse(group.isRunning)
            XCTAssertEqual(group.completedDurationSeconds ?? 0, 6.5, accuracy: 0.1)
        } else {
            XCTFail("Expected .workLog entry at index 1")
        }
        if case .plan(let plan) = entries[3] {
            XCTAssertEqual(plan.title, "Refactor Plan")
            XCTAssertTrue(plan.markdown.contains("Step one"))
        } else {
            XCTFail("Expected .plan entry at index 3")
        }
    }
}
