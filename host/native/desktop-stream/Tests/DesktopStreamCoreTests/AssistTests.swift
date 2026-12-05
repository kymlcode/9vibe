import XCTest
@testable import DesktopStreamCore

final class AssistTests: XCTestCase {
    private let small = CGRect(x: 10, y: 20, width: 14, height: 14)
    private let large = CGRect(x: 0, y: 0, width: 1500, height: 900)

    func testWhatAFingerWouldHit() {
        let window = ElementLook(role: "AXWindow", frame: large, hasChildren: true)
        func hit(_ chain: ElementLook...) -> HitTarget { HitTarget.of(chain + [window]) }
        XCTAssertEqual(hit(ElementLook(role: "AXButton", frame: small)), .control(small))
        // The icon in a button, the text in a row of a list.
        XCTAssertEqual(hit(ElementLook(role: "AXImage", frame: large), ElementLook(role: "AXButton", frame: small)), .control(small))
        XCTAssertEqual(hit(ElementLook(role: "AXStaticText", frame: large), ElementLook(role: "AXCell", frame: small)), .control(small))
        // A group that is a button without saying so.
        XCTAssertEqual(hit(ElementLook(role: "AXGroup", frame: small, canPress: true)), .control(small))
        // Plain text, also in a web page; a text to write in; an empty part of a window.
        XCTAssertEqual(hit(ElementLook(role: "AXStaticText", frame: small)), .background)
        XCTAssertEqual(hit(ElementLook(role: "AXStaticText", frame: small), ElementLook(role: "AXWebArea", frame: large, canPress: true, hasChildren: true)), .background)
        XCTAssertEqual(hit(ElementLook(role: "AXTextArea", frame: large, canPress: true)), .background)
        XCTAssertEqual(hit(ElementLook(role: "AXGroup", frame: large, hasChildren: true)), .background)
        XCTAssertEqual(hit(), .background)
        // An app that does not tell what it shows.
        XCTAssertEqual(hit(ElementLook(role: "AXGroup", frame: large)), .unknown)
        XCTAssertEqual(hit(ElementLook(role: "AXWebArea", frame: large)), .unknown)
        XCTAssertEqual(HitTarget.of([ElementLook(role: "AXWindow", frame: large)]), .unknown)
        XCTAssertEqual(HitTarget.of([]), .unknown)
        XCTAssertEqual(hit(ElementLook(role: "AXButton", frame: nil)), .unknown)
    }

    func testCaret() {
        let field = CGRect(x: 100, y: 100, width: 400, height: 60)
        XCTAssertTrue(Caret.isPlausible(CGRect(x: 120, y: 105, width: 0, height: 17), in: field))
        XCTAssertFalse(Caret.isPlausible(CGRect(x: 0, y: 0, width: 0, height: 17), in: field), "somewhere else")
        XCTAssertFalse(Caret.isPlausible(CGRect(x: 120, y: 105, width: 0, height: 0), in: field), "empty")
        XCTAssertFalse(Caret.isPlausible(CGRect(x: 100, y: 100, width: 400, height: 60), in: field), "the whole field")
        XCTAssertFalse(Caret.isPlausible(CGRect(x: 120, y: CGFloat.infinity, width: 0, height: 17), in: field))
        XCTAssertFalse(Caret.isPlausible(CGRect(x: 0, y: 0, width: 0, height: 17), in: nil))
        XCTAssertTrue(Caret.isPlausible(CGRect(x: 5, y: 5, width: 1, height: 17), in: nil))
    }

    func testWindowsAreListedAsTheyLie() {
        func window(_ id: Int, _ frame: CGRect?, minimized: Bool = false) -> WindowLook {
            WindowLook(id: id, app: "App", bundle: "b", title: "T", frame: frame, isMinimized: minimized)
        }
        let a = CGRect(x: 0, y: 0, width: 10, height: 10), b = CGRect(x: 5, y: 5, width: 10, height: 10)
        let list = WindowLook.ordered([(1, window(1, a, minimized: true)), (1, window(2, nil)), (1, window(3, a)), (2, window(4, b)), (2, window(5, CGRect(x: 1, y: 1, width: 1, height: 1)))],
                                      onScreen: [(2, b), (1, a.offsetBy(dx: 1, dy: 0)), (2, a)])
        XCTAssertEqual(list.map(\.id), [4, 3, 5, 1, 2])
        XCTAssertEqual(WindowLook.ordered((0..<200).map { (1, window($0, nil)) }, onScreen: []).count, WindowLook.maxCount)
        let fields = WindowLook(id: 3, app: "A", bundle: "b", title: String(repeating: "x", count: 500), frame: CGRect(x: 0.123, y: -5, width: 10, height: 10), isMinimized: false).fields
        XCTAssertEqual((fields["title"] as? String)?.count, WindowLook.maxTitle)
        XCTAssertEqual(fields["rect"] as? [Double], [0.1, -5, 10, 10])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(fields))
    }

    func testGeometryThatCannotBeWrittenOut() {
        XCTAssertTrue(CGRect(x: -3000, y: 10, width: 800, height: 600).isUsable)
        for bad in [CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1), CGRect(x: 0, y: CGFloat.infinity, width: 1, height: 1),
                    CGRect(x: 0, y: 0, width: 1e9, height: 1)] { XCTAssertFalse(bad.isUsable, "\(bad)") }
    }

    func testQuestions() {
        func command(_ fields: String) -> Command? { Command.parse(#"{"viewer":7,"# + fields + "}")?.command }
        XCTAssertEqual(command(#""op":"hit","x":-1920.5,"y":12"#), .hit(CGPoint(x: -1920.5, y: 12)))
        XCTAssertEqual(command(#""op":"typing","on":true"#), .typing(true))
        XCTAssertEqual(command(#""op":"windows""#), .windows)
        XCTAssertEqual(command(#""op":"show","window":12"#), .show(12))
        for bad in [#""op":"hit","x":1"#, #""op":"hit","x":1e9,"y":1"#, #""op":"typing""#, #""op":"show""#, #""op":"show","window":"1""#] { XCTAssertNil(command(bad), bad) }
    }
}
