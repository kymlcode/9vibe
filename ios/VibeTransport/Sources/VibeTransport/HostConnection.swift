import Foundation
import VibeProtocol

/// One device's connection to one host: connect, prove the key, wait for the host's user, then carry events.
/// Port of the client side of shared/protocol.md sections 4 and 6. One instance serves one attempt; after a drop
/// create a new one (the owner decides when, because it knows about backgrounding and the network).
@MainActor
public final class HostConnection {
    public enum State: Equatable {
        case idle
        case connecting
        /// Key proven; the host's user has not yet allowed this device.
        case awaitingHostApproval
        case admitted
        case rejected(RejectReason)
        case closed(String)
    }

    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public var onStateChange: ((State) -> Void)?
    /// First pairing only: the host hands over the long-term TAIL after the one-time code was accepted. Store it
    /// (with the pinned host key) and use it for every later login.
    public var onKeyIssued: ((String) -> Void)?
    /// Library-level failures worth logging (`wire:error`), never silently dropped.
    public var onWireError: (([Any]) -> Void)?
    /// Latest `serverInfo` broadcast by the host (captured during handshake before `terminal:ready` as well as live updates).
    public private(set) var lastServerInfo: TerminalSession.HostServerInfo?

    public let identity: DeviceIdentity
    private let credentials: Credentials
    private let wire: WireSocket

    private var listeners: [String: [UUID: ([Any]) -> Void]] = [:]
    private var closeListeners: [UUID: (String) -> Void] = [:]
    private var closeAnnounced = false
    private var sawApproved = false
    private var sawTerminalReady = false
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var openTimer: Task<Void, Never>?

    public init(endpoint: HostEndpoint, identity: DeviceIdentity, credentials: Credentials,
                wire: WireSocket? = nil) {
        self.identity = identity
        self.credentials = credentials
        self.wire = wire ?? SocketIOWire(endpoint: endpoint)
        self.wire.onConnect = { [weak self] in self?.wireConnected() }
        self.wire.onDisconnect = { [weak self] reason in self?.wireDisconnected(reason) }
        self.wire.onEvent = { [weak self] name, items in self?.wireEvent(name, items) }
    }

    // MARK: opening

    /// Connect and wait until the host admits this device. Returns once `state == .admitted`; throws if the host
    /// refuses, the connection drops, or `timeout` passes. While the host's user decides, `state` is
    /// `.awaitingHostApproval` (observe `onStateChange` to show it), and `timeout` should be generous.
    public func open(timeout: TimeInterval = 120) async throws {
        guard state == .idle else { throw HostError.notAdmitted }
        state = .connecting
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            openContinuation = c
            openTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.finishOpen(.failure(HostError.timeout))
            }
            wire.connect(auth: credentials.handshakeAuth(identity: identity))
        }
    }

    /// Requests waiting for an answer. They are failed at once when the link goes away: the socket library would otherwise
    /// keep each one until its own timeout (15 s for a folder listing), and then report "no answer" as if the host were slow.
    private var pending: [UUID: (String) -> Void] = [:]

    /// Requests waiting for an answer right now. For tests: a finished request must not stay in the table.
    var pendingRequestCount: Int { pending.count }

    private func failPending(_ reason: String) {
        let all = pending
        pending = [:]
        for fail in all.values { fail(reason) }
    }

    public func close() {
        switch state {
        case .closed, .rejected: break          // keep the more specific reason
        default: state = .closed("closed by client")
        }
        // Settle a pending open() with OUR reason first: tearing the socket down fires the library's disconnect
        // callback, which would otherwise win and report "io client disconnect".
        finishOpen(.failure(HostError.connectionLost("closed by client")))
        failPending("closed by client")
        announceClosed("closed by client")
        wire.disconnect()
    }

    /// Runs the handlers once, the first time this connection goes away (drop, close or refusal).
    private func announceClosed(_ reason: String) {
        guard !closeAnnounced else { return }
        closeAnnounced = true
        let handlers = Array(closeListeners.values)
        closeListeners = [:]
        for handler in handlers { handler(reason) }
    }

    private func finishOpen(_ result: Result<Void, Error>) {
        openTimer?.cancel()
        openTimer = nil
        guard let c = openContinuation else { return }
        openContinuation = nil
        switch result {
        case .success: c.resume()
        case .failure(let e):
            // Do not leave a half-open socket behind a failed open.
            if state != .admitted { wire.disconnect() }
            c.resume(throwing: e)
        }
    }

    // MARK: wire callbacks

    private func wireConnected() {
        // Order matters and is verified against the live host: announce capabilities first (so output is binary),
        // then say we are ready for events. The library drops anything sent before this point.
        wire.emit("caps", [["binOut": true] as [String: Any]])
        wire.emit("device:clientReady", [])
    }

    private func wireDisconnected(_ reason: String) {
        switch state {
        case .rejected, .closed: break
        default: state = .closed(reason.isEmpty ? "disconnected" : reason)
        }
        finishOpen(.failure(HostError.connectionLost(reason)))
        failPending(reason.isEmpty ? "disconnected" : reason)
        announceClosed(reason.isEmpty ? "disconnected" : reason)
    }

    private func wireEvent(_ name: String, _ items: [Any]) {
        switch name {
        case "device:pendingApproval":
            if state == .connecting { state = .awaitingHostApproval }
        case "device:approved":
            sawApproved = true
            checkAdmitted()
        case "terminal:ready":
            sawTerminalReady = true
            checkAdmitted()
        case "device:tailRejected":
            reject(RejectReason(wire: (items.first as? [String: Any])?["reason"] as? String))
        case "device:rejected":
            reject(.deviceRejected)
        case "device:keyIssued":
            if let tail = (items.first as? [String: Any])?["tail"] as? String { onKeyIssued?(tail) }
        case "serverInfo":
            if let info = TerminalSession.parseServerInfo(items) { lastServerInfo = info }
        case "wire:error":
            onWireError?(items)
        default: break
        }
        if let subs = listeners[name]?.values { for handler in Array(subs) { handler(items) } }
    }

    private func checkAdmitted() {
        // terminal:ready and device:approved can arrive in either order; both are needed.
        guard sawApproved, sawTerminalReady, state == .connecting || state == .awaitingHostApproval else { return }
        state = .admitted
        finishOpen(.success(()))
    }

    private func reject(_ reason: RejectReason) {
        state = .rejected(reason)
        finishOpen(.failure(HostError.rejected(reason)))
    }

    // MARK: events

    public final class Subscription {
        private let cancelAction: () -> Void
        init(_ cancel: @escaping () -> Void) { cancelAction = cancel }
        public func cancel() { cancelAction() }
    }

    /// Listen for a host event. Handlers run on the main actor, in arrival order.
    @discardableResult
    public func on(_ event: String, _ handler: @escaping ([Any]) -> Void) -> Subscription {
        let id = UUID()
        listeners[event, default: [:]][id] = handler
        return Subscription { [weak self] in self?.listeners[event]?[id] = nil }
    }

    /// Download ids this connection told the host to stop (bounded). Frames for them can still be in flight and must not
    /// be mistaken for the next download's.
    private(set) var abandonedDownloadIds: Set<UInt32> = []
    private var abandonedOrder: [UInt32] = []

    func noteAbandoned(downloadId: UInt32) {
        guard abandonedDownloadIds.insert(downloadId).inserted else { return }
        abandonedOrder.append(downloadId)
        if abandonedOrder.count > 64 { abandonedDownloadIds.remove(abandonedOrder.removeFirst()) }
    }

    /// Handlers registered right now (events and close notifications). For tests: a finished transfer must leave none.
    var listenerCount: Int { listeners.values.reduce(0) { $0 + $1.count } + closeListeners.count }

    /// Be told when the connection goes away, for work that has no request waiting on it (a download in progress). The
    /// handler is not called if the connection is already closed when this is called: check `state` first.
    @discardableResult
    public func onClosed(_ handler: @escaping (String) -> Void) -> Subscription {
        let id = UUID()
        closeListeners[id] = handler
        return Subscription { [weak self] in self?.closeListeners[id] = nil }
    }

    /// Fire and forget. Only valid while admitted.
    public func send(_ event: String, _ payload: Any? = nil) throws {
        guard state == .admitted else { throw HostError.notAdmitted }
        wire.emit(event, payload.map { [$0] } ?? [])
    }

    /// Sends an acked event synchronously on the wire and delivers the host's first ack argument asynchronously
    /// (or `nil` on timeout / disconnect / no ack). Lets callers emit immediately without suspending while still
    /// acting on the host's reply (e.g., `requestGap` returning `{ hit: false }`).
    public func requestAsync(_ event: String, _ payload: Any? = nil, timeout: TimeInterval = 5,
                             onReply: @escaping @MainActor (Any?) -> Void) throws {
        guard state == .admitted else { throw HostError.notAdmitted }
        final class Once { var done = false }
        let once = Once()
        let id = UUID()
        let finish: @MainActor (Any?) -> Void = { [weak self] reply in
            guard !once.done else { return }
            once.done = true
            self?.pending[id] = nil
            onReply(reply)
        }
        pending[id] = { _ in finish(nil) }
        wire.emitWithAck(event, payload.map { [$0] } ?? [], timeout: timeout) { reply in
            finish(reply.map { $0.first ?? NSNull() })
        }
    }

    /// Send and wait for the host's acknowledgement (its first argument).
    public func request(_ event: String, _ payload: Any? = nil, timeout: TimeInterval = 10) async throws -> Any {
        guard state == .admitted else { throw HostError.notAdmitted }
        final class Once { var done = false }
        let once = Once()
        let id = UUID()
        let reply: [Any]? = try await withCheckedThrowingContinuation { (c: CheckedContinuation<[Any]?, Error>) in
            let finish: (Result<[Any]?, Error>) -> Void = { [weak self] result in
                guard !once.done else { return }        // the answer and the drop can both arrive
                once.done = true
                self?.pending[id] = nil
                c.resume(with: result)
            }
            pending[id] = { reason in finish(.failure(HostError.connectionLost(reason))) }
            wire.emitWithAck(event, payload.map { [$0] } ?? [], timeout: timeout) { finish(.success($0)) }
        }
        guard let reply else { throw HostError.timeout }
        // An ack with no arguments is legal (some handlers call callback()); that is NSNull here.
        return reply.first ?? NSNull()
    }
}
