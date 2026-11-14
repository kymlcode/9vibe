import Foundation

/// The only thing the rest of the app knows about the network library. Main-actor only: callbacks arrive on the
/// main queue, which is also where UI state lives.
@MainActor
public protocol WireSocket: AnyObject {
    var isConnected: Bool { get }
    var onConnect: (() -> Void)? { get set }
    /// Reason text from the library; empty when it gives none.
    var onDisconnect: ((String) -> Void)? { get set }
    var onEvent: ((String, [Any]) -> Void)? { get set }

    /// Open the connection, delivering `auth` in the Socket.IO CONNECT packet.
    func connect(auth: [String: Any])
    func disconnect()
    /// Sending before `onConnect` has fired is a programming error (the library drops it); callers wait first.
    func emit(_ event: String, _ items: [Any])
    /// `completion(nil)` means the ack never came within `timeout`.
    func emitWithAck(_ event: String, _ items: [Any], timeout: TimeInterval, _ completion: @escaping ([Any]?) -> Void)
}
