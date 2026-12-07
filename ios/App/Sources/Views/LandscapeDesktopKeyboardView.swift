import SwiftUI
import UIKit
import VibeTransport

/// Compact right-docked virtual keyboard for Landscape Remote Desktop mode.
/// - NEVER pops up the bottom iOS system keyboard in landscape!
/// - Fully adapts to the app's Light (Day) and Dark (Night) themes.
/// - Supports 4 clearly color-coded input modes directly inside the right keyboard:
///   1. `中文` (Accent Blue) — Built-in offline Simplified Chinese Pinyin IME with live candidate bar
///   2. `EN` (Neutral) — English QWERTY
///   3. `日本` (Purple) — Built-in offline Japanese Romaji -> Hiragana / Katakana IME
///   4. `Mac语` (Emerald Green) — Raw physical keystrokes (`raw: true`) to the remote Mac's active system IME,
///      plus one-tap `⌃Space` switcher to cycle ANY language installed on the Mac!
/// - Top: native `UITextView` with `inputView = UIView(frame: .zero)` so tapping/editing/pasting/double-tap selecting/
///   Select All work natively with a live tracking caret and ZERO bottom system keyboard.
struct LandscapeDesktopKeyboardView: View {
    enum Page { case letters, numbers, symbols }

    let model: RemoteDesktopModel
    let onClose: () -> Void

    @AppStorage("landscapeKeyboardInputMode") private var inputModeRaw: String = LandscapeInputMode.pinyin.rawValue
    @State private var page: Page = .letters
    @State private var shiftOnce = false
    @State private var capsLock = false
    @State private var showModePicker = false
    @State private var composingBuffer = ""
    @State private var macSwitchPulse = false
    @State private var draftController = LandscapeDraftController()

    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var inputMode: LandscapeInputMode {
        LandscapeInputMode(rawValue: inputModeRaw) ?? .pinyin
    }

    private func setInputMode(_ next: LandscapeInputMode) {
        if !composingBuffer.isEmpty {
            commitText(composingBuffer)
            composingBuffer = ""
        }
        inputModeRaw = next.rawValue
        if next.sendsRawToHost {
            draftController.resignFocus()
        }
    }

    private var uppercased: Bool {
        shiftOnce || capsLock || model.armed.contains(.shift)
    }

    /// True when tapping right-side QWERTY keys edits the top input box (not in Host IME raw mode, and no modifier armed).
    private var editingInputBox: Bool {
        !inputMode.sendsRawToHost && (draftController.isFocused || !draftController.text.isEmpty) && model.armed.isEmpty
    }

    private var activeCandidates: [PinyinIMEEngine.Candidate] {
        guard !composingBuffer.isEmpty else { return [] }
        switch inputMode {
        case .pinyin: return PinyinIMEEngine.candidates(for: composingBuffer, limit: 32)
        case .japanese: return PinyinIMEEngine.japaneseCandidates(for: composingBuffer)
        case .english, .hostIME: return []
        }
    }

    private var activeModeColor: Color {
        switch inputMode {
        case .pinyin: theme.swiftUIAccent
        case .english: theme.isLight ? Color(red: 0.42, green: 0.46, blue: 0.54) : Color.white.opacity(0.28)
        case .japanese: Color.purple
        case .hostIME: Color(red: 0.14, green: 0.64, blue: 0.42)
        }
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
            if showModePicker {
                Divider().overlay(theme.swiftUIBorder)
                inlineModePickerBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Divider().overlay(theme.swiftUIBorder)
            inputAreaCard
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            Divider().overlay(theme.swiftUIBorder)
            if !composingBuffer.isEmpty && (inputMode == .pinyin || inputMode == .japanese) {
                candidateBar
            } else if inputMode == .hostIME {
                hostIMEStrip
            } else {
                quickActionStrip
            }
            Divider().overlay(theme.swiftUIBorder)
            keyGrid
                .frame(minWidth: 0, maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.top, 5)
                .padding(.bottom, 7)
        }
        .background(theme.swiftUISurface)
        .clipped()
        .overlay(alignment: .leading) {
            theme.swiftUIBorder.frame(width: 0.8)
        }
        .animation(.easeOut(duration: 0.16), value: showModePicker)
        .animation(.easeOut(duration: 0.14), value: inputModeRaw)
        .onDisappear {
            composingBuffer = ""
            draftController.resignFocus()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-landscape-keyboard")
    }

    // MARK: header

    private var headerBar: some View {
        HStack(spacing: 6) {
            // Instant 中文 <-> EN toggle with unmistakable color + text state change!
            let isChineseActive = inputMode == .pinyin
            Button {
                haptic.impactOccurred()
                showModePicker = false
                setInputMode(isChineseActive ? .english : .pinyin)
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(isChineseActive ? Color.white : theme.swiftUIMuted)
                        .frame(width: 6, height: 6)
                    Text(verbatim: isChineseActive ? "中文" : "EN")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(isChineseActive ? .white : theme.swiftUIForeground)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(isChineseActive ? theme.swiftUIAccent : specialKeyBackground, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Chinese or English")
            .accessibilityValue(isChineseActive ? "中文" : "EN")
            .accessibilityIdentifier("landscape-kb-mac-ime")

            // Inline multi-language IME switcher (ZERO bottom iOS system keyboard!)
            Button {
                haptic.impactOccurred()
                showModePicker.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .semibold))
                    Text(verbatim: inputMode.shortBadge)
                        .font(.system(size: 10.5, weight: .bold))
                    Image(systemName: showModePicker ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .foregroundStyle(showModePicker || inputMode != .english ? .white : theme.swiftUIForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    (showModePicker || inputMode != .english) ? activeModeColor : specialKeyBackground,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch input method")
            .accessibilityValue(inputMode.shortBadge)
            .accessibilityIdentifier("landscape-kb-system-ime")

            Spacer(minLength: 4)

            Button {
                haptic.impactOccurred()
                composingBuffer = ""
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

    /// Inline 4-mode language picker inside the right panel — never pops up the bottom system keyboard!
    private var inlineModePickerBar: some View {
        HStack(spacing: 5) {
            modeChip(.pinyin, title: "中·拼音", accent: theme.swiftUIAccent)
            modeChip(.english, title: "English", accent: Color.secondary)
            modeChip(.japanese, title: "日·かな", accent: Color.purple)
            modeChip(.hostIME, title: String(appLocalized: "Computer's input method"), accent: Color(red: 0.14, green: 0.64, blue: 0.42))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.swiftUISurfaceElevated.opacity(0.7))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("landscape-kb-mode-picker")
    }

    private func modeChip(_ mode: LandscapeInputMode, title: String, accent: Color) -> some View {
        let selected = inputMode == mode
        return Button {
            haptic.impactOccurred()
            setInputMode(mode)
            showModePicker = false
        } label: {
            Text(verbatim: title)
                .font(.system(size: 10.5, weight: selected ? .bold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(selected ? .white : theme.swiftUIForeground)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(selected ? accent : specialKeyBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("landscape-kb-mode-\(mode.rawValue)")
    }

    // MARK: candidate bar (shown while composing Chinese Pinyin or Japanese Romaji)

    private var candidateBar: some View {
        let preedit = inputMode == .pinyin
            ? PinyinIMEEngine.formattedPreedit(composingBuffer)
            : composingBuffer
        let list = activeCandidates

        return HStack(spacing: 6) {
            Text(verbatim: preedit)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(activeModeColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .lineLimit(1)
                .accessibilityIdentifier("landscape-kb-preedit")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, cand in
                        Button {
                            haptic.impactOccurred()
                            chooseCandidate(cand)
                        } label: {
                            Text(verbatim: cand.text)
                                .font(.system(size: 13.5, weight: idx == 0 ? .semibold : .regular))
                                .foregroundStyle(idx == 0 ? activeModeColor : theme.swiftUIForeground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    idx == 0 ? activeModeColor.opacity(0.14) : specialKeyBackground,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("landscape-kb-cand-\(idx)")
                    }
                }
            }

            Button {
                haptic.impactOccurred()
                composingBuffer = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(height: 36)
        .background(theme.swiftUISurfaceElevated.opacity(0.85))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("landscape-kb-candidates")
    }

    /// Shown when in Computer IME (`Mac语`) mode: lets user cycle ANY input source on the Mac via `⌃Space` + quick arrows!
    private var hostIMEStrip: some View {
        HStack(spacing: 6) {
            Button {
                haptic.impactOccurred()
                model.shortcut("space", [.control])
                macSwitchPulse = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    macSwitchPulse = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Switch Mac language")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Text(verbatim: "⌃Space")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    macSwitchPulse ? theme.swiftUIAccent : Color(red: 0.14, green: 0.64, blue: 0.42),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("landscape-kb-cycle-mac-ime")

            Spacer(minLength: 2)

            HStack(spacing: 3) {
                compactArrowKey("arrow.left", name: "left", id: "landscape-kb-arrow-left")
                compactArrowKey("arrow.up", name: "up", id: "landscape-kb-arrow-up")
                compactArrowKey("arrow.down", name: "down", id: "landscape-kb-arrow-down")
                compactArrowKey("arrow.right", name: "right", id: "landscape-kb-arrow-right")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(height: 36)
    }

    // MARK: native UITextView input card (real caret, tap/double-tap select, Select All, ZERO bottom system keyboard)

    private var inputAreaCard: some View {
        let isEmpty = draftController.text.isEmpty && composingBuffer.isEmpty
        return VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                NoKeyboardTextView(
                    controller: draftController,
                    textColor: theme.foregroundUIColor,
                    tintColor: theme.accentUIColor
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("landscape-kb-input")

                if draftController.text.isEmpty {
                    Text(verbatim: inputMode.inputPlaceholder)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.78))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(theme.swiftUIBorder.opacity(0.75))

            // Clean text-labeled action bar: Paste | Clear | Active Mode indicator | Send | Return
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
                    composingBuffer = ""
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
                    draftController.isFocused ? activeModeColor.opacity(0.92) : theme.swiftUIBorder,
                    lineWidth: draftController.isFocused ? 1.4 : 0.9
                )
        )
    }

    private func sendDraft(withReturn: Bool) {
        if !composingBuffer.isEmpty {
            let committed = activeCandidates.first?.text ?? composingBuffer
            composingBuffer = ""
            draftController.insert(committed)
        }
        let text = draftController.takeTextAndClear()
        if !text.isEmpty {
            model.type(text)
        }
        if withReturn {
            model.pressKey("enter")
        }
    }

    private func commitText(_ text: String) {
        guard !text.isEmpty else { return }
        if editingInputBox {
            draftController.insert(text)
        } else {
            model.type(text)
        }
    }

    private func chooseCandidate(_ cand: PinyinIMEEngine.Candidate) {
        commitText(cand.text)
        let drop = min(cand.consumedChars, composingBuffer.count)
        composingBuffer.removeFirst(drop)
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
                        model.selectAllAndCopy()
                    } label: {
                        miniCap(Text("All+C"), active: false)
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
        .frame(height: 36)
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

    // MARK: full-width QWERTY / 123 / #+= key grid

    private static let keyHeight: CGFloat = 35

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
                    .accessibilityLabel(Text(verbatim: "Shift"))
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
                    if !composingBuffer.isEmpty {
                        composingBuffer.removeLast()
                    } else if editingInputBox {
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

            // Row 4: 123/ABC + 🌐 Cycle Input Mode (NO bottom keyboard!) + Space + Return
            HStack(spacing: 4) {
                Button {
                    haptic.impactOccurred()
                    page = (page == .letters) ? .numbers : .letters
                } label: {
                    Text(verbatim: page == .letters ? "123" : "ABC")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .frame(width: 44, height: Self.keyHeight)
                        .background(specialKeyBackground,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("landscape-kb-page-toggle")

                Button {
                    haptic.impactOccurred()
                    let modes = LandscapeInputMode.allCases
                    let idx = modes.firstIndex(of: inputMode) ?? 0
                    let next = modes[(idx + 1) % modes.count]
                    setInputMode(next)
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "globe")
                            .font(.system(size: 12, weight: .semibold))
                        Text(verbatim: inputMode.shortBadge)
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(inputMode == .english ? theme.swiftUIForeground : .white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 50)
                    .frame(height: Self.keyHeight)
                    .background(inputMode == .english ? specialKeyBackground : activeModeColor,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .shadow(color: keyShadowColor, radius: 0.5, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch input method")
                .accessibilityValue(inputMode.shortBadge)
                .accessibilityIdentifier("landscape-kb-ime-switch")

                Button {
                    haptic.impactOccurred()
                    if !composingBuffer.isEmpty {
                        if let first = activeCandidates.first {
                            chooseCandidate(first)
                        } else {
                            let raw = composingBuffer
                            composingBuffer = ""
                            commitText(raw)
                        }
                    } else if inputMode.sendsRawToHost {
                        model.pressKey("space")
                    } else if editingInputBox {
                        draftController.insert(" ")
                    } else {
                        model.type(" ")
                    }
                } label: {
                    Text(verbatim: !composingBuffer.isEmpty
                         ? (activeCandidates.first?.text ?? inputMode.spaceLabel)
                         : inputMode.spaceLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.92))
                        .lineLimit(1)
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
                    if !composingBuffer.isEmpty {
                        // Pressing Return while composing commits the raw Latin letters (just like iOS/macOS Pinyin).
                        let raw = composingBuffer
                        composingBuffer = ""
                        commitText(raw)
                    } else if !draftController.text.isEmpty && !inputMode.sendsRawToHost {
                        sendDraft(withReturn: true)
                    } else {
                        model.pressKey("enter")
                    }
                } label: {
                    Text("Return")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 60, height: Self.keyHeight)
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
            handleCharTap(raw: raw, display: display)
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

    private func handleCharTap(raw: String, display: String) {
        defer { if shiftOnce && !capsLock { shiftOnce = false } }

        // Armed shortcut modifier always sends the shortcut straight to the remote Mac.
        if !model.armed.isEmpty {
            composingBuffer = ""
            model.type(display)
            return
        }

        // Computer IME mode: send physical raw keystrokes directly to macOS's active input source!
        if inputMode == .hostIME {
            if raw.count == 1, raw.first?.isASCII == true, (raw.first?.isLetter == true || raw.first?.isNumber == true) {
                model.rawKey(raw, modifiers: uppercased ? [.shift] : [])
            } else {
                model.type(display)
            }
            return
        }

        // Built-in Chinese Pinyin or Japanese Romaji mode on lowercase letters:
        if (inputMode == .pinyin || inputMode == .japanese) && page == .letters && !uppercased {
            composingBuffer.append(raw.lowercased())
            return
        }

        // Flush any composing buffer before inserting uppercase / numbers / punctuation.
        if !composingBuffer.isEmpty {
            if let first = activeCandidates.first {
                commitText(first.text)
            } else {
                commitText(composingBuffer)
            }
            composingBuffer = ""
        }

        let output = (inputMode == .pinyin && page != .letters)
            ? PinyinIMEEngine.chinesePunctuation(for: display)
            : display
        commitText(output)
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

    @ObservationIgnored weak var textView: UITextView? {
        didSet {
            // Keep terminal/code token deletions exact on iPadOS (disable Smart Insert/Delete space collapsing).
            textView?.smartInsertDeleteType = .no
        }
    }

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
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 7, bottom: 8, right: 7)
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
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
