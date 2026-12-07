import SwiftUI
import UIKit
import UserNotifications
import VibeTransport

/// Settings -> Alerts panel: configures native iOS local notifications (`UNUserNotificationCenter`) for AI agent
/// task completions (`done`) and confirmation requests (`blocked`), lets users send a test notification, and shows
/// a clickable feed of recent agent alerts that jump straight to the target Canvas terminal.
struct AlertsSettingsPane: View {
    @Environment(AppModel.self) private var app
    @State private var feedbackText: String?
    @State private var feedbackTask: Task<Void, Never>?

    private var settings: TerminalSettings { TerminalSettings.shared }
    private var notifications: AgentNotificationManager { AgentNotificationManager.shared }
    private var theme: AppTheme { settings.appTheme }

    var body: some View {
        let groupedCard = theme.isLight ? theme.swiftUISurface : theme.swiftUISurfaceElevated
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                permissionCard(groupedCard: groupedCard)
                rulesCard(groupedCard: groupedCard)
                recentAlertsCard(groupedCard: groupedCard)
                Color.clear.frame(height: 36)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("alerts-settings-pane")
        .task {
            await notifications.refreshAuthorizationStatus()
        }
        .onDisappear {
            feedbackTask?.cancel()
            feedbackTask = nil
        }
    }

    private func permissionCard(groupedCard: Color) -> some View {
        let status = notifications.authorizationStatus
        let authorized = notifications.isAuthorized
        let denied = status == .denied
        let tint: Color = authorized ? .green : (denied ? .orange : theme.swiftUIAccent)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(tint.opacity(0.15))
                    Image(systemName: authorized ? "bell.badge.fill" : (denied ? "bell.slash.fill" : "bell.badge"))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Local task alerts")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Text(statusSubtitle(for: status))
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                if !authorized {
                    Button {
                        if denied {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } else {
                            Task {
                                let ok = await notifications.requestAuthorization()
                                showFeedback(ok ? String(appLocalized: "Notifications enabled") : String(appLocalized: "Notification permission not granted"))
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: denied ? "gearshape" : "bell.badge")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(denied ? "Open iOS Settings" : "Enable notifications")
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("alerts-request-permission")
                }

                Button {
                    Task {
                        let sent = await notifications.sendTestNotification()
                        showFeedback(sent ? String(appLocalized: "Test notification sent") : String(appLocalized: "Enable notifications in iOS Settings first"))
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "paperplane")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Send test alert")
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundStyle(authorized ? theme.swiftUIAccent : theme.swiftUIForeground)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        authorized ? theme.swiftUIAccent.opacity(0.14) : theme.swiftUIBackground,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("alerts-send-test")
            }

            if let feedbackText {
                Text(verbatim: feedbackText)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIAccent)
                    .accessibilityIdentifier("alerts-feedback")
            }
        }
        .padding(16)
        .background(groupedCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func rulesCard(groupedCard: Color) -> some View {
        T3SettingsSection(
            title: "Agent activity",
            footer: "Alerts pause automatically while you are actively viewing that terminal."
        ) {
            T3SettingsSwitchRow(
                icon: "checkmark.circle",
                label: "Notify when task completes",
                subtitle: "Alert when Claude, Codex or Antigravity finishes its turn.",
                isOn: Binding(get: { settings.notifyOnAgentDone }, set: { settings.notifyOnAgentDone = $0 }),
                accessibilityID: "settings-notify-done"
            )
            T3SettingsDivider()
            T3SettingsSwitchRow(
                icon: "exclamationmark.bubble",
                label: "Notify when agent needs input",
                subtitle: "Time-sensitive alert when an agent pauses for approval or a question.",
                isOn: Binding(get: { settings.notifyOnAgentBlocked }, set: { settings.notifyOnAgentBlocked = $0 }),
                accessibilityID: "settings-notify-blocked"
            )
            T3SettingsDivider()
            T3SettingsSwitchRow(
                icon: "speaker.wave.2",
                label: "Notification sound",
                subtitle: "Play the default alert sound alongside banners.",
                isOn: Binding(get: { settings.notifySoundEnabled }, set: { settings.notifySoundEnabled = $0 }),
                accessibilityID: "settings-notify-sound"
            )
        }
    }

    private func recentAlertsCard(groupedCard: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent agent alerts")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 8)
                Spacer()
                if !notifications.recentAlerts.isEmpty {
                    Button("Clear") {
                        notifications.clearRecentAlerts()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                }
            }

            if notifications.recentAlerts.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell")
                        .font(.system(size: 20))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.7))
                    Text("No recent task alerts yet")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIMuted)
                    Text("Completed turns and approval prompts appear here for quick one-tap return.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 14)
                .background(groupedCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(notifications.recentAlerts.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            T3SettingsDivider(leadingInset: 44)
                        }
                        Button {
                            app.requireSignIn(reason: String(appLocalized: "Sign in first to open your computer session.")) {
                                if let profile = app.profiles.first(where: { $0.id == item.computerID }) {
                                    app.openTerminal(item.terminalID, on: profile)
                                    app.sessions[item.computerID]?.clearDoneStatus(for: item.terminalID)
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                AgentIconView(kind: AgentKind.from(agent: item.agent, title: item.terminalTitle), size: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: item.terminalTitle)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(theme.swiftUIForeground)
                                            .lineLimit(1)
                                        AgentStatusBadge(state: item.state, compact: true)
                                    }
                                    Text(verbatim: "\(item.computerName) · \(Self.relativeTime(item.timestamp))")
                                        .font(.caption2)
                                        .foregroundStyle(theme.swiftUIMuted)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.swiftUIMuted.opacity(0.45))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(groupedCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }

    private func statusSubtitle(for status: UNAuthorizationStatus) -> LocalizedStringKey {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return "Active — alerts fire when agents finish or ask for input"
        case .denied:
            return "Blocked in iOS Settings — allow notifications to receive task alerts"
        case .notDetermined:
            return "Get notified when long-running AI tasks finish or pause for approval"
        @unknown default:
            return "Get notified when long-running AI tasks finish or pause for approval"
        }
    }

    private func showFeedback(_ message: String) {
        feedbackText = message
        feedbackTask?.cancel()
        feedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            feedbackText = nil
        }
    }

    private static func relativeTime(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return String(appLocalized: "Just now") }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd HH:mm"
        return fmt.string(from: date)
    }
}
