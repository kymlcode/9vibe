import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VibeTransport

/// Bottom command composer + always-ready terminal key row:
/// - CWD path line
/// - Text input pill with photo/file attachment menu (`clipboard-attach`), command history and Send button
/// - Full horizontally scrollable quick key strip: Esc, Up/Down/Left/Right arrows side by side,
///   Select All / Copy / Paste, ^C, sticky Ctrl/Opt/Shift, Tab, Home/End/PgUp/PgDn, /, -, |, ~, ^D, ^Z, ^L
/// - Pinned right cluster: Enter + dynamic Show/Hide keyboard toggle button.
struct TerminalCommandBar: View {
    let pane: TerminalPane
    let cwd: String?
    var isConnected: Bool = true
    var session: HostSession? = nil
    @State private var draft = ""
    @State private var history: [String] = []
    @State private var armedCtrl = false
    @State private var armedOpt = false
    @State private var armedShift = false
    @State private var keyboardVisible = false
    /// Taps on the bar's keys never trigger the app-wide "tap anywhere hides the keyboard".
    @State private var keepKeyboardProbe = IOSViewFrameProbe()
    @State private var copiedFlash = false
    @State private var copiedTask: Task<Void, Never>?
    @State private var showingPhotoPicker = false
    @State private var showingFileImporter = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var uploadingAttachment = false
    @State private var attachmentBanner: (message: String, isError: Bool)?
    @State private var attachmentBannerTask: Task<Void, Never>?
    @State private var activeMenuSheet: VibeMenuSpec?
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

            if let banner = attachmentBanner {
                HStack(spacing: 6) {
                    Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(verbatim: banner.message)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button { attachmentBanner = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(banner.isError ? .orange : .green)
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .accessibilityIdentifier("command-bar-attachment-banner")
            }

            // Command composer row
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if isConnected {
                        Button {
                            activeMenuSheet = VibeMenuSpec(
                                title: String(appLocalized: "Attach photo or file"),
                                symbol: "paperclip",
                                accessibilityID: "command-bar-attach-sheet",
                                sections: [
                                    VibeMenuSection(items: [
                                        VibeMenuItem(
                                            title: String(appLocalized: "Attach photo or screenshot"),
                                            symbol: "photo",
                                            deferAction: true,
                                            accessibilityID: "command-bar-attach-photo"
                                        ) {
                                            showingPhotoPicker = true
                                        },
                                        VibeMenuItem(
                                            title: String(appLocalized: "Attach file…"),
                                            symbol: "doc",
                                            deferAction: true,
                                            accessibilityID: "command-bar-attach-file"
                                        ) {
                                            showingFileImporter = true
                                        }
                                    ])
                                ]
                            )
                        } label: {
                            Group {
                                if uploadingAttachment {
                                    TaoGeometricLoader(size: .mini)
                                } else {
                                    Image(systemName: "paperclip")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(theme.swiftUIMuted)
                                }
                            }
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(uploadingAttachment)
                        .accessibilityLabel("Attach photo or file")
                        .accessibilityIdentifier("command-bar-attach")
                    }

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
                        Button {
                            let items = history.enumerated().map { idx, item in
                                VibeMenuItem(
                                    id: "cmd-history-\(idx)",
                                    title: item,
                                    symbol: "terminal"
                                ) {
                                    draft = item
                                }
                            }
                            activeMenuSheet = VibeMenuSpec(
                                title: String(appLocalized: "Command history"),
                                symbol: "clock.arrow.circlepath",
                                accessibilityID: "command-bar-history-sheet",
                                sections: [VibeMenuSection(items: items)]
                            )
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 15))
                                .foregroundStyle(theme.swiftUIMuted)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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

            // Quick special keys row: all keys directly reachable via horizontal scroll, pinned Enter + Show/Hide keyboard on right
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        keyButton("Esc", id: "command-bar-key-esc") { sendBytes([0x1b]) }
                        symbolKey("arrow.up", label: "Up", id: "command-bar-key-up") { sendArrow(0x41) }
                        symbolKey("arrow.down", label: "Down", id: "command-bar-key-down") { sendArrow(0x42) }
                        symbolKey("arrow.left", label: "Left", id: "command-bar-key-left") { sendArrow(0x44) }
                        symbolKey("arrow.right", label: "Right", id: "command-bar-key-right") { sendArrow(0x43) }
                        localizedKeyButton("Select All", id: "command-bar-select-all") { performSelectAll() }
                        localizedKeyButton(copiedFlash ? "Copied" : "Copy", id: "command-bar-copy", accent: copiedFlash) { performCopy() }
                        localizedKeyButton("Paste", id: "command-bar-paste") { performPaste() }
                        keyButton("^C", id: "command-bar-key-ctrl-c") { sendBytes([0x03]) }
                        modifierButton("Ctrl", active: armedCtrl) { armedCtrl.toggle() }
                        modifierButton("Opt", active: armedOpt) { armedOpt.toggle() }
                        modifierButton("Shift", active: armedShift) { armedShift.toggle() }
                        keyButton("Tab", id: "command-bar-key-tab") {
                            if armedShift {
                                sendBytes([0x1b, 0x5b, 0x5a]) // Shift+Tab (CSI Z)
                                clearModifiers()
                            } else {
                                sendBytes([0x09])
                            }
                        }
                        keyButton("Home", id: "command-bar-key-home") { sendBytes([0x1b, 0x5b, 0x48]) }
                        keyButton("End", id: "command-bar-key-end") { sendBytes([0x1b, 0x5b, 0x46]) }
                        keyButton("PgUp", id: "command-bar-key-pgup") { sendBytes([0x1b, 0x5b, 0x35, 0x7e]) }
                        keyButton("PgDn", id: "command-bar-key-pgdn") { sendBytes([0x1b, 0x5b, 0x36, 0x7e]) }
                        keyButton("/") { sendText("/") }
                        keyButton("-") { sendText("-") }
                        keyButton("|") { sendText("|") }
                        keyButton("~") { sendText("~") }
                        keyButton("^D", id: "command-bar-key-ctrl-d") { sendBytes([0x04]) }
                        keyButton("^Z", id: "command-bar-key-ctrl-z") { sendBytes([0x1a]) }
                        keyButton("^L", id: "command-bar-key-ctrl-l") { sendBytes([0x0c]) }
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                }
                .frame(height: 32)
                .accessibilityIdentifier("command-bar-key-strip")

                // Pinned right cluster — Enter + Show/Hide Keyboard toggle
                HStack(spacing: 4) {
                    symbolKey("return", label: "Enter", accent: true, id: "command-bar-key-enter") { sendBytes([0x0d]) }
                    keyboardToggleButton
                }
                .padding(.trailing, 8)
            }
            .padding(.bottom, 6)
        }
        .background(theme.swiftUISurface)
        .background(IOSFrameProbeView(probe: keepKeyboardProbe, keepsKeyboard: true))
        .overlay(alignment: .top) { theme.swiftUIBorder.frame(height: 0.5) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .onDisappear {
            copiedTask?.cancel()
            copiedTask = nil
            attachmentBannerTask?.cancel()
            attachmentBannerTask = nil
        }
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task { await handlePickedPhoto(item) }
        }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            Task { await handleImportedFile(result) }
        }
    }

    private var keyboardToggleButton: some View {
        Button {
            if isKeyboardActive {
                dismissKeyboard()
            } else {
                showKeyboard()
            }
        } label: {
            Image(systemName: isKeyboardActive ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(isKeyboardActive ? .white : theme.swiftUIAccent)
                .frame(minWidth: 36, minHeight: 30)
                .background(
                    isKeyboardActive ? theme.swiftUIAccent : theme.swiftUISurfaceElevated,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isKeyboardActive ? Color.clear : theme.swiftUIBorder, lineWidth: 0.8)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isKeyboardActive ? "Hide keyboard" : "Show keyboard")
        .accessibilityIdentifier(isKeyboardActive ? "command-bar-hide-keyboard" : "command-bar-show-keyboard")
    }

    private func showKeyboard() {
        NotificationCenter.default.post(name: .vibeFocusTerminalKeyboard, object: pane.id)
        // If no terminal view claimed first responder synchronously (e.g. disconnected preview), focus the command field.
        DispatchQueue.main.async {
            if !keyboardVisible && !composerFocused {
                composerFocused = true
            }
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

    private func performSelectAll() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if composerFocused {
            UIApplication.shared.sendAction(#selector(UIResponderStandardEditActions.selectAll(_:)), to: nil, from: nil, for: nil)
        } else {
            NotificationCenter.default.post(
                name: .vibeTerminalEditAction,
                object: pane.id,
                userInfo: ["action": "selectAll"]
            )
        }
    }

    private func performCopy() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if composerFocused {
            let before = UIPasteboard.general.changeCount
            UIApplication.shared.sendAction(#selector(UIResponderStandardEditActions.copy(_:)), to: nil, from: nil, for: nil)
            if UIPasteboard.general.changeCount == before, !draft.isEmpty {
                UIPasteboard.general.string = draft
            }
        } else {
            NotificationCenter.default.post(
                name: .vibeTerminalEditAction,
                object: pane.id,
                userInfo: ["action": "copy"]
            )
        }
        copiedFlash = true
        if TerminalSettings.shared.clipboardSyncEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                if let text = UIPasteboard.general.string, !text.isEmpty {
                    try? session?.pushClipboardToHost(text, respectGate: true)
                }
            }
        }
        copiedTask?.cancel()
        copiedTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            copiedFlash = false
        }
    }

    private func handlePickedPhoto(_ item: PhotosPickerItem) async {
        uploadingAttachment = true
        defer { uploadingAttachment = false }
        do {
            guard let raw = try await item.loadTransferable(type: Data.self), !raw.isEmpty else {
                showAttachmentBanner(String(appLocalized: "Could not read selected photo."), isError: true)
                return
            }
            var payload = raw
            var mime = "image/png"
            var filename = "screenshot.png"
            // Re-encode oversized camera photos to JPEG so mobile uploads stay fast and under the 10 MB cap.
            if payload.count > 4 * 1024 * 1024, let img = UIImage(data: raw), let jpeg = img.jpegData(compressionQuality: 0.82) {
                payload = jpeg
                mime = "image/jpeg"
                filename = "photo.jpg"
            } else if let contentType = item.supportedContentTypes.first, let preferredMime = contentType.preferredMIMEType {
                mime = preferredMime
                if let ext = contentType.preferredFilenameExtension {
                    filename = "photo.\(ext)"
                }
            }
            try await pane.attachFile(filename: filename, mimeType: mime, data: payload)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showAttachmentBanner(String(appLocalized: "Photo attached to terminal"), isError: false)
        } catch {
            showAttachmentBanner(error.localizedDescription, isError: true)
        }
    }

    private func handleImportedFile(_ result: Result<[URL], Error>) async {
        switch result {
        case .failure(let error):
            showAttachmentBanner(error.localizedDescription, isError: true)
        case .success(let urls):
            guard let url = urls.first else { return }
            uploadingAttachment = true
            defer { uploadingAttachment = false }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                if let size = (attrs[.size] as? NSNumber)?.intValue, size > TerminalSession.maxAttachmentBytes {
                    throw TerminalSession.AttachmentError.tooLarge(maxBytes: TerminalSession.maxAttachmentBytes)
                }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let filename = url.lastPathComponent
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                try await pane.attachFile(filename: filename, mimeType: mime, data: data)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showAttachmentBanner(String(appLocalized: "Attached \(filename)"), isError: false)
            } catch {
                showAttachmentBanner(error.localizedDescription, isError: true)
            }
        }
    }

    private func showAttachmentBanner(_ message: String, isError: Bool) {
        attachmentBanner = (message, isError)
        attachmentBannerTask?.cancel()
        attachmentBannerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: isError ? 3_500_000_000 : 2_200_000_000)
            guard !Task.isCancelled else { return }
            attachmentBanner = nil
        }
    }

    private func performPaste() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if composerFocused {
            if let text = UIPasteboard.general.string, !text.isEmpty {
                draft += text
            }
        } else {
            NotificationCenter.default.post(
                name: .vibeTerminalEditAction,
                object: pane.id,
                userInfo: ["action": "paste"]
            )
        }
    }

    private func keyButton(_ title: String, id: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
                .padding(.horizontal, 7)
                .frame(minWidth: 28, minHeight: 30)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id ?? "command-bar-key-\(title)")
    }

    private func localizedKeyButton(_ title: LocalizedStringKey, id: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(accent ? .white : theme.swiftUIForeground)
                .padding(.horizontal, 8)
                .frame(minWidth: 34, minHeight: 30)
                .background(accent ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func symbolKey(_ symbol: String, label: LocalizedStringKey, accent: Bool = false, id: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent ? theme.swiftUIAccent : theme.swiftUIForeground)
                .frame(minWidth: 28, minHeight: 30)
                .background(accent ? theme.swiftUIAccent.opacity(0.18) : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id ?? "command-bar-symbol-\(symbol)")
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
        .accessibilityIdentifier("command-bar-mod-\(title.lowercased())")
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
