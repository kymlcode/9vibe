import XCTest
@testable import VibeProtocol

final class ApiKeyTests: XCTestCase {
    func testFullKeySplitsIntoHeadAndTail() throws {
        let k = try XCTUnwrap(ApiKey.parse("sk-abcd1234-qrstuvwx-mnpqrstu"))
        XCTAssertEqual(k.head, "sk-abcd1234-qrstuvwx")
        XCTAssertEqual(k.tail, "mnpqrstu")
        XCTAssertTrue(k.hasTail)
    }

    func testBareHeadHasNoTail() throws {
        let k = try XCTUnwrap(ApiKey.parse("sk-abcd1234-qrstuvwx"))
        XCTAssertEqual(k.head, "sk-abcd1234-qrstuvwx")
        XCTAssertNil(k.tail)
    }

    func testWhitespaceAndCaseAreForgiven() {
        XCTAssertEqual(ApiKey.parse("  SK-ABCD1234-QRSTUVWX-MNPQRSTU \n")?.tail, "mnpqrstu")
    }

    /// Rows come from the HOST's own generator and validators (shared/vectors/<set>/apikeys.json).
    func testAgreesWithTheHostOnEveryGeneratedAndInvalidKey() throws {
        struct Row: Decodable { let key: String; let valid: Bool; let head: String?; let tail: String? }
        struct File: Decodable { let rows: [Row] }
        for set in ["9vibe", "upstream"] {
            let file: File = try Vectors.load(set, "apikeys")
            XCTAssertGreaterThan(file.rows.count, 200)
            XCTAssertTrue(file.rows.contains { $0.valid && $0.tail != nil } && file.rows.contains { $0.valid && $0.tail == nil } && file.rows.contains { !$0.valid })
            for row in file.rows {
                let parsed = ApiKey.parse(row.key)
                if row.valid {
                    XCTAssertEqual(parsed?.head, row.head, "\(set): \(row.key)")
                    XCTAssertEqual(parsed?.tail, row.tail, "\(set): \(row.key)")
                } else {
                    // The host is case-sensitive; we fold case on purpose, so uppercase input is the one allowed difference.
                    if row.key != row.key.lowercased(), ApiKey.parse(row.key.lowercased()) != nil { continue }
                    XCTAssertNil(parsed, "\(set): \(row.key)")
                }
            }
        }
    }

    func testTheHostsRealGeneratorOutputAlwaysParses() {
        // The host draws rand8 from this alphabet and the machine id from [a-z0-9]; any such key must be accepted.
        let alphabet = Array("abcdefghijklmnpqrstuvwxyz123456789")
        let machine = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        for _ in 0..<500 {
            func r(_ a: [Character]) -> String { String((0..<8).map { _ in a.randomElement()! }) }
            let key = "sk-\(r(machine))-\(r(alphabet))-\(r(alphabet))"
            XCTAssertNotNil(ApiKey.parse(key), key)
        }
    }

    func testRejectsWhatTheHostRejects() {
        let bad = [
            "", "sk-", "sk-abcd1234", "sk-abcd1234-qrstuvwx-mnpqrstu-extra",
            "sk-abcd123-qrstuvwx-mnpqrstu",          // machine id 7 chars
            "sk-abcd1234-qrstuvw-mnpqrstu",          // keyId 7 chars
            "sk-abcd1234-qrstuvwx-mnpqrst",          // tail 7 chars
            "sk-abcd1234-qrstuvwo-mnpqrstu",         // 'o' is not in the alphabet
            "sk-abcd1234-qrstuv0x-mnpqrstu",         // '0' is not in the alphabet
            "sk-abcd1234-qrstuvwx-mnpqrst!",         // symbol
            "pk-abcd1234-qrstuvwx-mnpqrstu",         // wrong prefix
            "sk-abcd1234-abcd-0123ab",               // legacy v1 shape sk-{machine8}-{id4}-{crc6}
            "sk--qrstuvwx-mnpqrstu", "sk-abcd1234--mnpqrstu",
        ]
        for s in bad { XCTAssertNil(ApiKey.parse(s), s) }
    }

    func testMachineIdMayContainOAndZeroButTheRandomPartsMayNot() {
        XCTAssertNotNil(ApiKey.parse("sk-o0o0o0o0-qrstuvwx-mnpqrstu"))
        XCTAssertNil(ApiKey.parse("sk-abcd1234-0rstuvwx-mnpqrstu"))
    }

    func testMaskedDisplayNeverShowsATail() {
        XCTAssertEqual(ApiKey.masked(head: "sk-abcd1234-qrstuvwx"), "sk-abcd1234-qrstuvwx")
        XCTAssertEqual(ApiKey.masked(head: "sk-abcd1234-qrstuvwx-mnpqrstu"), "sk-••••••••", "a full key is not displayed")
        XCTAssertEqual(ApiKey.masked(head: "garbage"), "sk-••••••••")
    }
}
