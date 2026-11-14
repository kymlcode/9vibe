import Foundation
import SocketIO

/// `WireSocket` on socket.io-client-swift 16.1.1 (WebSocket only, no polling, no built-in reconnect: reconnection
/// policy belongs to `HostConnection`'s owner, which knows about app state and the network).
@MainActor
public final class SocketIOWire: WireSocket {
    private let manager: SocketManager
    private let socket: SocketIOClient

    public var onConnect: (() -> Void)?
    public var onDisconnect: ((String) -> Void)?
    public var onEvent: ((String, [Any]) -> Void)?

    public var isConnected: Bool { socket.status == .connected }

    public init(endpoint: HostEndpoint) {
        var config: SocketIOClientConfiguration = [
            .log(false), .forceWebsockets(true), .reconnects(false), .version(.three), .path(endpoint.path),
        ]
        if endpoint.compress { config.insert(.compress) }
        if !endpoint.extraHeaders.isEmpty { config.insert(.extraHeaders(endpoint.extraHeaders)) }
        if ["https", "wss"].contains(endpoint.url.scheme?.lowercased() ?? "") { config.insert(.secure(true)) }
        manager = SocketManager(socketURL: endpoint.url, config: config)
        socket = manager.defaultSocket

        socket.on(clientEvent: .connect) { [weak self] _, _ in MainActor.assumeIsolated { self?.onConnect?() } }
        socket.on(clientEvent: .disconnect) { [weak self] data, _ in
            let reason = data.first as? String ?? ""
            MainActor.assumeIsolated { self?.onDisconnect?(reason) }
        }
        // The library reports its own failures (e.g. "emit while not connected") as an `error` client event, and
        // everything the host sends as a named event. Named events go to `onEvent`; `error` is surfaced the same way
        // under the reserved name "wire:error" so nothing is swallowed.
        socket.onAny { [weak self] event in
            let name = event.event
            let items = event.items ?? []
            MainActor.assumeIsolated {
                if name == "error" { self?.onEvent?("wire:error", items); return }
                if ["statusChange", "websocketUpgrade", "connect", "disconnect", "reconnect", "reconnectAttempt", "ping", "pong"].contains(name) { return }
                self?.onEvent?(name, items)
            }
        }
    }

    public func connect(auth: [String: Any]) { socket.connect(withPayload: auth) }

    public func disconnect() {
        socket.disconnect()
        manager.disconnect()
    }

    /// The library only sends `SocketData` values (String, numbers, Data, arrays and dictionaries of them). Anything
    /// else is a programming error on our side; it is reported rather than silently dropped.
    private func socketData(_ items: [Any]) -> [SocketData] {
        items.compactMap { item in
            if let ok = item as? SocketData { return ok }
            assertionFailure("not sendable over Socket.IO: \(type(of: item))")
            return nil
        }
    }

    public func emit(_ event: String, _ items: [Any]) {
        socket.emit(event, with: socketData(items), completion: nil)
    }

    public func emitWithAck(_ event: String, _ items: [Any], timeout: TimeInterval, _ completion: @escaping ([Any]?) -> Void) {
        socket.emitWithAck(event, with: socketData(items)).timingOut(after: timeout) { data in
            let noAck = (data.first as? String) == SocketAckStatus.noAck.rawValue
            MainActor.assumeIsolated { completion(noAck ? nil : data) }
        }
    }
}
