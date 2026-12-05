import Foundation

/// Transport diagnostics reported inside `/api/ui/state`.
public struct TransportState: Decodable, Equatable, Sendable {
    public var signaling: String?
    public var rtcDisabled: Bool?
    public var rtcPeers: Int?
    public var wsPeers: Int?

    public init(signaling: String? = nil, rtcDisabled: Bool? = nil, rtcPeers: Int? = nil, wsPeers: Int? = nil) {
        self.signaling = signaling
        self.rtcDisabled = rtcDisabled
        self.rtcPeers = rtcPeers
        self.wsPeers = wsPeers
    }
}

/// What the host's `/api/ui/state` says that the app shows. The permanent key is deliberately NOT decoded: nothing in the app
/// needs it, and a value that is never read cannot be logged or leaked by accident.
public struct HostState: Decodable, Equatable, Sendable {
    public var step: Int?
    public var tunnelUrl: String?
    public var oneTimeKey: String?
    /// Milliseconds since 1970 (what the host sends), or nil when no code is active.
    public var oneTimeKeyExpiresAt: Double?
    public var qrUrl: String?
    public var remoteAvailable: Bool?
    public var desktopEnabled: Bool?
    public var screenRecording: Bool?
    public var accessibility: Bool?
    public var localIp: String?
    public var loopbackOrigin: String?
    public var transport: TransportState?

    public init(step: Int? = nil, tunnelUrl: String? = nil, oneTimeKey: String? = nil, oneTimeKeyExpiresAt: Double? = nil, qrUrl: String? = nil,
                remoteAvailable: Bool? = nil, desktopEnabled: Bool? = nil, screenRecording: Bool? = nil, accessibility: Bool? = nil,
                localIp: String? = nil, loopbackOrigin: String? = nil, transport: TransportState? = nil) {
        self.step = step; self.tunnelUrl = tunnelUrl; self.oneTimeKey = oneTimeKey; self.oneTimeKeyExpiresAt = oneTimeKeyExpiresAt
        self.qrUrl = qrUrl; self.remoteAvailable = remoteAvailable; self.desktopEnabled = desktopEnabled
        self.screenRecording = screenRecording; self.accessibility = accessibility
        self.localIp = localIp; self.loopbackOrigin = loopbackOrigin; self.transport = transport
    }

    /// A code that can still be used: present, and not past its expiry.
    public func activeCode(now: Date = Date()) -> (code: String, expires: Date?)? {
        guard let key = oneTimeKey, !key.isEmpty else { return nil }
        let expires = oneTimeKeyExpiresAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        if let expires, expires <= now { return nil }
        return (key, expires)
    }

    /// The host has its relay (or tunnel) up: a phone can find this Mac.
    public var isOnline: Bool { !(tunnelUrl ?? "").isEmpty }
}

public struct PendingDevice: Decodable, Equatable, Sendable, Identifiable {
    public let socketId: String
    public let deviceId: String
    public let ip: String?
    public var id: String { socketId }
}

public struct ApprovedDevice: Decodable, Equatable, Sendable, Identifiable {
    public let deviceId: String
    public let label: String?
    public let approvedAt: String?
    public var id: String { deviceId }

    public init(deviceId: String, label: String? = nil, approvedAt: String? = nil) {
        self.deviceId = deviceId
        self.label = label
        self.approvedAt = approvedAt
    }
}

public struct RejectedDevice: Decodable, Equatable, Sendable, Identifiable {
    public let deviceId: String
    public let ip: String?
    public let socketId: String?
    public var id: String { deviceId }
}

public struct ActiveConnection: Decodable, Equatable, Sendable, Identifiable {
    public let socketId: String
    public let ip: String?
    public let deviceId: String?
    public let type: String?
    public let connectedAt: Double?
    public var id: String { socketId }

    /// A phone that looks at the desktop has a direct connection next to its ordinary one: it is still one phone.
    public static func withoutSecondConnections(_ all: [ActiveConnection]) -> [ActiveConnection] {
        let ordinary = Set(all.filter { $0.type != "direct" }.compactMap(\.deviceId))
        return all.filter { $0.type != "direct" || !ordinary.contains($0.deviceId ?? "") }
    }
}

public struct HostSessionItem: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let createdAt: Double?
    public let shellLabel: String?
    public let cwd: String?
    public let foregroundProcess: String?
    public let agent: String?
    public let agentsUsed: [String]?
    public let agentStatus: String?
    public let agentMessage: String?
    public let conversationId: String?
    /// Set for the shell under another session's conversation; such a terminal is not a session of its own.
    public let companionOf: String?

    public init(id: String, name: String, createdAt: Double? = nil, shellLabel: String? = nil, cwd: String? = nil,
                foregroundProcess: String? = nil, agent: String? = nil, agentsUsed: [String]? = nil,
                agentStatus: String? = nil, agentMessage: String? = nil, conversationId: String? = nil,
                companionOf: String? = nil) {
        self.id = id; self.name = name; self.createdAt = createdAt; self.shellLabel = shellLabel
        self.cwd = cwd; self.foregroundProcess = foregroundProcess; self.agent = agent; self.agentsUsed = agentsUsed
        self.agentStatus = agentStatus; self.agentMessage = agentMessage; self.conversationId = conversationId
        self.companionOf = companionOf
    }

    public var normalizedStatus: String {
        (agentStatus ?? "idle").lowercased()
    }
}

public struct SystemStats: Decodable, Equatable, Sendable {
    public struct AgentMemory: Decodable, Equatable, Sendable {
        public let heapUsedMB: Double?
        public let heapTotalMB: Double?
        public let rssMB: Double?
    }
    public struct AgentInfo: Decodable, Equatable, Sendable {
        public let pid: Int?
        public let version: String?
        public let nodeVersion: String?
        public let platform: String?
        public let uptimeSec: Int?
        public let memory: AgentMemory?
    }
    public struct OSInfo: Decodable, Equatable, Sendable {
        public let hostname: String?
        public let platform: String?
        public let arch: String?
        public let uptimeSec: Int?
        public let cpuCount: Int?
        public let totalMemMB: Int?
        public let freeMemMB: Int?
    }
    public struct RemoteInfo: Decodable, Equatable, Sendable {
        public let available: Bool?
        public let total: Int?
        public let streaming: Int?
    }

    public let agent: AgentInfo?
    public let os: OSInfo?
    public let remote: RemoteInfo?
}

public struct SleepInhibitState: Decodable, Equatable, Sendable {
    public let mode: String
    public let active: Bool
    public let presets: [String]
}

public struct QuotaWindow: Decodable, Equatable, Sendable {
    public let usedPercent: Double
    public let windowMinutes: Int
    public let resetsAt: Double?

    public var clampedPercent: Double { min(100, max(0, usedPercent)) }

    public func resetCountdown(now: Date = Date()) -> String? {
        guard let resetsAt, resetsAt.isFinite, resetsAt > 0 else { return nil }
        let resetDate = Date(timeIntervalSince1970: resetsAt > 1e11 ? resetsAt / 1000 : resetsAt)
        let seconds = Int(resetDate.timeIntervalSince(now))
        guard seconds > 0 else { return nil }
        if seconds < 60 { return "< 1m" }
        let minutes = seconds / 60
        let hours = minutes / 60
        let days = hours / 24
        if days > 0 {
            let remH = hours % 24
            return remH > 0 ? "\(days)d \(remH)h" : "\(days)d"
        }
        if hours > 0 {
            let remM = minutes % 60
            return remM > 0 ? "\(hours)h \(remM)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }
}

public struct QuotaProvider: Decodable, Equatable, Sendable, Identifiable {
    public let provider: String
    public let status: String
    public let error: String?
    public let session: QuotaWindow?
    public let weekly: QuotaWindow?
    public let monthly: QuotaWindow?
    public let updatedAt: Double?

    public var id: String { provider }
    public var hasAnyWindow: Bool { session != nil || weekly != nil || monthly != nil }

    public var displayName: String {
        switch provider.lowercased() {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "kimi": "Kimi Code"
        case "grok": "Grok CLI"
        default: provider.capitalized
        }
    }
}

public struct QuotaSnapshot: Decodable, Equatable, Sendable {
    public let success: Bool
    public let providers: [String: QuotaProvider]?
    public let cachedAt: Double?
    public let error: String?

    private static let preferredOrder = ["claude", "codex", "kimi", "grok"]

    public var orderedProviders: [QuotaProvider] {
        guard let providers else { return [] }
        return providers.values.sorted { lhs, rhs in
            let li = Self.preferredOrder.firstIndex(of: lhs.provider.lowercased()) ?? Int.max
            let ri = Self.preferredOrder.firstIndex(of: rhs.provider.lowercased()) ?? Int.max
            if li != ri { return li < ri }
            return lhs.provider.localizedCaseInsensitiveCompare(rhs.provider) == .orderedAscending
        }
    }
}

/// What this Mac's own window needs to reach its own host: the connection key and the host's public keys. Asked for only to
/// connect (the poll never reads it), never shown and never logged.
public struct LocalKey: Decodable, Equatable, Sendable {
    public let key: String
    public let hostPublicKey: String
    public let hostX25519Key: String

    public init(key: String, hostPublicKey: String, hostX25519Key: String) {
        self.key = key; self.hostPublicKey = hostPublicKey; self.hostX25519Key = hostX25519Key
    }
}

public struct OneTimeKey: Decodable, Equatable, Sendable {
    public let oneTimeKey: String
    public let qrUrl: String
    public let expiresAt: Double?
}

public struct HostCloudLinkState: Decodable, Equatable, Sendable {
    public let userId: String
    public let issuer: String
    public let relayMintPublicKey: String
    public let requireDeviceApproval: Bool
    public let linkedAt: Int64?

    public init(userId: String, issuer: String, relayMintPublicKey: String, requireDeviceApproval: Bool, linkedAt: Int64? = nil) {
        self.userId = userId
        self.issuer = issuer
        self.relayMintPublicKey = relayMintPublicKey
        self.requireDeviceApproval = requireDeviceApproval
        self.linkedAt = linkedAt
    }
}

public struct HostCloudOwnershipProof: Decodable, Equatable, Sendable {
    public let ts: Int64
    public let sig: String
    public let hasPairedPhone: Bool?

    public init(ts: Int64, sig: String, hasPairedPhone: Bool? = nil) {
        self.ts = ts
        self.sig = sig
        self.hasPairedPhone = hasPairedPhone
    }
}

public struct HostCloudLinkResponse: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let linked: Bool
    public let apiKeyHead: String?
    public let hasPairedPhone: Bool?
    public let cloudLink: HostCloudLinkState?
    public let hostProof: HostCloudOwnershipProof?
}

public enum HostAPIError: Error, Equatable { case unreachable, badStatus(Int), badBody }

/// The host's local API on 127.0.0.1 (the same one `9vibe devices`, `9vibe approve` and the terminal menu use).
public struct HostAPI: Sendable {
    public let base: URL
    private let session: URLSession

    /// Nothing the host says goes to disk: `URLSession.shared` keeps answers in `Cache.db`, and `/api/ui/state` holds the key.
    public static let uncached: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public init(port: Int = HostEnvironment.port, session: URLSession = HostAPI.uncached) {
        self.base = URL(string: "http://127.0.0.1:\(port)")!
        self.session = session
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval = 4) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var req = URLRequest(url: components.url!, timeoutInterval: timeout)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch { throw HostAPIError.unreachable }
        guard let http = response as? HTTPURLResponse else { throw HostAPIError.badBody }
        guard (200..<300).contains(http.statusCode) else { throw HostAPIError.badStatus(http.statusCode) }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw HostAPIError.badBody }
    }

    /// True when a 9Vibe host answers. Anything else listening on the port does not.
    public func isHealthy(timeout: TimeInterval = 2) async -> Bool {
        guard let data = try? await request("api/health", timeout: timeout),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["status"] as? String == "ok"
    }

    public func version() async throws -> String {
        struct R: Decodable { let version: String }
        return try decode(R.self, try await request("api/version")).version
    }

    public func state() async throws -> HostState { try decode(HostState.self, try await request("api/ui/state")) }

    public func connections() async throws -> [ActiveConnection] {
        struct R: Decodable { let connections: [ActiveConnection] }
        return ActiveConnection.withoutSecondConnections(try decode(R.self, try await request("api/connections")).connections)
    }

    public func pending() async throws -> [PendingDevice] {
        struct R: Decodable { let pending: [PendingDevice] }
        return try decode(R.self, try await request("api/device/pending")).pending
    }

    public func approved() async throws -> [ApprovedDevice] {
        struct R: Decodable { let devices: [ApprovedDevice] }
        return try decode(R.self, try await request("api/device/approved")).devices
    }

    public func rejected() async throws -> [RejectedDevice] {
        struct R: Decodable { let rejected: [RejectedDevice] }
        return try decode(R.self, try await request("api/device/rejected")).rejected
    }

    public func approve(socketId: String) async throws { _ = try await request("api/device/approve", method: "POST", body: ["socketId": socketId]) }
    public func reject(socketId: String) async throws { _ = try await request("api/device/reject", method: "POST", body: ["socketId": socketId]) }
    public func approveRejected(deviceId: String) async throws { _ = try await request("api/device/approve-rejected", method: "POST", body: ["deviceId": deviceId]) }
    public func clearRejected(deviceId: String) async throws { _ = try await request("api/device/clear-rejected", method: "POST", body: ["deviceId": deviceId]) }
    public func remove(deviceId: String) async throws { _ = try await request("api/device/remove", method: "POST", body: ["deviceId": deviceId]) }
    public func disconnect(deviceId: String) async throws { _ = try await request("api/device/disconnect", method: "POST", body: ["deviceId": deviceId]) }
    public func setDeviceLabel(deviceId: String, label: String) async throws {
        _ = try await request("api/device/label", method: "POST", body: ["deviceId": deviceId, "label": label])
    }

    public func autoApprove() async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        return try decode(R.self, try await request("api/device/auto-approve")).enabled
    }

    @discardableResult
    public func setAutoApprove(_ enabled: Bool) async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        return try decode(R.self, try await request("api/device/auto-approve", method: "POST", body: ["enabled": enabled])).enabled
    }

    @discardableResult
    public func setDesktopEnabled(_ enabled: Bool) async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        return try decode(R.self, try await request("api/desktop/toggle", method: "POST", body: ["enabled": enabled])).enabled
    }

    public func remoteEnabled() async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        return try decode(R.self, try await request("api/remote/enabled")).enabled
    }

    @discardableResult
    public func setRemoteEnabled(_ enabled: Bool) async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        return try decode(R.self, try await request("api/remote/enabled", method: "POST", body: ["enabled": enabled])).enabled
    }

    public func sleepInhibit() async throws -> SleepInhibitState {
        try decode(SleepInhibitState.self, try await request("api/sleep-inhibit"))
    }

    @discardableResult
    public func setSleepInhibit(mode: String) async throws -> SleepInhibitState {
        try decode(SleepInhibitState.self, try await request("api/sleep-inhibit", method: "POST", body: ["mode": mode]))
    }

    public func sessions() async throws -> [HostSessionItem] {
        struct R: Decodable { let sessions: [HostSessionItem] }
        return try decode(R.self, try await request("api/sessions")).sessions.filter { $0.companionOf == nil }
    }

    public func deleteSession(sessionId: String) async throws {
        _ = try await request("api/sessions/delete", method: "POST", body: ["sessionId": sessionId])
    }

    public func systemStats() async throws -> SystemStats {
        try decode(SystemStats.self, try await request("api/system/stats"))
    }

    public func logs(lines: Int = 200) async throws -> [String] {
        struct R: Decodable { let logs: [String] }
        return try decode(R.self, try await request("api/logs", query: [URLQueryItem(name: "lines", value: "\(lines)")])).logs
    }

    public func clearLogs() async throws {
        _ = try await request("api/logs/clear", method: "POST", body: [:])
    }

    public func quota() async throws -> QuotaSnapshot {
        try decode(QuotaSnapshot.self, try await request("api/quota", timeout: 20))
    }

    public func localKey() async throws -> LocalKey {
        try decode(LocalKey.self, try await request("api/key/local"))
    }

    public func newOneTimeKey() async throws -> OneTimeKey {
        try decode(OneTimeKey.self, try await request("api/key/one-time", method: "POST", body: [:], timeout: 20))
    }

    public func cloudLinkStatus() async throws -> HostCloudLinkResponse {
        try decode(HostCloudLinkResponse.self, try await request("api/cloud/link"))
    }

    @discardableResult
    public func setCloudLink(
        userId: String,
        issuer: String,
        relayMintPublicKey: String,
        ownDeviceId: String? = nil,
        hasPairedPhone: Bool? = nil,
        requireDeviceApproval: Bool? = nil
    ) async throws -> HostCloudLinkResponse {
        var body: [String: Any] = [
            "userId": userId,
            "issuer": issuer,
            "relayMintPublicKey": relayMintPublicKey,
        ]
        if let ownDeviceId, !ownDeviceId.isEmpty { body["ownDeviceId"] = ownDeviceId }
        if let hasPairedPhone { body["hasPairedPhone"] = hasPairedPhone }
        if let requireDeviceApproval { body["requireDeviceApproval"] = requireDeviceApproval }
        return try decode(HostCloudLinkResponse.self, try await request("api/cloud/link", method: "POST", body: body, timeout: 8))
    }

    public func clearCloudLink() async throws {
        _ = try await request("api/cloud/link", method: "DELETE", timeout: 8)
    }

    @discardableResult
    public func setRequireCloudDeviceApproval(_ enabled: Bool) async throws -> HostCloudLinkState {
        struct R: Decodable { let ok: Bool; let cloudLink: HostCloudLinkState }
        return try decode(
            R.self,
            try await request("api/cloud/device-approval", method: "POST", body: ["requireDeviceApproval": enabled], timeout: 8)
        ).cloudLink
    }
}
