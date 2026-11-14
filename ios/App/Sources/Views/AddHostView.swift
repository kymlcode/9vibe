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
                    SecureField("Key", text: $draft.key, prompt: Text("sk-…"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("host-key")
                    TextField("Host key (recommended)", text: $draft.hostKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("host-pinned-key")
                } footer: {
                    Text("Enter the full key shown by 9Vibe on your computer. With the host key the key is encrypted so only your computer can read it; without it, it is sent as it is. Use that only on a network you trust.")
                }
                if let problem {
                    Section { Label { Text(problem) } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) } }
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
