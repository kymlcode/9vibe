import Foundation
import VibeProtocol

/// Where to connect. This is the swap point for a relay: the app builds a `HostEndpoint` from whatever the
/// pairing step resolved (a tunnel URL, a LAN address, a relay URL plus its access header) and nothing below
/// this type cares which one it is.
public struct HostEndpoint: Equatable, Sendable {
    /// Scheme, host and port of the host or relay, e.g. `https://xyz.trycloudflare.com` or `http://192.168.1.5:2308`.
    public var url: URL
    /// Socket.IO path on that server.
    public var path: String
    /// Extra HTTP headers on the WebSocket upgrade (a relay access token, for example).
    public var extraHeaders: [String: String]
    /// permessage-deflate. Off by default: Starscream 4.0.8 marks its PONG and close frames as compressed (RSV1) once
    /// deflate is negotiated, which `ws` servers refuse, so a relay's keepalive ping cut the link every ~25 s
    /// (docs/relay-design.md). The relay no longer negotiates it either; this covers a host reached directly or by tunnel.
    public var compress: Bool

    /// Header a relay routes by (docs/relay-design.md). The key HEAD is routing data, not a secret; the TAIL never goes here.
    public static let relayHeadHeader = "x-9vibe-head"

    /// The endpoint for an address a backend resolved. When that address IS the backend's own origin, the backend is the
    /// relay and needs the HEAD to find the host; a tunnel or a LAN address gets no extra header.
    public static func resolved(address: URL, backend: URL?, apiKeyHead: String) -> HostEndpoint {
        guard let backend, Self.sameOrigin(address, backend), Self.isKeyHead(apiKeyHead) else { return HostEndpoint(url: address) }
        return HostEndpoint(url: address, extraHeaders: [relayHeadHeader: apiKeyHead])
    }

    /// Exactly `sk-xxxxxxxx-xxxxxxxx`: a value that also carries the TAIL (the device secret) never becomes a header.
    static func isKeyHead(_ text: String) -> Bool {
        text.range(of: "^sk-[a-z0-9]{8}-[a-np-z1-9]{8}$", options: .regularExpression) != nil
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let ah = a.host?.lowercased(), let bh = b.host?.lowercased() else { return false }
        let port = { (u: URL) in u.port ?? (u.scheme?.lowercased() == "https" ? 443 : 80) }
        return ah == bh && port(a) == port(b) && a.scheme?.lowercased() == b.scheme?.lowercased()
    }

    public init(url: URL, path: String = "/socket.io", extraHeaders: [String: String] = [:], compress: Bool = false) {
        self.url = url
        self.path = path
        self.extraHeaders = extraHeaders
        self.compress = compress
    }
}

/// Identifies this install to the host. `deviceId` must stay the same across launches: the host remembers an
/// approved device by it. `peerId` addresses one tab/instance (`deviceId:tab`).
public struct DeviceIdentity: Equatable, Sendable {
    public var deviceId: String
    public var peerId: String

    public init(deviceId: String, instance: String = "app") {
        self.deviceId = deviceId
        self.peerId = "\(deviceId):\(instance)"
    }

    /// Generates a unique per-connection `peerId` (`<deviceId>:<prefix>-<rand8>`) while keeping `deviceId` fixed
    /// across launches so force-quitting and immediately reopening the app never collides with a lingering socket's
    /// `Connection` entry in the host's `ConnectionRegistry`.
    public static func fresh(deviceId: String, prefix: String = "app") -> DeviceIdentity {
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        return DeviceIdentity(deviceId: deviceId, instance: "\(prefix)-\(token)")
    }
}

/// What the device proves to the host.
public struct Credentials: Equatable, Sendable {
    /// Proof-of-Possession bootstrap credential minted via TAO Cloud Connect (single-use; exchanged for the
    /// permanent host `tail` over the direct Socket.IO handshake via `device:keyIssued`).
    public struct CloudBootstrap: Equatable, Sendable {
        public var token: String
        public var clientPublicKey: String
        public var ts: Int64
        public var sig: String

        public init(token: String, clientPublicKey: String, ts: Int64, sig: String) {
            self.token = token
            self.clientPublicKey = clientPublicKey
            self.ts = ts
            self.sig = sig
        }
    }

    /// Key HEAD (`sk-xxxxxxxx-xxxxxxxx`), the routing half.
    public var apiKeyHead: String
    /// Long-term key TAIL, the device secret. Absent on a first pairing, which uses `tempKey` plus the code's tail,
    /// or during a Cloud Connect bootstrap, which uses `cloudBootstrap`.
    public var tail: String?
    /// The host's X25519 key, pinned after the user compared the fp2 characters. With it the tail is sealed;
    /// without it the tail travels in clear (the host accepts both).
    public var pinnedHostX25519: String?
    /// One-time pairing code's 6-character part, during pairing only.
    public var tempKey: String?
    /// Single-use DPoP-bound Cloud Connect bootstrap proof (cleared once `device:keyIssued` delivers `tail`).
    public var cloudBootstrap: CloudBootstrap?
    /// HKDF info string for sealing. Only tests change this (to prove a wrong value is refused).
    public var sealInfo: String

    public init(apiKeyHead: String, tail: String?, pinnedHostX25519: String? = nil, tempKey: String? = nil,
                cloudBootstrap: CloudBootstrap? = nil, sealInfo: String = TailSeal.defaultInfo) {
        self.apiKeyHead = apiKeyHead
        self.tail = tail
        self.pinnedHostX25519 = pinnedHostX25519
        self.tempKey = tempKey
        self.cloudBootstrap = cloudBootstrap
        self.sealInfo = sealInfo
    }

    /// The Socket.IO `auth` object (shared/protocol.md section 6a). Rebuilt for every attempt: a sealed tail uses a
    /// fresh ephemeral key each time, and a tail may be learned between attempts.
    func handshakeAuth(identity: DeviceIdentity) -> [String: Any] {
        var auth: [String: Any] = [
            "deviceId": identity.deviceId,
            "peerId": identity.peerId,
            "apiKey": apiKeyHead,
            // The web client also sends `connectionMode`; the host never reads it (checked), so it is left out.
        ]
        if let tempKey { auth["tempKey"] = tempKey }
        if let cloudBootstrap {
            auth["cloudBootstrap"] = [
                "token": cloudBootstrap.token,
                "clientPublicKey": cloudBootstrap.clientPublicKey,
                "ts": cloudBootstrap.ts,
                "sig": cloudBootstrap.sig,
            ]
        }
        guard let tail, !tail.isEmpty else { return auth }
        if let pinned = pinnedHostX25519, let sealed = TailSeal.seal(tail: tail, hostPublicKey: pinned, info: sealInfo) {
            auth["keyTailSealed"] = ["epk": sealed.epk, "iv": sealed.iv, "ct": sealed.ct]
        } else {
            auth["keyTail"] = tail
        }
        return auth
    }
}

public enum RejectReason: Equatable, Sendable {
    /// Wrong tail. Final: the user has to enter the key again.
    case mismatch
    /// Sealed to a key the host does not hold (stale pin). Drop the pin and retry in clear.
    case sealUnreadable
    /// No proof within the host's 20 s window.
    case proofTimeout
    /// The host's user said no.
    case deviceRejected
    case other(String)

    init(wire: String?) {
        switch wire {
        case "mismatch": self = .mismatch
        case "seal-unreadable": self = .sealUnreadable
        case "proof-timeout": self = .proofTimeout
        case "device-rejected": self = .deviceRejected
        default: self = .other(wire ?? "unknown")
        }
    }
}

public enum HostError: Error, LocalizedError, Equatable {
    case rejected(RejectReason)
    case connectionLost(String)
    case timeout
    case notAdmitted
    case badReply(String)

    public var errorDescription: String? {
        switch self {
        case .rejected(let reason):
            switch reason {
            case .mismatch: return "Authentication key mismatch."
            case .sealUnreadable: return "Host encryption key changed. Please reconnect."
            case .proofTimeout: return "Host authentication timed out."
            case .deviceRejected: return "This device was rejected by the host."
            case .other(let detail): return "Connection rejected: \(detail)"
            }
        case .connectionLost(let reason):
            return reason.isEmpty ? "Connection to the computer was lost." : "Connection lost: \(reason)"
        case .timeout:
            return "Request timed out waiting for the host."
        case .notAdmitted:
            return "Waiting for host admission."
        case .badReply(let detail):
            return detail.isEmpty ? "Received an unexpected reply from the host." : detail
        }
    }
}
