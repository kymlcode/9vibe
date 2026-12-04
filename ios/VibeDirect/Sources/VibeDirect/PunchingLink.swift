import Foundation
import VibeTransport

/// This device's public IPv4 addresses on the network its packets go out of, read from the addresses the WebRTC library found.
struct PublicAddresses: Equatable {
    /// This device's own address there. A phone on Wi-Fi asks through the phone network too, which says nothing about the Wi-Fi.
    let own: String
    private(set) var addresses: [String] = []
    private(set) var ports: [Int] = []
    /// The network gave one port of this device several public ones: one per destination.
    private(set) var isHard = false
    private var portsOfOwn: [String: Set<Int>] = [:]

    init(own: String) { self.own = own }

    /// The address a connection to the internet starts from. Nothing is sent.
    static func defaultOwn() -> String {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        guard sockaddr_in("1.1.1.1", port: 53)?.call({ connect(fd, $0, $1) }) == 0 else { return "" }
        return sockaddr_in.filled { getsockname(fd, $0, $1) }?.addressText ?? ""
    }

    mutating func add(_ candidate: String) {
        // candidate:<foundation> <component> udp <priority> <address> <port> typ srflx raddr <own address> rport <own port> ...
        let parts = candidate.split(separator: " ").map(String.init)
        guard parts.count >= 12, parts[6] == "typ", parts[7] == "srflx", parts[9] == own, !parts[4].contains(":"), let port = Int(parts[5]) else { return }
        if !addresses.contains(parts[4]) { addresses.append(parts[4]) }
        if !ports.contains(port) { ports.append(port) }
        portsOfOwn[parts[11], default: []].insert(port)
        isHard = portsOfOwn.values.contains { $0.count > 1 }
    }
}

@MainActor
protocol OrdinaryLink: DirectLink {
    var publicSeen: PublicAddresses { get }
}

/// A direct link by whatever works: the ordinary one first, and from a network where that cannot work a hole punch.
@MainActor
public final class PunchingLink: DirectLink {
    /// The computer has tried all its ports after about 4 s.
    nonisolated static let punchTimeout: TimeInterval = 6
    /// Chance decides whether two ports meet, so a second time at once, with other ports.
    nonisolated static let punchRounds = 2
    /// What the computer accepts (host/lib/transportConstants.js).
    nonisolated static let maxAddresses = 2, maxPorts = 8

    public var path: DirectPath? { link.path }
    public var isUsable: Bool { !isClosed && link.isUsable }
    public var onClosed: (() -> Void)? { didSet { link.onClosed = onClosed } }

    private let ordinary: OrdinaryLink
    private let canPunch: () -> Bool
    private let meet: @MainActor (PublicAddresses) async throws -> DirectLink
    private var link: DirectLink
    private var meeting: Task<DirectLink, Error>?
    private var isClosed = false

    public convenience init(relay: HostConnection, hostEd25519: String) {
        self.init(relay: relay, hostEd25519: hostEd25519, stunServers: WebRTCLink.stunServers, own: PublicAddresses.defaultOwn())
    }

    convenience init(relay: HostConnection, hostEd25519: String, stunServers: [String], own: String) {
        self.init(ordinary: WebRTCLink(relay: relay, hostEd25519: hostEd25519, stunServers: stunServers, own: own),
                  canPunch: { relay.lastServerInfo?.supportsPunch == true },
                  meet: { try await Self.meet(relay: relay, hostEd25519: hostEd25519, seen: $0) })
    }

    /// `meet` finds a pair of ports and returns the link that will run over it.
    init(ordinary: OrdinaryLink, canPunch: @escaping () -> Bool, meet: @escaping @MainActor (PublicAddresses) async throws -> DirectLink) {
        self.ordinary = ordinary
        self.canPunch = canPunch
        self.meet = meet
        link = ordinary
    }

    public func open() async throws -> HostEndpoint {
        do {
            return try await ordinary.open()
        } catch WebRTCLink.Failure.notOpened where !isClosed && ordinary.publicSeen.isHard && canPunch() {
            do { return try await openPunched() } catch {
                throw !isClosed && Self.isFinal(error) ? DirectLinkUnlikely() : error
            }
        }
    }

    private func openPunched() async throws -> HostEndpoint {
        let meeting = Task { [meet, seen = ordinary.publicSeen] in
            for _ in 1..<Self.punchRounds {
                do { return try await meet(seen) } catch HolePunch.Failure.notMet { try Task.checkCancellation() }
            }
            return try await meet(seen)
        }
        self.meeting = meeting
        let over = try await meeting.value
        guard !isClosed else { over.close(); throw WebRTCLink.Failure.closed }
        over.onClosed = onClosed
        link = over
        return try await over.open()
    }

    /// The two networks are the reason, and not a relay that was gone or a computer that was busy.
    private static func isFinal(_ error: Error) -> Bool {
        if case HolePunch.Failure.notMet = error { return true }
        switch error as? WebRTCLink.Failure {
        case .notOpened, .refused("hard NAT"): return true
        default: return false
        }
    }

    private static func meet(relay: HostConnection, hostEd25519: String, seen: PublicAddresses) async throws -> DirectLink {
        let id = UUID().uuidString.lowercased()
        do {
            let request: [String: Any] = ["v": 1, "id": id, "addresses": Array(seen.addresses.suffix(maxAddresses)), "ports": Array(seen.ports.suffix(maxPorts))]
            let reply: Any? = try await withCheckedThrowingContinuation { done in
                do { try relay.requestAsync("direct:punch", request, timeout: WebRTCLink.answerTimeout) { done.resume(returning: $0) } } catch { done.resume(throwing: error) }
            }
            guard let reply = reply as? [String: Any] else { throw HostError.timeout }
            guard reply["success"] as? Bool == true, let address = reply["address"] as? String, let port = (reply["port"] as? Int).flatMap(UInt16.init(exactly:)),
                  let token = (reply["token"] as? String).flatMap(Data.init(hex:)) else { throw WebRTCLink.Failure.refused(reply["error"] as? String ?? "") }
            let socket = try await HolePunch().meet(address: address, port: port, token: token, timeout: punchTimeout)
            guard let punched = PunchedPath(socket: socket) else { throw WebRTCLink.Failure.library }
            return WebRTCLink(relay: relay, hostEd25519: hostEd25519, stunServers: [], own: seen.own, punched: punched, id: id)
        } catch {
            // The computer would otherwise go on for a while.
            try? relay.send("direct:close", ["id": id])
            throw error
        }
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        onClosed = nil
        meeting?.cancel()
        link.close()
    }
}

extension Data {
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        self.init(capacity: digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index...index + 1], as: UTF8.self), radix: 16) else { return nil }
            append(byte)
        }
    }
}
