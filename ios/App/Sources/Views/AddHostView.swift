import SwiftUI
import UIKit
import VibeProtocol
import VibeTransport

/// Adding a computer. Styled to match 9Vibe's overall Day/Night visual language (`LayoutPickerSheet`, `ThemeGalleryView`,
/// `cloudSyncSettingsPane`). The normal path is the computer's 10-character one-time code (typed, pasted, or scanned);
/// scanning or pasting a `9VSYNC-...` Cloud Sync key auto-routes seamlessly to Cloud Sync and imports synced computers.
struct AddHostView: View {
    enum Mode: Hashable { case code, manual }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.code
    @State private var draft = HostDraft()
    @State private var code = ""
    @State private var codeName = ""
    @State private var isPairing = false
    @State private var showScanner = false
    @State private var problem: LocalizedStringKey?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        VStack(spacing: 0) {
            // Custom themed modal header (matching LayoutPickerSheet & DirectoryPickerSheet)
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.swiftUIAccent.opacity(0.16))
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                }
                .frame(width: 30, height: 30)

                Text("Add computer")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)

                Spacer()

                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 30, height: 30)
                        .background(theme.swiftUISurfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(theme.swiftUISurface)
            .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // FIRST, not last: strictly above every field so validation messages are ALWAYS visible above the
                    // software keyboard (tested by frame comparison in AppUITests).
                    if let problem {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "xmark.octagon.fill")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(theme.swiftUIForeground)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("form-problem")
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(Color.red.opacity(theme.isLight ? 0.10 : 0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.38), lineWidth: 1))
                    }

                    // Custom themed pill switcher
                    HStack(spacing: 4) {
                        modePill(.code, title: "Pairing code")
                        modePill(.manual, title: "Address and key")
                    }
                    .padding(4)
                    .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("add-mode")

                    if mode == .code { codeSections } else { manualSections }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)

            // Bottom primary CTA footer
            VStack(spacing: 0) {
                theme.swiftUIBorder.frame(height: 0.5)
                HStack(spacing: 10) {
                    if mode == .code {
                        let empty = code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        Button { pair(code) } label: {
                            Group {
                                if isPairing {
                                    ProgressView()
                                        .tint(.white)
                                        .accessibilityIdentifier("pairing-progress")
                                } else {
                                    Text("Pair")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                (empty || isPairing) ? theme.swiftUIAccent.opacity(0.42) : theme.swiftUIAccent,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(empty || isPairing)
                        .accessibilityIdentifier("pair-confirm")
                    } else {
                        let empty = draft.address.isEmpty || draft.key.isEmpty
                        Button(action: add) {
                            Text("Add")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(
                                    empty ? theme.swiftUIAccent.opacity(0.42) : theme.swiftUIAccent,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(empty)
                        .accessibilityIdentifier("add-confirm")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(theme.swiftUISurface)
            }
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showScanner) {
            QRScannerView(prompt: "Point the camera at a pairing QR code or a Cloud Sync QR code.") { scanned in
                code = scanned
                pair(scanned)
            }
        }
        .onChange(of: mode) { _, _ in problem = nil }
    }

    private func modePill(_ target: Mode, title: LocalizedStringKey) -> some View {
        let selected = mode == target
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) { mode = target }
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : theme.swiftUIMuted)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(selected ? theme.swiftUIAccent : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var codeSections: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Code")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                TextField("ABCDEF…", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                    .accessibilityIdentifier("pair-code")
                    .onSubmit { if !code.isEmpty { pair(code) } }
            }

            HStack(spacing: 10) {
                Button {
                    if let pasted = UIPasteboard.general.string {
                        code = pasted
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13.5, weight: .medium))
                        Text("Paste")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button { showScanner = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Scan QR code")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(theme.swiftUIAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(theme.swiftUIAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIAccent.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("scan-qr")
            }

            Text("Open 9Vibe on your computer and show its pairing code or QR code. You can also scan a 9VSYNC Cloud Sync QR code from another phone.")
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))

        VStack(alignment: .leading, spacing: 6) {
            Text("Name (optional)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.swiftUIMuted)
            TextField("Name (optional)", text: $codeName)
                .font(.body)
                .foregroundStyle(theme.swiftUIForeground)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                .accessibilityIdentifier("pair-name")
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    @ViewBuilder
    private var manualSections: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField(label: "Name", placeholder: "Name", text: $draft.name, id: "host-name")
            labeledField(
                label: "Address",
                placeholder: "192.168.1.5:2308",
                text: $draft.address,
                id: "host-address",
                keyboard: .URL,
                autocap: .never,
                disableAutocorrect: true,
                monospaced: true
            )
            Text("The address of your computer, or of the relay in front of it.")
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))

        VStack(alignment: .leading, spacing: 12) {
            // Deliberately NOT a SecureField (see docs/ios-app.md): prevents iOS from offering "Save Password?"
            // to iCloud Keychain for a device-bound secret.
            labeledField(
                label: "Key",
                placeholder: "sk-…",
                text: $draft.key,
                id: "host-key",
                keyboard: .asciiCapable,
                autocap: .never,
                disableAutocorrect: true,
                monospaced: true
            )
            labeledField(
                label: "Host key (recommended)",
                placeholder: "Host key (recommended)",
                text: $draft.hostKey,
                id: "host-pinned-key",
                keyboard: .asciiCapable,
                autocap: .never,
                disableAutocorrect: true,
                monospaced: true
            )
            Text("Enter the full key shown by 9Vibe on your computer. With the host key the key is encrypted so only your computer can read it; without it, it is sent as it is. Use that only on a network you trust.")
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private func labeledField(
        label: LocalizedStringKey,
        placeholder: LocalizedStringKey,
        text: Binding<String>,
        id: String,
        keyboard: UIKeyboardType = .default,
        autocap: TextInputAutocapitalization = .sentences,
        disableAutocorrect: Bool = false,
        monospaced: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.swiftUIMuted)
            TextField(placeholder, text: text)
                .font(monospaced ? .system(size: 14, design: .monospaced) : .body)
                .foregroundStyle(theme.swiftUIForeground)
                .keyboardType(keyboard)
                .textInputAutocapitalization(autocap)
                .autocorrectionDisabled(disableAutocorrect)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                .accessibilityIdentifier(id)
        }
    }

    private func pair(_ text: String) {
        guard !isPairing else { return }
        problem = nil
        // Smart auto-routing: if the user scanned or pasted a 9VSYNC Cloud Sync key (from another iPhone/iPad)
        // here in "Add computer", seamlessly join the Cloud Sync Vault, import computers/workspaces, and land cleanly!
        if SyncVaultKey.parse(text) != nil {
            isPairing = true
            let hadNoProfiles = app.profiles.isEmpty
            Task {
                defer { isPairing = false }
                do {
                    _ = try app.joinCloudSync(keyText: text)
                    await app.syncCloudNow()
                    if hadNoProfiles && !app.profiles.isEmpty {
                        if let first = app.profiles.first {
                            app.activate(first, connect: true)
                        }
                        app.activeTab = .sessions
                    } else {
                        app.openCloudSyncSettings()
                    }
                    dismiss()
                } catch {
                    problem = "Could not save the sync key to this device's Keychain."
                }
            }
            return
        }
        if Self.looksLikeSyncKeyAttempt(text) {
            problem = "Invalid sync key. Check for typos or scan the QR code again."
            return
        }
        isPairing = true
        Task {
            defer { isPairing = false }
            do {
                let profile = try await app.pair(code: text, name: codeName)
                dismiss()
                app.open(profile, connect: true)
            } catch let e as PairingError {
                problem = Self.message(for: e)
            } catch {
                problem = "Could not save the key on this device."
            }
        }
    }

    private static func looksLikeSyncKeyAttempt(_ raw: String) -> Bool {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return upper.hasPrefix("9VSYNC") || upper.contains("VIBE9://SYNC") || upper.contains("/SYNC#")
    }

    private func add() {
        do {
            try app.add(draft)
            dismiss()
        } catch let p as HostDraft.Problem {
            problem = Self.message(for: p)
        } catch {
            problem = "Could not save the key on this device."
        }
    }

    static func message(for error: PairingError) -> LocalizedStringKey {
        switch error {
        case .notACode: "That is not a pairing code. It has 10 letters and digits, for example ABCDEFXYRP."
        case .missingFingerprint: "This code has no fingerprint, so the computer cannot be verified. Update 9Vibe on your computer and show a new code."
        case .fingerprintMismatch: "The computer's keys do not match the code, so nothing was sent. Check that you typed the whole code, or that you are on a network you trust, then show a new code."
        case .hostKeysMissing: "The server did not give the computer's keys, so it cannot be verified."
        case .wrongComputer: "The server named a different computer than the code did."
        case .backend(.invalidCode): "The code was not found or was already used. Show a new code on your computer."
        case .backend(.expiredCode): "The code has expired. Show a new code on your computer."
        case .backend(.noSession): "The server does not know this computer. Open 9Vibe on it and show a new code."
        case .backend(.hostOffline), .backend(.notReady): "The computer is not online. Open 9Vibe on it and try again."
        case .backend(.tooManyAttempts): "Too many attempts. Wait a minute and try again."
        case .backend(.unreachable): "Could not reach the pairing server. Check your network."
        case .backend(.badReply): "The pairing server gave an answer this app cannot use."
        }
    }

    static func message(for problem: HostDraft.Problem) -> LocalizedStringKey {
        switch problem {
        case .badAddress: "The address is not valid."
        case .badKey: "The key is not valid."
        case .keyHasNoTail: "Enter the full key, not just its first part."
        case .badHostKey: "The host key is not valid."
        }
    }
}
