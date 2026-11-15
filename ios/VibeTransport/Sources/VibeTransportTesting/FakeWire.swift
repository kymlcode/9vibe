import Foundation
import VibeTransport

/// A scriptable stand-in for the network, so connection logic can be tested without a host.
///
/// It copies the behaviours of the real library that matter (found while testing socket.io-client-swift against a
/// real host, docs/transport-decision.md): the connect callback is asynchronous, anything emitted before it has
/// fired is DROPPED and reported as a `wire:error` event, and a missing ack is reported as `nil`.
///
/// A scripted host is just closures: `onEmit` reacts to what the client sends, `ackReply` answers requests.
/// Ready-made scripts: `FakeWire.admitting()`, `.requiringApproval()`, `.rejecting(_:)`.
@MainActor
public final class FakeWire: WireSocket {
    public private(set) var isConnected = false
    public var onConnect: (() -> Void)?
    public var onDisconnect: ((String) -> Void)?
    public var onEvent: ((String, [Any]) -> Void)?

    /// The auth object the client put in the CONNECT packet.
    public private(set) var receivedAuth: [String: Any]?
    public private(set) var connectCount = 0
    /// Everything the client emitted while connected, in order (acked requests included).
    public private(set) var emitted: [(event: String, items: [Any])] = []
    /// Events emitted before the connection was up: the real library drops these.
    public private(set) var droppedEmits: [String] = []

    /// React to something the client sent (`device:clientReady`, `input`, ...).
    public var onEmit: ((String, [Any]) -> Void)?
    /// Answer an acked request. Return nil to simulate "no ack".
    public var ackReply: ((String, [Any]) -> [Any]?)?
    /// Seconds before a request that gets no reply reports a timeout (real timeouts are far longer).
    public var noAckDelay: TimeInterval = 0.05
    /// Never fire the connect callback (an unreachable server).
    public var refuseConnect = false
    /// Keep every answer back until `releaseHeldAcks` (to answer out of order, or after the user has moved on).
    public var holdAcks = false
    private var heldAcks: [() -> Void] = []
    /// How many answers are being held.
    public var heldAckCount: Int { heldAcks.count }

    public init() {}

    // MARK: WireSocket

    public func connect(auth: [String: Any]) {
        receivedAuth = auth
        connectCount += 1
        guard !refuseConnect else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.isConnected else { return }
            self.isConnected = true
            self.onConnect?()
        }
    }

    public func disconnect() {
        guard isConnected else { return }
        isConnected = false
        onDisconnect?("io client disconnect")
    }

    public func emit(_ event: String, _ items: [Any]) {
        guard isConnected else {
            droppedEmits.append(event)
            onEvent?("wire:error", ["emit while not connected: \(event)"])
            return
        }
        emitted.append((event, items))
        onEmit?(event, items)
    }

    public func emitWithAck(_ event: String, _ items: [Any], timeout: TimeInterval, _ completion: @escaping ([Any]?) -> Void) {
        guard isConnected else {
            droppedEmits.append(event)
            completion(nil)
            return
        }
        emitted.append((event, items))
        onEmit?(event, items)
        if holdAcks {
            let reply = ackReply?(event, items)
            heldAcks.append { Task { @MainActor in completion(reply) } }
        } else if let reply = ackReply?(event, items) {
            Task { @MainActor in completion(reply) }
        } else {
            let wait = min(timeout, noAckDelay)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                completion(nil)
            }
        }
    }

    /// Answer held requests in the order given (indexes into the order they were asked); the rest stay held.
    public func releaseHeldAcks(_ order: [Int]) {
        let all = heldAcks
        let release = Set(order)
        heldAcks = all.enumerated().filter { !release.contains($0.offset) }.map(\.element)
        for i in order where all.indices.contains(i) { all[i]() }
    }

    // MARK: driving the "host" side

    /// The host sends an event.
    public func deliver(_ event: String, _ items: [Any] = []) { onEvent?(event, items) }

    /// The link dies (not the client's doing): a lost connection.
    public func drop(_ reason: String = "transport close") {
        guard isConnected else { return }
        isConnected = false
        onDisconnect?(reason)
    }

    public func emitted(_ event: String) -> [[Any]] { emitted.filter { $0.event == event }.map(\.items) }

    // MARK: ready-made hosts

    /// A host that lets the device straight in once the client says it is ready.
    public static func admitting() -> FakeWire {
        let w = FakeWire()
        w.onEmit = { [unowned w] event, _ in
            guard event == "device:clientReady" else { return }
            w.deliver("terminal:ready")
            w.deliver("device:approved")
        }
        return w
    }

    /// A host whose user must tap "allow": the device waits until `approve()` is called.
    public static func requiringApproval() -> PendingApprovalHost {
        let w = FakeWire()
        // The closure lives inside `w`, so `unowned w` cannot outlive it, and it does not depend on the host object.
        w.onEmit = { [unowned w] event, _ in
            if event == "device:clientReady" { w.deliver("device:pendingApproval") }
        }
        return PendingApprovalHost(wire: w)
    }

    /// A host that refuses the tail with `reason` (`mismatch`, `seal-unreadable`, `proof-timeout`).
    public static func rejecting(_ reason: String) -> FakeWire {
        let w = FakeWire()
        w.onEmit = { [unowned w] event, _ in
            if event == "device:clientReady" { w.deliver("device:tailRejected", [["reason": reason]]) }
        }
        return w
    }
}

@MainActor
public final class PendingApprovalHost {
    public let wire: FakeWire
    init(wire: FakeWire) { self.wire = wire }
    public func approve() {
        wire.deliver("terminal:ready")
        wire.deliver("device:approved")
    }
    public func hostUserSaysNo() { wire.deliver("device:rejected") }
}
