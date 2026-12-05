import Foundation
import VibeTransport

/// What a conversation needs from the app's session with a computer. The session outlives its connections: `liveConnection` is
/// another one after every reconnect.
@MainActor
public protocol ConversationHost: AnyObject {
    var isConnected: Bool { get }
    var liveConnection: HostConnection? { get }
    var ai: RemoteAI { get }
    var computerID: UUID { get }
    var computerName: String { get }

    func agentStatus(for terminalID: String?) -> TerminalSession.AgentStatus?
    func summary(for terminalID: String?) -> TerminalSession.Summary?
    /// The agent of a terminal the host names none for, when the app can tell from something else (its title).
    func inferredAgent(for terminalID: String) -> String?

    func transcript(for terminalID: String, maxItems: Int, beforeIndex: Int?) async throws -> TerminalSession.SessionTranscript
    func setSessionMode(_ terminalID: String, mode: String) async throws
    func applyLocalAgentUpdate(sessionId: String, agent: String?, agentsUsed: [String]?)
    func sendInput(_ text: String, to terminalID: String) throws
    func attachFile(filename: String, mimeType: String, data: Data, to terminalID: String) async throws
    /// Connects again now, for a person who asked for it.
    func retry() async
}

public extension ConversationHost {
    func inferredAgent(for terminalID: String) -> String? { nil }
}

/// What differs between the apps.
public struct ConversationStyle: Sendable {
    public enum Timeline: Sendable {
        /// Reasoning and tools of a stretch of work as one work log, proposed plans as cards.
        case activityFeed
        /// Only consecutive tool steps are folded.
        case toolGroups
    }

    public var timeline: Timeline
    /// Reads again soon after the terminal printed something, not only at the next poll.
    public var followsTerminalOutput: Bool
    /// Pauses between two reads of a conversation that has no live events, in seconds.
    public var afterSending: TimeInterval
    public var whileWorking: TimeInterval
    public var whileBlocked: TimeInterval
    public var whileConfirming: TimeInterval
    public var atRest: TimeInterval

    /// Mostly this Mac's own host.
    public static let desktop = ConversationStyle(
        timeline: .activityFeed, followsTerminalOutput: true,
        afterSending: 0.35, whileWorking: 0.75, whileBlocked: 1.2, whileConfirming: 0.8, atRest: 3.5
    )
    /// A mobile connection, where every read costs.
    public static let phone = ConversationStyle(
        timeline: .toolGroups, followsTerminalOutput: false,
        afterSending: 0.45, whileWorking: 1, whileBlocked: 1.6, whileConfirming: 1, atRest: 5
    )
}
