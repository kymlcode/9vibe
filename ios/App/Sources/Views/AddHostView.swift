import SwiftUI

/// Manual entry. The normal way to add a computer will be scanning its QR code (needs the pairing backend); until
/// then this is how a key, address and host key get into the app.
struct AddHostView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft = HostDraft()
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
            .navigationTitle("Add computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add)
                        .disabled(draft.address.isEmpty || draft.key.isEmpty)
                        .accessibilityIdentifier("add-confirm")
                }
            }
        }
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

    static func message(for problem: HostDraft.Problem) -> LocalizedStringKey {
        switch problem {
        case .badAddress: "The address is not valid."
        case .badKey: "The key is not valid."
        case .keyHasNoTail: "Enter the full key, not just its first part."
        case .badHostKey: "The host key is not valid."
        }
    }
}
