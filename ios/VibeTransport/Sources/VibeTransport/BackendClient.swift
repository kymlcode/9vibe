import Foundation
import VibeProtocol

/// The two public keys a host registered with the backend.
public struct HostKeys: Equatable, Sendable {
    /// Ed25519 (signs the host's registrations), raw 32 bytes, base64.
    public let ed25519: String
    /// X25519 (the tail is sealed to it), raw 32 bytes, base64.
    public let x25519: String

    public init(ed25519: String, x25519: String) {
        self.ed25519 = ed25519
        self.x25519 = x25519
    }

    /// Both are 32 raw bytes.
    var isWellFormed: Bool { B64.decode(ed25519).count == 32 && B64.decode(x25519).count == 32 }
}

/// What `POST /api/connect` answers (shared/protocol.md section 8).
public struct ResolvedHost: Equatable, Sendable {
    /// Where the host can be reached right now. It changes (quick tunnels get a new address every start), so it is
    /// never stored as an identity: the keys are the identity.
    public let tunnelURL: URL
    public let apiKeyHead: String
    public let tempKey: String?
    /// What the backend CLAIMS the host's keys are. Untrusted until checked against a fingerprint or a pin.
    public let hostKeys: HostKeys?
}

public enum BackendError: Error, Equatable {
    /// 401: the code is unknown, already used, or malformed.
    case invalidCode
    /// 410
    case expiredCode
    /// 404: the backend knows no such computer (key regenerated, or the session expired).
    case noSession
    /// 503 "Server not ready": the computer is registered but publishes no address yet.
    case notReady
    /// 503 `agent-offline`: the computer said goodbye or has not been heard from for minutes.
    case hostOffline
    /// 429
    case tooManyAttempts
    /// No answer at all.
    case unreachable(String)
    /// An answer this client does not understand, or one it refuses (an unusable address).
    case badReply(String)
}

/// Talks to the backend (the Cloudflare Worker upstream, or a stand-in) to turn a one-time code or a key HEAD into
/// "where is it, and which keys does it have". It carries only the 6-character temp key or the HEAD, never a tail
/// and never the fingerprint.
public struct BackendClient: Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let accessTokenProvider: (@Sendable () async -> String?)?

    /// Shared low-latency HTTP/2 keep-alive session (no disk cache, fast failure on offline networks).
    public static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        return URLSession(configuration: cfg)
    }()

    public init(
        baseURL: URL,
        session: URLSession = BackendClient.fastSession,
        accessTokenProvider: (@Sendable () async -> String?)? = nil
    ) {
        self.baseURL = baseURL
        self.session = session
        self.accessTokenProvider = accessTokenProvider
    }

    /// First pairing: the 6-character part of a one-time code.
    public func resolve(tempKey: String) async throws -> ResolvedHost {
        try await post(["token": tempKey.uppercased()])
    }

    /// Later logins: the key HEAD of an already paired computer.
    public func resolve(apiKeyHead: String) async throws -> ResolvedHost {
        try await post(["apiKey": apiKeyHead])
    }

    private func post(_ body: [String: String]) async throws -> ResolvedHost {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/connect"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = await accessTokenProvider?(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data, http: HTTPURLResponse
        do {
            let (d, r) = try await session.data(for: request)
            guard let h = r as? HTTPURLResponse else { throw BackendError.badReply("not an HTTP response") }
            (data, http) = (d, h)
        } catch let e as BackendError {
            throw e
        } catch {
            throw BackendError.unreachable((error as? URLError)?.localizedDescription ?? String(describing: error))
        }

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(http.statusCode) else {
            let message = json?["error"] as? String
            switch http.statusCode {
            case 401: throw BackendError.invalidCode
            case 410: throw BackendError.expiredCode
            case 404: throw BackendError.noSession
            case 429: throw BackendError.tooManyAttempts
            case 503: throw message == "agent-offline" ? BackendError.hostOffline : BackendError.notReady
            default: throw BackendError.badReply("HTTP \(http.statusCode)")
            }
        }
        // The real backend answers 200 with a null address for a computer that is registered but has not published one yet.
        if let json, json["apiKey"] is String, json["tunnelUrl"] is NSNull { throw BackendError.notReady }
        guard let json, let urlText = json["tunnelUrl"] as? String, let head = json["apiKey"] as? String else {
            throw BackendError.badReply("missing tunnelUrl or apiKey")
        }
        guard let url = Self.acceptableAddress(urlText) else { throw BackendError.badReply("unusable address") }
        var keys: HostKeys?
        if let k = json["hostKeys"] as? [String: Any], let ed = k["ed"] as? String, let x = k["x"] as? String {
            keys = HostKeys(ed25519: ed, x25519: x)
        }
        return ResolvedHost(tunnelURL: url, apiKeyHead: head, tempKey: json["tempKey"] as? String, hostKeys: keys)
    }

    /// The backend is only trusted to route, so what it names as an address is checked: `https` anywhere, or `http`
    /// only for a computer on this network (a LAN address cannot have a certificate). No credentials, no query.
    static func acceptableAddress(_ text: String) -> URL? {
        guard var c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/" else { return nil }
        switch scheme {
        case "https": break
        case "http": guard LocalNetwork.isLocal(host: host) else { return nil }
        default: return nil
        }
        c.scheme = scheme
        c.host = host.lowercased()
        c.path = ""
        return c.url
    }
}

/// Addresses that can only be reached from this network.
public enum LocalNetwork {
    /// Loopback, private IPv4 ranges, link-local, `localhost` and `.local` names, and bracketed IPv6 literals.
    public static func isLocal(host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasPrefix("[") || h.contains(":") { return true }
        let p = h.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, p.allSatisfy({ (0...255).contains($0) }) else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }
}
