import CryptoKit
import Foundation
import VibeTransport
@preconcurrency import WebRTC

/// A direct connection to the computer, made with the help of the connection through the relay.
///
/// Offer, answer and addresses go over `relay`, which the computer has already admitted. The computer signs its answer with the key
/// this device pinned when it was paired, so a relay in the middle cannot put itself between the two. Over the link the ordinary
/// `HostConnection` runs, with its own proof of the key.
@MainActor
public final class WebRTCLink: OrdinaryLink {
    public enum Failure: Error, Equatable {
        case library, refused(String), badSignature, notOpened, closed
    }

    /// Asked together. The first three answer quickly from mainland China. Must not need more than the address of this device.
    public nonisolated static let stunServers = [
        "stun:stun.miwifi.com:3478", "stun:stun.chat.bilibili.com:3478", "stun:stun.hitv.com:3478",
        "stun:stun.cloudflare.com:3478", "stun:stun.l.google.com:19302",
    ]
    public nonisolated static let answerTimeout: TimeInterval = 10
    public nonisolated static let linkTimeout: TimeInterval = 12
    /// A network that gives every destination another port: what works there works soon, and the rest of the time is for a hole punch.
    nonisolated static let hardNetworkTimeout: TimeInterval = 1.2
    /// After this long without a packet the library asks often instead of every 2.5 s...
    nonisolated static let quietMs: Int32 = 1500
    /// ...and when its questions stay unanswered for this long, the link is dead.
    nonisolated static let unansweredMs = 2000
    /// How often the computer is told what got lost on the way, for its log.
    nonisolated static let reportInterval: TimeInterval = 10
    nonisolated static let signaturePrefix = "9vibe-direct-v1"

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()
    /// For a link over a `PunchedPath`: it uses the loopback interface and no other.
    private static let loopbackFactory: RTCPeerConnectionFactory = {
        _ = WebRTCLink.factory      // starts the library's encryption
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.disableNetworkMonitor = true
        let made = RTCPeerConnectionFactory()
        made.setOptions(options)
        return made
    }()

    public private(set) var path: DirectPath?
    public var onClosed: (() -> Void)?

    private let relay: HostConnection
    private let hostEd25519: String
    private let stunServers: [String]
    /// Not nil: run over this pair of ports, found with the id of this link, and over nothing else.
    private let punched: PunchedPath?
    private let id: String
    /// This device's public addresses and ports, as the STUN servers saw them.
    private(set) var publicSeen: PublicAddresses
    private let queue = DispatchQueue(label: "cc.9vibe.direct", qos: .userInteractive)
    private let events = PeerEvents()
    private var peer: RTCPeerConnection?
    private var bridge: LocalBridge?
    private var iceSubscription: HostConnection.Subscription?
    private var reports: Task<Void, Never>?
    public var isUsable: Bool { !isClosed && bridge != nil }
    private var isOpen = false
    private var isClosed = false
    private var opened: CheckedContinuation<Void, Error>?
    private var ownCandidates: [RTCIceCandidate]? = []          // nil once they may be sent
    private var theirCandidates: [RTCIceCandidate]? = []        // nil once the answer is set

    public convenience init(relay: HostConnection, hostEd25519: String, stunServers: [String] = WebRTCLink.stunServers) {
        self.init(relay: relay, hostEd25519: hostEd25519, stunServers: stunServers, own: PublicAddresses.defaultOwn())
    }

    /// `own`: this device's address on the network whose kind matters.
    init(relay: HostConnection, hostEd25519: String, stunServers: [String], own: String, punched: PunchedPath? = nil, id: String = UUID().uuidString.lowercased()) {
        publicSeen = PublicAddresses(own: own)
        self.punched = punched
        self.id = id
        self.relay = relay
        self.hostEd25519 = hostEd25519
        self.stunServers = stunServers
    }

    public func open() async throws -> HostEndpoint {
        do {
            return try await connect()
        } catch {
            close()
            throw error
        }
    }

    private func connect() async throws -> HostEndpoint {
        guard peer == nil, !isClosed else { throw Failure.closed }
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = stunServers.isEmpty ? [] : [RTCIceServer(urlStrings: stunServers)]
        config.tcpCandidatePolicy = .disabled
        config.iceConnectionReceivingTimeout = Self.quietMs
        config.iceUnwritableTimeout = NSNumber(value: Self.unansweredMs)
        config.iceUnwritableMinChecks = 3
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        events.onState = { [weak self] state in self?.stateChanged(state) }
        events.onCandidate = { [weak self] candidate in self?.found(candidate) }
        let channelConfig = RTCDataChannelConfiguration()
        guard let peer = (punched == nil ? Self.factory : Self.loopbackFactory).peerConnection(with: config, constraints: constraints, delegate: events),
              let channel = peer.dataChannel(forLabel: "stream", configuration: channelConfig) else { throw Failure.library }
        self.peer = peer
        // The offer needs a channel; the first connection of the socket library takes it.
        let first = ChannelStream(channel: channel, queue: queue)
        queue.async { [weak self] in first.onOpen = { Task { @MainActor in self?.channelOpened() } } }
        if punched == nil { iceSubscription = relay.on("direct:ice") { [weak self] items in self?.heard(items) } }

        let offer = try await peer.offer(for: constraints)
        try check()
        try await peer.setLocalDescription(offer)
        try check()
        let answer = try await exchange(offer.sdp)
        try check()
        try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
        try check()
        for candidate in theirCandidates ?? [] { add(candidate) }
        theirCandidates = nil
        if let punched {
            add(RTCIceCandidate(sdp: "candidate:1 1 udp 2122260223 \(PunchedPath.address) \(punched.port) typ host", sdpMLineIndex: 0, sdpMid: "0"))
        }
        try await untilOpen()
        path = punched == nil ? await selectedPath(of: peer) : .internet
        try check()

        let unused = Once(first)
        let bridge = LocalBridge(queue: queue) {
            unused.take() ?? peer.dataChannel(forLabel: "stream", configuration: channelConfig).map { [queue = self.queue] in ChannelStream(channel: $0, queue: queue) }
        }
        bridge.onFailed = { [weak self] in Task { @MainActor in self?.broke() } }
        self.bridge = bridge
        let port = try await bridge.start()
        try check()
        if let punched { report(on: punched) }
        return HostEndpoint(url: URL(string: "http://127.0.0.1:\(port)")!, extraHeaders: [LocalBridge.header: bridge.token])
    }

    private func report(on punched: PunchedPath) {
        reports = Task { [weak self] in
            while true {
                do { try await Task.sleep(nanoseconds: UInt64(Self.reportInterval * 1_000_000_000)) } catch { return }
                guard let self, let counts = punched.takeCounts() else { continue }
                try? self.relay.send("direct:stats", ["id": self.id, "received": counts.received, "lost": counts.lost])
            }
        }
    }

    private func check() throws { if isClosed { throw Failure.closed } }

    /// Sends the offer, then what was found so far, and returns the computer's answer once its signature is right.
    private func exchange(_ sdp: String) async throws -> String {
        let reply: Any? = try await withCheckedThrowingContinuation { done in
            do {
                try relay.requestAsync("direct:offer", ["v": 1, "id": id, "sdp": sdp] as [String: Any], timeout: Self.answerTimeout) { done.resume(returning: $0) }
                let found = ownCandidates ?? []
                ownCandidates = nil
                for candidate in found { send(candidate) }
            } catch { done.resume(throwing: error) }
        }
        guard let reply = reply as? [String: Any] else { throw HostError.timeout }
        guard reply["success"] as? Bool == true, let answer = reply["sdp"] as? String, let sig = reply["sig"] as? String else {
            throw Failure.refused(reply["error"] as? String ?? "")
        }
        guard Self.isSigned(offer: sdp, answer: answer, signature: sig, by: hostEd25519) else { throw Failure.badSignature }
        return answer
    }

    /// shared/protocol.md section 1b; the same text is built by `directAnswerPayload` in host/lib/hostKey.js.
    nonisolated static func isSigned(offer: String, answer: String, signature: String, by hostEd25519: String) -> Bool {
        guard let raw = Data(base64Encoded: hostEd25519), let sig = Data(base64Encoded: signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        let hash = SHA256.hash(data: Data(offer.utf8)).map { String(format: "%02x", $0) }.joined()
        return key.isValidSignature(sig, for: Data("\(signaturePrefix)\n\(hash)\n\(answer)".utf8))
    }

    // MARK: addresses

    private func found(_ candidate: RTCIceCandidate) {
        publicSeen.add(candidate.sdp)
        guard punched == nil else { return }        // the computer knows where the pair is
        if ownCandidates != nil { ownCandidates?.append(candidate) } else { send(candidate) }
    }

    private func send(_ candidate: RTCIceCandidate) {
        guard !isClosed, !candidate.sdp.isEmpty else { return }
        // The relay connection may be gone already; the link then works with what was sent before.
        try? relay.send("direct:ice", ["id": id, "candidate": candidate.sdp, "mid": candidate.sdpMid ?? "0"])
    }

    private func heard(_ items: [Any]) {
        guard !isClosed, let data = items.first as? [String: Any], data["id"] as? String == id, let sdp = data["candidate"] as? String else { return }
        let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: 0, sdpMid: data["mid"] as? String)
        if theirCandidates != nil { theirCandidates?.append(candidate) } else { add(candidate) }
    }

    private func add(_ candidate: RTCIceCandidate) {
        // One address that cannot be used leaves the others.
        peer?.add(candidate) { _ in }
    }

    // MARK: state

    private func untilOpen() async throws {
        if isOpen { return }
        let timer = Task { [weak self] in
            let start = ContinuousClock.now
            // What the network is like may be known only later, when a STUN server is slow.
            while !Task.isCancelled, let self {
                let waited = ContinuousClock.now - start
                let isHopeless = self.publicSeen.isHard && self.relay.lastServerInfo?.supportsPunch == true
                if waited >= .seconds(isHopeless ? Self.hardNetworkTimeout : Self.linkTimeout) { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if !Task.isCancelled { self?.finishOpening(.failure(Failure.notOpened)) }
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { opened = $0 }
    }

    private func finishOpening(_ result: Result<Void, Error>) {
        opened?.resume(with: result)
        opened = nil
    }

    private func channelOpened() {
        isOpen = true
        finishOpening(.success(()))
    }

    private func stateChanged(_ state: RTCPeerConnectionState) {
        switch state {
        // "Disconnected" may heal, but the relay works now: go there, and make a new link.
        case .disconnected where isOpen, .failed, .closed: broke()
        default: break
        }
    }

    private func broke() {
        guard !isClosed else { return }
        let tell = onClosed
        close()
        tell?()
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        onClosed = nil
        iceSubscription?.cancel()
        reports?.cancel()
        finishOpening(.failure(Failure.closed))
        bridge?.stop()
        bridge = nil
        (events.onState, events.onCandidate) = (nil, nil)
        guard peer != nil || punched != nil else { return }
        let peer = self.peer
        self.peer = nil
        // The computer would otherwise keep an attempt that was given up for a while.
        try? relay.send("direct:close", ["id": id])
        // After the bridge has let its streams go; closing waits for the library's threads, so not here.
        queue.async { [events, punched, queue] in
            peer?.close()
            _ = events
            // The goodbye still goes through it.
            queue.asyncAfter(deadline: .now() + 0.2) { punched?.close() }
        }
    }

    private func selectedPath(of peer: RTCPeerConnection) async -> DirectPath? {
        let all = await peer.statistics().statistics
        func text(_ id: String?, _ key: String) -> String? { id.flatMap { all[$0]?.values[key] as? String } }
        guard let transport = all.values.first(where: { $0.type == "transport" }) else { return nil }
        let pair = transport.values["selectedCandidatePairId"] as? String
        func address(_ end: String) -> String? { text(text(pair, end), "address") ?? text(text(pair, end), "ip") }
        guard let remote = address("remoteCandidateId") else { return nil }
        return DirectPath.between(local: address("localCandidateId") ?? "", remote: remote)
    }
}

private final class Once: @unchecked Sendable {
    private var stream: ChannelStream?
    init(_ stream: ChannelStream) { self.stream = stream }
    /// On the bridge's queue.
    func take() -> ChannelStream? { defer { stream = nil }; return stream }
}

/// The library keeps its delegate weakly and calls it from its own threads.
private final class PeerEvents: NSObject, RTCPeerConnectionDelegate, @unchecked Sendable {
    @MainActor var onState: ((RTCPeerConnectionState) -> Void)?
    @MainActor var onCandidate: ((RTCIceCandidate) -> Void)?

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onState?(newState) } }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onCandidate?(candidate) } }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
