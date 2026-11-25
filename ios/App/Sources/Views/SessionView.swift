import SwiftUI
import VibeTransport

/// One open computer: status screens while connecting or failing, its workspace once connected.
struct SessionView: View {
    let session: HostSession
    let workspace: WorkspaceModel
    /// True while the user is actively viewing the Canvas screen (false while kept warm behind HomeHubView).
    var isCanvasVisible: Bool = true
    @Environment(AppModel.self) private var app
    /// Once the workspace has been on screen, keep it there through a reconnect instead of flashing a status screen.
    @State private var hadWorkspace = false

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        VStack(spacing: 0) {
            if !showingWorkspace {
                HStack(spacing: 8) {
                    Button { app.closeCanvas() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("canvas-back")
                    Text(verbatim: session.profile.name)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 4)
                .background(theme.swiftUISurface.ignoresSafeArea(edges: .top))
                .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .task(id: session.profile.id) {
            hadWorkspace = (session.phase == .connected)
            if session.phase == .idle {
                await session.connect()
            }
        }
        .onChange(of: session.phase) { _, phase in if phase == .connected { hadWorkspace = true } }
    }

    private var showingWorkspace: Bool {
        if workspace.isMultiComputer { return true }
        if case .connected = session.phase { return true }
        if case .idle = session.phase, session.hasCachedCanvasPreview { return true }
        if case .connecting = session.phase, session.hasCachedCanvasPreview { return true }
        if case .failed = session.phase, hadWorkspace && (session.isReconnecting || session.isRetrying) { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        if workspace.isMultiComputer {
            WorkspaceView(model: workspace, isCanvasVisible: isCanvasVisible)
        } else {
            switch session.phase {
            case .connected:
                WorkspaceView(model: workspace, isCanvasVisible: isCanvasVisible)
            case .idle where session.hasCachedCanvasPreview,
                 .connecting where session.hasCachedCanvasPreview:
                WorkspaceView(model: workspace, isCanvasVisible: isCanvasVisible)
            case .failed where hadWorkspace && (session.isReconnecting || session.isRetrying):
                WorkspaceView(model: workspace, isCanvasVisible: isCanvasVisible)
            case .idle, .connecting:
                PatientLoadingView(kind: .computer(name: session.profile.name))
                    .padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("status")
            case .awaitingApproval:
                StatusView(symbol: "lock.shield", title: "Waiting for approval",
                           detail: "On your computer, allow this device to connect.", retry: nil,
                           code: (label: "Your computer shows this device as", value: session.deviceCode))
            case .failed(let failure):
                StatusView(symbol: (session.isReconnecting || session.isRetrying) ? "wave.3.right" : "desktopcomputer",
                           title: (session.isReconnecting || session.isRetrying) ? "Reconnecting smoothly…" : "Could not connect",
                           detail: Self.message(for: failure),
                           retrying: session.isRetrying,
                           autoChecking: session.isReconnecting,
                           retry: { Task { await session.retry() } })
            }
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
    var retrying: Bool = false
    var autoChecking: Bool = false
    let retry: (() -> Void)?
    /// A value the person compares with what the computer shows (the device code on the approval prompt).
    var code: (label: LocalizedStringKey, value: String)? = nil

    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private var isActivelyWaiting: Bool { retrying || autoChecking || symbol == "lock.shield" }

    var body: some View {
        VStack(spacing: 16) {
            // Only the message is merged into one element. The Retry button must stay its own control: merged
            // into the group, VoiceOver and UI tests could not activate it.
            VStack(spacing: 12) {
                if let symbol {
                    ZStack {
                        Circle()
                            .fill((isActivelyWaiting ? theme.swiftUIAccent : theme.swiftUIMuted).opacity(0.12))
                        Image(systemName: symbol)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(isActivelyWaiting ? theme.swiftUIAccent : theme.swiftUIMuted)
                    }
                    .frame(width: 58, height: 58)
                }
                Text(title)
                    .font(.headline)
                    .foregroundStyle(theme.swiftUIForeground)
                    .multilineTextAlignment(.center)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIMuted)
                        .multilineTextAlignment(.center)
                }
                if let code {
                    Text(code.label).font(.footnote).foregroundStyle(theme.swiftUIMuted)
                    Text(verbatim: code.value)
                        .font(.system(.title3, design: .monospaced))
                        .foregroundStyle(theme.swiftUIForeground)
                        .textSelection(.enabled)
                }
                if isActivelyWaiting {
                    CalmProgressTrack(height: 3.5, accent: theme.swiftUIAccent)
                        .frame(maxWidth: 220)
                        .padding(.top, 2)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("status")
            if let retry {
                Button(action: retry) {
                    Text(retrying ? "Reconnecting…" : "Retry")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 112)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.swiftUIAccent)
                .disabled(retrying)
                .accessibilityIdentifier("retry")
                if autoChecking && !retrying {
                    Text("Automatically reconnecting in the background…")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.swiftUIBackground)
    }
}
