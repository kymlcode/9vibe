import UIKit
import VibeTransport

/// An invisible view that owns the system keyboard for the remote desktop. It takes what the keyboard COMMITS and hands
/// it over: `insertText` is only called with finished text (a Chinese or Japanese candidate the person picked, a
/// letter, an emoji), never with half-typed pinyin, which stays in the keyboard's own candidate bar. It also reads a
/// hardware keyboard's arrows, Escape, function keys and shortcuts.
final class DesktopKeyInputView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    var onKey: ((String, [RemoteDesktopSession.Modifier]) -> Void)?
    var onResign: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }            // always true, so the keyboard keeps sending delete

    // The computer is typed into as-is: no corrections, capital letters or smart punctuation on the way.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default

    func insertText(_ text: String) {
        // Return arrives as a newline; the computer wants the Enter key (a newline in type-text would be stripped).
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, part) in parts.enumerated() {
            if !part.isEmpty { onText?(String(part)) }
            if i < parts.count - 1 { onKey?("enter", []) }
        }
    }

    func deleteBackward() { onBackspace?() }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onResign?() }
        return result
    }

    // MARK: hardware keyboard

    private static let named: [UIKeyboardHIDUsage: String] = [
        .keyboardEscape: "escape", .keyboardTab: "tab", .keyboardUpArrow: "up", .keyboardDownArrow: "down",
        .keyboardLeftArrow: "left", .keyboardRightArrow: "right", .keyboardHome: "home", .keyboardEnd: "end",
        .keyboardPageUp: "pageup", .keyboardPageDown: "pagedown", .keyboardDeleteForward: "delete",
        .keyboardF1: "f1", .keyboardF2: "f2", .keyboardF3: "f3", .keyboardF4: "f4", .keyboardF5: "f5", .keyboardF6: "f6",
        .keyboardF7: "f7", .keyboardF8: "f8", .keyboardF9: "f9", .keyboardF10: "f10", .keyboardF11: "f11", .keyboardF12: "f12",
    ]

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key else { unhandled.insert(press); continue }
            let flags = key.modifierFlags
            var mods: [RemoteDesktopSession.Modifier] = []
            if flags.contains(.control) { mods.append(.control) }
            if flags.contains(.command) { mods.append(.command) }
            if flags.contains(.alternate) { mods.append(.alt) }
            if flags.contains(.shift) { mods.append(.shift) }
            if let name = Self.named[key.keyCode] {
                onKey?(name, mods)
            } else if mods.contains(where: { $0 != .shift }), key.charactersIgnoringModifiers.count == 1 {
                onKey?(key.charactersIgnoringModifiers, mods)         // a shortcut: Cmd+C, Ctrl+A
            } else {
                unhandled.insert(press)                               // plain characters reach us through insertText
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }
}
