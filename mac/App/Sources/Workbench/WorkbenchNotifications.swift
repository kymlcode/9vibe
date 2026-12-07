import AppKit
import Foundation
import UserNotifications
import VibeTransport
import WorkbenchCore

/// Notification rules for the workbench (T3's notification coordinator): only when the person is not already looking at
/// that session, one banner per session (replaced, not stacked), and a click opens the workbench on it. This Mac's own
/// sessions are announced by the menu bar host model (it polls them anyway); this covers the other computers.
@MainActor
final class WorkbenchNotifications {
    static let shared = WorkbenchNotifications()

    static func identifier(computerID: UUID, terminalID: String) -> String {
        "9vibe.mac.workbench.\(computerID.uuidString).\(terminalID)"
    }

    func transition(session: ComputerSession, terminalID: String, previous: TerminalSession.AgentStatus.State?,
                    next: TerminalSession.AgentStatus, isViewing: Bool) {
        guard session.profile.kind == .remote, !isViewing, previous != next.state else { return }
        let manager = MacNotificationManager.shared
        guard manager.isAuthorized else { return }
        guard (next.state == .done && manager.notifyOnDone) || (next.state == .blocked && manager.notifyOnBlocked) else { return }
        let name = session.summary(for: terminalID)?.name ?? terminalID
        let content = UNMutableNotificationContent()
        if next.state == .blocked {
            content.title = String(appLocalized: "Needs input · \(name)")
            content.interruptionLevel = .timeSensitive
        } else {
            content.title = String(appLocalized: "Task completed · \(name)")
        }
        content.subtitle = session.profile.name
        content.body = next.message ?? (next.state == .blocked
            ? String(appLocalized: "An agent is waiting for your answer.")
            : String(appLocalized: "An agent finished its turn."))
        content.sound = .default
        content.userInfo = ["computerID": session.profile.id.uuidString, "terminalID": terminalID]
        let request = UNNotificationRequest(identifier: Self.identifier(computerID: session.profile.id, terminalID: terminalID),
                                            content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }

    func clearDelivered(computerID: UUID, terminalID: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let ids = [Self.identifier(computerID: computerID, terminalID: terminalID), "9vibe.mac.agent.\(terminalID)"]
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// A banner was clicked: open the workbench on that session. `computerID` is absent for this Mac's host banners.
    func open(userInfo: [AnyHashable: Any]) {
        guard let terminalID = userInfo["terminalID"] as? String else { return }
        let model = WorkbenchModel.shared
        let computerID = (userInfo["computerID"] as? String).flatMap(UUID.init(uuidString:)) ?? model.thisMac?.id
        WorkbenchWindow.show()
        guard let computerID else { return }
        model.selection = SessionSelection(computerID: computerID, terminalID: terminalID)
        model.centerMode = .conversation
    }
}
