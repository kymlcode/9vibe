import SwiftUI
import UIKit

/// Bottom command composer + always-ready terminal key row (inspired by modern mobile terminal workflows):
/// - CWD path line
/// - Text input pill with command history and terracotta Send button (supports Chinese IME natively)
/// - Quick key strip: Esc, Up, Down, ^C, sticky Ctrl/Opt/Shift, Tab, /, Enter, and More keys + Hide keyboard.
struct TerminalCommandBar: View {
    let pane: TerminalPane
    let cwd: String?
    var isConnected: Bool = true
    @State private var draft = ""
    @State private var history: [String] = []
    @State private var armedCtrl = false
    @State private var armedOpt = false
    @State private var armedShift = false
    @State private var keyboardVisible = false
    @FocusState private var composerFocused: Bool

    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private var isKeyboardActive: Bool { keyboardVisible || composerFocused }

    var body: some View {
        VStack(spacing: 6) {
            if let path = cwd, !path.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                    Text(verbatim: path)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                }
                .foregroundStyle(theme.swiftUIMuted)
                .padding(.horizontal, 12)
                .padding(.top, 5)
            }

            // Command composer row
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    TextField("Type a command…", text: $draft)
                        .font(.system(size: 14))
                        .foregroundStyle(theme.swiftUIForeground)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.send)
                        .focused($composerFocused)
                        .onSubmit { sendDraft() }
                        .accessibilityIdentifier("terminal-command-input")

                    if !history.isEmpty {
                        Menu {
                            ForEach(history, id: \.self) { item in
                                Button {
                                    draft = item
                                } label: {
                                    Text(verbatim: item)
                                }
                            }
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 15))
                                .foregroundStyle(theme.swiftUIMuted)
                                .frame(width: 28, height: 28)
                        }
                        .accessibilityLabel("Command history")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(theme.swiftUIBorder, lineWidth: 0.8)
                )

                Button { sendDraft() } label: {
                    Image(systemName: "return")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 36)
                        .background(theme.swiftUIAccent.opacity(isConnected ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!isConnected)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("terminal-command-send")
            }
            .padding(.horizontal, 10)
            .padding(.top, cwd?.isEmpty == false ? 0 : 6)

            // Quick special keys row: scrollable keys on left, pinned Enter / More / Hide Keyboard on right
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        keyButton("Esc") { sendBytes([0x1b]) }
                        symbolKey("arrow.up", label: "Up") { sendArrow(0x41) }
                        symbolKey("arrow.down", label: "Down") { sendArrow(0x42) }
                        keyButton("^C") { sendBytes([0x03]) }
                        modifierButton("Ctrl", active: armedCtrl) { armedCtrl.toggle() }
                        modifierButton("Opt", active: armedOpt) { armedOpt.toggle() }
                        modifierButton("Shift", active: armedShift) { armedShift.toggle() }
                        keyButton("Tab") {
                            if armedShift {
                                sendBytes([0x1b, 0x5b, 0x5a]) // Shift+Tab (CSI Z)
                                clearModifiers()
                            } else {
                                sendBytes([0x09])
                            }
                        }
                        keyButton("/") { sendText("/") }
                        keyButton("-") { sendText("-") }
                        keyButton("|") { sendText("|") }
                        keyButton("~") { sendText("~") }
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                }

                // Pinned right cluster — always immediately visible whenever the keyboard pops up
                HStack(spacing: 4) {
                    symbolKey("return", label: "Enter", accent: true) { sendBytes([0x0d]) }
                    moreKeysMenu
                    Button {
                        dismissKeyboard()
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isKeyboardActive ? .white : theme.swiftUIMuted)
                            .frame(minWidth: 34, minHeight: 30)
                            .background(isKeyboardActive ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide keyboard")
                    .accessibilityIdentifier("command-bar-hide-keyboard")
                }
                .padding(.trailing, 8)
            }
            .padding(.bottom, 6)
        }
        .background(theme.swiftUISurface)
        .overlay(alignment: .top) { theme.swiftUIBorder.frame(height: 0.5) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
    }

    private func dismissKeyboard() {
        composerFocused = false
        keyboardVisible = false
        NotificationCenter.default.post(name: .vibeDismissTerminalKeyboard, object: nil)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                window.endEditing(true)
            }
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var moreKeysMenu: some View {
        Menu {
            Button { sendArrow(0x44) } label: { Label("Left", systemImage: "arrow.left") }
            Button { sendArrow(0x43) } label: { Label("Right", systemImage: "arrow.right") }
            Button { sendBytes([0x1b, 0x5b, 0x48]) } label: { Text("Home") }
            Button { sendBytes([0x1b, 0x5b, 0x46]) } label: { Text("End") }
            Button { sendBytes([0x1b, 0x5b, 0x35, 0x7e]) } label: { Text("PgUp") }
            Button { sendBytes([0x1b, 0x5b, 0x36, 0x7e]) } label: { Text("PgDn") }
            Divider()
            Button { sendText("-") } label: { Text(verbatim: "-") }
            Button { sendText("|") } label: { Text(verbatim: "|") }
            Button { sendText("~") } label: { Text(verbatim: "~") }
            Button { sendBytes([0x04]) } label: { Text(verbatim: "^D (EOF)") }
            Button { sendBytes([0x1a]) } label: { Text(verbatim: "^Z (Suspend)") }
            Button { sendBytes([0x0c]) } label: { Text(verbatim: "^L (Clear)") }
            Divider()
            Button {
                dismissKeyboard()
            } label: {
                Label("Hide keyboard", systemImage: "keyboard.chevron.compact.down")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.swiftUIAccent)
                .frame(minWidth: 34, minHeight: 30)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .accessibilityLabel("More keys")
    }

    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
                .padding(.horizontal, 7)
                .frame(minWidth: 28, minHeight: 30)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func symbolKey(_ symbol: String, label: LocalizedStringKey, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent ? theme.swiftUIAccent : theme.swiftUIForeground)
                .frame(minWidth: 28, minHeight: 30)
                .background(accent ? theme.swiftUIAccent.opacity(0.18) : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func modifierButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? .white : theme.swiftUIForeground)
                .padding(.horizontal, 7)
                .frame(minWidth: 30, minHeight: 30)
                .background(active ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        if !text.isEmpty {
            history.removeAll { $0 == text }
            history.insert(text, at: 0)
            if history.count > 20 { history.removeLast() }
            sendText(text + "\r")
        } else {
            sendBytes([0x0d])
        }
    }

    private func sendText(_ text: String) {
        if armedCtrl, text.count == 1, let ascii = text.lowercased().utf8.first, ascii >= 97, ascii <= 122 {
            pane.sendInput(Data([ascii - 96]))
            clearModifiers()
            return
        }
        var payload = text
        if armedShift { payload = payload.uppercased() }
        if armedOpt { payload = "\u{1B}" + payload }
        pane.sendInput(Data(payload.utf8))
        clearModifiers()
    }

    private func sendBytes(_ bytes: [UInt8]) {
        pane.sendInput(Data(bytes))
        clearModifiers()
    }

    private func sendArrow(_ code: UInt8) {
        if armedShift || armedOpt || armedCtrl {
            var mod = 1
            if armedShift { mod += 1 }
            if armedOpt { mod += 2 }
            if armedCtrl { mod += 4 }
            pane.sendInput(Data("\u{1B}[1;\(mod)\(UnicodeScalar(code))".utf8))
            clearModifiers()
            return
        }
        pane.sendInput(Data([0x1b, 0x5b, code]))
    }

    private func clearModifiers() {
        armedCtrl = false
        armedOpt = false
        armedShift = false
    }
}
