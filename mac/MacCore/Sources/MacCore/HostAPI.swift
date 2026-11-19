import Foundation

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

    public init(step: Int? = nil, tunnelUrl: String? = nil, oneTimeKey: String? = nil, oneTimeKeyExpiresAt: Double? = nil, qrUrl: String? = nil,
                remoteAvailable: Bool? = nil, desktopEnabled: Bool? = nil, screenRecording: Bool? = nil, accessibility: Bool? = nil) {
        self.step = step; self.tunnelUrl = tunnelUrl; self.oneTimeKey = oneTimeKey; self.oneTimeKeyExpiresAt = oneTimeKeyExpiresAt
        self.qrUrl = qrUrl; self.remoteAvailable = remoteAvailable; self.desktopEnabled = desktopEnabled
        self.screenRecording = screenRecording; self.accessibility = accessibility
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
}

public struct OneTimeKey: Decodable, Equatable, Sendable {
    public let oneTimeKey: String
    public let qrUrl: String
    public let expiresAt: Double?
}

public enum HostAPIError: Error, Equatable { case unreachable, badStatus(Int), badBody }

/// The host's local API on 127.0.0.1 (the same one `9vibe devices`, `9vibe approve` and the terminal menu use).
public struct HostAPI: Sendable {
    public let base: URL
    private let session: URLSession

    public init(port: Int = HostEnvironment.port, session: URLSession = .shared) {
        self.base = URL(string: "http://127.0.0.1:\(port)")!
        self.session = session
    }

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval = 4) async throws -> Data {
        var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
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
    public func isHealthy() async -> Bool {
        guard let data = try? await request("api/health", timeout: 2),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["status"] as? String == "ok"
    }

    public func state() async throws -> HostState { try decode(HostState.self, try await request("api/ui/state")) }

    public func pending() async throws -> [PendingDevice] {
        struct R: Decodable { let pending: [PendingDevice] }
        return try decode(R.self, try await request("api/device/pending")).pending
    }

    public func approved() async throws -> [ApprovedDevice] {
        struct R: Decodable { let devices: [ApprovedDevice] }
        return try decode(R.self, try await request("api/device/approved")).devices
    }

    public func approve(socketId: String) async throws { _ = try await request("api/device/approve", method: "POST", body: ["socketId": socketId]) }
    public func reject(socketId: String) async throws { _ = try await request("api/device/reject", method: "POST", body: ["socketId": socketId]) }
    public func remove(deviceId: String) async throws { _ = try await request("api/device/remove", method: "POST", body: ["deviceId": deviceId]) }

    public func autoApprove() async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        return try decode(R.self, try await request("api/device/auto-approve")).enabled
    }

    public func newOneTimeKey() async throws -> OneTimeKey {
        try decode(OneTimeKey.self, try await request("api/key/one-time", method: "POST", body: [:], timeout: 20))
    }
}
