import AppKit
import MacCore
import SwiftUI
import WorkbenchCore

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview
    case devices
    case sessions
    case quota
    case logs
    case appearance

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .overview: "Overview"
        case .devices: "Devices"
        case .sessions: "Sessions & Agents"
        case .quota: "Usage"
        case .logs: "Logs & Settings"
        case .appearance: "Appearance"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .devices: "iphone"
        case .sessions: "apple.terminal"
        case .quota: "chart.xyaxis.line"
        case .logs: "gearshape.2"
        case .appearance: "paintpalette"
        }
    }
}

/// Full native macOS interactive Dashboard window (`NavigationSplitView`) keeping Mac and iOS v0.1.30 in sync:
/// Overview/QR Pairing/Permissions, Device Management (Online/Rename/Disconnect/Rejected/Auto-approve),
/// Live Terminal & AI Agent Sessions, Live AI Subscription Quotas, and Live Host Logs & Preferences.
struct DashboardWindowView: View {
    let model: HostModel
    @Bindable var nav: DashboardNavigation

    @State private var copiedCode = false
    @State private var copiedLan = false
    @State private var renamingDevice: ApprovedDevice?
    @State private var renameText = ""
    @State private var deletingSession: HostSessionItem?
    @State private var logSearch = ""
    @State private var testAlertFeedback: String?

    private var notifications: MacNotificationManager { MacNotificationManager.shared }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $renamingDevice) { device in
            renameDeviceSheet(device)
        }
        .sheet(isPresented: Binding(
            get: { WorkbenchModel.shared.showingAuthSheet },
            set: { WorkbenchModel.shared.showingAuthSheet = $0 }
        )) {
            MacAuthSheet(model: WorkbenchModel.shared)
        }
        .confirmationDialog(
            "Close terminal session?",
            isPresented: Binding(get: { deletingSession != nil }, set: { if !$0 { deletingSession = nil } }),
            titleVisibility: .visible
        ) {
            if let s = deletingSession {
                Button("Close \"\(s.name)\"", role: .destructive) {
                    model.deleteSession(s)
                    deletingSession = nil
                }
            }
            Button("Cancel", role: .cancel) { deletingSession = nil }
        } message: {
            Text("Ends this PTY process on your Mac immediately.")
        }
        .onAppear {
            Task { await model.refreshHostData(includeSlow: true) }
        }
        .onChange(of: nav.selectedSection) { _, next in
            if next == .logs {
                Task { await model.refreshLogs() }
            }
        }
    }

    // MARK: sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image("TaoHorizontal")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 24)
                    .accessibilityLabel("TAO")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            List(DashboardSection.allCases, selection: $nav.selectedSection) { section in
                HStack(spacing: 8) {
                    Label(section.title, systemImage: section.symbol)
                    Spacer()
                    if let badge = sidebarBadge(for: section) {
                        Text(verbatim: badge.text)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(badge.tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(badge.tint.opacity(0.15), in: Capsule())
                    }
                }
                .tag(section)
            }
            .listStyle(.sidebar)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ZStack(alignment: .bottomTrailing) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                            .frame(width: 28, height: 28)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
                            )
                            .overlay(
                                Image("TaoMark")
                                    .renderingMode(.original)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 21, height: 21)
                            )
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.2))
                            .offset(x: 2, y: 2)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(statusShortLabel).font(.caption.weight(.semibold))
                        Text(verbatim: "v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.30")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 6) {
                    switch model.phase {
                    case .stopped, .problem:
                        Button("Start") { model.start() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .t3Tooltip("Start local TAO host")
                    case .running(let attached):
                        if !attached {
                            Button("Restart") { model.restartOwnedHost() }
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                                .t3Tooltip("Restart local TAO host")
                            Button("Stop") { model.stop() }
                                .controlSize(.small)
                                .t3Tooltip("Stop local TAO host")
                        } else {
                            Text("Attached to CLI host")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    default:
                        TaoGeometricLoader(size: .small)
                    }
                }
            }
            .padding(12)
        }
    }

    private func sidebarBadge(for section: DashboardSection) -> (text: String, tint: Color)? {
        switch section {
        case .devices:
            if !model.pending.isEmpty { return ("\(model.pending.count)", .orange) }
            if !model.connections.isEmpty { return ("\(model.connections.count)", .green) }
            return nil
        case .sessions:
            let counts = model.agentActivityCounts
            if counts.blocked > 0 { return ("\(counts.blocked)", .orange) }
            if counts.working > 0 { return ("\(counts.working)", .accentColor) }
            if !model.sessions.isEmpty { return ("\(model.sessions.count)", .secondary) }
            return nil
        default:
            return nil
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch nav.selectedSection {
        case .overview: overviewPane
        case .devices: devicesPane
        case .sessions: sessionsPane
        case .quota: quotaPane
        case .logs: logsAndSettingsPane
        case .appearance: DesktopAppearancePanel()
        }
    }

    // MARK: 1. Overview

    private var overviewPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Overview").font(.title2.weight(.semibold))
                        Text("Host connection, pairing QR code, and macOS permissions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await model.refreshHostData(includeSlow: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .t3Tooltip("Refresh host status and devices")
                }

                if let refusal = model.refusal {
                    RefusalView(refusal: refusal, model: model)
                }

                if let msg = model.actionMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
                        Text(verbatim: msg).font(.caption)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                // Pending approvals inline banner
                if !model.pending.isEmpty {
                    pendingApprovalsSection
                }

                // Live Telemetry Hero Card
                hostTelemetryCard

                if case .running = model.phase {
                    HStack(alignment: .top, spacing: 16) {
                        PairingView(model: model, compact: false, copiedCode: $copiedCode)
                        PermissionsView(model: model)
                    }
                } else {
                    VStack(spacing: 12) {
                        Image("TaoVertical")
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 68, height: 68)
                            .opacity(0.86)
                            .accessibilityLabel("TAO")
                        Text("Host is not running")
                            .font(.headline)
                        Text("Start the TAO host so your iPhone or iPad can connect to terminals, files, and your Mac screen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                        Button("Start the host") { model.start() }
                            .buttonStyle(.borderedProminent)
                            .t3Tooltip("Start the local TAO host server")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(28)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(20)
        }
    }

    private var hostTelemetryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        )
                    Image("TaoMark")
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(verbatim: model.systemStats?.os?.hostname ?? ProcessInfo.processInfo.hostName)
                            .font(.headline)
                        Text(statusShortLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(statusColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(statusColor.opacity(0.14), in: Capsule())
                    }
                    if let lan = model.state?.localIp, !lan.isEmpty {
                        HStack(spacing: 6) {
                            Text(verbatim: String(appLocalized: "LAN: \(lan)"))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Button(copiedLan ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("http://\(lan)", forType: .string)
                                copiedLan = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedLan = false }
                            }
                            .font(.caption2)
                            .buttonStyle(.link)
                            .t3Tooltip("Copy LAN host address")
                        }
                    } else {
                        Text("Local port 127.0.0.1:2308")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            Divider()

            HStack(spacing: 20) {
                metricTile(title: "Connected", value: "\(model.connections.count)", symbol: "iphone")
                metricTile(title: "Terminals", value: "\(model.sessions.count)", symbol: "apple.terminal")
                metricTile(title: "Signaling", value: (model.state?.transport?.signaling ?? "—").capitalized, symbol: "antenna.radiowaves.left.and.right")
                if let mem = model.systemStats?.agent?.memory?.rssMB {
                    metricTile(title: "Host RAM", value: "\(Int(mem.rounded())) MB", symbol: "memorychip")
                }
                if let up = model.systemStats?.agent?.uptimeSec {
                    metricTile(title: "Uptime", value: Self.formatDuration(up), symbol: "clock")
                }
                Spacer()
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func metricTile(title: LocalizedStringKey, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.caption2).foregroundStyle(.secondary)
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    // MARK: 2. Devices

    private var devicesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Devices").font(.title2.weight(.semibold))
                        Text("Approve new phones, monitor live connections, rename or revoke access.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await model.refreshHostData(includeSlow: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .t3Tooltip("Refresh host status and devices")
                }

                if !model.pending.isEmpty {
                    pendingApprovalsSection
                }

                // Approved Devices
                VStack(alignment: .leading, spacing: 10) {
                    Text("Approved phones (\(model.approved.count))")
                        .font(.subheadline.weight(.semibold))

                    if model.approved.isEmpty {
                        emptyCard(symbol: "iphone.slash", title: "No paired devices yet", detail: "Generate a pairing code on Overview and scan it with the TAO iOS app.")
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(model.approved.enumerated()), id: \.element.id) { idx, device in
                                if idx > 0 { Divider().padding(.leading, 44) }
                                approvedDeviceRow(device)
                            }
                        }
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }

                // Rejected Devices
                if !model.rejected.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Rejected devices (\(model.rejected.count))")
                            .font(.subheadline.weight(.semibold))
                        VStack(spacing: 0) {
                            ForEach(Array(model.rejected.enumerated()), id: \.element.id) { idx, dev in
                                if idx > 0 { Divider().padding(.leading, 44) }
                                HStack(spacing: 10) {
                                    Image(systemName: "hand.raised.fill")
                                        .foregroundStyle(.red)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: String(dev.deviceId.prefix(12)))
                                            .font(.callout.monospaced().weight(.medium))
                                        if let ip = dev.ip {
                                            Text(verbatim: ip).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button("Approve") { model.approveRejected(dev) }
                                        .controlSize(.small)
                                        .t3Tooltip("Allow this device to connect")
                                    Button("Clear") { model.clearRejected(dev) }
                                        .controlSize(.small)
                                        .t3Tooltip("Remove from rejected list")
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                            }
                        }
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }

                // Security / Auto-approve Card
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto-approve paired devices").font(.callout.weight(.semibold))
                            Text("When ON, any device proving a valid access key connects without an approval prompt.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { model.autoApprove }, set: { model.setAutoApprove($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .t3PointerCursor()
                    }
                    if model.autoApprove {
                        Label("Auto-approve is ON: keep your access key private.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(20)
        }
    }

    private var pendingApprovalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Waiting for approval")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(model.pending) { req in
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: String(req.deviceId.prefix(12)))
                            .font(.callout.monospaced().weight(.semibold))
                        Text(verbatim: req.ip ?? String(appLocalized: "Unknown IP"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Deny") { model.rejectPending(req) }
                        .controlSize(.small)
                        .t3Tooltip("Reject this pairing request")
                    Button("Allow") { model.approvePending(req) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .t3Tooltip("Approve this device to connect")
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
            }
        }
    }

    private func approvedDeviceRow(_ device: ApprovedDevice) -> some View {
        let liveConns = model.activeConnections(for: device.deviceId)
        let isOnline = !liveConns.isEmpty
        let carrier = liveConns.first?.type?.uppercased()

        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "iphone")
                    .font(.system(size: 18))
                    .foregroundStyle(isOnline ? Color.accentColor : .secondary)
                    .frame(width: 24)
                Circle()
                    .fill(isOnline ? Color.green : Color.gray.opacity(0.45))
                    .frame(width: 7, height: 7)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: device.label?.isEmpty == false ? device.label! : String(device.deviceId.prefix(12)))
                        .font(.callout.weight(.semibold))
                    if isOnline {
                        Text(verbatim: carrier != nil ? String(appLocalized: "Online · \(carrier!)") : String(appLocalized: "Online"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                }
                Text(verbatim: String(device.deviceId.prefix(12)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Rename") {
                renameText = device.label ?? ""
                renamingDevice = device
            }
            .controlSize(.small)
            .t3Tooltip("Rename paired device")

            if isOnline {
                Button("Disconnect") { model.disconnect(device) }
                    .controlSize(.small)
                    .t3Tooltip("Disconnect active session")
            }

            Button("Remove", role: .destructive) { model.remove(device) }
                .controlSize(.small)
                .t3Tooltip("Revoke device access")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func renameDeviceSheet(_ device: ApprovedDevice) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename device").font(.headline)
            Text(verbatim: String(device.deviceId.prefix(12)))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            TextField("Device label (e.g. My iPhone)", text: $renameText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { renamingDevice = nil }
                    .t3Tooltip("Cancel")
                Button("Save") {
                    model.renameDevice(device, to: renameText)
                    renamingDevice = nil
                }
                .buttonStyle(.borderedProminent)
                .t3Tooltip("Save device name")
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    // MARK: 3. Sessions & Agents

    private var sessionsPane: some View {
        let counts = model.agentActivityCounts
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sessions & Agents").font(.title2.weight(.semibold))
                        Text("Live PTY terminals and AI coding agents running inside the persistent daemon.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await model.refreshHostData(includeSlow: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .t3Tooltip("Refresh host status and devices")
                }

                // Summary Strip
                HStack(spacing: 10) {
                    statusCounterPill(label: "Total", value: model.sessions.count, tint: .secondary)
                    statusCounterPill(label: "Working", value: counts.working, tint: .accentColor)
                    statusCounterPill(label: "Needs input", value: counts.blocked, tint: .orange)
                    statusCounterPill(label: "Done", value: counts.done, tint: .green)
                    Spacer()
                }

                if model.sessions.isEmpty {
                    emptyCard(symbol: "apple.terminal", title: "No active terminal sessions", detail: "Open a terminal or Claude/Codex/Antigravity agent from your iPhone to see it live here.")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(model.sessions.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { Divider().padding(.leading, 44) }
                            sessionRow(item)
                        }
                    }
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(20)
        }
    }

    private func statusCounterPill(label: LocalizedStringKey, value: Int, tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: "\(value)").font(.caption.weight(.semibold).monospacedDigit())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.4), in: Capsule())
    }

    private func sessionRow(_ item: HostSessionItem) -> some View {
        let status = item.normalizedStatus
        let statusColor: Color = switch status {
        case "working": .accentColor
        case "blocked": .orange
        case "done": .green
        default: .green.opacity(0.75)
        }
        let statusLabel: LocalizedStringKey = switch status {
        case "working": "Working"
        case "blocked": "Needs input"
        case "done": "Done"
        case "sleep": "Asleep"
        default: "Active"
        }

        let resolvedAgents = resolvedAgents(for: item)

        return HStack(spacing: 12) {
            StackedAgentIconsView(agents: resolvedAgents, size: 17, framed: true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: item.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if let proc = item.foregroundProcess, !proc.isEmpty {
                        Text(verbatim: proc)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary.opacity(0.6), in: Capsule())
                    }
                    Text(statusLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(statusColor.opacity(0.14), in: Capsule())
                }
                if let cwd = item.cwd, !cwd.isEmpty {
                    Text(verbatim: cwd)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer()

            if let cwd = item.cwd, !cwd.isEmpty {
                Button {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: cwd)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .t3Tooltip("Reveal in Finder")
            }

            Button(role: .destructive) {
                deletingSession = item
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.borderless)
            .t3Tooltip("Close terminal")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func resolvedAgents(for item: HostSessionItem) -> [AgentKind] {
        AgentKind.resolveAll(
            agentsUsed: item.agentsUsed,
            agent: item.agent,
            foregroundProcess: item.foregroundProcess
        )
    }

    // MARK: 4. Usage (Cost & Tokens — shared with Workbench)

    private var quotaPane: some View {
        UsagePanel(
            computerName: model.systemStats?.os?.hostname
                ?? Host.current().localizedName
                ?? String(appLocalized: "This Mac")
        )
    }

    // MARK: 5. Logs & Settings

    private var logsAndSettingsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Logs & Settings").font(.title2.weight(.semibold))

                // Host & macOS Preferences Card
                VStack(alignment: .leading, spacing: 10) {
                    Text("Host behavior").font(.subheadline.weight(.semibold))

                    Toggle("Keep host running & awake automatically", isOn: Binding(get: { model.keepAlwaysRunning }, set: { model.keepAlwaysRunning = $0 }))
                        .t3PointerCursor()
                    Toggle("Start the host when TAO opens", isOn: Binding(get: { model.startAtOpen }, set: { model.startAtOpen = $0 }))
                        .t3PointerCursor()
                    Toggle("Open TAO when I log in", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                        .t3PointerCursor()

                    if let sleep = model.sleepInhibit, !sleep.presets.isEmpty {
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mac sleep prevention").font(.callout.weight(.medium))
                                Text(sleep.active ? "Currently preventing idle sleep" : "Idle sleep allowed")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: Binding(get: { sleep.mode }, set: { model.setSleepInhibitMode($0) })) {
                                ForEach(sleep.presets, id: \.self) { mode in
                                    Text(verbatim: mode).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                            .t3PointerCursor()
                        }
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Host checkout folder").font(.callout.weight(.medium))
                            Text(verbatim: model.hostRoot ?? String(appLocalized: "Not configured"))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Change…") { model.chooseHostFolder() }
                            .controlSize(.small)
                            .t3Tooltip("Select host repository directory")
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                // macOS Local Task Alerts Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("macOS task alerts").font(.subheadline.weight(.semibold))
                        Spacer()
                        if !notifications.isAuthorized {
                            Button("Enable notifications") {
                                Task { _ = await notifications.requestAuthorization() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .t3Tooltip("Request macOS notification permission")
                        }
                        Button("Send test alert") {
                            Task {
                                let ok = await notifications.sendTestAlert()
                                testAlertFeedback = ok ? String(appLocalized: "Test notification sent") : String(appLocalized: "Enable notifications in System Settings first")
                            }
                        }
                        .controlSize(.small)
                        .t3Tooltip("Send a sample macOS notification")
                    }
                    Toggle("Notify when an agent task completes", isOn: Binding(get: { notifications.notifyOnDone }, set: { notifications.notifyOnDone = $0 }))
                        .t3PointerCursor()
                    Toggle("Notify when an agent needs input", isOn: Binding(get: { notifications.notifyOnBlocked }, set: { notifications.notifyOnBlocked = $0 }))
                        .t3PointerCursor()
                    if let fb = testAlertFeedback {
                        Text(verbatim: fb).font(.caption).foregroundStyle(Color.accentColor)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                // Live Host Logs Viewer Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("Live host logs").font(.subheadline.weight(.semibold))
                        Spacer()
                        TextField("Filter logs…", text: $logSearch)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                            .t3IBeamCursor()
                        Button {
                            Task { await model.refreshLogs() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .t3Tooltip("Refresh host logs")
                        Button("Clear") { model.clearLogs() }
                            .controlSize(.small)
                            .t3Tooltip("Clear displayed log lines")
                        Button("Open log file") { NSWorkspace.shared.open(model.logURL) }
                            .controlSize(.small)
                            .t3Tooltip("Open raw host log file")
                    }

                    let filtered = filteredLogs
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if filtered.isEmpty {
                                Text("No matching log lines.")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                            } else {
                                ForEach(Array(filtered.enumerated()), id: \.offset) { _, line in
                                    Text(verbatim: line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(10)
                    }
                    .frame(height: 220)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.8))
                }
                .padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(20)
        }
        .task { await model.refreshLogs() }
    }

    private var filteredLogs: [String] {
        let q = logSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return model.logs }
        return model.logs.filter { $0.lowercased().contains(q) }
    }

    private func emptyCard(symbol: String, title: LocalizedStringKey, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var statusColor: Color {
        switch model.phase {
        case .running: model.state?.isOnline == true ? .green : .orange
        case .starting, .checking: .yellow
        case .stopped: .gray
        case .problem: .red
        }
    }

    private var statusShortLabel: LocalizedStringKey {
        switch model.phase {
        case .checking: "Checking…"
        case .starting: "Starting…"
        case .stopped: "Stopped"
        case .problem: "Attention"
        case .running: model.state?.isOnline == true ? "Online" : "Local only"
        }
    }

    private static func formatDuration(_ sec: Int) -> String {
        if sec < 60 { return "\(sec)s" }
        let mins = sec / 60
        if mins < 60 { return "\(mins)m" }
        let hours = mins / 60
        let remM = mins % 60
        if hours < 24 { return remM > 0 ? "\(hours)h \(remM)m" : "\(hours)h" }
        return "\(hours / 24)d \(hours % 24)h"
    }
}
