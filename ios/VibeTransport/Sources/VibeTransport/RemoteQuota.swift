import Foundation

/// Live AI subscription quota client talking to `host/features/quotaTracker/quotaTrackerSocket.js` (`quota:get`).
/// Aggregates Claude Code, Codex, Kimi Code, and Grok CLI rolling usage windows (session / weekly / monthly).
@MainActor
public final class RemoteQuota {
    public struct Window: Equatable, Sendable {
        /// Percentage used in the current rolling window (`0...100`).
        public var usedPercent: Double
        /// Rolling window length in minutes (e.g. `300` for 5h, `10080` for 7d, `43200` for 30d).
        public var windowMinutes: Int
        /// Reset epoch timestamp in milliseconds, or `nil` when unknown.
        public var resetsAt: Double?

        public init(usedPercent: Double, windowMinutes: Int, resetsAt: Double? = nil) {
            self.usedPercent = min(100, max(0, usedPercent))
            self.windowMinutes = max(1, windowMinutes)
            self.resetsAt = resetsAt
        }

        public var remainingPercent: Double {
            max(0, 100 - usedPercent)
        }

        /// Human-friendly countdown until reset (e.g. `"2h 15m"`, `"3d 4h"`, `"< 1m"`), or `nil` if unknown/past.
        public nonisolated func resetCountdown(now: Date = Date()) -> String? {
            guard let resetsAt, resetsAt.isFinite, resetsAt > 0 else { return nil }
            let resetDate = Date(timeIntervalSince1970: resetsAt > 1e11 ? resetsAt / 1000 : resetsAt)
            let seconds = Int(resetDate.timeIntervalSince(now))
            guard seconds > 0 else { return nil }
            if seconds < 60 { return "< 1m" }
            let minutes = seconds / 60
            let hours = minutes / 60
            let days = hours / 24
            if days > 0 {
                let remHours = hours % 24
                return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
            }
            if hours > 0 {
                let remMins = minutes % 60
                return remMins > 0 ? "\(hours)h \(remMins)m" : "\(hours)h"
            }
            return "\(minutes)m"
        }
    }

    public struct ProviderQuota: Equatable, Identifiable, Sendable {
        public enum Status: String, Equatable, Sendable {
            case ok
            case unavailable
            case error
        }

        public var id: String { provider }
        public var provider: String
        public var status: Status
        public var error: String?
        public var session: Window?
        public var weekly: Window?
        public var monthly: Window?
        public var updatedAt: Double?

        public init(
            provider: String,
            status: Status,
            error: String? = nil,
            session: Window? = nil,
            weekly: Window? = nil,
            monthly: Window? = nil,
            updatedAt: Double? = nil
        ) {
            self.provider = provider
            self.status = status
            self.error = error
            self.session = session
            self.weekly = weekly
            self.monthly = monthly
            self.updatedAt = updatedAt
        }

        public var hasAnyWindow: Bool {
            session != nil || weekly != nil || monthly != nil
        }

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

    public struct Snapshot: Equatable, Sendable {
        public var providers: [ProviderQuota]
        public var cachedAt: Double?

        public init(providers: [ProviderQuota], cachedAt: Double? = nil) {
            self.providers = providers
            self.cachedAt = cachedAt
        }
    }

    public enum QuotaError: Error, Equatable, LocalizedError {
        case notConnected
        case hostRefused(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: "Not connected to the computer."
            case .hostRefused(let msg): msg
            }
        }
    }

    private nonisolated static let preferredOrder = ["claude", "codex", "kimi", "grok"]
    private let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    /// Requests the host's cached or fresh aggregate quota snapshot (`quota:get`).
    public func fetch(timeout: TimeInterval = 20) async throws -> Snapshot {
        guard let conn = connection() else { throw QuotaError.notConnected }
        let reply = try await conn.request("quota:get", [:], timeout: timeout)
        return try Self.parse(reply)
    }

    public nonisolated static func parse(_ reply: Any) throws -> Snapshot {
        guard let dict = reply as? [String: Any] else {
            throw QuotaError.hostRefused("Malformed quota:get reply")
        }
        guard dict["success"] as? Bool == true else {
            let err = dict["error"] as? String ?? "quota:get failed"
            throw QuotaError.hostRefused(err)
        }
        let rawProviders = dict["providers"] as? [String: Any] ?? [:]
        var list: [ProviderQuota] = []
        list.reserveCapacity(rawProviders.count)
        for (key, value) in rawProviders {
            guard let row = value as? [String: Any] else { continue }
            let name = (row["provider"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
            let rawStatus = (row["status"] as? String)?.lowercased() ?? "unavailable"
            let status = ProviderQuota.Status(rawValue: rawStatus) ?? .unavailable
            let error = (row["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let updatedAt = parseDouble(row["updatedAt"])
            list.append(ProviderQuota(
                provider: name,
                status: status,
                error: error,
                session: parseWindow(row["session"]),
                weekly: parseWindow(row["weekly"]),
                monthly: parseWindow(row["monthly"]),
                updatedAt: updatedAt
            ))
        }
        list.sort { lhs, rhs in
            let li = preferredOrder.firstIndex(of: lhs.provider.lowercased()) ?? Int.max
            let ri = preferredOrder.firstIndex(of: rhs.provider.lowercased()) ?? Int.max
            if li != ri { return li < ri }
            return lhs.provider.localizedCaseInsensitiveCompare(rhs.provider) == .orderedAscending
        }
        return Snapshot(providers: list, cachedAt: parseDouble(dict["cachedAt"]))
    }

    private nonisolated static func parseWindow(_ raw: Any?) -> Window? {
        guard let dict = raw as? [String: Any],
              let used = parseDouble(dict["usedPercent"]), used.isFinite else { return nil }
        let mins = RemoteFiles.int(dict["windowMinutes"]) ?? 300
        let resetsAt = parseDouble(dict["resetsAt"])
        return Window(usedPercent: used, windowMinutes: mins, resetsAt: resetsAt)
    }

    private nonisolated static func parseDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double, d.isFinite { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }
}
