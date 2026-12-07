import Foundation
import SQLite3
import VibeTransport

/// Full 1:1 Swift port of T3 Code's `UsageService` + transcript readers (Claude Code, Codex,
/// Antigravity SQLite protobufs, OpenCode SQLite/JSON, Grok, Gemini) + LiteLLM pricing + aggregation.
/// Scans local CLI transcripts directly on this Mac with incremental `(size, mtime)` file caching
/// so every installed AI agent's model usage, cost, token mix, and hourly/daily time-series load fast.
public final class UsageEngine: @unchecked Sendable {
    public static let shared = UsageEngine()

    // MARK: - Public Types

    public enum ProviderKind: String, CaseIterable, Identifiable, Hashable, Sendable {
        case codex
        case claude
        case antigravity
        case opencode
        case cursor
        case grok
        case gemini
        case kimi

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .codex: "Codex"
            case .claude: "Claude Code"
            case .antigravity: "Antigravity"
            case .opencode: "OpenCode"
            case .cursor: "Cursor"
            case .grok: "Grok"
            case .gemini: "Gemini CLI"
            case .kimi: "Kimi Code"
            }
        }

        public var agentKind: AgentKind {
            switch self {
            case .codex: .codex
            case .claude: .claude
            case .antigravity: .antigravity
            case .opencode: .opencode
            case .cursor: .cursor
            case .grok: .grok
            case .gemini: .gemini
            case .kimi: .kimi
            }
        }
    }

    public enum WindowPreset: Int, CaseIterable, Identifiable, Sendable {
        case day1 = 1
        case days7 = 7
        case days30 = 30
        case all = 3650

        public var id: Int { rawValue }

        public var isHourly: Bool { self == .day1 }

        public var shortLabel: String {
            switch self {
            case .day1: "24h"
            case .days7: "7d"
            case .days30: "30d"
            case .all: AppText.string("All")
            }
        }
    }

    public enum Speed: String, Hashable, Sendable {
        case standard
        case fast
        case ultrafast
    }

    public struct TokenTotals: Equatable, Sendable {
        public var uncachedInputTokens: Int64
        public var cachedInputTokens: Int64
        public var cacheCreationTokens: Int64
        public var outputTokens: Int64
        public var reasoningTokens: Int64

        public static let zero = TokenTotals(uncachedInputTokens: 0, cachedInputTokens: 0, cacheCreationTokens: 0, outputTokens: 0, reasoningTokens: 0)

        public init(
            uncachedInputTokens: Int64 = 0,
            cachedInputTokens: Int64 = 0,
            cacheCreationTokens: Int64 = 0,
            outputTokens: Int64 = 0,
            reasoningTokens: Int64 = 0
        ) {
            self.uncachedInputTokens = max(0, uncachedInputTokens)
            self.cachedInputTokens = max(0, cachedInputTokens)
            self.cacheCreationTokens = max(0, cacheCreationTokens)
            self.outputTokens = max(0, outputTokens)
            self.reasoningTokens = max(0, min(outputTokens, reasoningTokens))
        }

        public var totalTokens: Int64 {
            uncachedInputTokens + cachedInputTokens + cacheCreationTokens + outputTokens
        }

        public var promptTokens: Int64 {
            uncachedInputTokens + cachedInputTokens + cacheCreationTokens
        }

        public mutating func add(_ other: TokenTotals) {
            uncachedInputTokens += other.uncachedInputTokens
            cachedInputTokens += other.cachedInputTokens
            cacheCreationTokens += other.cacheCreationTokens
            outputTokens += other.outputTokens
            reasoningTokens += other.reasoningTokens
        }

        public func mergedMax(_ other: TokenTotals) -> TokenTotals {
            TokenTotals(
                uncachedInputTokens: max(uncachedInputTokens, other.uncachedInputTokens),
                cachedInputTokens: max(cachedInputTokens, other.cachedInputTokens),
                cacheCreationTokens: max(cacheCreationTokens, other.cacheCreationTokens),
                outputTokens: max(outputTokens, other.outputTokens),
                reasoningTokens: max(reasoningTokens, other.reasoningTokens)
            )
        }
    }

    public struct CategoryCost: Equatable, Sendable {
        public var input: Double = 0
        public var cacheRead: Double = 0
        public var cacheWrite: Double = 0
        public var output: Double = 0
        public var unsplit: Double = 0

        public mutating func add(_ other: CategoryCost) {
            input += other.input
            cacheRead += other.cacheRead
            cacheWrite += other.cacheWrite
            output += other.output
            unsplit += other.unsplit
        }
    }

    public struct SpeedCost: Equatable, Sendable {
        public var standard: Double = 0
        public var fast: Double = 0
        public var ultrafast: Double = 0
        public var premium: Double = 0
    }

    public struct UsageRecord: Equatable, Sendable {
        public let provider: ProviderKind
        public let timestampMs: Int64
        public let model: String
        public let rateModel: String?
        public let sessionId: String
        public let totals: TokenTotals
        public let cacheCreation1hTokens: Int64
        public let reportedCostUsd: Double?
        public let speed: Speed
        public let dedupeKey: String?

        public init(
            provider: ProviderKind,
            timestampMs: Int64,
            model: String,
            rateModel: String? = nil,
            sessionId: String,
            totals: TokenTotals,
            cacheCreation1hTokens: Int64 = 0,
            reportedCostUsd: Double? = nil,
            speed: Speed = .standard,
            dedupeKey: String? = nil
        ) {
            self.provider = provider
            self.timestampMs = timestampMs
            self.model = model
            self.rateModel = rateModel
            self.sessionId = sessionId
            self.totals = totals
            self.cacheCreation1hTokens = cacheCreation1hTokens
            self.reportedCostUsd = reportedCostUsd
            self.speed = speed
            self.dedupeKey = dedupeKey
        }
    }

    public struct ProviderTotals: Identifiable, Equatable, Sendable {
        public var id: ProviderKind { provider }
        public let provider: ProviderKind
        public let tokens: TokenTotals
        public let totalTokens: Int64
        public let costUsd: Double
        public let sessions: Int
        public let tokenShare: Double
        public let costShare: Double
    }

    public struct PeriodValue: Equatable, Sendable {
        public var totalTokens: Int64
        public var costUsd: Double

        public init(totalTokens: Int64 = 0, costUsd: Double = 0) {
            self.totalTokens = totalTokens
            self.costUsd = costUsd
        }
    }

    public struct PeriodTotals: Identifiable, Equatable, Sendable {
        public var id: String { key }
        public let key: String           // YYYY-MM-DD or YYYY-MM-DDTHH
        public let date: Date
        public let totalTokens: Int64
        public let costUsd: Double
        public let byProvider: [ProviderKind: PeriodValue]

        public init(key: String, date: Date, totalTokens: Int64, costUsd: Double, byProvider: [ProviderKind: PeriodValue]) {
            self.key = key
            self.date = date
            self.totalTokens = totalTokens
            self.costUsd = costUsd
            self.byProvider = byProvider
        }
    }

    public struct ModelTotals: Identifiable, Equatable, Sendable {
        public var id: String { "\(provider.rawValue):\(model)" }
        public let provider: ProviderKind
        public let model: String
        public let tokens: TokenTotals
        public let totalTokens: Int64
        public let unpricedTokens: Int64
        public let costUsd: Double
        public let cacheSavingsUsd: Double
        public let categoryCost: CategoryCost
        public let sessions: Int
        public let tokenShare: Double
        public let costShare: Double
        public let isCostUnknown: Bool
        public let byPeriod: [String: PeriodValue]

        public var cacheHitRate: Double? {
            let input = tokens.promptTokens
            return input == 0 ? nil : Double(tokens.cachedInputTokens) / Double(input)
        }

        public var costPerMillionTokens: Double? {
            let priced = totalTokens - unpricedTokens
            guard priced > 0, !isCostUnknown else { return nil }
            return (costUsd / Double(priced)) * 1_000_000.0
        }
    }

    public struct Summary: Equatable, Sendable {
        public let window: WindowPreset
        public let generatedAt: Date
        public let isHourly: Bool
        public let periodKeys: [String]
        public let periodDates: [String: Date]
        public let tokens: TokenTotals
        public let totalTokens: Int64
        public let costUsd: Double
        public let cacheSavingsUsd: Double
        public let unpricedShare: Double
        public let sessions: Int
        public let categoryCost: CategoryCost
        public let speedCost: SpeedCost
        public let providers: [ProviderTotals]
        public let periods: [PeriodTotals]
        public let models: [ModelTotals]
        public let scannedFiles: Int
        public let pricingModelsCount: Int
    }

    // MARK: - Pricing Engine (LiteLLM compatible + built-in fallback)

    public struct TokenRates: Sendable {
        public let inputPerToken: Double
        public let outputPerToken: Double
        public let cacheReadPerToken: Double
        public let cacheWritePerToken: Double
        public let cacheWrite1hPerToken: Double
    }

    public struct ModelRate: Sendable {
        public let standard: TokenRates
        public let fast: TokenRates?
        public let ultrafast: TokenRates?
        public let contextTiers: [(threshold: Int64, standard: TokenRates, fast: TokenRates?, ultrafast: TokenRates?)]
    }

    private struct CachedFileEntry {
        let size: UInt64
        let mtime: TimeInterval
        let records: [UsageRecord]
    }

    private let lock = NSLock()
    private var fileCache: [String: CachedFileEntry] = [:]
    private var rateTable: [String: ModelRate]? = nil

    public init() {}

    /// Converts a `RemoteUsage.Summary` received from a remote 9Vibe host (`usage:get`)
    /// into a local `UsageEngine.Summary`, applying any active `hiddenProviders` filter.
    public static func summary(
        from remote: RemoteUsage.Summary,
        window: WindowPreset,
        hiddenProviders: Set<ProviderKind> = []
    ) -> Summary {
        func mapTokens(_ t: RemoteUsage.TokenTotals) -> TokenTotals {
            TokenTotals(
                uncachedInputTokens: t.uncachedInputTokens,
                cachedInputTokens: t.cachedInputTokens,
                cacheCreationTokens: t.cacheCreationTokens,
                outputTokens: t.outputTokens,
                reasoningTokens: t.reasoningTokens
            )
        }

        let visibleProviders = remote.providers.compactMap { row -> (ProviderKind, RemoteUsage.ProviderTotals)? in
            guard let kind = ProviderKind(rawValue: row.provider.lowercased()),
                  !hiddenProviders.contains(kind) else { return nil }
            return (kind, row)
        }

        let visibleModels = remote.models.compactMap { row -> (ProviderKind, RemoteUsage.ModelTotals)? in
            guard let kind = ProviderKind(rawValue: row.provider.lowercased()),
                  !hiddenProviders.contains(kind) else { return nil }
            return (kind, row)
        }

        let isFiltered = !hiddenProviders.isEmpty

        var aggTokens = TokenTotals.zero
        var aggCost = 0.0
        var aggSavings = 0.0
        var aggSessions = 0
        var aggUnpriced: Int64 = 0

        if isFiltered {
            for (_, p) in visibleProviders {
                aggTokens.add(mapTokens(p.tokens))
                aggCost += p.costUsd
                aggSessions += p.sessions
            }
            for (_, m) in visibleModels {
                aggSavings += m.cacheSavingsUsd
                aggUnpriced += m.unpricedTokens
            }
        } else {
            aggTokens = mapTokens(remote.tokens)
            aggCost = remote.costUsd
            aggSavings = remote.cacheSavingsUsd
            aggSessions = remote.sessions
        }

        let totalTokens = isFiltered ? aggTokens.totalTokens : remote.totalTokens
        let unpricedShare = isFiltered
            ? (totalTokens > 0 ? Double(aggUnpriced) / Double(totalTokens) : 0)
            : remote.unpricedShare

        let providers: [ProviderTotals] = visibleProviders.map { kind, p in
            ProviderTotals(
                provider: kind,
                tokens: mapTokens(p.tokens),
                totalTokens: p.totalTokens,
                costUsd: p.costUsd,
                sessions: p.sessions,
                tokenShare: isFiltered ? (totalTokens > 0 ? Double(p.totalTokens) / Double(totalTokens) : 0) : p.tokenShare,
                costShare: isFiltered ? (aggCost > 0 ? p.costUsd / aggCost : 0) : p.costShare
            )
        }

        let periods: [PeriodTotals] = remote.periods.map { p in
            var byProv: [ProviderKind: PeriodValue] = [:]
            var pTokens: Int64 = 0
            var pCost = 0.0
            for (k, v) in p.byProvider {
                guard let kind = ProviderKind(rawValue: k.lowercased()), !hiddenProviders.contains(kind) else { continue }
                byProv[kind] = PeriodValue(totalTokens: v.totalTokens, costUsd: v.costUsd)
                pTokens += v.totalTokens
                pCost += v.costUsd
            }
            return PeriodTotals(
                key: p.key,
                date: p.date,
                totalTokens: isFiltered ? pTokens : p.totalTokens,
                costUsd: isFiltered ? pCost : p.costUsd,
                byProvider: byProv
            )
        }

        let models: [ModelTotals] = visibleModels.map { kind, m in
            ModelTotals(
                provider: kind,
                model: m.model,
                tokens: mapTokens(m.tokens),
                totalTokens: m.totalTokens,
                unpricedTokens: m.unpricedTokens,
                costUsd: m.costUsd,
                cacheSavingsUsd: m.cacheSavingsUsd,
                categoryCost: CategoryCost(),
                sessions: m.sessions,
                tokenShare: isFiltered ? (totalTokens > 0 ? Double(m.totalTokens) / Double(totalTokens) : 0) : m.tokenShare,
                costShare: isFiltered ? (aggCost > 0 ? m.costUsd / aggCost : 0) : m.costShare,
                isCostUnknown: m.isCostUnknown,
                byPeriod: [:]
            )
        }

        let categoryCost = CategoryCost(
            input: remote.categoryCost.input,
            cacheRead: remote.categoryCost.cacheRead,
            cacheWrite: remote.categoryCost.cacheWrite,
            output: remote.categoryCost.output,
            unsplit: remote.categoryCost.unsplit
        )

        var periodDates: [String: Date] = [:]
        for p in periods { periodDates[p.key] = p.date }

        return Summary(
            window: window,
            generatedAt: remote.generatedAt,
            isHourly: remote.isHourly,
            periodKeys: periods.map(\.key),
            periodDates: periodDates,
            tokens: aggTokens,
            totalTokens: totalTokens,
            costUsd: aggCost,
            cacheSavingsUsd: aggSavings,
            unpricedShare: unpricedShare,
            sessions: aggSessions,
            categoryCost: categoryCost,
            speedCost: SpeedCost(),
            providers: providers,
            periods: periods,
            models: models,
            scannedFiles: remote.scannedFiles,
            pricingModelsCount: 0
        )
    }

    // MARK: - Main Public Entry Point

    /// Scans all local CLI transcript sources under `homeDirectory` and aggregates usage for `window`.
    public func readSummary(
        window: WindowPreset,
        hiddenProviders: Set<ProviderKind> = [],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date(),
        forceRescan: Bool = false
    ) -> Summary {
        if forceRescan {
            lock.lock()
            fileCache.removeAll()
            rateTable = nil
            lock.unlock()
        }

        let rates = loadRateTable(homeDirectory: homeDirectory)
        let cal = Calendar.current
        let (sinceMs, periodKeys, periodDates) = Self.buildWindowBuckets(window: window, now: now, calendar: cal)
        // Slack of 36h on file mtime so transcripts written across midnight aren't missed
        let mtimeCutoff: TimeInterval = window == .all ? 0 : (Double(sinceMs) / 1000.0 - 36 * 3600)

        var allRecords: [UsageRecord] = []
        var scannedCount = 0

        if !hiddenProviders.contains(.claude) {
            let (recs, n) = scanClaude(home: homeDirectory, mtimeCutoff: mtimeCutoff)
            allRecords.append(contentsOf: recs)
            scannedCount += n
        }
        if !hiddenProviders.contains(.codex) {
            let (recs, n) = scanCodex(home: homeDirectory, mtimeCutoff: mtimeCutoff)
            allRecords.append(contentsOf: recs)
            scannedCount += n
        }
        if !hiddenProviders.contains(.antigravity) {
            let (recs, n) = scanAntigravity(home: homeDirectory, sinceMs: sinceMs)
            allRecords.append(contentsOf: recs)
            scannedCount += n
        }
        if !hiddenProviders.contains(.opencode) {
            let (recs, n) = scanOpenCode(home: homeDirectory, sinceMs: sinceMs, mtimeCutoff: mtimeCutoff)
            allRecords.append(contentsOf: recs)
            scannedCount += n
        }
        if !hiddenProviders.contains(.grok) {
            let (recs, n) = scanGrok(home: homeDirectory, mtimeCutoff: mtimeCutoff)
            allRecords.append(contentsOf: recs)
            scannedCount += n
        }
        if !hiddenProviders.contains(.gemini) {
            let (recs, n) = scanGemini(home: homeDirectory, mtimeCutoff: mtimeCutoff)
            allRecords.append(contentsOf: recs)
            scannedCount += n
        }

        return Self.aggregate(
            records: allRecords,
            window: window,
            sinceMs: sinceMs,
            periodKeys: periodKeys,
            periodDates: periodDates,
            rates: rates,
            scannedFiles: scannedCount,
            now: now,
            calendar: cal
        )
    }

    /// Lightweight helper used by `CLIModelDiscovery` to surface recent Antigravity models from SQLite DBs.
    public static func recentAntigravityModels(homeDirectory: URL, limit: Int = 12) -> [String] {
        let engine = UsageEngine.shared
        let sinceMs = Int64((Date().timeIntervalSince1970 - 30 * 86400) * 1000)
        let (recs, _) = engine.scanAntigravity(home: homeDirectory, sinceMs: sinceMs)
        var latestByModel: [String: Int64] = [:]
        for r in recs where !r.model.isEmpty && !r.model.hasPrefix("antigravity-") {
            latestByModel[r.model] = max(latestByModel[r.model] ?? 0, r.timestampMs)
        }
        return latestByModel.sorted { $0.value > $1.value }.prefix(limit).map(\.key)
    }

    // MARK: - Window Buckets

    private static func buildWindowBuckets(
        window: WindowPreset,
        now: Date,
        calendar: Calendar
    ) -> (sinceMs: Int64, keys: [String], dates: [String: Date]) {
        if window == .day1 {
            // Last 24 full hours up to current hour
            let currentHourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
            var keys: [String] = []
            var dates: [String: Date] = [:]
            let startHour = calendar.date(byAdding: .hour, value: -23, to: currentHourStart) ?? currentHourStart
            for offset in 0..<24 {
                if let d = calendar.date(byAdding: .hour, value: offset, to: startHour) {
                    let k = hourKey(d, calendar: calendar)
                    keys.append(k)
                    dates[k] = d
                }
            }
            return (Int64(startHour.timeIntervalSince1970 * 1000), keys, dates)
        }

        if window == .all {
            // For "All", start at 0; actual day range is computed dynamically from observed records (min 30 days).
            return (0, [], [:])
        }

        let todayStart = calendar.startOfDay(for: now)
        let days = window.rawValue
        let startDay = calendar.date(byAdding: .day, value: -(days - 1), to: todayStart) ?? todayStart
        var keys: [String] = []
        var dates: [String: Date] = [:]
        for offset in 0..<days {
            if let d = calendar.date(byAdding: .day, value: offset, to: startDay) {
                let k = dayKey(d, calendar: calendar)
                keys.append(k)
                dates[k] = d
            }
        }
        return (Int64(startDay.timeIntervalSince1970 * 1000), keys, dates)
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    static func hourKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return String(format: "%04d-%02d-%02dT%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0)
    }

    // MARK: - Aggregation & Pricing

    public static func aggregate(
        records: [UsageRecord],
        window: WindowPreset,
        sinceMs: Int64,
        periodKeys initialKeys: [String],
        periodDates initialDates: [String: Date],
        rates: [String: ModelRate],
        scannedFiles: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Summary {
        let isHourly = window.isHourly
        let nowMs = Int64(now.timeIntervalSince1970 * 1000) + 60_000

        // Filter to window & dedupe across files where dedupeKey is present (keep max per token channel, matching T3 Code).
        var deduped: [UsageRecord] = []
        var byDedupeKey: [String: Int] = [:]
        for rec in records {
            guard rec.timestampMs >= sinceMs && rec.timestampMs <= nowMs else { continue }
            guard rec.totals.totalTokens > 0 else { continue }
            if let dk = rec.dedupeKey, !dk.isEmpty {
                let fullKey = "\(rec.provider.rawValue)\0\(dk)"
                if let idx = byDedupeKey[fullKey] {
                    let prev = deduped[idx]
                    deduped[idx] = UsageRecord(
                        provider: prev.provider,
                        timestampMs: min(prev.timestampMs, rec.timestampMs),
                        model: prev.model.isEmpty ? rec.model : prev.model,
                        rateModel: prev.rateModel ?? rec.rateModel,
                        sessionId: prev.sessionId.isEmpty ? rec.sessionId : prev.sessionId,
                        totals: prev.totals.mergedMax(rec.totals),
                        cacheCreation1hTokens: max(prev.cacheCreation1hTokens, rec.cacheCreation1hTokens),
                        reportedCostUsd: maxOptional(prev.reportedCostUsd, rec.reportedCostUsd),
                        speed: prev.speed,
                        dedupeKey: prev.dedupeKey
                    )
                    continue
                }
                byDedupeKey[fullKey] = deduped.count
            }
            deduped.append(rec)
        }

        // Resolve period buckets for .all
        var periodKeys = initialKeys
        var periodDates = initialDates
        if window == .all {
            let today = calendar.startOfDay(for: now)
            let earliestMs = deduped.map(\.timestampMs).min()
            let earliestDate = earliestMs.map { calendar.startOfDay(for: Date(timeIntervalSince1970: Double($0) / 1000.0)) }
                ?? (calendar.date(byAdding: .day, value: -29, to: today) ?? today)
            let spanDays = max(7, min(365, (calendar.dateComponents([.day], from: earliestDate, to: today).day ?? 29) + 1))
            let start = calendar.date(byAdding: .day, value: -(spanDays - 1), to: today) ?? today
            for offset in 0..<spanDays {
                if let d = calendar.date(byAdding: .day, value: offset, to: start) {
                    let k = dayKey(d, calendar: calendar)
                    periodKeys.append(k)
                    periodDates[k] = d
                }
            }
        }

        var grandTokens = TokenTotals.zero
        var grandCost: Double = 0
        var grandCacheSavings: Double = 0
        var grandUnpricedRecords = 0
        var grandCategoryCost = CategoryCost()
        var grandSpeedCost = SpeedCost()
        var allSessions = Set<String>()

        struct ProvAcc {
            var tokens = TokenTotals.zero
            var cost: Double = 0
            var sessions = Set<String>()
        }
        var provAcc: [ProviderKind: ProvAcc] = [:]

        struct ModelAcc {
            let provider: ProviderKind
            let model: String
            var tokens = TokenTotals.zero
            var unpricedTokens: Int64 = 0
            var cost: Double = 0
            var cacheSavings: Double = 0
            var categoryCost = CategoryCost()
            var sessions = Set<String>()
            var anyPriced = false
            var byPeriod: [String: PeriodValue] = [:]
        }
        var modelAcc: [String: ModelAcc] = [:]

        struct PeriodAcc {
            var totalTokens: Int64 = 0
            var cost: Double = 0
            var byProvider: [ProviderKind: PeriodValue] = [:]
        }
        var periodAcc: [String: PeriodAcc] = [:]

        for rec in deduped {
            let priced = priceRecord(rec, rates: rates)
            let recTokens = rec.totals.totalTokens
            grandTokens.add(rec.totals)
            grandCost += priced.costUsd
            grandCacheSavings += priced.cacheSavingsUsd
            if priced.unpriced { grandUnpricedRecords += 1 }
            grandCategoryCost.add(priced.categoryCost)

            switch rec.speed {
            case .standard: grandSpeedCost.standard += priced.costUsd
            case .fast: grandSpeedCost.fast += priced.costUsd
            case .ultrafast: grandSpeedCost.ultrafast += priced.costUsd
            }
            grandSpeedCost.premium += priced.speedPremiumUsd

            let sessKey = rec.sessionId.isEmpty ? "\(rec.provider.rawValue):\(rec.timestampMs / 60_000)" : "\(rec.provider.rawValue):\(rec.sessionId)"
            allSessions.insert(sessKey)

            var p = provAcc[rec.provider] ?? ProvAcc()
            p.tokens.add(rec.totals)
            p.cost += priced.costUsd
            p.sessions.insert(sessKey)
            provAcc[rec.provider] = p

            let recDate = Date(timeIntervalSince1970: Double(rec.timestampMs) / 1000.0)
            let pKey = isHourly ? hourKey(recDate, calendar: calendar) : dayKey(recDate, calendar: calendar)

            var pa = periodAcc[pKey] ?? PeriodAcc()
            pa.totalTokens += recTokens
            pa.cost += priced.costUsd
            var pv = pa.byProvider[rec.provider] ?? PeriodValue()
            pv.totalTokens += recTokens
            pv.costUsd += priced.costUsd
            pa.byProvider[rec.provider] = pv
            periodAcc[pKey] = pa

            let mKey = "\(rec.provider.rawValue):\(rec.model)"
            var m = modelAcc[mKey] ?? ModelAcc(provider: rec.provider, model: rec.model)
            m.tokens.add(rec.totals)
            if priced.unpriced { m.unpricedTokens += recTokens } else { m.anyPriced = true }
            m.cost += priced.costUsd
            m.cacheSavings += priced.cacheSavingsUsd
            m.categoryCost.add(priced.categoryCost)
            m.sessions.insert(sessKey)
            var mpv = m.byPeriod[pKey] ?? PeriodValue()
            mpv.totalTokens += recTokens
            mpv.costUsd += priced.costUsd
            m.byPeriod[pKey] = mpv
            modelAcc[mKey] = m
        }

        let totalTokens = grandTokens.totalTokens
        let providers: [ProviderTotals] = ProviderKind.allCases.compactMap { kind in
            guard let acc = provAcc[kind], acc.tokens.totalTokens > 0 || acc.cost > 0 else { return nil }
            let tt = acc.tokens.totalTokens
            return ProviderTotals(
                provider: kind,
                tokens: acc.tokens,
                totalTokens: tt,
                costUsd: acc.cost,
                sessions: acc.sessions.count,
                tokenShare: totalTokens > 0 ? Double(tt) / Double(totalTokens) : 0,
                costShare: grandCost > 0 ? acc.cost / grandCost : 0
            )
        }

        let periods: [PeriodTotals] = periodKeys.map { key in
            let acc = periodAcc[key] ?? PeriodAcc()
            return PeriodTotals(
                key: key,
                date: periodDates[key] ?? now,
                totalTokens: acc.totalTokens,
                costUsd: acc.cost,
                byProvider: acc.byProvider
            )
        }

        let models: [ModelTotals] = modelAcc.values.map { acc in
            let tt = acc.tokens.totalTokens
            return ModelTotals(
                provider: acc.provider,
                model: acc.model,
                tokens: acc.tokens,
                totalTokens: tt,
                unpricedTokens: acc.unpricedTokens,
                costUsd: acc.cost,
                cacheSavingsUsd: acc.cacheSavings,
                categoryCost: acc.categoryCost,
                sessions: acc.sessions.count,
                tokenShare: totalTokens > 0 ? Double(tt) / Double(totalTokens) : 0,
                costShare: grandCost > 0 ? acc.cost / grandCost : 0,
                isCostUnknown: !acc.anyPriced && acc.cost <= 0,
                byPeriod: acc.byPeriod
            )
        }.sorted {
            if $0.costUsd != $1.costUsd { return $0.costUsd > $1.costUsd }
            return $0.totalTokens > $1.totalTokens
        }

        let unpricedShare = deduped.isEmpty ? 0 : Double(grandUnpricedRecords) / Double(deduped.count)

        return Summary(
            window: window,
            generatedAt: now,
            isHourly: isHourly,
            periodKeys: periodKeys,
            periodDates: periodDates,
            tokens: grandTokens,
            totalTokens: totalTokens,
            costUsd: grandCost,
            cacheSavingsUsd: grandCacheSavings,
            unpricedShare: unpricedShare,
            sessions: allSessions.count,
            categoryCost: grandCategoryCost,
            speedCost: grandSpeedCost,
            providers: providers,
            periods: periods,
            models: models,
            scannedFiles: scannedFiles,
            pricingModelsCount: rates.count
        )
    }

    // MARK: - 1. Claude Code Scanner (~/.claude/projects/**/*.jsonl)

    private func scanClaude(home: URL, mtimeCutoff: TimeInterval) -> ([UsageRecord], Int) {
        let dir = home.appendingPathComponent(".claude/projects")
        let files = listFiles(in: dir, suffix: ".jsonl", mtimeCutoff: mtimeCutoff)
        var all: [UsageRecord] = []
        for file in files {
            let recs = cachedRead(file: file, keyPrefix: "claude") {
                Self.parseClaudeFile(at: file.url)
            }
            all.append(contentsOf: recs)
        }
        return (all, files.count)
    }

    public static func parseClaudeFile(at url: URL) -> [UsageRecord] {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else { return [] }
        var out: [UsageRecord] = []
        for rawLine in content.split(separator: "\n") {
            guard rawLine.contains("\"usage\"") else { continue }
            out.append(contentsOf: parseClaudeLine(String(rawLine)))
        }
        return out
    }

    public static func parseClaudeLine(_ line: String) -> [UsageRecord] {
        guard let data = line.data(using: .utf8),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (record["type"] as? String) == "assistant",
              let message = record["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let timestampMs = parseTimestampMs(record["timestamp"]),
              let model = message["model"] as? String,
              !model.isEmpty, model != "<synthetic>" else { return [] }

        let sessionId = (record["sessionId"] as? String) ?? ""
        let messageId = message["id"] as? String
        let requestId = record["requestId"] as? String
        let dedupeKey: String? = (messageId == nil && requestId == nil) ? nil : "\(messageId ?? ""):\(requestId ?? "")"
        let reportedCost = finiteDouble(record["costUSD"])
        let speed: Speed = (usage["speed"] as? String) == "fast" ? .fast : .standard

        func cache1h(_ dict: [String: Any]) -> Int64 {
            guard let split = dict["cache_creation"] as? [String: Any] else { return 0 }
            return tokenInt64(split["ephemeral_1h_input_tokens"])
        }

        let executor = UsageRecord(
            provider: .claude,
            timestampMs: timestampMs,
            model: model,
            sessionId: sessionId,
            totals: TokenTotals(
                uncachedInputTokens: tokenInt64(usage["input_tokens"]),
                cachedInputTokens: tokenInt64(usage["cache_read_input_tokens"]),
                cacheCreationTokens: tokenInt64(usage["cache_creation_input_tokens"]),
                outputTokens: tokenInt64(usage["output_tokens"]),
                reasoningTokens: 0
            ),
            cacheCreation1hTokens: cache1h(usage),
            reportedCostUsd: reportedCost,
            speed: speed,
            dedupeKey: dedupeKey
        )

        var records = [executor]
        if let iterations = usage["iterations"] as? [[String: Any]] {
            for (idx, iter) in iterations.enumerated() {
                guard (iter["type"] as? String) == "advisor_message",
                      let advModel = iter["model"] as? String,
                      !advModel.isEmpty, advModel != "<synthetic>" else { continue }
                records.append(UsageRecord(
                    provider: .claude,
                    timestampMs: timestampMs,
                    model: advModel,
                    sessionId: sessionId,
                    totals: TokenTotals(
                        uncachedInputTokens: tokenInt64(iter["input_tokens"]),
                        cachedInputTokens: tokenInt64(iter["cache_read_input_tokens"]),
                        cacheCreationTokens: tokenInt64(iter["cache_creation_input_tokens"]),
                        outputTokens: tokenInt64(iter["output_tokens"]),
                        reasoningTokens: 0
                    ),
                    cacheCreation1hTokens: cache1h(iter),
                    reportedCostUsd: nil,
                    speed: speed,
                    dedupeKey: dedupeKey.map { "\($0):advisor:\(idx)" }
                ))
            }
        }
        return records
    }

    // MARK: - 2. Codex Scanner (~/.codex/sessions/**/*.jsonl)

    private func scanCodex(home: URL, mtimeCutoff: TimeInterval) -> ([UsageRecord], Int) {
        let envCodex = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let codexBase = (envCodex?.isEmpty == false) ? URL(fileURLWithPath: envCodex!) : home.appendingPathComponent(".codex")
        let dir = codexBase.appendingPathComponent("sessions")
        let files = listFiles(in: dir, suffix: ".jsonl", mtimeCutoff: mtimeCutoff)
        var all: [UsageRecord] = []
        for file in files {
            let recs = cachedRead(file: file, keyPrefix: "codex") {
                Self.parseCodexFile(at: file.url)
            }
            all.append(contentsOf: recs)
        }
        return (all, files.count)
    }

    public static func parseCodexFile(at url: URL) -> [UsageRecord] {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else { return [] }

        var model = ""
        var sessionId = ""
        var speed: Speed = .standard
        var sawSessionMeta = false
        var suppressingForkCopies = false
        var forkCopyAnchorMs: Int64 = 0
        var requestLedgerActive = false
        var lastCumulativeTotal: Int64? = nil
        var lastSignature: String? = nil
        var out: [UsageRecord] = []

        func isForkCopy(_ ts: Int64) -> Bool {
            guard suppressingForkCopies else { return false }
            if ts - forkCopyAnchorMs < 1000 {
                forkCopyAnchorMs = ts
                return true
            }
            suppressingForkCopies = false
            lastSignature = nil
            return false
        }

        for rawLine in content.split(separator: "\n") {
            let line = String(rawLine)
            guard line.contains("\"token_count\"")
                    || line.contains("\"token_usage_record\"")
                    || line.contains("\"turn_context\"")
                    || line.contains("\"thread_settings_applied\"")
                    || line.contains("\"session_meta\"") else { continue }
            guard let ldata = line.data(using: .utf8),
                  let record = try? JSONSerialization.jsonObject(with: ldata) as? [String: Any],
                  let payload = record["payload"] as? [String: Any] else { continue }

            let recType = record["type"] as? String
            let payloadType = payload["type"] as? String

            if recType == "session_meta" {
                guard !sawSessionMeta else { continue }
                sawSessionMeta = true
                if let id = (payload["id"] as? String) ?? (payload["session_id"] as? String) {
                    sessionId = id
                }
                if let ts = parseTimestampMs(record["timestamp"]),
                   payload["forked_from_id"] is String {
                    suppressingForkCopies = true
                    forkCopyAnchorMs = ts
                }
                continue
            }

            if recType == "turn_context" {
                requestLedgerActive = false
                if let m = payload["model"] as? String, !m.isEmpty { model = m }
                continue
            }

            if payloadType == "thread_settings_applied" {
                if let settings = payload["thread_settings"] as? [String: Any],
                   let tier = settings["service_tier"] as? String {
                    speed = (tier == "priority" || tier == "fast") ? .fast : (tier == "ultrafast" ? .ultrafast : .standard)
                }
                continue
            }

            if recType == "token_usage_record" {
                guard let ts = parseTimestampMs(record["timestamp"]),
                      !model.isEmpty,
                      let usage = payload["usage"] as? [String: Any],
                      let totals = readCodexTotals(usage),
                      totals.totalTokens > 0 else { continue }
                if isForkCopy(ts) { continue }
                let responseId = payload["response_id"] as? String
                if let responseId, !responseId.isEmpty {
                    requestLedgerActive = true
                    out.append(UsageRecord(
                        provider: .codex,
                        timestampMs: ts,
                        model: model,
                        sessionId: sessionId,
                        totals: totals,
                        speed: speed,
                        dedupeKey: "codex:\(sessionId):\(responseId)"
                    ))
                }
                continue
            }

            if payloadType == "token_count" {
                guard let ts = parseTimestampMs(record["timestamp"]),
                      !model.isEmpty,
                      let info = payload["info"] as? [String: Any] else { continue }
                if isForkCopy(ts) { continue }
                if requestLedgerActive { continue }
                guard let lastDict = info["last_token_usage"] as? [String: Any],
                      let totals = readCodexTotals(lastDict),
                      totals.totalTokens > 0 else { continue }

                let cumTotal: Int64? = (info["total_token_usage"] as? [String: Any]).map {
                    tokenInt64($0["input_tokens"]) + tokenInt64($0["output_tokens"])
                }
                if let cumTotal, let prevCum = lastCumulativeTotal, cumTotal <= prevCum {
                    continue
                }
                let sig = "\(totals.uncachedInputTokens):\(totals.cachedInputTokens):\(totals.cacheCreationTokens):\(totals.outputTokens):\(totals.reasoningTokens)"
                if cumTotal == nil && sig == lastSignature { continue }
                if let cumTotal { lastCumulativeTotal = cumTotal }
                lastSignature = sig

                out.append(UsageRecord(
                    provider: .codex,
                    timestampMs: ts,
                    model: model,
                    sessionId: sessionId,
                    totals: totals,
                    speed: speed
                ))
            }
        }
        return out
    }

    private static func readCodexTotals(_ raw: [String: Any]) -> TokenTotals? {
        guard raw["input_tokens"] != nil, raw["output_tokens"] != nil else { return nil }
        let input = tokenInt64(raw["input_tokens"])
        let cached = tokenInt64(raw["cached_input_tokens"])
        let cacheWrite = tokenInt64(raw["cache_write_input_tokens"])
        let output = tokenInt64(raw["output_tokens"])
        let reasoning = tokenInt64(raw["reasoning_output_tokens"])
        guard cached + cacheWrite <= input else { return nil }
        return TokenTotals(
            uncachedInputTokens: max(0, input - cached - cacheWrite),
            cachedInputTokens: cached,
            cacheCreationTokens: cacheWrite,
            outputTokens: output,
            reasoningTokens: min(output, reasoning)
        )
    }

    // MARK: - 3. Antigravity SQLite + Protobuf Scanner (exact port of antigravityUsageReader.ts)

    private func scanAntigravity(home: URL, sinceMs: Int64) -> ([UsageRecord], Int) {
        var roots: [URL] = [
            home.appendingPathComponent(".gemini/antigravity/conversations"),
            home.appendingPathComponent(".gemini/antigravity-cli/conversations"),
            home.appendingPathComponent(".gemini/antigravity-ide/conversations"),
            home.appendingPathComponent(".gemini/antigravity-backup/conversations"),
            home.appendingPathComponent(".config/antigravity/conversations"),
        ]
        let t3Ag = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        if let children = try? FileManager.default.contentsOfDirectory(at: t3Ag, includingPropertiesForKeys: nil) {
            for child in children {
                roots.append(child.appendingPathComponent("antigravity-acp/conversations"))
            }
        }

        var visitedDirs = Set<String>()
        var dbFiles: [FileItem] = []
        for root in roots {
            let resolved = root.resolvingSymlinksInPath().path
            guard visitedDirs.insert(resolved).inserted else { continue }
            // Do not skip by mtime for Antigravity because WAL files hold fresh writes while main .db mtime may lag.
            dbFiles.append(contentsOf: listFiles(in: root, suffix: ".db", mtimeCutoff: 0))
        }

        var all: [UsageRecord] = []
        var visitedPaths = Set<String>()
        for file in dbFiles {
            let canonical = file.url.resolvingSymlinksInPath().path
            guard visitedPaths.insert(canonical).inserted else { continue }
            if file.url.lastPathComponent == "conversation_summaries.db" { continue }
            // Fingerprint includes `-wal` mtime/size
            let walURL = URL(fileURLWithPath: canonical + "-wal")
            let walAttrs = try? FileManager.default.attributesOfItem(atPath: walURL.path)
            let walSize = (walAttrs?[.size] as? UInt64) ?? 0
            let walMtime = (walAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let combinedSize = file.size &+ walSize
            let combinedMtime = max(file.mtime, walMtime)
            let composite = FileItem(url: file.url, size: combinedSize, mtime: combinedMtime)
            let recs = cachedRead(file: composite, keyPrefix: "antigravity") {
                Self.parseAntigravityDatabase(at: file.url)
            }
            all.append(contentsOf: recs.filter { $0.timestampMs >= sinceMs })
        }
        return (all, dbFiles.count)
    }

    private static let antigravityModelIDs: [Int: String] = [
        246: "gemini-2.5-pro", 312: "gemini-2.5-flash", 313: "gemini-2.5-flash-thinking",
        329: "gemini-2.5-flash-thinking", 330: "gemini-2.5-flash-lite",
        281: "claude-sonnet-4", 282: "claude-sonnet-4", 290: "claude-opus-4", 291: "claude-opus-4",
        333: "claude-sonnet-4-5", 334: "claude-sonnet-4-5", 340: "claude-haiku-4-5", 341: "claude-haiku-4-5",
        342: "gpt-oss-120b-medium", 1026: "claude-opus-4-6", 1035: "claude-sonnet-4-6",
        1016: "gemini-3.1-pro", 1036: "gemini-3.1-pro", 1037: "gemini-3.1-pro",
        1018: "gemini-3-flash-preview", 1084: "gemini-3-flash-preview", 1047: "gemini-3-flash-preview",
        1020: "gemini-3.5-flash-medium", 1021: "gemini-3.1-flash-image", 1050: "gemini-3.1-flash-lite",
        1071: "gemini-3.6-flash-high", 1072: "gemini-3.6-flash-medium", 1073: "gemini-3.6-flash-low",
        1132: "gemini-3.5-flash-high", 1133: "gemini-3.5-flash-high", 1187: "gemini-3.5-flash-extra-low",
        1196: "gemini-3.6-flash", 1266: "gemini-3.6-flash",
        1298: "gemini-3.7-flash-high", 1299: "gemini-3.7-flash-medium", 1300: "gemini-3.7-flash-low", 1301: "gemini-3.7-flash-tiered",
        1318: "gemini-3.8-flash-high", 1319: "gemini-3.8-flash-medium", 1320: "gemini-3.8-flash-low", 1322: "gemini-3.8-flash-tiered",
        1402: "claude-opus-5-5",
        1417: "gemini-4-argon", 1418: "gemini-4-argon", 1419: "gemini-4-argon",
        1427: "gemini-4-carbon", 1437: "gemini-4-carbon",
        1525: "gemini-4-hydrogen", 1526: "gemini-4-hydrogen", 1527: "gemini-4-hydrogen",
        1532: "gemini-4-neon", 1533: "gemini-4-neon",
        1537: "gemini-pro-orchestrator-neon", 1667: "gemini-pro-orchestrator", 1669: "gemini-4-hydrogen-orchestrator",
    ]

    public static func antigravityRateModel(_ model: String) -> String {
        let suffixes = ["-extra-low", "-low", "-medium", "-high", "-tiered", "-control", "-thinking", "-agent", "-orchestrator", "-trial", "-n", "-r"]
        var base = model
        for s in suffixes where base.hasSuffix(s) {
            base = String(base.dropLast(s.count))
            break
        }
        if model.hasPrefix("gemini-3-flash-agent") || model == "gemini-3-flash-a" || model == "gemini-3-flash-b" { return "gemini-3.5-flash" }
        if model == "gemini-3.7-flash-safety-le" { return "gemini-3.7-flash" }
        if model == "gemini-pro-orchestrator-neon" { return "gemini-4-neon" }
        if model == "gemini-pro-orchestrator-g1-pro" { return "gemini-4-argon" }
        if model == "gemini-pro-orchestrator" { return "gemini-4-carbon" }
        if base == "gemini-3-flash" { return "gemini-3-flash-preview" }
        return base
    }

    private struct ProtoFieldValue {
        var intValue: UInt64?
        var bytesValue: Data?
    }

    private typealias ProtoFields = [Int: [ProtoFieldValue]]

    private static func decodeProtobuf(_ data: Data) -> ProtoFields? {
        var result: ProtoFields = [:]
        var offset = 0
        let count = data.count
        return data.withUnsafeBytes { raw -> ProtoFields? in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [:] }
            func readVarint() -> UInt64? {
                var value: UInt64 = 0
                var shift: UInt64 = 0
                while shift < 70 {
                    guard offset < count else { return nil }
                    let byte = ptr[offset]
                    offset += 1
                    value |= UInt64(byte & 0x7F) << shift
                    if byte < 0x80 { return value }
                    shift += 7
                }
                return nil
            }
            while offset < count {
                guard let tag = readVarint() else { return nil }
                let fieldNumber = Int(tag >> 3)
                let wire = Int(tag & 0x07)
                guard fieldNumber > 0 else { return nil }
                switch wire {
                case 0:
                    guard let v = readVarint() else { return nil }
                    result[fieldNumber, default: []].append(ProtoFieldValue(intValue: v, bytesValue: nil))
                case 1:
                    guard offset + 8 <= count else { return nil }
                    offset += 8
                case 5:
                    guard offset + 4 <= count else { return nil }
                    offset += 4
                case 2:
                    guard let len64 = readVarint(), len64 <= UInt64(count - offset) else { return nil }
                    let len = Int(len64)
                    let sub = Data(bytes: ptr + offset, count: len)
                    offset += len
                    result[fieldNumber, default: []].append(ProtoFieldValue(intValue: nil, bytesValue: sub))
                default:
                    return nil
                }
            }
            return result
        }
    }

    private static func parseAntigravityDatabase(at url: URL) -> [UsageRecord] {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)

        var tables = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type = 'table'", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { tables.insert(String(cString: c)) }
            }
            sqlite3_finalize(stmt)
        }
        guard tables.contains("gen_metadata") || tables.contains("steps") else { return [] }

        let sessionId = url.deletingPathExtension().lastPathComponent
        let fallbackMs = Int64(((try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000)

        func numAt(_ f: ProtoFields, _ k: Int) -> Int64 { Int64(bitPattern: f[k]?.first?.intValue ?? 0) }
        func bytesAt(_ f: ProtoFields, _ k: Int) -> Data? { f[k]?.first?.bytesValue }
        func nested(_ f: ProtoFields, _ k: Int) -> ProtoFields { bytesAt(f, k).flatMap(decodeProtobuf) ?? [:] }
        func textAt(_ f: ProtoFields, _ k: Int) -> String {
            guard let b = bytesAt(f, k), let s = String(data: b, encoding: .utf8) else { return "" }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func protoTs(_ f: ProtoFields) -> Int64? {
            let secs = numAt(f, 1)
            guard secs > 0 else { return nil }
            return secs * 1000 + numAt(f, 2) / 1_000_000
        }
        func normalizeAgModel(_ raw: String) -> String {
            guard !raw.isEmpty else { return "" }
            var s = raw.lowercased()
            if let open = s.lastIndex(of: "("), let close = s.lastIndex(of: ")"), open < close {
                let inner = s[s.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
                let prefix = s[..<open].trimmingCharacters(in: .whitespaces)
                s = "\(prefix)-\(inner)"
            }
            s = s.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            if s.hasPrefix("claude-") {
                s = s.replacingOccurrences(of: ".", with: "-")
            }
            return s
        }
        func isConcrete(_ m: String) -> Bool {
            (m.hasPrefix("gemini-") || m.hasPrefix("claude-") || m.hasPrefix("gpt-")) && !m.hasPrefix("gemini-3-flash-agent")
        }

        struct Meta {
            let model: String
            let modelId: Int
            let timestampMs: Int64?
            let usages: [ProtoFields]
        }

        func decodeMeta(_ blob: Data, step: Bool) -> Meta? {
            guard let root = decodeProtobuf(blob) else { return nil }
            let data = step ? root : nested(root, 1)
            let modelFields = step ? nested(data, 24) : data
            var usages: [ProtoFields] = []
            if let primary = bytesAt(data, step ? 9 : 4).flatMap(decodeProtobuf) {
                usages.append(primary)
            }
            for retryVal in data[step ? 28 : 17] ?? [] {
                if let rb = retryVal.bytesValue, let rf = decodeProtobuf(rb),
                   let ru = bytesAt(rf, 2).flatMap(decodeProtobuf) {
                    usages.append(ru)
                }
            }
            let names = [textAt(modelFields, step ? 12 : 19), textAt(modelFields, step ? 8 : 21)].map(normalizeAgModel)
            let chosenModel = names.first(where: isConcrete) ?? names.first(where: { !$0.isEmpty && !$0.hasPrefix("model_") && !$0.hasPrefix("model-") }) ?? ""
            let primaryId = usages.first.map { Int(numAt($0, 1)) } ?? 0
            let modelId = Int(numAt(modelFields, step ? 1 : 3))
            let ts: Int64? = step
                ? (protoTs(nested(data, 8)) ?? protoTs(nested(data, 1)))
                : protoTs(nested(nested(data, 9), 4))
            return Meta(model: chosenModel, modelId: modelId != 0 ? modelId : primaryId, timestampMs: ts, usages: usages)
        }

        var trajectoryTs: Int64? = nil
        if tables.contains("trajectory_metadata_blob") {
            var q: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT data FROM trajectory_metadata_blob LIMIT 1", -1, &q, nil) == SQLITE_OK {
                if sqlite3_step(q) == SQLITE_ROW, let blob = sqlite3_column_blob(q, 0) {
                    let len = Int(sqlite3_column_bytes(q, 0))
                    if let root = decodeProtobuf(Data(bytes: blob, count: len)) {
                        trajectoryTs = protoTs(nested(root, 2))
                    }
                }
                sqlite3_finalize(q)
            }
        }

        func readTable(_ sql: String, step: Bool) -> [(Int, Meta)] {
            var rows: [(Int, Meta)] = []
            var q: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(q) }
            while sqlite3_step(q) == SQLITE_ROW {
                guard sqlite3_column_type(q, 1) == SQLITE_BLOB,
                      let blobPtr = sqlite3_column_blob(q, 1) else { continue }
                let idx = Int(sqlite3_column_int64(q, 0))
                let len = Int(sqlite3_column_bytes(q, 1))
                if let m = decodeMeta(Data(bytes: blobPtr, count: len), step: step) {
                    rows.append((idx, m))
                }
            }
            return rows
        }

        let generations = tables.contains("gen_metadata") ? readTable("SELECT idx, data FROM gen_metadata ORDER BY rowid", step: false) : []
        let steps = tables.contains("steps") ? readTable("SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL ORDER BY rowid", step: true) : []

        var learnedModels: [Int: String] = [:]
        for (_, entry) in generations + steps where entry.modelId > 0 && isConcrete(entry.model) {
            learnedModels[entry.modelId] = entry.model
        }
        let genByIdx = Dictionary(generations.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })

        var records: [UsageRecord] = []
        for (source, list) in [("step", steps), ("generation", generations)] {
            for (rowIndex, (idx, entry)) in list.enumerated() {
                for (uIdx, usage) in entry.usages.enumerated() {
                    let uModelId = Int(numAt(usage, 1))
                    let modelId = uModelId != 0 ? uModelId : entry.modelId
                    let gen = source == "step" ? genByIdx[idx] : nil
                    let rawModel: String = {
                        if !entry.model.isEmpty && (modelId == 0 || entry.modelId == modelId) { return entry.model }
                        if let gen, !gen.model.isEmpty && (modelId == 0 || gen.modelId == modelId) { return gen.model }
                        if let learned = learnedModels[modelId] { return learned }
                        if let mapped = antigravityModelIDs[modelId] { return mapped }
                        return modelId > 0 ? "antigravity-model-\(modelId)" : "antigravity-unknown"
                    }()
                    let outTokens = max(numAt(usage, 3), numAt(usage, 9) + numAt(usage, 10))
                    let totals = TokenTotals(
                        uncachedInputTokens: numAt(usage, 2),
                        cachedInputTokens: numAt(usage, 5),
                        cacheCreationTokens: numAt(usage, 4),
                        outputTokens: outTokens,
                        reasoningTokens: min(outTokens, numAt(usage, 9))
                    )
                    guard totals.totalTokens > 0 else { continue }
                    let idKey = [11, 12, 7].compactMap { k -> String? in
                        let t = textAt(usage, k)
                        return t.isEmpty ? nil : "antigravity:\(k):\(t)"
                    }.first ?? "antigravity:\(sessionId):\(source):\(rowIndex):\(uIdx)"
                    let rm = antigravityRateModel(rawModel)
                    records.append(UsageRecord(
                        provider: .antigravity,
                        timestampMs: entry.timestampMs ?? trajectoryTs ?? fallbackMs,
                        model: rawModel,
                        rateModel: rm == rawModel ? nil : rm,
                        sessionId: sessionId,
                        totals: totals,
                        dedupeKey: idKey
                    ))
                }
            }
        }
        return records
    }

    // MARK: - 4. OpenCode Scanner (~/.local/share/opencode)

    private func scanOpenCode(home: URL, sinceMs: Int64, mtimeCutoff: TimeInterval) -> ([UsageRecord], Int) {
        let root = home.appendingPathComponent(".local/share/opencode")
        var all: [UsageRecord] = []
        var count = 0

        // SQLite DBs (opencode*.db) + WAL composite fingerprint
        if let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
            for url in entries where url.lastPathComponent.hasPrefix("opencode") && url.pathExtension == "db" {
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let walAttrs = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")
                let walSize = (walAttrs?[.size] as? UInt64) ?? 0
                let walMtime = (walAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let baseSize = UInt64(vals?.fileSize ?? 0)
                let baseMtime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let item = FileItem(url: url, size: baseSize &+ walSize, mtime: max(baseMtime, walMtime))
                let recs = cachedRead(file: item, keyPrefix: "opencode-db") {
                    Self.parseOpenCodeDatabase(at: url)
                }
                all.append(contentsOf: recs.filter { $0.timestampMs >= sinceMs })
                count += 1
            }
        }

        // Legacy storage/message/**/*.json
        let legacyDir = root.appendingPathComponent("storage/message")
        let jsonFiles = listFiles(in: legacyDir, suffix: ".json", mtimeCutoff: mtimeCutoff)
        for file in jsonFiles {
            let recs = cachedRead(file: file, keyPrefix: "opencode-json") {
                guard let data = try? Data(contentsOf: file.url),
                      let text = String(data: data, encoding: .utf8),
                      let rec = Self.parseOpenCodeMessageJSON(text, fallbackId: file.url.deletingPathExtension().lastPathComponent) else {
                    return []
                }
                return [rec]
            }
            all.append(contentsOf: recs)
        }
        count += jsonFiles.count
        return (all, count)
    }

    private static func parseOpenCodeDatabase(at url: URL) -> [UsageRecord] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)

        var out: [UsageRecord] = []
        for table in ["message", "session_message"] {
            var q: OpaquePointer?
            let sql = "SELECT id, session_id, time_created, data FROM \(table)"
            guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(q) }
            while sqlite3_step(q) == SQLITE_ROW {
                let id = sqlite3_column_text(q, 0).map { String(cString: $0) } ?? ""
                let sid = sqlite3_column_text(q, 1).map { String(cString: $0) } ?? ""
                let created: Int64? = {
                    switch sqlite3_column_type(q, 2) {
                    case SQLITE_NULL:
                        return nil
                    case SQLITE_INTEGER, SQLITE_FLOAT:
                        return parseTimestampMs(NSNumber(value: sqlite3_column_double(q, 2)))
                    default:
                        return sqlite3_column_text(q, 2).flatMap { parseTimestampMs(String(cString: $0)) }
                    }
                }()
                guard let dataPtr = sqlite3_column_text(q, 3) else { continue }
                if let rec = parseOpenCodeMessageJSON(String(cString: dataPtr), fallbackId: id, fallbackSessionId: sid, fallbackTimestampMs: created) {
                    out.append(rec)
                }
            }
        }
        return out
    }

    public static func parseOpenCodeMessageJSON(
        _ source: String,
        fallbackId: String = "",
        fallbackSessionId: String = "",
        fallbackTimestampMs: Int64? = nil
    ) -> UsageRecord? {
        guard let data = source.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let role = msg["role"] as? String, role != "assistant" { return nil }
        guard let usage = msg["tokens"] as? [String: Any] else { return nil }
        let cache = (usage["cache"] as? [String: Any]) ?? [:]
        let modelRef = (msg["model"] as? [String: Any]) ?? [:]
        let model = (modelRef["id"] as? String) ?? (modelRef["modelID"] as? String) ?? (msg["modelID"] as? String) ?? ""
        guard !model.isEmpty else { return nil }
        let timeObj = (msg["time"] as? [String: Any]) ?? [:]
        let ts = parseTimestampMs(timeObj["created"]) ?? fallbackTimestampMs
        guard let ts else { return nil }
        let reasoning = tokenInt64(usage["reasoning"])
        let totals = TokenTotals(
            uncachedInputTokens: tokenInt64(usage["input"]),
            cachedInputTokens: tokenInt64(cache["read"]),
            cacheCreationTokens: tokenInt64(cache["write"]),
            outputTokens: tokenInt64(usage["output"]) + reasoning,
            reasoningTokens: reasoning
        )
        guard totals.totalTokens > 0 else { return nil }
        let id = !fallbackId.isEmpty ? fallbackId : ((msg["id"] as? String) ?? "")
        let sid = !fallbackSessionId.isEmpty ? fallbackSessionId : ((msg["sessionID"] as? String) ?? "")
        let rawCost = finiteDouble(msg["cost"])
        let reportedCost = (rawCost != nil && rawCost! > 0) ? rawCost : nil
        return UsageRecord(
            provider: .opencode,
            timestampMs: ts,
            model: model,
            sessionId: sid,
            totals: totals,
            reportedCostUsd: reportedCost,
            dedupeKey: id.isEmpty ? nil : "opencode:\(id)"
        )
    }

    // MARK: - 5. Grok Scanner (~/.grok/sessions/**/updates.jsonl)

    private func scanGrok(home: URL, mtimeCutoff: TimeInterval) -> ([UsageRecord], Int) {
        let dir = home.appendingPathComponent(".grok/sessions")
        let files = listFiles(in: dir, exactFileName: "updates.jsonl", mtimeCutoff: mtimeCutoff)
        var all: [UsageRecord] = []
        for file in files {
            let recs = cachedRead(file: file, keyPrefix: "grok") {
                Self.parseGrokFile(at: file.url)
            }
            all.append(contentsOf: recs)
        }
        return (all, files.count)
    }

    public static func parseGrokFile(at url: URL) -> [UsageRecord] {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else { return [] }
        var out: [UsageRecord] = []
        for rawLine in content.split(separator: "\n") {
            guard rawLine.contains("\"turn_completed\"") else { continue }
            guard let ldata = String(rawLine).data(using: .utf8),
                  let rec = try? JSONSerialization.jsonObject(with: ldata) as? [String: Any],
                  let params = rec["params"] as? [String: Any],
                  let update = params["update"] as? [String: Any],
                  (update["sessionUpdate"] as? String) == "turn_completed",
                  let usage = update["usage"] as? [String: Any] else { continue }
            let meta = params["_meta"] as? [String: Any]
            guard let ts = parseTimestampMs(meta?["agentTimestampMs"]) ?? parseTimestampMs(rec["timestamp"]) else { continue }
            let sid = (params["sessionId"] as? String) ?? ""
            let promptId = update["prompt_id"] as? String

            func toTotals(_ d: [String: Any]) -> (TokenTotals, Double?) {
                let input = tokenInt64(d["inputTokens"])
                let cached = tokenInt64(d["cachedReadTokens"])
                let cacheWrite = tokenInt64(d["cacheCreationTokens"])
                let output = tokenInt64(d["outputTokens"])
                let reasoning = tokenInt64(d["reasoningTokens"])
                let totals = TokenTotals(
                    uncachedInputTokens: max(0, input - cached - cacheWrite),
                    cachedInputTokens: cached,
                    cacheCreationTokens: cacheWrite,
                    outputTokens: output,
                    reasoningTokens: min(output, reasoning)
                )
                let cost = finiteDouble(d["costUsdTicks"]).map { $0 / 10_000_000_000.0 }
                return (totals, cost)
            }

            if let modelUsage = usage["modelUsage"] as? [String: Any], !modelUsage.isEmpty {
                for (m, raw) in modelUsage {
                    guard !m.isEmpty, let md = raw as? [String: Any] else { continue }
                    let (totals, cost) = toTotals(md)
                    guard totals.totalTokens > 0 else { continue }
                    out.append(UsageRecord(
                        provider: .grok,
                        timestampMs: ts,
                        model: m,
                        sessionId: sid,
                        totals: totals,
                        reportedCostUsd: cost,
                        dedupeKey: promptId.map { "\(sid):\($0):\(ts):\(m)" }
                    ))
                }
            } else {
                let (totals, cost) = toTotals(usage)
                guard totals.totalTokens > 0 else { continue }
                out.append(UsageRecord(
                    provider: .grok,
                    timestampMs: ts,
                    model: "grok",
                    sessionId: sid,
                    totals: totals,
                    reportedCostUsd: cost,
                    dedupeKey: promptId.map { "\(sid):\($0):\(ts):grok" }
                ))
            }
        }
        return out
    }

    // MARK: - 6. Gemini CLI Scanner (~/.gemini/tmp/*/chats/*.json)

    private func scanGemini(home: URL, mtimeCutoff: TimeInterval) -> ([UsageRecord], Int) {
        let dir = home.appendingPathComponent(".gemini/tmp")
        let files = listFiles(in: dir, suffix: ".json", mtimeCutoff: mtimeCutoff)
            .filter { $0.url.path.contains("/chats/") }
        var all: [UsageRecord] = []
        for file in files {
            let recs = cachedRead(file: file, keyPrefix: "gemini") {
                Self.parseGeminiChatFile(at: file.url)
            }
            all.append(contentsOf: recs)
        }
        return (all, files.count)
    }

    private static func parseGeminiChatFile(at url: URL) -> [UsageRecord] {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]] else { return [] }
        let sid = (json["sessionId"] as? String) ?? url.deletingPathExtension().lastPathComponent
        var out: [UsageRecord] = []
        for (idx, msg) in messages.enumerated() {
            guard (msg["type"] as? String) == "gemini",
                  let tokens = msg["tokens"] as? [String: Any] else { continue }
            let model = (msg["model"] as? String) ?? "gemini-2.5-pro"
            let ts = parseTimestampMs(msg["timestamp"]) ?? Int64(Date().timeIntervalSince1970 * 1000)
            let input = tokenInt64(tokens["input"])
            let cached = tokenInt64(tokens["cached"])
            let output = tokenInt64(tokens["output"]) + tokenInt64(tokens["thoughts"])
            let totals = TokenTotals(
                uncachedInputTokens: max(0, input - cached),
                cachedInputTokens: cached,
                cacheCreationTokens: 0,
                outputTokens: output,
                reasoningTokens: tokenInt64(tokens["thoughts"])
            )
            guard totals.totalTokens > 0 else { continue }
            out.append(UsageRecord(
                provider: .gemini,
                timestampMs: ts,
                model: model,
                sessionId: sid,
                totals: totals,
                dedupeKey: "gemini:\(sid):\(idx)"
            ))
        }
        return out
    }

    // MARK: - Pricing Lookup & LiteLLM Rate Loader

    private func loadRateTable(homeDirectory: URL) -> [String: ModelRate] {
        lock.lock()
        if let cached = rateTable {
            lock.unlock()
            return cached
        }
        lock.unlock()

        var table = Self.builtInFallbackRates()

        // Load full LiteLLM rate table if cached locally (either 9Vibe's own cache or T3 Code's cache).
        let candidatePaths = [
            homeDirectory.appendingPathComponent("Library/Application Support/9Vibe/usage-model-rates.json"),
            homeDirectory.appendingPathComponent(".t3/userdata/usage-model-rates.json"),
        ]
        for url in candidatePaths {
            if let data = try? Data(contentsOf: url),
               let parsed = Self.parseLiteLLMRatesJSON(data),
               !parsed.isEmpty {
                for (k, v) in parsed { table[k] = v }
                break
            }
        }

        lock.lock()
        rateTable = table
        lock.unlock()
        return table
    }

    public static func parseLiteLLMRatesJSON(_ data: Data) -> [String: ModelRate]? {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let doc = (raw["document"] as? [String: Any]) ?? raw
        var table: [String: ModelRate] = [:]
        var aliases: [(String, ModelRate, Bool)] = []
        let firstParty: Set<String> = ["anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"]

        for (rawName, val) in doc {
            guard let entry = val as? [String: Any],
                  let input = finiteDouble(entry["input_cost_per_token"]),
                  let output = finiteDouble(entry["output_cost_per_token"]) else { continue }
            let cacheRead = finiteDouble(entry["cache_read_input_token_cost"]) ?? input
            let cacheWrite = finiteDouble(entry["cache_creation_input_token_cost"]) ?? input
            let cacheWrite1h = finiteDouble(entry["cache_creation_input_token_cost_above_1hr"]) ?? cacheWrite
            let standard = TokenRates(
                inputPerToken: input,
                outputPerToken: output,
                cacheReadPerToken: cacheRead,
                cacheWritePerToken: cacheWrite,
                cacheWrite1hPerToken: cacheWrite1h
            )
            let rate = ModelRate(standard: standard, fast: nil, ultrafast: nil, contextTiers: [])
            let key = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            table[key] = rate
            if let slash = key.lastIndex(of: "/") {
                let prefix = String(key[..<slash])
                let bare = String(key[key.index(after: slash)...])
                if !bare.isEmpty && bare != key {
                    aliases.append((bare, rate, firstParty.contains(prefix)))
                }
            }
        }
        // First-party aliases win over reseller aliases
        for (bare, rate, isFirstParty) in aliases where isFirstParty {
            if table[bare] == nil { table[bare] = rate }
        }
        for (bare, rate, isFirstParty) in aliases where !isFirstParty {
            if table[bare] == nil { table[bare] = rate }
        }
        return table
    }

    private static func builtInFallbackRates() -> [String: ModelRate] {
        func make(inM: Double, outM: Double, cacheReadM: Double? = nil, cacheWriteM: Double? = nil) -> ModelRate {
            let i = inM / 1_000_000
            let o = outM / 1_000_000
            let cr = (cacheReadM ?? inM * 0.1) / 1_000_000
            let cw = (cacheWriteM ?? inM * 1.25) / 1_000_000
            return ModelRate(
                standard: TokenRates(inputPerToken: i, outputPerToken: o, cacheReadPerToken: cr, cacheWritePerToken: cw, cacheWrite1hPerToken: cw),
                fast: nil,
                ultrafast: nil,
                contextTiers: []
            )
        }
        return [
            // Claude family
            "claude-opus-5-5": make(inM: 5, outM: 25, cacheReadM: 0.5, cacheWriteM: 6.25),
            "claude-opus-5.5": make(inM: 5, outM: 25, cacheReadM: 0.5, cacheWriteM: 6.25),
            "claude-sonnet-5-5": make(inM: 3, outM: 15, cacheReadM: 0.3, cacheWriteM: 3.75),
            "claude-sonnet-5.5": make(inM: 3, outM: 15, cacheReadM: 0.3, cacheWriteM: 3.75),
            "claude-haiku-5-5": make(inM: 0.8, outM: 4, cacheReadM: 0.08, cacheWriteM: 1.0),
            "claude-haiku-5.5": make(inM: 0.8, outM: 4, cacheReadM: 0.08, cacheWriteM: 1.0),
            "claude-opus-4-6": make(inM: 5, outM: 25, cacheReadM: 0.5, cacheWriteM: 6.25),
            "claude-opus-4-5": make(inM: 5, outM: 25, cacheReadM: 0.5, cacheWriteM: 6.25),
            "claude-opus-4-1": make(inM: 15, outM: 75, cacheReadM: 1.5, cacheWriteM: 18.75),
            "claude-opus-4": make(inM: 15, outM: 75, cacheReadM: 1.5, cacheWriteM: 18.75),
            "claude-sonnet-4-6": make(inM: 3, outM: 15, cacheReadM: 0.3, cacheWriteM: 3.75),
            "claude-sonnet-4-5": make(inM: 3, outM: 15, cacheReadM: 0.3, cacheWriteM: 3.75),
            "claude-sonnet-4": make(inM: 3, outM: 15, cacheReadM: 0.3, cacheWriteM: 3.75),
            "claude-haiku-4-5": make(inM: 0.8, outM: 4, cacheReadM: 0.08, cacheWriteM: 1.0),
            // OpenAI / Codex family
            "gpt-5.5": make(inM: 2.5, outM: 15, cacheReadM: 0.25, cacheWriteM: 2.5),
            "gpt-5.4": make(inM: 2.5, outM: 15, cacheReadM: 0.25, cacheWriteM: 2.5),
            "gpt-5.4-mini": make(inM: 0.75, outM: 4.5, cacheReadM: 0.075, cacheWriteM: 0.75),
            "gpt-5.3-codex": make(inM: 1.75, outM: 14, cacheReadM: 0.175, cacheWriteM: 1.75),
            "gpt-5.2": make(inM: 1.75, outM: 14, cacheReadM: 0.175, cacheWriteM: 1.75),
            "gpt-5": make(inM: 1.25, outM: 10, cacheReadM: 0.125, cacheWriteM: 1.25),
            "o3": make(inM: 2.0, outM: 8.0, cacheReadM: 0.5, cacheWriteM: 2.0),
            // Gemini / Antigravity family
            "gemini-2.5-pro": make(inM: 1.25, outM: 10, cacheReadM: 0.31, cacheWriteM: 1.25),
            "gemini-2.5-flash": make(inM: 0.3, outM: 2.5, cacheReadM: 0.075, cacheWriteM: 0.3),
            "gemini-3.1-pro": make(inM: 2.0, outM: 12, cacheReadM: 0.2, cacheWriteM: 2.0),
            "gemini-3-flash-preview": make(inM: 0.5, outM: 3.0, cacheReadM: 0.05, cacheWriteM: 0.5),
            "gemini-4-neon": make(inM: 1.25, outM: 10, cacheReadM: 0.31, cacheWriteM: 1.25),
            "gemini-4-carbon": make(inM: 1.25, outM: 10, cacheReadM: 0.31, cacheWriteM: 1.25),
            "gemini-4-argon": make(inM: 0.5, outM: 3.0, cacheReadM: 0.05, cacheWriteM: 0.5),
            "gemini-4-hydrogen": make(inM: 0.3, outM: 2.5, cacheReadM: 0.075, cacheWriteM: 0.3),
            // DeepSeek family
            "deepseek-v4-pro": make(inM: 0.28, outM: 0.42, cacheReadM: 0.028, cacheWriteM: 0.28),
            "deepseek-flash": make(inM: 0.14, outM: 0.28, cacheReadM: 0.014, cacheWriteM: 0.14),
            "deepseek-chat": make(inM: 0.27, outM: 1.1, cacheReadM: 0.07, cacheWriteM: 0.27),
            "deepseek-reasoner": make(inM: 0.55, outM: 2.19, cacheReadM: 0.14, cacheWriteM: 0.55),
            // Grok / Kimi
            "grok-4": make(inM: 3.0, outM: 15.0, cacheReadM: 0.75, cacheWriteM: 3.0),
            "kimi-k2": make(inM: 0.6, outM: 2.5, cacheReadM: 0.15, cacheWriteM: 0.6),
        ]
    }

    private struct PricedResult {
        let costUsd: Double
        let cacheSavingsUsd: Double
        let categoryCost: CategoryCost
        let speedPremiumUsd: Double
        let unpriced: Bool
    }

    private static func lookupRate(_ model: String, in table: [String: ModelRate]) -> ModelRate? {
        var key = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let bracket = key.firstIndex(of: "[") { key = String(key[..<bracket]) }
        func probe(_ candidate: String) -> ModelRate? {
            guard !candidate.isEmpty else { return nil }
            if let hit = table[candidate] { return hit }
            let dashed = candidate.replacingOccurrences(of: ".", with: "-")
            if let hit = table[dashed] { return hit }
            let dotted = candidate.replacingOccurrences(of: "-5-5", with: "-5.5")
                .replacingOccurrences(of: "-4-6", with: "-4.6")
                .replacingOccurrences(of: "-4-5", with: "-4.5")
            if let hit = table[dotted] { return hit }
            if candidate.count > 9 {
                let tail = candidate.suffix(9)
                if tail.first == "-" && tail.dropFirst().allSatisfy(\.isNumber) {
                    let stem = String(candidate.dropLast(9))
                    if let hit = table[stem] { return hit }
                    let stemDashed = stem.replacingOccurrences(of: ".", with: "-")
                    if let hit = table[stemDashed] { return hit }
                }
            }
            return nil
        }
        if let direct = probe(key) { return direct }
        if let firstSlash = key.firstIndex(of: "/"),
           let lastSlash = key.lastIndex(of: "/") {
            if firstSlash != lastSlash {
                let mid = String(key[key.index(after: firstSlash)...])
                if let hit = probe(mid) { return hit }
            }
            let bare = String(key[key.index(after: lastSlash)...])
            if let hit = probe(bare) { return hit }
        }
        return nil
    }

    private static func priceRecord(_ rec: UsageRecord, rates: [String: ModelRate]) -> PricedResult {
        let rate = (rec.rateModel.flatMap { lookupRate($0, in: rates) }) ?? lookupRate(rec.model, in: rates)
        guard let rate else {
            if let reported = rec.reportedCostUsd {
                var cat = CategoryCost()
                cat.unsplit = reported
                return PricedResult(costUsd: reported, cacheSavingsUsd: 0, categoryCost: cat, speedPremiumUsd: 0, unpriced: false)
            }
            return PricedResult(costUsd: 0, cacheSavingsUsd: 0, categoryCost: CategoryCost(), speedPremiumUsd: 0, unpriced: true)
        }
        let r = rate.standard
        let oneHour = min(rec.cacheCreation1hTokens, rec.totals.cacheCreationTokens)
        let inputC = Double(rec.totals.uncachedInputTokens) * r.inputPerToken
        let cacheReadC = Double(rec.totals.cachedInputTokens) * r.cacheReadPerToken
        let cacheWriteC = Double(rec.totals.cacheCreationTokens - oneHour) * r.cacheWritePerToken
            + Double(oneHour) * r.cacheWrite1hPerToken
        let outputC = Double(rec.totals.outputTokens) * r.outputPerToken
        let listCost = inputC + cacheReadC + cacheWriteC + outputC
        let finalCost = rec.reportedCostUsd ?? listCost
        let scale = (rec.reportedCostUsd != nil && listCost > 0) ? (finalCost / listCost) : 1.0
        let cat = CategoryCost(
            input: inputC * scale,
            cacheRead: cacheReadC * scale,
            cacheWrite: cacheWriteC * scale,
            output: outputC * scale,
            unsplit: (rec.reportedCostUsd != nil && listCost <= 0) ? finalCost : 0
        )
        let savings = max(0, Double(rec.totals.cachedInputTokens) * (r.inputPerToken - r.cacheReadPerToken))
        return PricedResult(costUsd: finalCost, cacheSavingsUsd: savings, categoryCost: cat, speedPremiumUsd: 0, unpriced: false)
    }

    // MARK: - File Listing & Cache Helpers

    private struct FileItem {
        let url: URL
        let size: UInt64
        let mtime: TimeInterval
    }

    private func cachedRead(file: FileItem, keyPrefix: String, parse: () -> [UsageRecord]) -> [UsageRecord] {
        let key = "\(keyPrefix):\(file.url.path)"
        lock.lock()
        if let hit = fileCache[key], hit.size == file.size, hit.mtime == file.mtime {
            lock.unlock()
            return hit.records
        }
        lock.unlock()
        let parsed = parse()
        lock.lock()
        fileCache[key] = CachedFileEntry(size: file.size, mtime: file.mtime, records: parsed)
        lock.unlock()
        return parsed
    }

    private func listFiles(in root: URL, suffix: String? = nil, exactFileName: String? = nil, mtimeCutoff: TimeInterval) -> [FileItem] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else { return [] }

        var out: [FileItem] = []
        for case let url as URL in enumerator {
            if let exactFileName {
                guard url.lastPathComponent == exactFileName else { continue }
            } else if let suffix {
                guard url.lastPathComponent.hasSuffix(suffix) else { continue }
            }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else { continue }
            let mtime = vals.contentModificationDate?.timeIntervalSince1970 ?? 0
            if mtimeCutoff > 0 && mtime < mtimeCutoff { continue }
            out.append(FileItem(url: url, size: UInt64(vals.fileSize ?? 0), mtime: mtime))
        }
        return out
    }

    // MARK: - Parsing Primitives

    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parseTimestampMs(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber {
            let d = n.doubleValue
            guard d.isFinite, d > 0 else { return nil }
            return Int64(d > 1e12 ? d : d * 1000.0)
        }
        if let raw = value as? String {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { return nil }
            if let d = isoWithFrac.date(from: s) ?? isoBasic.date(from: s) {
                return Int64(d.timeIntervalSince1970 * 1000.0)
            }
            // Handle SQLite "YYYY-MM-DD HH:MM:SS(.sss)" timestamps identically to JS Date.parse
            if s.count >= 19, s[s.index(s.startIndex, offsetBy: 10)] == " " {
                var normalized = s
                let idx = normalized.index(normalized.startIndex, offsetBy: 10)
                normalized.replaceSubrange(idx...idx, with: "T")
                if !normalized.hasSuffix("Z") && !normalized.dropFirst(11).contains("+") && !normalized.dropFirst(11).contains("-") {
                    normalized += "Z"
                }
                if let d = isoWithFrac.date(from: normalized) ?? isoBasic.date(from: normalized) {
                    return Int64(d.timeIntervalSince1970 * 1000.0)
                }
            }
            if let num = Double(s), num.isFinite, num > 0 {
                return Int64(num > 1e12 ? num : num * 1000.0)
            }
        }
        return nil
    }

    private static func tokenInt64(_ value: Any?) -> Int64 {
        guard let n = value as? NSNumber else { return 0 }
        let v = n.int64Value
        return v > 0 ? v : 0
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func maxOptional(_ a: Double?, _ b: Double?) -> Double? {
        switch (a, b) {
        case (nil, nil): nil
        case (let x?, nil): x
        case (nil, let y?): y
        case (let x?, let y?): max(x, y)
        }
    }

    // MARK: - Formatting helpers (matching T3 Code usageFormat.ts)

    public static func formatTokens(_ count: Int64) -> String {
        let d = Double(count)
        if d >= 1_000_000_000 { return String(format: "%.2fB", d / 1_000_000_000) }
        if d >= 1_000_000 { return String(format: "%.1fM", d / 1_000_000) }
        if d >= 10_000 { return String(format: "%.0fK", d / 1_000) }
        if d >= 1_000 { return String(format: "%.1fK", d / 1_000) }
        return "\(count)"
    }

    public static func formatUsd(_ usd: Double) -> String {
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

    public static func formatPercent(_ ratio: Double) -> String {
        let pct = ratio * 100
        if pct > 0 && pct < 1 { return "<1%" }
        return String(format: "%.0f%%", pct.rounded())
    }
}
