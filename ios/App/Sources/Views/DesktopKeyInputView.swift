import UIKit
import VibeTransport

/// An invisible view that owns the system keyboard for the remote desktop. It hands over what the keyboard inserts:
/// `insertText` for letters, emoji and whatever a Chinese or Japanese input method commits, `deleteBackward` for Backspace.
/// It also reads a hardware keyboard's arrows, Escape, function keys and shortcuts.
///
/// NOT verified (never run on a device): that a CJK input method only ever calls `insertText` with finished text and keeps
/// its half-typed pinyin in the keyboard's own candidate bar. That is what a plain `UIKeyInput` (without `UITextInput`
/// marked text) is documented to give, and the app relies on it.
final class DesktopKeyInputView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    var onKey: ((String, [RemoteDesktopSession.Modifier]) -> Void)?
    var onResign: (() -> Void)?
    /// Asked before every repeat: false (not streaming, connection gone, app not active) ends the repeat for good.
    /// UIKit may send `pressesCancelled` when the app goes to the background, but that is not relied on (and not verified on a device).
    var mayRepeat: (() -> Bool)?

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

    /// Everything inserted goes on as text. A line break (Return arrives as "\n"; a paste or dictation can bring "\r\n") is
    /// split into an Enter key press by `KeyText` inside the session, in order with the text around it.
    func insertText(_ text: String) { onText?(text) }

    func deleteBackward() { onBackspace?() }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { stopAllRepeats(); onResign?() }
        return result
    }

    // MARK: hardware keyboard

    private static let named: [UIKeyboardHIDUsage: String] = [
        .keyboardEscape: "escape", .keyboardTab: "tab", .keyboardUpArrow: "up", .keyboardDownArrow: "down",
        .keyboardLeftArrow: "left", .keyboardRightArrow: "right", .keyboardHome: "home", .keyboardEnd: "end",
        .keyboardPageUp: "pageup", .keyboardPageDown: "pagedown", .keyboardDeleteForward: "delete",
        .keyboardDeleteOrBackspace: "backspace", .keyboardReturnOrEnter: "enter", .keypadEnter: "enter", .keyboardSpacebar: "space",
        .keyboardF1: "f1", .keyboardF2: "f2", .keyboardF3: "f3", .keyboardF4: "f4", .keyboardF5: "f5", .keyboardF6: "f6",
        .keyboardF7: "f7", .keyboardF8: "f8", .keyboardF9: "f9", .keyboardF10: "f10", .keyboardF11: "f11", .keyboardF12: "f12",
    ]

    /// Keys that repeat while held (UIKit sends one `pressesBegan` and no repeats to a plain responder).
    private static let repeating: Set<String> = ["up", "down", "left", "right", "backspace", "delete", "pageup", "pagedown", "tab"]
    private static let repeatDelay = 0.4
    private static let repeatInterval = 0.06
    private var repeats: [UIPress: Task<Void, Never>] = [:]

    private func modifiers(of flags: UIKeyModifierFlags) -> [RemoteDesktopSession.Modifier] {
        var mods: [RemoteDesktopSession.Modifier] = []
        if flags.contains(.control) { mods.append(.control) }
        if flags.contains(.command) { mods.append(.command) }
        if flags.contains(.alternate) { mods.append(.alt) }
        if flags.contains(.shift) { mods.append(.shift) }
        return mods
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key else { unhandled.insert(press); continue }
            let mods = modifiers(of: key.modifierFlags)
            if let name = Self.named[key.keyCode] {
                onKey?(name, mods)
                startRepeat(for: press, name: name, mods: mods)
            } else if mods.contains(where: { $0 != .shift }), key.charactersIgnoringModifiers.count == 1 {
                // A shortcut (Cmd+C, Ctrl+A). The characters can be a control character for a few keys: robotjs wants names.
                let characters = key.charactersIgnoringModifiers
                onKey?(HardwareKeyName.name(forCharacters: characters) ?? characters, mods)
            } else {
                unhandled.insert(press)                               // plain characters reach us through insertText
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        presses.forEach(stopRepeat)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        presses.forEach(stopRepeat)
        super.pressesCancelled(presses, with: event)
    }

    private func startRepeat(for press: UIPress, name: String, mods: [RemoteDesktopSession.Modifier]) {
        guard Self.repeating.contains(name) else { return }
        repeats[press]?.cancel()
        repeats[press] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.repeatDelay * 1_000_000_000))
            while !Task.isCancelled, let view = self, view.window != nil {
                guard view.mayRepeat?() ?? true else { view.stopAllRepeats(); return }
                view.onKey?(name, mods)
                try? await Task.sleep(nanoseconds: UInt64(Self.repeatInterval * 1_000_000_000))
            }
        }
    }

    private func stopRepeat(_ press: UIPress) {
        repeats[press]?.cancel()
        repeats[press] = nil
    }

    /// The keyboard went away or the view left the screen: nothing may keep repeating.
    func stopAllRepeats() {
        repeats.values.forEach { $0.cancel() }
        repeats = [:]
    }

    override func removeFromSuperview() {
        stopAllRepeats()
        super.removeFromSuperview()
    }

    /// Leaving the window (a screen closing, a cover dismissed) ends every repeat, even if nothing removes the view.
    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { stopAllRepeats() }
        super.willMove(toWindow: newWindow)
    }

    deinit { repeats.values.forEach { $0.cancel() } }
}
