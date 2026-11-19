import UIKit
import VibeTransport

/// An invisible text view that owns the system keyboard for the remote desktop.
///
/// It is a real `UITextView` (not a bare `UIKeyInput`) because an input method needs one: Chinese and Japanese typing keeps
/// half-typed text ("marked text": the pinyin before a character is chosen) inside the view it types into. A bare `UIKeyInput`
/// has no marked text, and the keyboard then either shows no candidates or sends the Latin letters as they are (0.1.3: English
/// worked, Chinese did not). Here the marked text stays in this view, and only text that is FINISHED is sent to the computer:
/// after each change, if nothing is marked, whatever the view holds is sent and the view is emptied.
///
/// Backspace: while something is being composed it edits the composition; otherwise (the view is always empty then) it is
/// sent to the computer as a Backspace.
///
/// Verified: the rules below, in the simulator, by driving the text-input calls an input method makes (`setMarkedText`,
/// `insertText`, `unmarkText`). NOT verified: a real Chinese or Japanese keyboard on a device.
final class DesktopKeyInputView: UITextView, UITextViewDelegate {
    var onText: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    var onKey: ((String, [RemoteDesktopSession.Modifier]) -> Void)?
    var onResign: (() -> Void)?
    /// What is being composed right now ("ni hao"), or "" when nothing is. For a preview the person can see.
    var onComposing: ((String) -> Void)?
    /// Asked before every repeat: false (not streaming, connection gone, app not active) ends the repeat for good.
    /// UIKit may send `pressesCancelled` when the app goes to the background, but that is not relied on (and not verified on a device).
    var mayRepeat: (() -> Bool)?

    private var clearing = false

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        delegate = self
        isScrollEnabled = false
        isEditable = true
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        textContainerInset = .zero
        // The computer is typed into as-is: no corrections, capital letters or smart punctuation on the way.
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardType = .default
        returnKeyType = .default
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        text = ""
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: what the keyboard did

    func textViewDidChange(_ textView: UITextView) {
        guard !clearing else { return }
        if markedTextRange != nil {
            // Still composing: nothing goes to the computer. Show the person what they have typed so far.
            onComposing?(markedText())
            return
        }
        onComposing?("")
        flush()
    }

    /// Sends what is finished and empties the view, so the next change is always the new text and nothing else.
    private func flush() {
        let finished = text ?? ""
        guard !finished.isEmpty else { return }
        clearing = true
        text = ""
        clearing = false
        // A line break (Return arrives as "\n"; a paste or dictation can bring "\r\n") is split into an Enter key press by
        // `KeyText` inside the session, in order with the text around it.
        onText?(finished)
    }

    private func markedText() -> String {
        guard let range = markedTextRange else { return "" }
        return text(in: range) ?? ""
    }

    override func deleteBackward() {
        if markedTextRange != nil || !(text ?? "").isEmpty { super.deleteBackward(); return }
        onBackspace?()
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            // The keyboard went away half way through a word: that word is dropped, not typed into the computer.
            clearing = true
            unmarkText()
            text = ""
            clearing = false
            onComposing?("")
            stopAllRepeats()
            onResign?()
        }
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
