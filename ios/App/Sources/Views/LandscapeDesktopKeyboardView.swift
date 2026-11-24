import SwiftUI
import UIKit
import VibeTransport

/// Compact right-docked virtual keyboard for Landscape Remote Desktop mode.
/// - Fully adapts to the app's Light (Day) and Dark (Night) themes.
/// - Top: native `UITextView` with `inputView = UIView(frame: .zero)` so tapping/editing/pasting/double-tap selecting/
///   Select All work natively with a live tracking iOS caret while NEVER popping up the bottom iOS system keyboard.
/// - Middle: scrollable quick-key strip (`Esc`, `Tab`, `Ctrl`, `⌘`, `⌥`, `⇧`, `⌘C`, `⌘V`, `Del`) on the left +
///   always-visible compact horizontal `← ↑ ↓ →` arrow cluster pinned on the right (zero width stolen from letters!).
/// - Bottom: full-width 4-row QWERTY / `123` / `#+=` keyboard with dedicated 🌐 IME switch key next to `123`, plus a
///   header `中/英` (`Ctrl+Space`) button to switch the remote computer's own input source directly.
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
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var uppercased: Bool {
        shiftOnce || capsLock || model.armed.contains(.shift)
    }

    /// True when tapping right-side QWERTY keys edits the top input box (focused or non-empty, and no modifier armed).
    private var editingInputBox: Bool {
        (draftController.isFocused || !draftController.text.isEmpty) && model.armed.isEmpty
    }

    /// Apple-style secondary functional key fill matching Day (light gray) and Night (translucent slate) keyboards.
    private var specialKeyBackground: Color {
        theme.isLight ? Color(red: 0.82, green: 0.84, blue: 0.88) : Color.white.opacity(0.18)
    }

    private var letterKeyBackground: Color {
        theme.isLight ? theme.swiftUISurfaceElevated : Color.white.opacity(0.14)
    }

    private var keyShadowColor: Color {
        theme.isLight ? Color.black.opacity(0.14) : Color.clear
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
            Divider().overlay(theme.swiftUIBorder)
            inputAreaCard
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            Divider().overlay(theme.swiftUIBorder)
            quickActionStrip
            Divider().overlay(theme.swiftUIBorder)
            keyGrid
                .frame(minWidth: 0, maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 8)
        }
        .background(theme.swiftUISurface)
        .clipped()
        .overlay(alignment: .leading) {
            theme.swiftUIBorder.frame(width: 0.8)
        }
        .onDisappear { draftController.resignFocus() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-landscape-keyboard")
    }

    // MARK: header

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.swiftUIMuted)
            Text("Keyboard")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.swiftUIForeground)

            Spacer(minLength: 4)

            // Toggle remote computer input source (Ctrl+Space on macOS) without leaving the side keyboard
            Button {
                haptic.impactOccurred()
                model.shortcut("space", [.control])
            } label: {
                Text("中/EN")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(specialKeyBackground, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch computer input method")
            .accessibilityIdentifier("landscape-kb-mac-ime")

            // Switch to iPhone's System IME (Pinyin / Handwriting / Emoji / Voice)
            Button {
                haptic.impactOccurred()
                draftController.resignFocus()
                onSwitchToSystemKeyboard()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .medium))
                    Text("Switch IME")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(theme.swiftUIForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(specialKeyBackground, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch input method")
            .accessibilityIdentifier("landscape-kb-system-ime")

            Button {
                haptic.impactOccurred()
                draftController.resignFocus()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(specialKeyBackground, in: Circle())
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
                NoKeyboardTextView(
                    controller: draftController,
                    textColor: theme.foregroundUIColor,
                    tintColor: theme.accentUIColor
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("landscape-kb-input")

                if isEmpty {
                    Text("Tap here to type or paste before sending; tap keys directly when unfocused…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.75))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(theme.swiftUIBorder.opacity(0.75))

            // Clean text-labeled action bar: Paste | Clear (text!) | Spacer | Send | Send+Return
            HStack(spacing: 6) {
                Button {
                    haptic.impactOccurred()
                    draftController.pasteFromClipboard()
                } label: {
                    Text("Paste")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(specialKeyBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-paste")

                Button {
                    haptic.impactOccurred()
                    draftController.clear()
                } label: {
                    Text("Clear")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isEmpty ? theme.swiftUIMuted.opacity(0.5) : theme.swiftUIForeground)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(
                            isEmpty ? theme.swiftUISurface : specialKeyBackground,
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
                        .foregroundStyle(isEmpty ? theme.swiftUIMuted.opacity(0.6) : .white)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(
                            isEmpty ? theme.swiftUISurface : theme.swiftUIAccent,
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
                        .foregroundStyle(isEmpty ? theme.swiftUIMuted.opacity(0.6) : .white)
                        .frame(width: 28, height: 26)
                        .background(
                            isEmpty ? theme.swiftUISurface : theme.swiftUIAccent.opacity(0.88),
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
            .background(theme.swiftUISurface.opacity(theme.isLight ? 0.55 : 0.45))
        }
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    draftController.isFocused ? theme.swiftUIAccent.opacity(0.9) : theme.swiftUIBorder,
                    lineWidth: draftController.isFocused ? 1.3 : 0.9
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

    // MARK: modifiers & pinned horizontal arrows (keeps 100% full width for comfortable QWERTY typing below!)

    private var quickActionStrip: some View {
        HStack(spacing: 0) {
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
                .padding(.leading, 8)
                .padding(.trailing, 6)
                .padding(.vertical, 5)
            }

            theme.swiftUIBorder
                .frame(width: 0.8, height: 22)

            // Pinned compact horizontal arrows: always reachable with zero scrolling and zero squeeze on QWERTY keys!
            HStack(spacing: 3) {
                compactArrowKey("arrow.left", name: "left", id: "landscape-kb-arrow-left")
                compactArrowKey("arrow.up", name: "up", id: "landscape-kb-arrow-up")
                compactArrowKey("arrow.down", name: "down", id: "landscape-kb-arrow-down")
                compactArrowKey("arrow.right", name: "right", id: "landscape-kb-arrow-right")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("landscape-kb-arrow-pad")
        }
    }

    private func compactArrowKey(_ symbol: String, name: String, id: String) -> some View {
        Button {
            haptic.impactOccurred()
            model.pressKey(name)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.swiftUIForeground)
                .frame(width: 28, height: 26)
                .background(specialKeyBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityIdentifier(id)
    }

    // MARK: full-width QWERTY / 123 / #+= key grid (matches native iPhone portrait key width!)

    private static let keyHeight: CGFloat = 36

    private var keyGrid: some View {
        let rows: [[String]] = switch page {
        case .letters: Self.letterRows
        case .numbers: Self.numberRows
        case .symbols: Self.symbolRows
        }

        return VStack(spacing: 5) {
            // Row 1 (10 keys — full width!)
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
            .padding(.horizontal, rows[1].count < 10 ? 14 : 0)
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
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(uppercased ? .white : theme.swiftUIForeground)
                            .frame(width: 40, height: Self.keyHeight)
                            .background(uppercased ? theme.swiftUIAccent : specialKeyBackground,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Shift")
                } else {
                    Button {
                        haptic.impactOccurred()
                        page = (page == .numbers) ? .symbols : .numbers
                    } label: {
                        Text(verbatim: page == .numbers ? "#+=" : "123")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .frame(width: 40, height: Self.keyHeight)
                            .background(specialKeyBackground,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: keyShadowColor, radius: 0.5, y: 1)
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
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .frame(width: 40, height: Self.keyHeight)
                        .background(specialKeyBackground,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("landscape-kb-backspace")
            }
            .frame(height: Self.keyHeight)

            // Row 4: 123/ABC + 🌐 Switch IME + Space + Return
            HStack(spacing: 4) {
                Button {
                    haptic.impactOccurred()
                    page = (page == .letters) ? .numbers : .letters
                } label: {
                    Text(verbatim: page == .letters ? "123" : "ABC")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .frame(width: 46, height: Self.keyHeight)
                        .background(specialKeyBackground,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-page-toggle")

                Button {
                    haptic.impactOccurred()
                    draftController.resignFocus()
                    onSwitchToSystemKeyboard()
                } label: {
                    Image(systemName: "globe")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .frame(width: 40, height: Self.keyHeight)
                        .background(specialKeyBackground,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch input method")
                .accessibilityIdentifier("landscape-kb-ime-switch")

                Button {
                    haptic.impactOccurred()
                    if editingInputBox {
                        draftController.insert(" ")
                    } else {
                        model.type(" ")
                    }
                } label: {
                    Text("Space")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.keyHeight)
                        .background(letterKeyBackground,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: keyShadowColor, radius: 0.5, y: 1)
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
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: Self.keyHeight)
                        .background(theme.swiftUIAccent,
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
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .background(letterKeyBackground,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("landscape-kb-key-\(raw)")
    }

    private func miniCap(_ content: some View, active: Bool) -> some View {
        content
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(active ? .white : theme.swiftUIForeground)
            .padding(.horizontal, 8)
            .frame(minWidth: 30, minHeight: 26)
            .background(active ? theme.swiftUIAccent : specialKeyBackground,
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
    let textColor: UIColor
    let tintColor: UIColor

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(frame: .zero)
        tv.backgroundColor = .clear
        tv.textColor = textColor
        tv.tintColor = tintColor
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
        if uiView.textColor != textColor { uiView.textColor = textColor }
        if uiView.tintColor != tintColor { uiView.tintColor = tintColor }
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
