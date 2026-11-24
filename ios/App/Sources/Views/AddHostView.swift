import SwiftUI
import VibeProtocol
import VibeTransport

/// Adding a computer. The normal way is its one-time code (typed, pasted or scanned): the app checks the computer's keys
/// against the fingerprint inside the code. Entering the address and key by hand stays for computers on a trusted network
/// and for troubleshooting.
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

    var body: some View {
        NavigationStack {
            Form {
                // FIRST, not last: below the fields it ends up behind the software keyboard, and the person sees
                // "Add" do nothing without knowing why (found by looking at a screenshot of the failing case).
                if let problem {
                    Section {
                        Label { Text(problem) } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }
                            .accessibilityIdentifier("form-problem")
                    }
                }
                Section {
                    Picker("Method", selection: $mode) {
                        Text("Pairing code").tag(Mode.code)
                        Text("Address and key").tag(Mode.manual)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("add-mode")
                }
                if mode == .code { codeSections } else { manualSections }
            }
            .navigationTitle("Add computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isPairing {
                        ProgressView().accessibilityIdentifier("pairing-progress")
                    } else if mode == .code {
                        Button("Pair") { pair(code) }
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("pair-confirm")
                    } else {
                        Button("Add", action: add)
                            .disabled(draft.address.isEmpty || draft.key.isEmpty)
                            .accessibilityIdentifier("add-confirm")
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerView(prompt: "Point the camera at a pairing QR code or a Cloud Sync QR code.") { scanned in
                    code = scanned
                    pair(scanned)
                }
            }
            .onChange(of: mode) { _, _ in problem = nil }
        }
    }

    @ViewBuilder
    private var codeSections: some View {
        Section {
            TextField("Code", text: $code, prompt: Text("ABCDEF…"))
                .textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable)
                .font(.system(.body, design: .monospaced))
                .accessibilityIdentifier("pair-code")
                .onSubmit { if !code.isEmpty { pair(code) } }
            HStack {
                PasteButton(payloadType: String.self) { strings in if let first = strings.first { code = first } }
                Spacer()
                Button { showScanner = true } label: { Label("Scan QR code", systemImage: "qrcode.viewfinder") }
                    .accessibilityIdentifier("scan-qr")
            }
        } footer: {
            Text("Open 9Vibe on your computer and show its pairing code or QR code. The code contains a fingerprint of your computer, so this app can tell that it is really talking to it.")
        }
        Section {
            TextField("Name (optional)", text: $codeName).accessibilityIdentifier("pair-name")
        }
    }

    @ViewBuilder
    private var manualSections: some View {
        Section {
            TextField("Name", text: $draft.name)
                .accessibilityIdentifier("host-name")
            TextField("Address", text: $draft.address, prompt: Text("192.168.1.5:2308"))
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .accessibilityIdentifier("host-address")
        } footer: {
            Text("The address of your computer, or of the relay in front of it.")
        }
        Section {
            // Deliberately NOT a SecureField. This is a device secret, not an account password: next to other
            // text fields a secure field makes iOS treat the form as a login and offer "Save Password?" when it
            // is dismissed (observed on iOS 26.2, and .textContentType(.oneTimeCode) did not stop it). Accepting
            // would copy the key into iCloud Keychain and sync it to other devices, against the design (the
            // Keychain item is "this device only"). The cost is that the key is visible while typed; it is
            // normally pasted, and scanning the computer's QR code will replace typing it.
            TextField("Key", text: $draft.key, prompt: Text("sk-…"))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .accessibilityIdentifier("host-key")
            TextField("Host key (recommended)", text: $draft.hostKey)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("host-pinned-key")
        } footer: {
            Text("Enter the full key shown by 9Vibe on your computer. With the host key the key is encrypted so only your computer can read it; without it, it is sent as it is. Use that only on a network you trust.")
        }
    }

    private func pair(_ text: String) {
        guard !isPairing else { return }
        problem = nil
        // Smart auto-routing: if the user scanned or pasted a 9VSYNC Cloud Sync key (from another iPhone/iPad)
        // here in "Add computer", seamlessly join the Cloud Sync Vault and jump straight to Settings -> Cloud Sync!
        if SyncVaultKey.parse(text) != nil {
            isPairing = true
            Task {
                defer { isPairing = false }
                do {
                    _ = try app.joinCloudSync(keyText: text)
                    await app.syncCloudNow()
                    app.openCloudSyncSettings()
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
                app.open(profile)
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
