import Foundation

/// Secure loopback-only HTTP port-forwarding client talking to `host/features/portForward/portForwardSocket.js`.
/// Every request targets `127.0.0.1:<port>` on the remote computer, enforces the host's port allow-list,
/// and blocks off-machine or cross-port redirects.
@MainActor
public final class RemotePort {
    public nonisolated static let minPort = 1024
    public nonisolated static let maxPort = 65535
    public nonisolated static let customScheme = "vibe-port"

    public struct PortStatus: Equatable, Identifiable, Sendable {
        public var id: Int { port }
        public var port: Int
        public var listening: Bool

        public init(port: Int, listening: Bool) {
            self.port = port
            self.listening = listening
        }
    }

    /// Auto-discovered local web/dev server running on the host (`getLocalSites` / `portScanner.js`).
    public struct LocalSite: Equatable, Identifiable, Sendable {
        public var id: Int { port }
        public var port: Int
        public var protocolName: String
        public var url: String
        public var name: String
        public var status: Int?

        public init(port: Int, protocolName: String = "http", url: String? = nil, name: String, status: Int? = nil) {
            self.port = port
            self.protocolName = protocolName
            self.url = url ?? "\(protocolName)://localhost:\(port)"
            self.name = name
            self.status = status
        }
    }

    public struct PortListResult: Equatable, Sendable {
        public var allowed: [Int]
        public var statuses: [PortStatus]
        public var hostPort: Int?

        public init(allowed: [Int], statuses: [PortStatus], hostPort: Int? = nil) {
            self.allowed = allowed
            self.statuses = statuses
            self.hostPort = hostPort
        }
    }

    public struct HTTPResponse: Equatable, Sendable {
        public var status: Int
        public var statusText: String
        public var headers: [String: String]
        public var contentType: String
        public var body: Data
        public var redirectPath: String?

        public init(status: Int, statusText: String = "", headers: [String: String] = [:],
                    contentType: String = "application/octet-stream", body: Data = Data(),
                    redirectPath: String? = nil) {
            self.status = status
            self.statusText = statusText
            self.headers = headers
            self.contentType = contentType
            self.body = body
            self.redirectPath = redirectPath
        }
    }

    public enum PortError: Error, Equatable, LocalizedError {
        case notConnected
        case invalidPort
        case blockedRedirect(String)
        case hostRefused(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: "Not connected to the computer."
            case .invalidPort: "Port must be between 1024 and 65535."
            case .blockedRedirect(let msg): msg
            case .hostRefused(let msg): msg
            }
        }
    }

    private let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    private func requireConnection() throws -> HostConnection {
        guard let conn = connection() else { throw PortError.notConnected }
        return conn
    }

    // MARK: pure URL & validation helpers

    public nonisolated static func isValidPort(_ port: Int) -> Bool {
        port >= minPort && port <= maxPort
    }

    /// Normalizes a user-entered path into a safe single-leading-slash relative path.
    public static func normalizePath(_ raw: String?) -> String {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "/"
        }
        trimmed = trimmed.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
        while trimmed.hasPrefix("//") { trimmed.removeFirst() }
        if !trimmed.hasPrefix("/") { trimmed = "/" + trimmed }
        if trimmed.hasPrefix("/\\") { trimmed = "/" + trimmed.dropFirst(2) }
        return trimmed.isEmpty ? "/" : trimmed
    }

    /// Builds a custom-scheme URL (`vibe-port://port-3000/path?q=1`) for `WKWebView` + `WKURLSchemeHandler`.
    public static func customURL(port: Int, path: String?) -> URL? {
        guard isValidPort(port) else { return nil }
        let safePath = normalizePath(path)
        return URL(string: "\(customScheme)://port-\(port)\(safePath)")
    }

    /// Parses a custom-scheme URL (`vibe-port://port-3000/foo?a=1`) back into `(port, path)`.
    /// Returns `nil` for any external scheme or malformed host so `WKWebView` never leaks requests off-machine.
    public static func parseCustomURL(_ url: URL) -> (port: Int, path: String)? {
        guard url.scheme?.lowercased() == customScheme,
              let host = url.host?.lowercased(),
              host.hasPrefix("port-"),
              let port = Int(host.dropFirst("port-".count)),
              isValidPort(port) else { return nil }
        var full = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty { full += "?\(query)" }
        return (port, normalizePath(full))
    }

    // MARK: wire RPCs

    public func list() async throws -> PortListResult {
        let conn = try requireConnection()
        let reply = try await conn.request("port:list", [:])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw PortError.hostRefused((reply as? [String: Any])?["error"] as? String ?? "port:list failed")
        }
        let allowed = (dict["ports"] as? [Any])?.compactMap(RemoteFiles.int) ?? []
        let rawStatuses = (dict["statuses"] as? [[String: Any]]) ?? []
        let statuses: [PortStatus] = rawStatuses.compactMap { row in
            guard let p = RemoteFiles.int(row["port"]) else { return nil }
            return PortStatus(port: p, listening: row["listening"] as? Bool ?? false)
        }
        let hostPort = RemoteFiles.int(dict["hostPort"])
        return PortListResult(allowed: allowed, statuses: statuses, hostPort: hostPort)
    }

    /// Queries the host's port scanner (`getLocalSites`) to discover live local dev servers (Vite, Next.js, Flask, etc.).
    public func discoverLocalSites(timeout: TimeInterval = 8) async throws -> [LocalSite] {
        let conn = try requireConnection()
        let reply = try await conn.request("getLocalSites", nil, timeout: timeout)
        return try Self.parseLocalSites(reply)
    }

    public nonisolated static func parseLocalSites(_ reply: Any) throws -> [LocalSite] {
        guard let dict = reply as? [String: Any] else {
            throw PortError.hostRefused("Malformed getLocalSites reply")
        }
        if let err = dict["error"] as? String, !err.isEmpty {
            throw PortError.hostRefused(err)
        }
        let rows = dict["sites"] as? [[String: Any]] ?? []
        var seen = Set<Int>()
        var sites: [LocalSite] = []
        for row in rows {
            guard let port = RemoteFiles.int(row["port"]), isValidPort(port), seen.insert(port).inserted else { continue }
            let proto = (row["protocol"] as? String)?.lowercased() ?? "http"
            let rawName = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty == false) ? rawName! : "localhost:\(port)"
            let url = (row["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let status = RemoteFiles.int(row["status"])
            sites.append(LocalSite(port: port, protocolName: proto, url: url, name: name, status: status))
        }
        return sites.sorted { $0.port < $1.port }
    }

    @discardableResult
    public func allow(port: Int) async throws -> [Int] {
        guard Self.isValidPort(port) else { throw PortError.invalidPort }
        let conn = try requireConnection()
        let reply = try await conn.request("port:allow", ["port": port])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw PortError.hostRefused((reply as? [String: Any])?["error"] as? String ?? "port:allow failed")
        }
        return (dict["ports"] as? [Any])?.compactMap(RemoteFiles.int) ?? []
    }

    @discardableResult
    public func disallow(port: Int) async throws -> [Int] {
        guard Self.isValidPort(port) else { throw PortError.invalidPort }
        let conn = try requireConnection()
        let reply = try await conn.request("port:disallow", ["port": port])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw PortError.hostRefused((reply as? [String: Any])?["error"] as? String ?? "port:disallow failed")
        }
        return (dict["ports"] as? [Any])?.compactMap(RemoteFiles.int) ?? []
    }

    public func fetch(port: Int, path: String, method: String = "GET",
                      headers: [String: String] = [:], body: Data? = nil) async throws -> HTTPResponse {
        guard Self.isValidPort(port) else { throw PortError.invalidPort }
        let conn = try requireConnection()
        var payload: [String: Any] = [
            "port": port,
            "method": method.uppercased(),
            "path": Self.normalizePath(path),
        ]
        if !headers.isEmpty { payload["headers"] = headers }
        if let body, !body.isEmpty { payload["bodyBase64"] = body.base64EncodedString() }

        let reply = try await conn.request("port:fetch", payload, timeout: 15)
        guard let dict = reply as? [String: Any] else {
            throw PortError.hostRefused("Malformed reply from host")
        }
        guard dict["ok"] as? Bool == true else {
            let err = dict["error"] as? String ?? "Request failed"
            if dict["blocked"] as? Bool == true { throw PortError.blockedRedirect(err) }
            throw PortError.hostRefused(err)
        }
        let status = RemoteFiles.int(dict["status"]) ?? 200
        let statusText = dict["statusText"] as? String ?? ""
        let rawHeaders = dict["headers"] as? [String: Any] ?? [:]
        var cleanHeaders: [String: String] = [:]
        for (k, v) in rawHeaders {
            if let s = v as? String { cleanHeaders[k] = s }
        }
        let contentType = (dict["contentType"] as? String) ?? cleanHeaders["content-type"] ?? "application/octet-stream"
        let b64 = dict["bodyBase64"] as? String ?? ""
        let data = Data(base64Encoded: b64) ?? Data()
        let redirectPath = dict["redirectPath"] as? String
        return HTTPResponse(status: status, statusText: statusText, headers: cleanHeaders,
                            contentType: contentType, body: data, redirectPath: redirectPath)
    }
}
