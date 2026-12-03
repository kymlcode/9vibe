import Foundation

/// Remote AI cost & token usage client speaking `usage:get` (`host/features/quotaTracker/usageScanner.js`),
/// powering identical Cost & Tokens statistics on iOS and remote Mac Workbench views.
@MainActor
public final class RemoteUsage {
    public struct TokenTotals: Equatable, Sendable {
        public let uncachedInputTokens: Int64
        public let cachedInputTokens: Int64
        public let cacheCreationTokens: Int64
        public let outputTokens: Int64
        public let reasoningTokens: Int64

        public var totalTokens: Int64 {
            uncachedInputTokens + cachedInputTokens + cacheCreationTokens + outputTokens
        }

        public init(
            uncachedInputTokens: Int64 = 0,
            cachedInputTokens: Int64 = 0,
            cacheCreationTokens: Int64 = 0,
            outputTokens: Int64 = 0,
            reasoningTokens: Int64 = 0
        ) {
            self.uncachedInputTokens = uncachedInputTokens
            self.cachedInputTokens = cachedInputTokens
            self.cacheCreationTokens = cacheCreationTokens
            self.outputTokens = outputTokens
            self.reasoningTokens = reasoningTokens
        }
    }

    public struct CategoryCost: Equatable, Sendable {
        public let input: Double
        public let cacheRead: Double
        public let cacheWrite: Double
        public let output: Double
        public let unsplit: Double
    }

    public struct ProviderTotals: Equatable, Identifiable, Sendable {
        public var id: String { provider }
        public let provider: String
        public let tokens: TokenTotals
        public let totalTokens: Int64
        public let costUsd: Double
        public let sessions: Int
        public let tokenShare: Double
        public let costShare: Double

        public var displayName: String {
            switch provider.lowercased() {
            case "claude": "Claude Code"
            case "codex": "Codex"
            case "antigravity": "Antigravity"
            case "opencode": "OpenCode"
            case "cursor": "Cursor"
            case "grok": "Grok"
            case "gemini": "Gemini CLI"
            case "kimi": "Kimi Code"
            default: provider.capitalized
            }
        }
    }

    public struct PeriodValue: Equatable, Sendable {
        public let totalTokens: Int64
        public let costUsd: Double
    }

    public struct PeriodTotals: Equatable, Identifiable, Sendable {
        public var id: String { key }
        public let key: String
        public let date: Date
        public let totalTokens: Int64
        public let costUsd: Double
        public let byProvider: [String: PeriodValue]
    }

    public struct ModelTotals: Equatable, Identifiable, Sendable {
        public var id: String { "\(provider):\(model)" }
        public let provider: String
        public let model: String
        public let tokens: TokenTotals
        public let totalTokens: Int64
        public let unpricedTokens: Int64
        public let costUsd: Double
        public let cacheSavingsUsd: Double
        public let sessions: Int
        public let tokenShare: Double
        public let costShare: Double
        public let isCostUnknown: Bool
    }

    public struct Summary: Equatable, Sendable {
        public let windowDays: Int
        public let generatedAt: Date
        public let isHourly: Bool
        public let tokens: TokenTotals
        public let totalTokens: Int64
        public let costUsd: Double
        public let cacheSavingsUsd: Double
        public let unpricedShare: Double
        public let sessions: Int
        public let categoryCost: CategoryCost
        public let providers: [ProviderTotals]
        public let periods: [PeriodTotals]
        public let models: [ModelTotals]
        public let scannedFiles: Int
    }

    public enum UsageError: Error, LocalizedError, Equatable {
        case notConnected
        case hostRefused(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: "Not connected to the computer."
            case .hostRefused(let msg): msg
            }
        }
    }

    private let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    public func fetch(windowDays: Int = 7, force: Bool = false, timeout: TimeInterval = 25) async throws -> Summary {
        guard let conn = connection() else { throw UsageError.notConnected }
        let reply = try await conn.request("usage:get", ["windowDays": windowDays, "force": force], timeout: timeout)
        return try Self.parse(reply)
    }

    public nonisolated static func parse(_ reply: Any) throws -> Summary {
        guard let dict = reply as? [String: Any] else {
            throw UsageError.hostRefused("Malformed usage:get reply")
        }
        guard dict["success"] as? Bool == true else {
            let err = dict["error"] as? String ?? "usage:get failed"
            throw UsageError.hostRefused(err)
        }
        let windowDays = RemoteFiles.int(dict["windowDays"]) ?? 7
        let genMs = numDouble(dict["generatedAt"]) ?? (Date().timeIntervalSince1970 * 1000)
        let isHourly = dict["isHourly"] as? Bool == true
        let tokens = parseTokens(dict["tokens"])
        let cat = parseCategoryCost(dict["categoryCost"])

        let providers: [ProviderTotals] = ((dict["providers"] as? [[String: Any]]) ?? []).compactMap { row in
            guard let p = row["provider"] as? String, !p.isEmpty else { return nil }
            return ProviderTotals(
                provider: p,
                tokens: parseTokens(row["tokens"]),
                totalTokens: numInt64(row["totalTokens"]),
                costUsd: numDouble(row["costUsd"]) ?? 0,
                sessions: RemoteFiles.int(row["sessions"]) ?? 0,
                tokenShare: numDouble(row["tokenShare"]) ?? 0,
                costShare: numDouble(row["costShare"]) ?? 0
            )
        }

        let periods: [PeriodTotals] = ((dict["periods"] as? [[String: Any]]) ?? []).compactMap { row in
            guard let key = row["key"] as? String, !key.isEmpty else { return nil }
            let ms = numDouble(row["dateMs"]) ?? genMs
            var byProv: [String: PeriodValue] = [:]
            if let map = row["byProvider"] as? [String: Any] {
                for (k, v) in map {
                    if let d = v as? [String: Any] {
                        byProv[k] = PeriodValue(
                            totalTokens: numInt64(d["totalTokens"]),
                            costUsd: numDouble(d["costUsd"]) ?? 0
                        )
                    }
                }
            }
            return PeriodTotals(
                key: key,
                date: Date(timeIntervalSince1970: ms / 1000.0),
                totalTokens: numInt64(row["totalTokens"]),
                costUsd: numDouble(row["costUsd"]) ?? 0,
                byProvider: byProv
            )
        }

        let models: [ModelTotals] = ((dict["models"] as? [[String: Any]]) ?? []).compactMap { row in
            guard let p = row["provider"] as? String, let m = row["model"] as? String, !m.isEmpty else { return nil }
            return ModelTotals(
                provider: p,
                model: m,
                tokens: parseTokens(row["tokens"]),
                totalTokens: numInt64(row["totalTokens"]),
                unpricedTokens: numInt64(row["unpricedTokens"]),
                costUsd: numDouble(row["costUsd"]) ?? 0,
                cacheSavingsUsd: numDouble(row["cacheSavingsUsd"]) ?? 0,
                sessions: RemoteFiles.int(row["sessions"]) ?? 0,
                tokenShare: numDouble(row["tokenShare"]) ?? 0,
                costShare: numDouble(row["costShare"]) ?? 0,
                isCostUnknown: row["isCostUnknown"] as? Bool == true
            )
        }

        return Summary(
            windowDays: windowDays,
            generatedAt: Date(timeIntervalSince1970: genMs / 1000.0),
            isHourly: isHourly,
            tokens: tokens,
            totalTokens: numInt64(dict["totalTokens"]),
            costUsd: numDouble(dict["costUsd"]) ?? 0,
            cacheSavingsUsd: numDouble(dict["cacheSavingsUsd"]) ?? 0,
            unpricedShare: numDouble(dict["unpricedShare"]) ?? 0,
            sessions: RemoteFiles.int(dict["sessions"]) ?? 0,
            categoryCost: cat,
            providers: providers,
            periods: periods,
            models: models,
            scannedFiles: RemoteFiles.int(dict["scannedFiles"]) ?? 0
        )
    }

    private nonisolated static func parseTokens(_ raw: Any?) -> TokenTotals {
        guard let d = raw as? [String: Any] else { return TokenTotals() }
        return TokenTotals(
            uncachedInputTokens: numInt64(d["uncachedInputTokens"]),
            cachedInputTokens: numInt64(d["cachedInputTokens"]),
            cacheCreationTokens: numInt64(d["cacheCreationTokens"]),
            outputTokens: numInt64(d["outputTokens"]),
            reasoningTokens: numInt64(d["reasoningTokens"])
        )
    }

    private nonisolated static func parseCategoryCost(_ raw: Any?) -> CategoryCost {
        guard let d = raw as? [String: Any] else {
            return CategoryCost(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, unsplit: 0)
        }
        return CategoryCost(
            input: numDouble(d["input"]) ?? 0,
            cacheRead: numDouble(d["cacheRead"]) ?? 0,
            cacheWrite: numDouble(d["cacheWrite"]) ?? 0,
            output: numDouble(d["output"]) ?? 0,
            unsplit: numDouble(d["unsplit"]) ?? 0
        )
    }

    private nonisolated static func numInt64(_ raw: Any?) -> Int64 {
        if let n = raw as? Int64 { return n }
        if let i = raw as? Int { return Int64(i) }
        if let n = raw as? NSNumber { return n.int64Value }
        return 0
    }

    private nonisolated static func numDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double, d.isFinite { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }

    public nonisolated static func formatTokens(_ count: Int64) -> String {
        let d = Double(count)
        if d >= 1_000_000_000 { return String(format: "%.2fB", d / 1_000_000_000) }
        if d >= 1_000_000 { return String(format: "%.1fM", d / 1_000_000) }
        if d >= 10_000 { return String(format: "%.0fK", d / 1_000) }
        if d >= 1_000 { return String(format: "%.1fK", d / 1_000) }
        return "\(count)"
    }

    public nonisolated static func formatUsd(_ usd: Double) -> String {
        if usd == 0 { return "$0.00" }
        if usd < 0.01 { return String(format: "$%.4f", usd) }
        if usd >= 1000 {
            let f = NumberFormatter()
            f.numberStyle = .currency
            f.currencyCode = "USD"
            f.currencySymbol = "$"
            f.maximumFractionDigits = 0
            return f.string(from: NSNumber(value: usd)) ?? String(format: "$%.0f", usd)
        }
        return String(format: "$%.2f", usd)
    }

    public nonisolated static func formatPercent(_ ratio: Double) -> String {
        let pct = ratio * 100
        if pct > 0 && pct < 1 { return "<1%" }
        return String(format: "%.0f%%", pct.rounded())
    }
}
