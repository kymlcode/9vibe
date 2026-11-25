import AppKit
import MacCore
import SwiftUI

struct MenuContent: View {
    let model: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let refusal = model.refusal { RefusalView(refusal: refusal, model: model) }
            if case .running = model.phase {
                PairingView(model: model)
                PermissionsView(model: model)
                DevicesView(model: model)
            }
            footer
        }
        .padding(16)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(statusColor).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("9Vibe").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private var statusColor: Color {
        switch model.phase {
        case .running: model.state?.isOnline == true ? .green : .orange
        case .starting, .checking: .yellow
        case .stopped: .gray
        case .problem: .red
        }
    }

    private var statusText: LocalizedStringKey {
        switch model.phase {
        case .checking: "Checking…"
        case .starting: "Starting the host…"
        case .stopped: "The host is not running"
        case .problem(let text): LocalizedStringKey(text)
        case .running(let attached):
            if model.state?.isOnline != true { "Running, not reachable from your phone yet" }
            else if attached { "Running (started in a terminal). Phones can connect." }
            else { "Running. Phones can connect." }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                switch model.phase {
                case .stopped, .problem: Button("Start the host") { model.start() }.buttonStyle(.borderedProminent)
                case .running(let attached): if !attached { Button("Stop the host") { model.stop() } }
                default: EmptyView()
                }
                Spacer()
                Button("Open window") { MainWindow.show() }.buttonStyle(.link)
                Button("Open log") { NSWorkspace.shared.open(model.logURL) }.buttonStyle(.link)
            }
            Toggle("Keep host running & awake automatically", isOn: Binding(get: { model.keepAlwaysRunning }, set: { model.keepAlwaysRunning = $0 })).toggleStyle(.checkbox)
            Toggle("Start the host when 9Vibe opens", isOn: Binding(get: { model.startAtOpen }, set: { model.startAtOpen = $0 })).toggleStyle(.checkbox)
            Toggle("Open 9Vibe when I log in", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })).toggleStyle(.checkbox)
            HStack {
                Text(verbatim: "v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
    }
}

struct RefusalView: View {
    let refusal: StartRefusal
    let model: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            switch refusal {
            case .hostFolderMissing: Button("Choose the 9Vibe folder…") { model.chooseHostFolder() }
            case .nodeMissing: Button("Get Node.js") { NSWorkspace.shared.open(URL(string: "https://nodejs.org/en/download")!) }
            case .envFileWouldOverride(let files): Text(verbatim: files.joined(separator: "\n")).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            case .portUsedByOtherProgram: EmptyView()
            }
        }
    }

    private var message: LocalizedStringKey {
        switch refusal {
        case .nodeMissing: "Node.js 22.14 or newer is needed and was not found."
        case .hostFolderMissing: "The 9Vibe folder was not found."
        case .envFileWouldOverride: "These files would change the host's safety settings. Move them away first:"
        case .portUsedByOtherProgram: "Another program is using port 2308. Starting would stop it, so 9Vibe did not start. Close that program and try again."
        }
    }
}

struct PairingView: View {
    let model: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a phone").font(.subheadline.weight(.semibold))
            if let code = model.codeText {
                HStack(alignment: .top, spacing: 14) {
                    if let url = model.qrURL, let image = QRCode.image(for: url, scale: 4) {
                        Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 120, height: 120).accessibilityLabel("QR code to add this Mac")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: code).font(.system(.title3, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                        if let expires = model.codeExpires { Text(expires, style: .relative).font(.caption).foregroundStyle(.secondary) }
                        Button("Copy code") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string) }.buttonStyle(.link)
                        Text("One use only.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No code at the moment.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(model.codeText == nil ? "Make a code" : "New code") { model.newCode() }.disabled(model.busyNewCode)
                if model.busyNewCode { ProgressView().controlSize(.small) }
            }
            if let error = model.codeError { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}

struct PermissionsView: View {
    let model: HostModel

    /// The host's own report is the truth about what it can do (it checks from inside its process chain); the app's own check
    /// is only a fallback until the host has answered.
    private var screen: Bool { model.state?.screenRecording ?? model.screenRecordingGranted }
    private var access: Bool { model.state?.accessibility ?? model.accessibilityGranted }
    private var attached: Bool { if case .running(let a) = model.phase { return a }; return false }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("To control this Mac from a phone").font(.subheadline.weight(.semibold))
            row("Screen Recording", on: screen) { Permissions.requestScreenRecording() }
            row("Accessibility (mouse and keyboard)", on: access) { Permissions.requestAccessibility() }
            if attached && !(screen && access) {
                Text("The host was started in a terminal, so these belong to that terminal app. Allow them there, or quit that host and let 9Vibe start it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if screen && access && model.state?.desktopEnabled != true {
                Text("Both are on. Restart the host if the remote screen does not appear.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, on: Bool, ask: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(on ? .green : .red)
            Text(title).font(.callout)
            Spacer()
            // Asking only helps when this app is the one that runs the host.
            if !on && !attached { Button("Allow…", action: ask) }
        }
    }
}

struct DevicesView: View {
    let model: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Phones that can connect").font(.subheadline.weight(.semibold))
            if model.autoApprove {
                Label("Auto-approve is ON: any phone with a valid code connects without asking.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            if model.approved.isEmpty {
                Text("None yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(model.approved) { device in
                    HStack {
                        Image(systemName: "iphone")
                        Text(verbatim: device.label?.isEmpty == false ? device.label! : String(device.deviceId.prefix(12))).font(.system(.callout, design: .monospaced))
                        Spacer()
                        Button("Remove") { model.remove(device) }.buttonStyle(.link)
                    }
                }
            }
        }
    }
}
