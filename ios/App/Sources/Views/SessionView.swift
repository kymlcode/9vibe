import SwiftUI
import VibeTransport

/// One open computer: status screens while connecting or failing, the terminal once connected.
struct SessionView: View {
    let session: HostSession
    /// Once a terminal has been on screen, keep it there through a reconnect instead of flashing a status screen.
    @State private var hadTerminal = false
    @State private var showFiles = false
    @State private var showDesktop = false
    /// The one terminal pane this screen shows (the workspace with several blocks replaces this).
    @State private var pane: TerminalPane?

    var body: some View {
        content
            .navigationTitle(session.profile.name)
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if pane == nil { pane = session.pane(UUID()) }      // before connecting, so the connect gives it a terminal
                await session.connect()
            }
            .onChange(of: session.phase) { _, phase in if phase == .connected { hadTerminal = true } }
            .toolbar {
                if session.phase == .connected {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showFiles = true } label: { Image(systemName: "folder").accessibilityLabel("Files") }
                            .accessibilityIdentifier("files-button")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showDesktop = true } label: { Image(systemName: "display").accessibilityLabel("Remote desktop") }
                            .accessibilityIdentifier("desktop-button")
                    }
                }
            }
            .sheet(isPresented: $showFiles) { FilesView(session: session) }
            .fullScreenCover(isPresented: $showDesktop) { RemoteDesktopView(session: session) }
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .connected:
            if let pane { TerminalScreen(session: session, pane: pane) }
        case .failed where hadTerminal && session.isReconnecting:
            if let pane { TerminalScreen(session: session, pane: pane) }
        case .idle, .connecting:
            StatusView(symbol: nil, title: "Connecting to \(session.profile.name)…", detail: nil, retry: nil)
        case .awaitingApproval:
            StatusView(symbol: "lock.shield", title: "Waiting for approval",
                       detail: "On your computer, allow this device to connect.", retry: nil,
                       code: (label: "Your computer shows this device as", value: session.deviceCode))
        case .failed(let failure):
            StatusView(symbol: "exclamationmark.triangle", title: "Could not connect",
                       detail: Self.message(for: failure), retry: { Task { await session.retry() } })
        }
    }

    static func message(for failure: HostSession.Failure) -> LocalizedStringKey {
        switch failure {
        case .noKey: "No key is saved for this computer. Remove it and add it again."
        case .rejected(.mismatch): "The key was not accepted. Check it and add the computer again."
        case .rejected(.sealUnreadable): "The computer's key has changed. Check its fingerprint on the computer, then add it again."
        case .rejected(.proofTimeout): "The computer did not answer in time."
        case .rejected(.deviceRejected): "The computer refused this device."
        case .rejected(.other): "The computer refused the connection."
        case .codeRefused: "The computer did not accept the code. It was wrong or had already been used. Remove this computer and add it again with a new code."
        case .hostKeyChanged: "The computer's keys are not the ones saved when it was added, so nothing was sent. If you reinstalled 9Vibe on it, remove this computer and add it again with a new code."
        case .hostOffline: "The computer is not online. Open 9Vibe on it."
        case .computerGone: "The server no longer knows this computer. Remove it and add it again with a new code."
        case .unreachable: "Could not reach the computer. Check the address and your network."
        case .timedOut: "Nobody allowed this device in time."
        case .lost: "The connection was lost."
        case .other(let text): "Something went wrong: \(text)"
        }
    }
}

private struct StatusView: View {
    let symbol: String?
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    let retry: (() -> Void)?
    /// A value the person compares with what the computer shows (the device code on the approval prompt).
    var code: (label: LocalizedStringKey, value: String)? = nil

    var body: some View {
        VStack(spacing: 14) {
            // Only the message is merged into one element. The Retry button must stay its own control: merged
            // into the group, VoiceOver and UI tests could not activate it.
            VStack(spacing: 14) {
                if let symbol { Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.secondary) } else { ProgressView().controlSize(.large) }
                Text(title).font(.headline).multilineTextAlignment(.center)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                if let code {
                    Text(code.label).font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: code.value).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                }
                if symbol == "lock.shield" { ProgressView() }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("status")
            if let retry { Button("Retry", action: retry).buttonStyle(.borderedProminent).accessibilityIdentifier("retry") }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
