import Foundation

/// Streams and controls a host-side Chrome browser tab (`host/features/browser/browserSocket.js`).
/// Reuses the same `TileBatch` binary tile protocol (`browser:tiles-bin`) as Remote Desktop.
@MainActor
public final class RemoteBrowser {
    public struct Tab: Equatable, Identifiable, Sendable {
        public var id: String
        public var url: String
        public var title: String
        public var active: Bool
    }

    public struct Dimensions: Equatable, Sendable {
        public var width: Int
        public var height: Int
    }

    public var onDimensions: ((Dimensions) -> Void)?
    public var onBatch: ((TileBatch) -> Void)?

    private let connection: @MainActor () -> HostConnection?
    private var subscriptions: [HostConnection.Subscription] = []
    private var activeTargetId: String?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    private func requireConnection() throws -> HostConnection {
        guard let conn = connection() else { throw HostError.notAdmitted }
        return conn
    }

    // MARK: tab actions

    public func listTabs(profile: String = "default") async throws -> [Tab] {
        let conn = try requireConnection()
        let reply = try await conn.request("browser:invoke", ["action": "tabs", "payload": ["profile": profile]])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw HostError.badReply((reply as? [String: Any])?["error"] as? String ?? "browser:tabs failed")
        }
        let rows = (dict["tabs"] as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return Tab(
                id: id,
                url: row["url"] as? String ?? "",
                title: row["title"] as? String ?? "",
                active: row["active"] as? Bool ?? false
            )
        }
    }

    public func openTab(url: String, profile: String = "default") async throws -> Tab {
        let conn = try requireConnection()
        let normalized = Self.normalizeURL(url)
        let reply = try await conn.request("browser:invoke", [
            "action": "open",
            "payload": ["profile": profile, "url": normalized]
        ])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw HostError.badReply((reply as? [String: Any])?["error"] as? String ?? "browser:open failed")
        }
        let id = (dict["id"] as? String) ?? (dict["targetId"] as? String) ?? ""
        guard !id.isEmpty else { throw HostError.badReply("browser:open returned no tab id") }
        return Tab(id: id, url: dict["url"] as? String ?? normalized, title: dict["title"] as? String ?? normalized, active: true)
    }

    public func navigate(targetId: String, url: String, profile: String = "default") async throws {
        let conn = try requireConnection()
        let normalized = Self.normalizeURL(url)
        let reply = try await conn.request("browser:invoke", [
            "action": "navigate",
            "payload": ["profile": profile, "targetId": targetId, "url": normalized]
        ])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw HostError.badReply((reply as? [String: Any])?["error"] as? String ?? "browser:navigate failed")
        }
    }

    public func back(targetId: String, profile: String = "default") async throws {
        let conn = try requireConnection()
        _ = try await conn.request("browser:invoke", ["action": "back", "payload": ["profile": profile, "targetId": targetId]])
    }

    public func forward(targetId: String, profile: String = "default") async throws {
        let conn = try requireConnection()
        _ = try await conn.request("browser:invoke", ["action": "forward", "payload": ["profile": profile, "targetId": targetId]])
    }

    public func reload(targetId: String, profile: String = "default") async throws {
        let conn = try requireConnection()
        _ = try await conn.request("browser:invoke", ["action": "reload", "payload": ["profile": profile, "targetId": targetId]])
    }

    // MARK: streaming

    public func startStream(targetId: String, width: Int, height: Int, scale: Double = 1, mobile: Bool = true, profile: String = "default") async throws -> String {
        let conn = try requireConnection()
        stopStream()
        subscriptions = [
            conn.on("browser:screen-dimensions") { [weak self] items in
                guard let dict = items.first as? [String: Any],
                      let w = (dict["width"] as? Int) ?? (dict["width"] as? Double).map(Int.init),
                      let h = (dict["height"] as? Int) ?? (dict["height"] as? Double).map(Int.init),
                      w > 0, h > 0 else { return }
                self?.onDimensions?(Dimensions(width: w, height: h))
            },
            conn.on("browser:tiles-bin") { [weak self] items in
                guard let data = items.first as? Data, let batch = try? TileBatch.parse(data) else { return }
                self?.onBatch?(batch)
            }
        ]
        let reply = try await conn.request("browser:stream.start", [
            "targetId": targetId,
            "width": max(320, width),
            "height": max(320, height),
            "quality": 70,
            "scale": scale,
            "mobile": mobile,
            "profile": profile
        ])
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            stopStream()
            throw HostError.badReply((reply as? [String: Any])?["error"] as? String ?? "browser:stream.start failed")
        }
        let liveId = (dict["targetId"] as? String) ?? targetId
        activeTargetId = liveId
        return liveId
    }

    public func ack(timestamp: Double) {
        guard let conn = connection(), let tid = activeTargetId else { return }
        try? conn.send("browser:stream.ack", ["targetId": tid, "ts": timestamp])
    }

    public func stopStream() {
        for sub in subscriptions { sub.cancel() }
        subscriptions.removeAll()
        if let tid = activeTargetId, let conn = connection() {
            try? conn.send("browser:stream.stop", ["targetId": tid])
        }
        activeTargetId = nil
    }

    // MARK: input

    public func tap(targetId: String, x: Double, y: Double, profile: String = "default") {
        guard let conn = connection() else { return }
        let events: [[String: Any]] = [
            ["t": "pointer", "type": "press", "button": "left", "x": x, "y": y, "clickCount": 1],
            ["t": "pointer", "type": "release", "button": "left", "x": x, "y": y, "clickCount": 1]
        ]
        try? conn.send("browser:input", ["targetId": targetId, "profile": profile, "events": events])
    }

    public func scroll(targetId: String, x: Double, y: Double, deltaX: Double, deltaY: Double, profile: String = "default") {
        guard let conn = connection() else { return }
        let events: [[String: Any]] = [
            ["t": "wheel", "x": x, "y": y, "deltaX": deltaX, "deltaY": deltaY]
        ]
        try? conn.send("browser:input", ["targetId": targetId, "profile": profile, "events": events])
    }

    public func typeText(targetId: String, text: String, profile: String = "default") {
        guard let conn = connection(), !text.isEmpty else { return }
        let events: [[String: Any]] = [["t": "text", "text": text]]
        try? conn.send("browser:input", ["targetId": targetId, "profile": profile, "events": events])
    }

    public static func normalizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "https://www.google.com" }
        if trimmed.contains("://") || trimmed.hasPrefix("about:") { return trimmed }
        if trimmed.contains(".") || trimmed.hasPrefix("localhost") { return "https://" + trimmed }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        return "https://www.google.com/search?q=\(encoded)"
    }
}
