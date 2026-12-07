import AppKit
import MacCore
import SwiftUI

/// Compact menu bar popover (360pt wide) for instant status, pending approval, quick QR pairing,
/// one-click toggles, and direct shortcuts into the full Dashboard window.
struct MenuContent: View {
    let model: HostModel
    @State private var copiedCode = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let refusal = model.refusal {
                RefusalView(refusal: refusal, model: model)
            }

            if case .running = model.phase {
                if !model.pending.isEmpty {
                    pendingBanner
                }

                quickJumpStrip

                PairingView(model: model, compact: true, copiedCode: $copiedCode)

                quickControls
            }

            footer
        }
        .padding(14)
        .frame(width: 360)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
                    .frame(width: 32, height: 32)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                    )
                    .overlay(
                        Image("TaoMark")
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 24, height: 24)
                    )
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image("TaoWordmark")
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 16)
                        .accessibilityLabel("TAO")
                    if let ver = model.hostVersion {
                        Text(verbatim: "v\(ver)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if case .running = model.phase {
                let counts = model.agentActivityCounts
                HStack(spacing: 4) {
                    if counts.blocked > 0 {
                        miniBadge(symbol: "exclamationmark.bubble.fill", count: counts.blocked, tint: .orange)
                    }
                    if counts.working > 0 {
                        miniBadge(symbol: "sparkles", count: counts.working, tint: .accentColor)
                    }
                    if counts.done > 0 {
                        miniBadge(symbol: "checkmark.circle.fill", count: counts.done, tint: .green)
                    }
                }
            }
        }
    }

    private var pendingBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.pending) { req in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "person.badge.shield.checkmark.fill")
                            .foregroundStyle(.orange)
                        Text("Device waiting for approval")
                            .font(.caption.weight(.semibold))
                        Spacer()
                    }
                    Text(verbatim: "\(String(req.deviceId.prefix(12))) · \(req.ip ?? "unknown")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Deny") { model.rejectPending(req) }
                            .controlSize(.small)
                            .t3Tooltip("Reject this pairing request")
                        Button("Allow") { model.approvePending(req) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .t3Tooltip("Approve this device to connect")
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.8))
            }
        }
    }

    private var quickJumpStrip: some View {
        HStack(spacing: 6) {
            jumpPill(symbol: "apple.terminal", title: "Sessions", badge: model.sessions.count, section: .sessions)
            jumpPill(symbol: "iphone", title: "Devices", badge: model.connections.count, section: .devices)
            jumpPill(symbol: "chart.xyaxis.line", title: "Usage", badge: nil, section: .quota)
            jumpPill(symbol: "doc.text", title: "Logs", badge: nil, section: .logs)
        }
    }

    private func jumpPill(symbol: String, title: LocalizedStringKey, badge: Int?, section: DashboardSection) -> some View {
        Button {
            MainWindow.show(section: section)
        } label: {
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                    if let badge, badge > 0 {
                        Text(verbatim: "\(badge)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .t3Tooltip(title)
    }

    private var quickControls: some View {
        let screen = model.state?.screenRecording ?? model.screenRecordingGranted
        let access = model.state?.accessibility ?? model.accessibilityGranted
        let permsReady = screen && access
        let attached: Bool = { if case .running(let a) = model.phase { return a }; return false }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Remote access", systemImage: "network")
                    .font(.callout)
                Spacer()
                Toggle("", isOn: Binding(get: { model.remoteEnabled }, set: { next in
                    if next && !WorkbenchModel.shared.auth.isSignedIn {
                        WorkbenchModel.shared.requireSignIn(reason: String(appLocalized: "Sign in to enable Remote Access.")) {
                            model.setRemoteEnabled(true)
                        }
                    } else {
                        model.setRemoteEnabled(next)
                    }
                }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .t3PointerCursor()
            }

            HStack {
                Label("Remote desktop", systemImage: "display")
                    .font(.callout)
                Spacer()
                if permsReady {
                    Toggle("", isOn: Binding(get: { model.state?.desktopEnabled == true }, set: { next in
                        if next && !WorkbenchModel.shared.auth.isSignedIn {
                            WorkbenchModel.shared.requireSignIn(reason: String(appLocalized: "Sign in to enable Remote Desktop.")) {
                                model.setDesktopEnabled(true)
                            }
                        } else {
                            model.setDesktopEnabled(next)
                        }
                    }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .t3PointerCursor()
                } else {
                    Button("Permissions…") { MainWindow.show(section: .overview) }
                        .controlSize(.small)
                        .foregroundStyle(.orange)
                        .t3Tooltip("Open permissions setup in Dashboard")
                }
            }

            if !permsReady && !attached {
                HStack(spacing: 8) {
                    if !screen {
                        Button("Allow Screen Recording") { PermissionGuide.show(.screenRecording) }
                            .font(.caption)
                            .buttonStyle(.link)
                            .t3Tooltip("Grant macOS Screen Recording permission")
                    }
                    if !access {
                        Button("Allow Accessibility") { PermissionGuide.show(.accessibility) }
                            .font(.caption)
                            .buttonStyle(.link)
                            .t3Tooltip("Grant macOS Accessibility permission")
                    }
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.needsRecovery {
                VStack(alignment: .leading, spacing: 6) {
                    Label("The host failed to start several times.", systemImage: "exclamationmark.octagon")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    HStack(spacing: 8) {
                        Button("Retry") { model.retryAfterRecovery() }
                            .t3Tooltip("Retry starting the local host")
                        Button("Copy Log") { model.copyRecentLog() }
                            .t3Tooltip("Copy recent host logs")
                        Button("Open Log") { NSWorkspace.shared.open(model.logURL) }
                            .t3Tooltip("Open raw host log file")
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            Divider()
            Button {
                WorkbenchWindow.show()
            } label: {
                Label("Open Workbench", systemImage: "sparkles.rectangle.stack")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .t3Tooltip("Open the TAO desktop workbench", shortcut: "⇧⌘W")
            HStack(spacing: 8) {
                Button {
                    MainWindow.show()
                } label: {
                    Label("Open Dashboard", systemImage: "macwindow")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .keyboardShortcut("o")
                .t3Tooltip("Open Host Dashboard & Settings", shortcut: "⌘O")

                switch model.phase {
                case .stopped, .problem:
                    Button("Start") { model.start() }
                        .controlSize(.regular)
                        .t3Tooltip("Start local TAO host")
                case .running(let attached):
                    if !attached {
                        Button("Stop") { model.stop() }
                            .controlSize(.regular)
                            .t3Tooltip("Stop local TAO host")
                    }
                default:
                    EmptyView()
                }
            }

            HStack {
                Text(verbatim: "TAO Mac v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.30")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Open log") { NSWorkspace.shared.open(model.logURL) }
                    .font(.caption)
                    .buttonStyle(.link)
                    .t3Tooltip("Open host log file")
                Text(verbatim: "·").foregroundStyle(.tertiary)
                Button("Quit") { NSApp.terminate(nil) }
                    .font(.caption)
                    .buttonStyle(.link)
                    .keyboardShortcut("q")
                    .t3Tooltip("Quit TAO", shortcut: "⌘Q")
            }
        }
    }

    private func miniBadge(symbol: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            Text(verbatim: "\(count)").font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(tint.opacity(0.14), in: Capsule())
    }

    private var statusColor: Color {
        switch model.phase {
        case .running: model.state?.isOnline == true ? .green : .orange
        case .starting, .checking: .yellow
        case .stopped: .gray
        case .problem: .red
        }
    }

    private var statusText: String {
        switch model.phase {
        case .checking: String(appLocalized: "Checking…")
        case .starting: String(appLocalized: "Starting the host…")
        case .stopped: String(appLocalized: "The host is not running")
        case .problem(let text): text
        case .running(let attached):
            if model.state?.isOnline != true { String(appLocalized: "Running, not reachable from your phone yet") }
            else if attached { String(appLocalized: "Running (started in a terminal). Phones can connect.") }
            else { String(appLocalized: "Running. Phones can connect.") }
        }
    }
}

struct RefusalView: View {
    let refusal: StartRefusal
    let model: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            switch refusal {
            case .hostFolderMissing:
                Button("Choose the TAO folder…") { model.chooseHostFolder() }
                    .t3Tooltip("Select your local TAO repository folder")
            case .nodeMissing:
                Button("Get Node.js") { NSWorkspace.shared.open(URL(string: "https://nodejs.org/en/download")!) }
                    .t3Tooltip("Open Node.js download page")
            case .envFileWouldOverride(let files):
                Text(verbatim: files.joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            case .portUsedByOtherProgram:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var message: LocalizedStringKey {
        switch refusal {
        case .nodeMissing: "Node.js 22.14 or newer is needed and was not found."
        case .hostFolderMissing: "The TAO folder was not found."
        case .envFileWouldOverride: "These files would change the host's safety settings. Move them away first:"
        case .portUsedByOtherProgram: "Another program is using port 2308. Starting would stop it, so TAO did not start. Close that program and try again."
        }
    }
}

struct PairingView: View {
    let model: HostModel
    var compact: Bool = false
    @Binding var copiedCode: Bool

    private var workbench: WorkbenchModel { WorkbenchModel.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Add a phone").font(.subheadline.weight(.semibold))
                Spacer()
                if model.busyNewCode {
                    TaoGeometricLoader(size: .small)
                }
            }

            if !workbench.auth.isSignedIn {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sign in to pair your phone")
                            .font(.callout.weight(.medium))
                        Text("Sign in to generate a pairing QR code for this Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Button("Sign In") {
                        workbench.requireSignIn(reason: String(appLocalized: "Sign in to generate a pairing QR code.")) {
                            model.newCode()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .t3Tooltip("Sign in to TAO to generate a pairing QR code")
                }
                .padding(.vertical, 4)
            } else if let code = model.codeText {
                HStack(alignment: .top, spacing: 14) {
                    if let url = model.qrURL, let image = QRCode.image(for: url, scale: 4) {
                        Image(decorative: image, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: compact ? 108 : 144, height: compact ? 108 : 144)
                            .padding(6)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityLabel("QR code to add this Mac")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: code)
                            .font(.system(compact ? .title3 : .title2, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                        if let expires = model.codeExpires {
                            HStack(spacing: 4) {
                                Image(systemName: "clock").font(.caption2)
                                Text(expires, style: .relative).font(.caption)
                            }
                            .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Button(copiedCode ? "Copied" : "Copy code") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                                copiedCode = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedCode = false }
                            }
                            .controlSize(.small)
                            .t3Tooltip("Copy one-time pairing code")

                            Button("New code") {
                                workbench.requireSignIn(reason: String(appLocalized: "Sign in to generate a pairing QR code.")) {
                                    model.newCode()
                                }
                            }
                            .controlSize(.small)
                            .t3Tooltip("Generate a fresh one-time pairing code")
                            .disabled(model.busyNewCode)
                        }
                        Text("One use only.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack {
                    Text("No active pairing code.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Make a code") {
                        workbench.requireSignIn(reason: String(appLocalized: "Sign in to generate a pairing QR code.")) {
                            model.newCode()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .t3Tooltip("Generate a one-time pairing code and QR code")
                    .disabled(model.busyNewCode || !model.remoteEnabled)
                }
            }
            if let error = model.codeError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(compact ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct PermissionsView: View {
    let model: HostModel

    private var screen: Bool { model.state?.screenRecording ?? model.screenRecordingGranted }
    private var access: Bool { model.state?.accessibility ?? model.accessibilityGranted }
    private var attached: Bool { if case .running(let a) = model.phase { return a }; return false }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("To control this Mac from a phone").font(.subheadline.weight(.semibold))
            row("Screen Recording", on: screen) { PermissionGuide.show(.screenRecording) }
            row("Accessibility (mouse and keyboard)", on: access) { PermissionGuide.show(.accessibility) }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remote desktop streaming").font(.callout.weight(.medium))
                    Text("Stream displays and accept touch/trackpad input from paired phones.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { model.state?.desktopEnabled == true }, set: { next in
                    if next && !WorkbenchModel.shared.auth.isSignedIn {
                        WorkbenchModel.shared.requireSignIn(reason: String(appLocalized: "Sign in to enable Remote Desktop.")) {
                            model.setDesktopEnabled(true)
                        }
                    } else {
                        model.setDesktopEnabled(next)
                    }
                }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .t3PointerCursor()
                    .disabled(!(screen && access))
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remote access").font(.callout.weight(.medium))
                    Text("Allow paired phones to reach this Mac over relay and WebRTC.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { model.remoteEnabled }, set: { next in
                    if next && !WorkbenchModel.shared.auth.isSignedIn {
                        WorkbenchModel.shared.requireSignIn(reason: String(appLocalized: "Sign in to enable Remote Access.")) {
                            model.setRemoteEnabled(true)
                        }
                    } else {
                        model.setRemoteEnabled(next)
                    }
                }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .t3PointerCursor()
            }
            if attached && !(screen && access) {
                Text("The host was started in a terminal, so these belong to that terminal app. Allow them there, or quit that host and let TAO start it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if screen && access && model.state?.desktopEnabled != true {
                Text("Both permissions are granted. Turn on Remote desktop streaming above if needed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func row(_ title: LocalizedStringKey, on: Bool, ask: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(on ? .green : .red)
            Text(title).font(.callout)
            Spacer()
            if !on && !attached {
                Button("Allow…", action: ask)
                    .controlSize(.small)
                    .t3Tooltip("Open macOS System Settings to grant permission")
            }
        }
    }
}
