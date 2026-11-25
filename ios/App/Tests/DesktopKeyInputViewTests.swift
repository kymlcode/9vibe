import UIKit
import XCTest
@testable import VibeApp

/// What an input method does to the view it types into (`setMarkedText` while the pinyin is being written, `insertText` when a
/// character is chosen), and what then reaches the computer. The calls are the documented ones of the text-input protocol; a
/// real Chinese keyboard on a device is NOT covered by these.
@MainActor
final class DesktopKeyInputViewTests: XCTestCase {
    var view: DesktopKeyInputView!
    var window: UIWindow!
    var sent: [String] = []
    var backspaces = 0
    var composing: [String] = []

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        view = DesktopKeyInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        window.addSubview(view)
        window.makeKeyAndVisible()
        view.onText = { [unowned self] in sent.append($0) }
        view.onBackspace = { [unowned self] in backspaces += 1 }
        view.onComposing = { [unowned self] in composing.append($0) }
        _ = view.becomeFirstResponder()
    }

    override func tearDown() async throws { view.resignFirstResponder(); view.removeFromSuperview(); window.isHidden = true }

    func compose(_ s: String) { view.setMarkedText(s, selectedRange: NSRange(location: (s as NSString).length, length: 0)) }

    func testPlainLettersAreSentAsTheyAreTyped() {
        view.insertText("h"); view.insertText("i")
        XCTAssertEqual(sent, ["h", "i"])
        XCTAssertEqual(view.text, "", "the view is emptied after each, so the next change is only new text")
    }

    func testPinyinBeingComposedIsNotSentOnlyTheChosenCharactersAre() {
        compose("n"); compose("ni"); compose("ni h"); compose("ni hao")
        XCTAssertEqual(sent, [], "half-typed pinyin must never reach the computer")
        XCTAssertEqual(composing.last, "ni hao", "but the person sees what they have typed")
        view.insertText("你好")                                       // the candidate was chosen
        XCTAssertEqual(sent, ["你好"])
        XCTAssertEqual(composing.last, "")
        XCTAssertEqual(view.text, "")
    }

    func testSeveralWordsInARow() {
        compose("zhong"); view.insertText("中")
        compose("wen"); view.insertText("文")
        XCTAssertEqual(sent, ["中", "文"])
    }

    func testBackspaceEditsTheCompositionAndOtherwiseGoesToTheComputer() {
        compose("ni")
        view.deleteBackward()
        XCTAssertEqual(backspaces, 0, "while composing, Backspace removes a letter of the pinyin")
        XCTAssertEqual(sent, [])
        view.unmarkText(); view.text = ""
        view.deleteBackward()
        XCTAssertEqual(backspaces, 1, "with nothing being composed, Backspace is the computer's")
    }

    func testReturnIsSentAsALineBreak() {
        view.insertText("\n")
        XCTAssertEqual(sent, ["\n"], "the session turns it into an Enter key press")
    }

    func testClosingTheKeyboardMidWordDropsTheWordInsteadOfTypingIt() {
        compose("nihao")
        view.resignFirstResponder()
        XCTAssertEqual(sent, [], "letters the person had not chosen must not appear in the computer")
        XCTAssertEqual(view.text, "")
        XCTAssertEqual(composing.last, "")
        _ = view.becomeFirstResponder()
        view.insertText("a")
        XCTAssertEqual(sent, ["a"], "and the next thing typed starts clean")
    }

    func testEmojiAndPastedTextAreSentWhole() {
        view.insertText("🙂")
        view.insertText("line one\nline two")
        XCTAssertEqual(sent, ["🙂", "line one\nline two"])
    }

    // MARK: - Built-in Pinyin & Japanese Romaji IME Engine

    func testPinyinEngineMultiSyllablePhrasesAndAbbreviations() {
        XCTAssertEqual(PinyinIMEEngine.formattedPreedit("nihao"), "ni'hao")
        let nihao = PinyinIMEEngine.candidates(for: "nihao")
        XCTAssertEqual(nihao.first?.text, "你好")
        XCTAssertEqual(nihao.first?.consumedChars, 5)

        let remoteDesktop = PinyinIMEEngine.candidates(for: "yuanchengzhuomian")
        XCTAssertEqual(remoteDesktop.first?.text, "远程桌面")
        XCTAssertEqual(remoteDesktop.first?.consumedChars, 17)
        // Prefix phrase "远程" should also be offered consuming only its 9 chars
        XCTAssertTrue(remoteDesktop.contains { $0.text == "远程" && $0.consumedChars == 9 })

        // First-letter abbreviation
        let abbr = PinyinIMEEngine.candidates(for: "nh")
        XCTAssertTrue(abbr.contains { $0.text == "你好" })

        // Partial initial syllable still surfaces common characters
        let partial = PinyinIMEEngine.candidates(for: "zh")
        XCTAssertFalse(partial.isEmpty)

        // Full-width Chinese punctuation mapping
        XCTAssertEqual(PinyinIMEEngine.chinesePunctuation(for: ","), "，")
        XCTAssertEqual(PinyinIMEEngine.chinesePunctuation(for: "."), "。")
        XCTAssertEqual(PinyinIMEEngine.chinesePunctuation(for: "?"), "？")
    }

    func testJapaneseRomajiEngineProducesHiraganaAndKatakana() {
        let kon = PinyinIMEEngine.japaneseCandidates(for: "konnichiwa")
        XCTAssertEqual(kon.first?.text, "こんにちは")
        XCTAssertTrue(kon.contains { $0.text == "コンニチワ" })

        let hai = PinyinIMEEngine.japaneseCandidates(for: "hai")
        XCTAssertEqual(hai.first?.text, "はい")
    }
}
