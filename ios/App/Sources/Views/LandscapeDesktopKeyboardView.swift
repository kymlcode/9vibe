import SwiftUI
import UIKit
import VibeTransport

/// Compact right-docked virtual keyboard for Landscape Remote Desktop mode.
/// Slides in from the trailing edge occupying only the right strip (~276–304pt) so the remote desktop screen
/// stays maximized across the full vertical height on the left. Includes sticky modifiers, quick nav keys,
/// 3-page touch keyboard (`abc` / `123` / `#+=`), and a 1-tap toggle to the iOS system IME for Chinese input.
struct LandscapeDesktopKeyboardView: View {
    enum Page { case letters, numbers, symbols }

    let model: RemoteDesktopModel
    let onSwitchToSystemKeyboard: () -> Void
    let onClose: () -> Void

    @State private var page: Page = .letters
    @State private var shiftOnce = false
    @State private var capsLock = false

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
            Divider().overlay(Color.white.opacity(0.12))
            quickActionStrip
            Divider().overlay(Color.white.opacity(0.08))
            keyGrid
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    // MARK: compact QWERTY / 123 / #+= key grid

    private var keyGrid: some View {
        let rows: [[String]] = switch page {
        case .letters: Self.letterRows
        case .numbers: Self.numberRows
        case .symbols: Self.symbolRows
        }

        return VStack(spacing: 6) {
            // Row 1 (10 keys)
            HStack(spacing: 3.5) {
                ForEach(rows[0], id: \.self) { ch in
                    charButton(ch)
                }
            }

            // Row 2 (9 or 10 keys)
            HStack(spacing: 3.5) {
                ForEach(rows[1], id: \.self) { ch in
                    charButton(ch)
                }
            }
            .padding(.horizontal, rows[1].count < 10 ? 8 : 0)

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
                            .frame(width: 34)
                            .frame(maxHeight: .infinity)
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
                            .frame(width: 36)
                            .frame(maxHeight: .infinity)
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
                    model.backspace()
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34)
                        .frame(maxHeight: .infinity)
                        .background(Color.white.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("landscape-kb-backspace")
            }

            // Row 4: 123/ABC + Space + Return
            HStack(spacing: 5) {
                Button {
                    haptic.impactOccurred()
                    page = (page == .letters) ? .numbers : .letters
                } label: {
                    Text(verbatim: page == .letters ? "123" : "ABC")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50)
                        .frame(maxHeight: .infinity)
                        .background(Color.white.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-page-toggle")

                Button {
                    haptic.impactOccurred()
                    model.type(" ")
                } label: {
                    Text("Space")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-space")

                Button {
                    haptic.impactOccurred()
                    model.pressKey("enter")
                } label: {
                    Text("Return")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 62)
                        .frame(maxHeight: .infinity)
                        .background(Color.accentColor.opacity(0.9),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-return")
            }
        }
    }

    private func charButton(_ raw: String) -> some View {
        let display = (page == .letters && uppercased) ? raw.uppercased() : raw
        return Button {
            haptic.impactOccurred()
            model.type(display)
            if shiftOnce && !capsLock { shiftOnce = false }
        } label: {
            Text(verbatim: display)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
