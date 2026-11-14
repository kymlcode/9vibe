import XCTest
@testable import VibeProtocol

final class PairingInputTests: XCTestCase {
    private struct Row: Decodable {
        struct Parsed: Decodable { let tempKey: String; let tail: String?; let fp2: String? }
        let input: String
        let parsed: Parsed?
    }
    private struct File: Decodable { let rows: [Row] }

    /// Every row's expected value is what the WEB client's own parser answered (shared/tools/gen-vectors.mjs).
    func testAgreesWithTheWebParserOnEveryRow() throws {
        let file: File = try Vectors.load("9vibe", "pairing")
        XCTAssertGreaterThan(file.rows.count, 600)
        XCTAssertGreaterThan(file.rows.filter { $0.parsed?.fp2 != nil }.count, 500, "mostly full 10-character codes")
        XCTAssertGreaterThan(file.rows.filter { $0.parsed != nil && $0.parsed?.tail == nil }.count, 3, "bare temp keys")
        XCTAssertGreaterThan(file.rows.filter { $0.parsed == nil }.count, 10, "refused inputs")
        for row in file.rows {
            let got = PairingInput.parse(row.input)
            let want = row.parsed.map { PairingInput(tempKey: $0.tempKey, tail: $0.tail, fp2: $0.fp2) }
            XCTAssertEqual(got, want, "input: \(row.input.debugDescription)")
        }
    }

    func testTheHostCodeSplitsIntoThreeParts() {
        XCTAssertEqual(PairingInput.parse("abcdefxyrp"), PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: "RP"))
        XCTAssertEqual(PairingInput.parse("ABCDEF-XY-RP"), PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: "RP"))
        XCTAssertEqual(PairingInput.parse("https://9vibe.cc/login?k=ABCDEF#ABCDEFXYRP"), PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: "RP"))
    }

    func testAnOldHostCodeHasNoFingerprint() {
        XCTAssertEqual(PairingInput.parse("ABCDEFXY"), PairingInput(tempKey: "ABCDEF", tail: "XY", fp2: nil))
    }

    func testRefusesWhatTheHostNeverMints() {
        for bad in ["", "ABCDEFXYIO", "ABCDEFXY01", "ABCDEFXYR", "ABCDEFXYRPQ", "ABCDE0XY", "sk-abcd1234-qrstuvwx-mnpqrstu"] {
            XCTAssertNil(PairingInput.parse(bad), bad)
        }
    }

    /// Foundation's whitespace set and JavaScript's differ at U+FEFF (JS trims it) and U+0085 (only Foundation does).
    func testTrimsLikeJavaScript() {
        XCTAssertNotNil(PairingInput.parse("\u{FEFF}ABCDEFXYRP\u{FEFF}"))
        XCTAssertNil(PairingInput.parse("\u{85}ABCDEFXYRP"))
    }
}
