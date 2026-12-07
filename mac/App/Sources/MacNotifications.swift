import Foundation
import MacCore
import Observation
import UserNotifications

/// Native macOS local task completion & attention notifications (`UNUserNotificationCenter`), mirroring iOS Stage 8.
@MainActor
@Observable
final class MacNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MacNotificationManager()

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var delegateInstalled = false

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    var notifyOnDone: Bool {
        get { UserDefaults.standard.object(forKey: "macNotifyOnDone") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "macNotifyOnDone") }
    }

    var notifyOnBlocked: Bool {
        get { UserDefaults.standard.object(forKey: "macNotifyOnBlocked") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "macNotifyOnBlocked") }
    }

    override init() {
        super.init()
    }

    func installIfPossible() {
        guard !delegateInstalled else { return }
        // Guard against running without an app bundle (e.g. unit test / swift run) where UNUserNotificationCenter throws.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        delegateInstalled = true
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshAuthorizationStatus() }
    }

    func refreshAuthorizationStatus() async {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if authorizationStatus != settings.authorizationStatus {
            authorizationStatus = settings.authorizationStatus
        }
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await refreshAuthorizationStatus()
            return granted || isAuthorized
        } catch {
            await refreshAuthorizationStatus()
            return false
        }
    }

    func notifyTransition(session: HostSessionItem, previous: String?, next: String) {
        guard isAuthorized, previous != next else { return }
        guard (next == "done" && notifyOnDone) || (next == "blocked" && notifyOnBlocked) else { return }

        let content = UNMutableNotificationContent()
        if next == "blocked" {
            content.title = String(appLocalized: "Needs input · \(session.name)")
            content.body = session.agentMessage?.isEmpty == false
                ? session.agentMessage!
                : String(appLocalized: "An AI agent session on this Mac is waiting for your confirmation.")
            content.interruptionLevel = .timeSensitive
        } else {
            content.title = String(appLocalized: "Task completed · \(session.name)")
            content.body = session.agentMessage?.isEmpty == false
                ? session.agentMessage!
                : String(appLocalized: "An AI agent session on this Mac finished its turn.")
        }
        content.sound = .default
        content.userInfo = ["terminalID": session.id]
        let req = UNNotificationRequest(identifier: "9vibe.mac.agent.\(session.id)", content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(req) }
    }

    @discardableResult
    func sendTestAlert() async -> Bool {
        if authorizationStatus == .notDetermined {
            let ok = await requestAuthorization()
            if !ok { return false }
        } else {
            await refreshAuthorizationStatus()
            if !isAuthorized { return false }
        }
        let content = UNMutableNotificationContent()
        content.title = String(appLocalized: "TAO Task Alerts")
        content.body = String(appLocalized: "macOS task completion and input alerts are active.")
        content.sound = .default
        let req = UNNotificationRequest(identifier: "9vibe.mac.test.\(UUID().uuidString)", content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(req)
            return true
        } catch {
            return false
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Clicking an agent banner opens the workbench on that session.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let terminalID = info["terminalID"] as? String
        let computerID = info["computerID"] as? String
        await MainActor.run {
            var payload: [AnyHashable: Any] = [:]
            if let terminalID { payload["terminalID"] = terminalID }
            if let computerID { payload["computerID"] = computerID }
            WorkbenchNotifications.shared.open(userInfo: payload)
        }
    }
}
