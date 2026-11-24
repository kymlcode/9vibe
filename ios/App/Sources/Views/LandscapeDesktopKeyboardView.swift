import SwiftUI
import UIKit
import VibeTransport

/// Compact right-docked virtual keyboard for Landscape Remote Desktop mode.
/// Features a dedicated input box above the keyboard (keeping the 4-row touch keyboard at natural,
/// undistorted keycap proportions) plus sticky modifiers, quick arrows, and a 1-tap System IME toggle.
struct LandscapeDesktopKeyboardView: View {
    enum Page { case letters, numbers, symbols }

    let model: RemoteDesktopModel
    let onSwitchToSystemKeyboard: () -> Void
    let onClose: () -> Void

    @State private var page: Page = .letters
    @State private var shiftOnce = false
    @State private var capsLock = false
    @State private var draftText = ""
    @FocusState private var inputFocused: Bool

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    private var uppercased: Bool {
        shiftOnce || capsLock || model.armed.contains(.shift)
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
            inputComposerBar
            Divider().overlay(Color.white.opacity(0.08))
            Spacer(minLength: 4)
            quickActionStrip
            Divider().overlay(Color.white.opacity(0.08))
            keyGrid
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 8)
        }
        .background(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.96))
        .overlay(alignment: .leading) {
            Color.white.opacity(0.14).frame(width: 0.8)
        }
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
                inputFocused = false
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
                inputFocused = false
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

    // MARK: input box above keyboard (keeps keyboard aspect ratio natural + supports text/Chinese/paste compose)

    private var inputComposerBar: some View {
        HStack(spacing: 6) {
            TextField("Type text to send…", text: $draftText)
                .font(.system(size: 13.5))
                .foregroundStyle(.white)
                .tint(.accentColor)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($inputFocused)
                .onSubmit { sendDraft(withReturn: true) }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(inputFocused ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.14), lineWidth: 1)
                )
                .accessibilityIdentifier("landscape-kb-input")

            if !draftText.isEmpty {
                Button {
                    haptic.impactOccurred()
                    draftText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            }

            Button {
                haptic.impactOccurred()
                sendDraft(withReturn: false)
            } label: {
                Text("Send")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 36)
                    .background(draftText.isEmpty ? Color.white.opacity(0.14) : Color.accentColor,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(draftText.isEmpty)
            .accessibilityIdentifier("landscape-kb-send")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }

    private func sendDraft(withReturn: Bool) {
        let text = draftText
        if !text.isEmpty {
            model.type(text)
            draftText = ""
        }
        if withReturn {
            model.pressKey("enter")
        }
    }

    // MARK: modifiers & quick keys

    private var quickActionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                specialKey("Esc", name: "escape")
                specialKey("Tab", name: "tab")
                modKey("Ctrl", .control)
                modKey("⌘", .command)
                modKey("⌥", .alt)
                modKey("⇧", .shift)
                arrowKey("arrow.left", name: "left")
                arrowKey("arrow.up", name: "up")
                arrowKey("arrow.down", name: "down")
                arrowKey("arrow.right", name: "right")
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
            HStack(spacing: 3.5) {
                ForEach(rows[0], id: \.self) { ch in
                    charButton(ch)
                }
            }
            .frame(height: Self.keyHeight)

            // Row 2 (9 or 10 keys)
            HStack(spacing: 3.5) {
                ForEach(rows[1], id: \.self) { ch in
                    charButton(ch)
                }
            }
            .padding(.horizontal, rows[1].count < 10 ? 10 : 0)
            .frame(height: Self.keyHeight)

            // Row 3: Shift/Page toggle + 7 keys + Backspace
            HStack(spacing: 3.5) {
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
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(uppercased ? .black : .white)
                            .frame(width: 36, height: Self.keyHeight)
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
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: Self.keyHeight)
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
                    if !draftText.isEmpty {
                        draftText.removeLast()
                    } else {
                        model.backspace()
                    }
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: Self.keyHeight)
                        .background(Color.white.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("landscape-kb-backspace")
            }
            .frame(height: Self.keyHeight)

            // Row 4: 123/ABC + Space + Return
            HStack(spacing: 5) {
                Button {
                    haptic.impactOccurred()
                    page = (page == .letters) ? .numbers : .letters
                } label: {
                    Text(verbatim: page == .letters ? "123" : "ABC")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: Self.keyHeight)
                        .background(Color.white.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-page-toggle")

                Button {
                    haptic.impactOccurred()
                    if !draftText.isEmpty {
                        draftText.append(" ")
                    } else {
                        model.type(" ")
                    }
                } label: {
                    Text("Space")
                        .font(.system(size: 12, weight: .medium))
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
                    if !draftText.isEmpty {
                        sendDraft(withReturn: true)
                    } else {
                        model.pressKey("enter")
                    }
                } label: {
                    Text("Return")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: Self.keyHeight)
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
            if !draftText.isEmpty && model.armed.isEmpty {
                draftText.append(display)
            } else {
                model.type(display)
            }
            if shiftOnce && !capsLock { shiftOnce = false }
        } label: {
            Text(verbatim: display)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .background(Color.white.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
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

    private func arrowKey(_ symbol: String, name: String) -> some View {
        Button {
            haptic.impactOccurred()
            model.pressKey(name)
        } label: {
            miniCap(Image(systemName: symbol).font(.system(size: 11, weight: .semibold)), active: false)
        }
        .buttonStyle(.plain)
    }

    private func modKey(_ title: String, _ modifier: RemoteDesktopSession.Modifier) -> some View {
        let on = model.armed.contains(modifier)
        return Button {
            haptic.impactOccurred()
            model.toggleArmed(modifier)
        } label: {
            miniCap(Text(verbatim: title), active: on)
        }
        .buttonStyle(.plain)
    }
}
