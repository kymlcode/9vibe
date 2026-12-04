import Foundation

/// How a direct connection runs.
public enum DirectPath: Equatable, Sendable {
    /// Both ends are on the same local network.
    case sameNetwork
    case internet

    /// `local` and `remote` are the two addresses the connection ended up using.
    public static func between(local: String, remote: String) -> DirectPath {
        if isPrivate(remote) { return .sameNetwork }
        let ours = ipv6Network(local)
        return ours != nil && ours == ipv6Network(remote) ? .sameNetwork : .internet
    }

    static func isPrivate(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        if parts.count == 4 {
            return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
                || (parts[0] == 169 && parts[1] == 254)
        }
        guard let network = ipv6Network(address) else { return false }
        return network[0] & 0xfe == 0xfc || (network[0] == 0xfe && network[1] & 0xc0 == 0x80)
    }

    /// The first 64 bits.
    private static func ipv6Network(_ address: String) -> [UInt8]? {
        var raw = in6_addr()
        let bare = address.split(separator: "%").first.map(String.init) ?? address
        guard inet_pton(AF_INET6, bare, &raw) == 1 else { return nil }
        return withUnsafeBytes(of: &raw) { Array($0.prefix(8)) }
    }
}

/// `DirectLink.open`: every way was tried, and the same network will not give another answer soon.
public struct DirectLinkUnlikely: Error { public init() {} }

/// One attempt at a direct connection, made by the package that has the WebRTC library (`VibeDirect`).
@MainActor
public protocol DirectLink: AnyObject {
    /// Known once `open` has returned.
    var path: DirectPath? { get }
    /// `open` has returned and the link has not broken since.
    var isUsable: Bool { get }
    /// The link broke after `open` returned. Not called for `close`.
    var onClosed: (() -> Void)? { get set }
    /// Returns where a `HostConnection` reaches the computer over this link. `close` while it runs makes it throw.
    func open() async throws -> HostEndpoint
    func close()
}

/// Keeps a second, direct connection to the computer next to the one through the relay, for as long as somebody wants it.
/// The relay connection is only needed to set it up. When it cannot be made or breaks, the owner goes on over the relay and this
/// tries again: after growing pauses, at once on a new relay connection, and after a change of network.
@MainActor
public final class DirectRoute {
    public struct Timing: Sendable {
        /// Pauses after the first, second, ... failure in a row; the last one repeats. Long, because on a phone network every attempt
        /// makes the picture over the relay stall, and one that failed four times fails again until the network is another.
        public var retryDelays: [TimeInterval] = [5, 15, 60, 900]
        /// A direct connection that lasted this long was a good one: its end does not count as one more failure.
        public var goodAfter: TimeInterval = 30
        /// A change of network arrives as several messages, and the new one needs a moment.
        public var networkSettle: TimeInterval = 0.7
        public var admitTimeout: TimeInterval = 10
        /// How often a replaced connection that is still in use is looked at.
        public var retireCheck: TimeInterval = 0.3
        public init() {}
    }

    /// Admitted, or nil: use the relay.
    public private(set) var connection: HostConnection?
    public var path: DirectPath? { connection == nil ? nil : link?.path }
    /// `connection` is another one, or gone.
    public var onChange: (() -> Void)?

    /// The owner still works over this connection (a drag that must not be torn apart). One that was replaced is closed after that.
    public var isInUse: (HostConnection) -> Bool = { _ in false }

    private let relay: () -> HostConnection?
    private let makeLink: (HostConnection) -> DirectLink
    private let makeConnection: (HostEndpoint) -> HostConnection
    private let timing: Timing
    private let clock: () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    private var link: DirectLink?
    private var connectedAt: TimeInterval = 0
    private var failures = 0
    private var attempt: Task<Void, Never>?
    private var attemptRelay: HostConnection?
    private var attemptLink: DirectLink?
    private var attemptConnection: HostConnection?
    private var retiring: [(link: DirectLink, connection: HostConnection, task: Task<Void, Never>)] = []
    /// The network changed since `connection` was made: it may be dead, or not the best way any more.
    private var outdated = false

    public init(relay: @escaping @MainActor () -> HostConnection?,
                makeLink: @escaping @MainActor (HostConnection) -> DirectLink,
                makeConnection: @escaping @MainActor (HostEndpoint) -> HostConnection,
                timing: Timing = Timing(),
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.relay = relay
        self.makeLink = makeLink
        self.makeConnection = makeConnection
        self.timing = timing
        self.clock = clock
        self.sleep = sleep
    }

    public var isWanted = false {
        didSet {
            guard isWanted != oldValue else { return }
            if isWanted { begin(after: 0) } else { end() }
        }
    }

    /// The relay connection is there (again), or the host has just said what it can do.
    public func relayReady() {
        guard isWanted, connection == nil || outdated else { return }
        // An attempt over this very connection goes on, and so does a pause after one that failed.
        if attempt != nil, attemptRelay === relay() { return }
        begin(after: 0)
    }

    public func networkChanged() {
        guard isWanted else { return }
        failures = 0
        outdated = connection != nil
        begin(after: timing.networkSettle)
    }

    private func end() {
        cancelAttempt()
        failures = 0
        outdated = false
        for old in retiring { old.task.cancel(); close(old.link, old.connection) }
        retiring = []
        drop()
    }

    private func close(_ link: DirectLink, _ connection: HostConnection) {
        link.onClosed = nil
        connection.close()
        link.close()
    }

    private func drop() {
        guard let oldLink = link, let old = connection else { return }
        link = nil
        connection = nil
        close(oldLink, old)
        onChange?()
    }

    private func cancelAttempt() {
        attempt?.cancel()
        attempt = nil
        attemptRelay = nil
        let (link, conn) = (attemptLink, attemptConnection)
        attemptLink = nil
        attemptConnection = nil
        conn?.close()
        link?.close()
    }

    private func begin(after delay: TimeInterval) {
        cancelAttempt()
        attemptRelay = relay()
        attempt = Task { [weak self, sleep] in
            if delay > 0 { try? await sleep(delay) }
            guard !Task.isCancelled else { return }
            await self?.dial()
        }
    }

    private func dial() async {
        // Without a relay connection, or with a host that does not know this yet: `relayReady` starts again.
        guard let relay = relay(), relay.state == .admitted, relay.lastServerInfo?.supportsDirect == true else {
            attempt = nil
            attemptRelay = nil
            return
        }
        attemptRelay = relay
        let link = makeLink(relay)
        attemptLink = link
        do {
            let conn = makeConnection(try await link.open())
            guard attemptLink === link else { return conn.close() }
            attemptConnection = conn
            try await conn.open(timeout: timing.admitTimeout)
            guard attemptLink === link else { return }
            // It can have ended between being admitted and this line, and nobody would be told any more.
            guard conn.state == .admitted, link.isUsable else { throw HostError.connectionLost("") }
            adopt(link, conn)
        } catch {
            guard attemptLink === link else { return }      // cancelled: a newer attempt, or nobody wants it any more
            cancelAttempt()
            // Chance decides whether a hole punch works, so once more, and then rarely.
            if error is DirectLinkUnlikely { failures = max(failures, timing.retryDelays.count - 2) }
            retryLater()
        }
    }

    private func adopt(_ newLink: DirectLink, _ conn: HostConnection) {
        attempt = nil
        attemptRelay = nil
        attemptLink = nil
        attemptConnection = nil
        let (oldLink, old) = (link, connection)
        link = newLink
        connection = conn
        connectedAt = clock()
        outdated = false
        newLink.onClosed = { [weak self, weak newLink] in if let newLink { self?.lost(newLink) } }
        conn.onClosed { [weak self, weak newLink] _ in if let newLink { self?.lost(newLink) } }
        onChange?()                     // the owner moves over while the old one still carries its goodbye
        if let oldLink, let old { retire(oldLink, old) }
    }

    private func retire(_ oldLink: DirectLink, _ old: HostConnection) {
        guard isInUse(old), old.state == .admitted else { return close(oldLink, old) }
        oldLink.onClosed = { [weak old] in old?.close() }
        let task = Task { [weak self, sleep, timing] in
            while !Task.isCancelled, let self, self.isInUse(old), old.state == .admitted { try? await sleep(timing.retireCheck) }
            guard !Task.isCancelled, let self else { return }
            let wasInUse = self.isInUse(old)
            self.retiring.removeAll { $0.connection === old }
            self.close(oldLink, old)
            if wasInUse { self.onChange?() }        // it broke under the owner, who has to move now
        }
        retiring.append((oldLink, old, task))
    }

    private func lost(_ dead: DirectLink) {
        guard link === dead else { return }
        if clock() - connectedAt >= timing.goodAfter { failures = 0 }
        drop()
        // A change of network has already started the next one.
        if isWanted, attempt == nil { retryLater() }
    }

    private func retryLater() {
        let delay = timing.retryDelays[min(failures, timing.retryDelays.count - 1)]
        failures += 1
        begin(after: delay)
    }
}
