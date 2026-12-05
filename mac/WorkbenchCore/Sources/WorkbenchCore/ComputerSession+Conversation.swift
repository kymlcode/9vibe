import Foundation
// Whoever shows a computer's sessions also shows their conversations, agents and timelines.
@_exported import VibeConversation
import VibeTransport

extension ComputerSession: ConversationHost {
    public var computerID: UUID { profile.id }
    public var computerName: String { profile.name }
    public func agentStatus(for terminalID: String?) -> TerminalSession.AgentStatus? { status(for: terminalID) }
}

public extension ConversationModel {
    convenience init(session: ComputerSession, terminalID: String) {
        self.init(session: session, terminalID: terminalID, style: .desktop)
    }
}
