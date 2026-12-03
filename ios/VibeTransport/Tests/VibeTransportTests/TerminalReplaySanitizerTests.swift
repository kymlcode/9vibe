import XCTest
@testable import VibeTransport

final class TerminalReplaySanitizerTests: XCTestCase {
    func testStripsQueriesEraseScrollbackAndClosesDec2026() {
        let dirty = [
            "\u{1B}[32mHello\u{1B}[0m",
            "\u{1B}[3J",
            "\u{1B}[6n",
            "\u{1B}[c",
            "\u{1B}[>0q",
            "\u{1B}[?2026$p",
            "\u{1B}[?u",
            "\u{1B}P$qm\u{1B}\\",
            "\u{1B}]10;?\u{07}",
            "\u{1B}]4;0;?;1;?\u{1B}\\",
            "\u{1B}[?2026hBody line"
        ].joined()

        let cleaned = String(decoding: TerminalReplaySanitizer.sanitize(Data(dirty.utf8)), as: UTF8.self)
        XCTAssertEqual(cleaned, "\u{1B}[32mHello\u{1B}[0m\u{1B}[?2026hBody line\u{1B}[?2026l")
    }

    func testPreservesPlainTextAndNormalColorsAndClosedDec2026() {
        let clean = "\u{1B}[1;36m❯\u{1B}[0m \u{1B}[?2026hRendered\u{1B}[?2026l\r\n"
        let input = Data(clean.utf8)
        XCTAssertEqual(TerminalReplaySanitizer.sanitize(input), input)
    }

    func testSessionTranscriptStartIndexDefaultAndExplicit() {
        let items = [
            TerminalSession.TranscriptItem(id: 10, role: .user, text: "hi"),
            TerminalSession.TranscriptItem(id: 11, role: .assistant, text: "hello")
        ]
        let inferred = TerminalSession.SessionTranscript(
            source: .transcript, agent: "claude", title: "Test",
            totalCount: 50, truncated: true, items: items
        )
        XCTAssertEqual(inferred.startIndex, 48)

        let explicit = TerminalSession.SessionTranscript(
            source: .transcript, agent: "claude", title: "Test",
            totalCount: 50, startIndex: 10, truncated: true, items: items
        )
        XCTAssertEqual(explicit.startIndex, 10)
    }
}
