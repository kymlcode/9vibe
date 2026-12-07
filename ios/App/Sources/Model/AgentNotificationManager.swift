import Foundation
import Observation
import UserNotifications
import VibeTransport

/// Pure, deterministic decision rules for local agent task notifications (unit-tested independently of iOS Notification Center).
struct AgentNotificationPolicy: Sendable {
    var notifyOnDone: Bool
    var notifyOnBlocked: Bool

    init(notifyOnDone: Bool = true, notifyOnBlocked: Bool = true) {
        self.notifyOnDone = notifyOnDone
        self.notifyOnBlocked = notifyOnBlocked
    }

    /// Returns true only on a fresh transition into an enabled alert state (`done` or `blocked`)
    /// when the user is NOT already looking at that exact terminal on screen.
    func shouldNotify(
        previous: TerminalSession.AgentStatus.State?,
        next: TerminalSession.AgentStatus.State,
        isViewingSameTerminal: Bool
    ) -> Bool {
        guard !isViewingSameTerminal else { return false }
        guard previous != next else { return false }
        switch next {
        case .done: return notifyOnDone
        case .blocked: return notifyOnBlocked
        case .idle, .working, .sleep: return false
        }
    }

    /// Stable notification request identifier per `(computerID, terminalID)` so updates coalesce cleanly and
    /// viewing a terminal cancels its delivered notification from Notification Center.
    static func identifier(computerID: UUID, terminalID: String) -> String {
        "9vibe.agent.\(computerID.uuidString).\(terminalID)"
    }
}

/// In-app record of a recent agent completion or attention request so users can inspect & jump straight into that session.
struct AgentAlertRecord: Identifiable, Equatable, Sendable {
    let id: UUID
    let computerID: UUID
    let computerName: String
    let terminalID: String
    let terminalTitle: String
    let agent: String?
    let state: TerminalSession.AgentStatus.State
    let message: String?
    let timestamp: Date

    init(
        id: UUID = UUID(),
        computerID: UUID,
        computerName: String,
        terminalID: String,
        terminalTitle: String,
        agent: String?,
        state: TerminalSession.AgentStatus.State,
        message: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.computerID = computerID
        self.computerName = computerName
        self.terminalID = terminalID
        self.terminalTitle = terminalTitle
        self.agent = agent
        self.state = state
        self.message = message
        self.timestamp = timestamp
    }
}

/// Manages local iOS notifications (`UNUserNotificationCenter`) for AI agent completions (`done`) and input requests (`blocked`),
/// suppresses redundant banners while viewing the active terminal, and routes notification taps straight to the target Canvas session.
@MainActor @Observable
final class AgentNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AgentNotificationManager()
    private static let maxRecentAlerts = 30

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var recentAlerts: [AgentAlertRecord] = []
    /// Updated from `VibeApp` `scenePhase` so notifications fire whenever the app is backgrounded or on another tab.
    var isAppActive: Bool = true

    /// Invoked when the user taps a delivered notification banner to open that exact computer & terminal in Canvas.
    @ObservationIgnored var onOpenTerminal: ((_ computerID: UUID, _ terminalID: String) -> Void)?
    /// Injectable hooks for fast, deterministic unit tests without triggering iOS simulator permission dialogs.
    @ObservationIgnored var scheduleSystemNotification: ((_ request: UNNotificationRequest) async -> Void)?
    @ObservationIgnored var clearDeliveredNotifications: ((_ identifiers: [String]) -> Void)?
    @ObservationIgnored private var delegateInstalled = false

    var isAuthorized: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    override init() {
        super.init()
    }

    /// Installs this manager as `UNUserNotificationCenter`'s delegate once on app launch and checks current permission
    /// without prompting the user (prompting happens only on explicit opt-in from Settings).
    func installDelegate() {
        guard !delegateInstalled else { return }
        delegateInstalled = true
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshAuthorizationStatus() }
    }

    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if authorizationStatus != settings.authorizationStatus {
            authorizationStatus = settings.authorizationStatus
        }
    }

    /// Requests system notification authorization from iOS. Returns true when granted.
    @discardableResult
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            return granted || isAuthorized
        } catch {
            await refreshAuthorizationStatus()
            return false
        }
    }

    /// Evaluates an agent status transition, logs it to the in-app recent alerts feed, and posts a local iOS notification
    /// when permitted and not suppressed by actively viewing the same terminal.
    func handleTransition(
        computerID: UUID,
        computerName: String,
        terminalID: String,
        terminalTitle: String,
        agent: String?,
        previous: TerminalSession.AgentStatus.State?,
        next: TerminalSession.AgentStatus,
        isViewingSameTerminal: Bool,
        settings: TerminalSettings = .shared
    ) {
        let policy = AgentNotificationPolicy(
            notifyOnDone: settings.notifyOnAgentDone,
            notifyOnBlocked: settings.notifyOnAgentBlocked
        )
        guard policy.shouldNotify(previous: previous, next: next.state, isViewingSameTerminal: isViewingSameTerminal) else {
            return
        }

        let record = AgentAlertRecord(
            computerID: computerID,
            computerName: computerName,
            terminalID: terminalID,
            terminalTitle: terminalTitle,
            agent: agent ?? next.tool,
            state: next.state,
            message: next.message
        )
        appendRecentAlert(record)

        // Dispatch a native iOS local notification if authorized (or if a test hook is installed).
        guard isAuthorized || scheduleSystemNotification != nil else { return }
        let request = Self.buildRequest(for: record, playSound: settings.notifySoundEnabled)
        Task { [weak self] in
            if let custom = self?.scheduleSystemNotification {
                await custom(request)
            } else {
                try? await UNUserNotificationCenter.current().add(request)
            }
        }
    }

    /// Removes any delivered notification for a terminal once the user views or responds to it.
    func clearDelivered(computerID: UUID, terminalID: String) {
        let id = AgentNotificationPolicy.identifier(computerID: computerID, terminalID: terminalID)
        if let custom = clearDeliveredNotifications {
            custom([id])
        } else {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        }
    }

    func clearRecentAlerts() {
        recentAlerts.removeAll()
    }

    /// Sends a local test notification so the user can confirm banners & sound work on this device.
    @discardableResult
    func sendTestNotification(settings: TerminalSettings = .shared) async -> Bool {
        if authorizationStatus == .notDetermined {
            let granted = await requestAuthorization()
            if !granted { return false }
        } else {
            await refreshAuthorizationStatus()
            if !isAuthorized && scheduleSystemNotification == nil { return false }
        }
        let content = UNMutableNotificationContent()
        content.title = String(appLocalized: "TAO Task Alerts")
        content.body = String(appLocalized: "Local task completion and attention alerts are active on this device.")
        if settings.notifySoundEnabled {
            content.sound = .default
        }
        let request = UNNotificationRequest(
            identifier: "9vibe.agent.test.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        if let custom = scheduleSystemNotification {
            await custom(request)
            return true
        }
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    private func appendRecentAlert(_ record: AgentAlertRecord) {
        // Coalesce identical back-to-back alerts for the same terminal within 2 seconds.
        if let latest = recentAlerts.first,
           latest.computerID == record.computerID,
           latest.terminalID == record.terminalID,
           latest.state == record.state,
           abs(record.timestamp.timeIntervalSince(latest.timestamp)) < 2.0 {
            return
        }
        recentAlerts.insert(record, at: 0)
        if recentAlerts.count > Self.maxRecentAlerts {
            recentAlerts.removeLast(recentAlerts.count - Self.maxRecentAlerts)
        }
    }

    static func buildRequest(for record: AgentAlertRecord, playSound: Bool) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        let agentLabel = Self.agentDisplayName(record.agent)
        if record.state == .blocked {
            content.title = String(appLocalized: "Needs input · \(record.terminalTitle)")
            content.body = record.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? record.message!
                : String(appLocalized: "\(agentLabel) on \(record.computerName) is waiting for your confirmation.")
            content.interruptionLevel = .timeSensitive
        } else {
            content.title = String(appLocalized: "Task completed · \(record.terminalTitle)")
            content.body = record.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? record.message!
                : String(appLocalized: "\(agentLabel) on \(record.computerName) finished its turn.")
            content.interruptionLevel = .active
        }
        content.subtitle = record.computerName
        if playSound {
            content.sound = .default
        }
        content.threadIdentifier = record.computerID.uuidString
        content.userInfo = [
            "computerID": record.computerID.uuidString,
            "terminalID": record.terminalID,
            "state": record.state.rawValue,
        ]
        let identifier = AgentNotificationPolicy.identifier(
            computerID: record.computerID,
            terminalID: record.terminalID
        )
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private static func agentDisplayName(_ raw: String?) -> String {
        guard let lower = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lower.isEmpty else {
            return String(appLocalized: "Agent")
        }
        if lower.hasPrefix("claude") { return "Claude Code" }
        if lower.hasPrefix("codex") || lower.hasPrefix("openai") { return "Codex" }
        if lower.hasPrefix("antigravity") || lower == "agy" { return "Antigravity" }
        if lower.hasPrefix("opencode") { return "OpenCode" }
        return raw ?? String(appLocalized: "Agent")
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let soundOn = await MainActor.run { TerminalSettings.shared.notifySoundEnabled }
        return soundOn ? [.banner, .list, .sound] : [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        guard let computerRaw = info["computerID"] as? String,
              let computerID = UUID(uuidString: computerRaw),
              let terminalID = info["terminalID"] as? String, !terminalID.isEmpty else { return }
        await MainActor.run {
            self.onOpenTerminal?(computerID, terminalID)
        }
    }
}
