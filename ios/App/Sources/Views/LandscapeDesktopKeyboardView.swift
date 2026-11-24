import SwiftUI
import UIKit
import VibeTransport

/// Compact right-docked virtual keyboard for Landscape Remote Desktop mode.
/// - Top: native `UITextView` with `inputView = UIView(frame: .zero)` so tapping/editing/pasting/double-tap selecting/
///   Select All all work natively with a live tracking iOS caret while NEVER popping up the bottom iOS system keyboard.
/// - Middle: clean quick-key strip (`Esc`, `Tab`, `Ctrl`, `⌘`, `⌥`, `⇧`, `⌘C`, `⌘V`, `Del`).
/// - Bottom: natural-proportion 4-row QWERTY / `123` / `#+=` keyboard on the left + dedicated `↑ ↓ ← →` arrow pad
///   column on the right.
struct LandscapeDesktopKeyboardView: View {
    enum Page { case letters, numbers, symbols }

    let model: RemoteDesktopModel
    let onSwitchToSystemKeyboard: () -> Void
    let onClose: () -> Void

    @State private var page: Page = .letters
    @State private var shiftOnce = false
    @State private var capsLock = false
    @State private var draftController = LandscapeDraftController()

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    private var uppercased: Bool {
        shiftOnce || capsLock || model.armed.contains(.shift)
    }

    /// True when tapping right-side QWERTY keys edits the top input box (focused or non-empty, and no modifier armed).
    private var editingInputBox: Bool {
        (draftController.isFocused || !draftController.text.isEmpty) && model.armed.isEmpty
    }

    private static let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]

    private static let numberRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'", "_", "="],
    ]

    private static let symbolRows: [[String]] = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "`", "·", "/", ":"],
        [".", ",", "?", "!", "'", "-", ";"],
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(Color.white.opacity(0.10))
            inputAreaCard
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            Divider().overlay(Color.white.opacity(0.08))
            quickActionStrip
            Divider().overlay(Color.white.opacity(0.08))
            HStack(alignment: .center, spacing: 6) {
                keyGrid
                    .frame(minWidth: 0, maxWidth: .infinity)
                Color.white.opacity(0.10)
                    .frame(width: 0.8)
                    .padding(.vertical, 4)
                arrowPadColumn
                    .frame(width: 82)
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .background(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.96))
        .clipped()
        .overlay(alignment: .leading) {
            Color.white.opacity(0.14).frame(width: 0.8)
        }
        .onDisappear { draftController.resignFocus() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-landscape-keyboard")
    }

    // MARK: header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text("Keyboard")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))

            Spacer(minLength: 4)

            Button {
                haptic.impactOccurred()
                draftController.resignFocus()
                onSwitchToSystemKeyboard()
            } label: {
                Text("System IME")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("landscape-kb-system-ime")

            Button {
                haptic.impactOccurred()
                draftController.resignFocus()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide keyboard")
            .accessibilityIdentifier("landscape-kb-close")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: native UITextView input card (real caret, tap/double-tap select, Select All, ZERO bottom system keyboard)

    private var inputAreaCard: some View {
        let isEmpty = draftController.text.isEmpty
        return VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                NoKeyboardTextView(controller: draftController)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("landscape-kb-input")

                if isEmpty {
                    Text("Tap here to type or paste before sending; tap keys directly when unfocused…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.42))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(Color.white.opacity(0.08))

            // Clean text-labeled action bar: Paste | Clear (text!) | Spacer | Send | Send+Return
            HStack(spacing: 6) {
                Button {
                    haptic.impactOccurred()
                    draftController.pasteFromClipboard()
                } label: {
                    Text("Paste")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-paste")

                Button {
                    haptic.impactOccurred()
                    draftController.clear()
                } label: {
                    Text("Clear")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isEmpty ? .white.opacity(0.35) : .white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(
                            isEmpty ? Color.white.opacity(0.06) : Color.white.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .accessibilityIdentifier("landscape-kb-clear")

                Spacer(minLength: 2)

                Button {
                    haptic.impactOccurred()
                    sendDraft(withReturn: false)
                } label: {
                    Text("Send")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(isEmpty ? 0.42 : 1))
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(
                            isEmpty ? Color.white.opacity(0.10) : Color.accentColor,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .accessibilityIdentifier("landscape-kb-send")

                Button {
                    haptic.impactOccurred()
                    sendDraft(withReturn: true)
                } label: {
                    Image(systemName: "return")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(isEmpty ? 0.42 : 1))
                        .frame(width: 28, height: 26)
                        .background(
                            isEmpty ? Color.white.opacity(0.10) : Color.accentColor.opacity(0.85),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .accessibilityLabel("Return")
                .accessibilityIdentifier("landscape-kb-send-enter")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.04))
        }
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    draftController.isFocused ? Color.accentColor.opacity(0.88) : Color.white.opacity(0.14),
                    lineWidth: draftController.isFocused ? 1.25 : 0.9
                )
        )
    }

    private func sendDraft(withReturn: Bool) {
        let text = draftController.takeTextAndClear()
        if !text.isEmpty {
            model.type(text)
        }
        if withReturn {
            model.pressKey("enter")
        }
    }

    // MARK: modifiers & quick keys (arrows moved to their own dedicated pad on the right of the letter keyboard)

    private var quickActionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                specialKey("Esc", name: "escape")
                specialKey("Tab", name: "tab")
                modKey("Ctrl", .control)
                modKey("⌘", .command)
                modKey("⌥", .alt)
                modKey("⇧", .shift)
                Button {
                    haptic.impactOccurred()
                    model.shortcut("c", [model.controlShortcuts ? .control : .command])
                } label: {
                    miniCap(Text(verbatim: model.controlShortcuts ? "⌃C" : "⌘C"), active: false)
                }
                .buttonStyle(.plain)
                Button {
                    haptic.impactOccurred()
                    model.shortcut("v", [model.controlShortcuts ? .control : .command])
                } label: {
                    miniCap(Text(verbatim: model.controlShortcuts ? "⌃V" : "⌘V"), active: false)
                }
                .buttonStyle(.plain)
                specialKey("Del", name: "delete")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }

    // MARK: dedicated arrow pad on the right of the letter keyboard

    private var arrowPadColumn: some View {
        VStack(spacing: 5) {
            arrowPadKey("arrow.up", name: "up", id: "landscape-kb-arrow-up", width: 42)
            HStack(spacing: 4) {
                arrowPadKey("arrow.left", name: "left", id: "landscape-kb-arrow-left", width: 39)
                arrowPadKey("arrow.right", name: "right", id: "landscape-kb-arrow-right", width: 39)
            }
            arrowPadKey("arrow.down", name: "down", id: "landscape-kb-arrow-down", width: 42)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("landscape-kb-arrow-pad")
    }

    private func arrowPadKey(_ symbol: String, name: String, id: String, width: CGFloat) -> some View {
        Button {
            haptic.impactOccurred()
            model.pressKey(name)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: width, height: Self.keyHeight)
                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: natural-proportion QWERTY / 123 / #+= key grid (fixed 36pt row height so keys never stretch)

    private static let keyHeight: CGFloat = 36

    private var keyGrid: some View {
        let rows: [[String]] = switch page {
        case .letters: Self.letterRows
        case .numbers: Self.numberRows
        case .symbols: Self.symbolRows
        }

        return VStack(spacing: 5) {
            // Row 1 (10 keys)
            HStack(spacing: 3) {
                ForEach(rows[0], id: \.self) { ch in
                    charButton(ch)
                }
            }
            .frame(height: Self.keyHeight)

            // Row 2 (9 or 10 keys)
            HStack(spacing: 3) {
                ForEach(rows[1], id: \.self) { ch in
                    charButton(ch)
                }
            }
            .padding(.horizontal, rows[1].count < 10 ? 8 : 0)
            .frame(height: Self.keyHeight)

            // Row 3: Shift/Page toggle + 7 keys + Backspace
            HStack(spacing: 3) {
                if page == .letters {
                    Button {
                        haptic.impactOccurred()
                        if capsLock {
                            capsLock = false
                            shiftOnce = false
                        } else if shiftOnce {
                            capsLock = true
                        } else {
                            shiftOnce = true
                        }
                    } label: {
                        Image(systemName: capsLock ? "capslock.fill" : (uppercased ? "shift.fill" : "shift"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(uppercased ? .black : .white)
                            .frame(width: 32, height: Self.keyHeight)
                            .background(uppercased ? Color.white : Color.white.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Shift")
                } else {
                    Button {
                        haptic.impactOccurred()
                        page = (page == .numbers) ? .symbols : .numbers
                    } label: {
                        Text(verbatim: page == .numbers ? "#+=" : "123")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: Self.keyHeight)
                            .background(Color.white.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                ForEach(rows[2], id: \.self) { ch in
                    charButton(ch)
                }

                Button {
                    haptic.impactOccurred()
                    if editingInputBox {
                        draftController.deleteBackward()
                    } else {
                        model.backspace()
                    }
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: Self.keyHeight)
                        .background(Color.white.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("landscape-kb-backspace")
            }
            .frame(height: Self.keyHeight)

            // Row 4: 123/ABC + Space + Return
            HStack(spacing: 4) {
                Button {
                    haptic.impactOccurred()
                    page = (page == .letters) ? .numbers : .letters
                } label: {
                    Text(verbatim: page == .letters ? "123" : "ABC")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: Self.keyHeight)
                        .background(Color.white.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-page-toggle")

                Button {
                    haptic.impactOccurred()
                    if editingInputBox {
                        draftController.insert(" ")
                    } else {
                        model.type(" ")
                    }
                } label: {
                    Text("Space")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.keyHeight)
                        .background(Color.white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-space")

                Button {
                    haptic.impactOccurred()
                    if !draftController.text.isEmpty {
                        sendDraft(withReturn: true)
                    } else {
                        model.pressKey("enter")
                    }
                } label: {
                    Text("Return")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: Self.keyHeight)
                        .background(Color.accentColor.opacity(0.9),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-return")
            }
            .frame(height: Self.keyHeight)
        }
    }

    private func charButton(_ raw: String) -> some View {
        let display = (page == .letters && uppercased) ? raw.uppercased() : raw
        return Button {
            haptic.impactOccurred()
            if editingInputBox {
                draftController.insert(display)
            } else {
                model.type(display)
            }
            if shiftOnce && !capsLock { shiftOnce = false }
        } label: {
            Text(verbatim: display)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .background(Color.white.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("landscape-kb-key-\(raw)")
    }

    private func miniCap(_ content: some View, active: Bool) -> some View {
        content
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(minWidth: 30, minHeight: 26)
            .background(active ? Color.accentColor : Color.white.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func specialKey(_ title: String, name: String) -> some View {
        Button {
            haptic.impactOccurred()
            model.pressKey(name)
        } label: {
            miniCap(Text(verbatim: title), active: false)
        }
        .buttonStyle(.plain)
    }

    private func modKey(_ title: String, _ mod: RemoteDesktopSession.Modifier) -> some View {
        Button {
            haptic.impactOccurred()
            model.toggleArmed(mod)
        } label: {
            miniCap(Text(verbatim: title), active: model.armed.contains(mod))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Native UITextView bridge with ZERO system keyboard popup

@MainActor @Observable
final class LandscapeDraftController {
    var text: String = ""
    var isFocused: Bool = false

    @ObservationIgnored weak var textView: UITextView?

    func focus() {
        guard let tv = textView else { return }
        if !tv.isFirstResponder {
            tv.becomeFirstResponder()
        }
        isFocused = true
    }

    func resignFocus() {
        textView?.resignFirstResponder()
        isFocused = false
    }

    /// Inserts text at the live native caret / replaces current selection, automatically moving the caret & scrolling.
    func insert(_ string: String) {
        guard let tv = textView else {
            text.append(string)
            return
        }
        if tv.window != nil && !tv.isFirstResponder {
            _ = tv.becomeFirstResponder()
        }
        tv.insertText(string)
        tv.scrollRangeToVisible(tv.selectedRange)
        text = tv.text ?? ""
    }

    /// Deletes the selected text or the character right before the live caret, keeping the caret synced & visible.
    func deleteBackward() {
        guard let tv = textView else {
            if !text.isEmpty { text.removeLast() }
            return
        }
        if tv.window != nil && !tv.isFirstResponder {
            _ = tv.becomeFirstResponder()
        }
        tv.deleteBackward()
        tv.scrollRangeToVisible(tv.selectedRange)
        text = tv.text ?? ""
    }

    func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string, !pasted.isEmpty else { return }
        insert(pasted)
    }

    func clear() {
        if let tv = textView {
            tv.text = ""
            tv.selectedRange = NSRange(location: 0, length: 0)
        }
        text = ""
    }

    func takeTextAndClear() -> String {
        let out = textView?.text ?? text
        clear()
        resignFocus()
        return out
    }
}

/// Real `UITextView` whose `inputView` is an empty zero-height `UIView`: preserves 100% native iOS caret movement,
/// double-tap word selection, Select All, Copy/Cut/Paste menu, and scrolling — while completely suppressing the
/// bottom iOS system keyboard and QuickType bar.
private struct NoKeyboardTextView: UIViewRepresentable {
    let controller: LandscapeDraftController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(frame: .zero)
        tv.backgroundColor = .clear
        tv.textColor = UIColor.white.withAlphaComponent(0.95)
        tv.tintColor = UIColor.systemBlue
        tv.font = UIFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        tv.textContainerInset = UIEdgeInsets(top: 9, left: 7, bottom: 9, right: 7)
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.alwaysBounceVertical = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // Suppress the bottom iOS software keyboard & shortcut bar completely!
        tv.inputView = UIView(frame: .zero)
        tv.inputAccessoryView = nil
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        tv.delegate = context.coordinator
        tv.text = controller.text
        controller.textView = tv
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        controller.textView = uiView
        if uiView.text != controller.text {
            uiView.text = controller.text
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let controller: LandscapeDraftController
        init(controller: LandscapeDraftController) { self.controller = controller }

        func textViewDidBeginEditing(_ textView: UITextView) {
            controller.isFocused = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            controller.isFocused = false
        }

        func textViewDidChange(_ textView: UITextView) {
            controller.text = textView.text ?? ""
        }
    }
}
