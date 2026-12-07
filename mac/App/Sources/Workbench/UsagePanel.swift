import AppKit
import SwiftUI
import VibeTransport
import WorkbenchCore

/// 1:1 SwiftUI replication of T3 Code's AI Usage ("用量") page (`UsagePage.tsx`, `UsageProviderChart.tsx`,
/// `UsageShareBar.tsx`, `UsageModelDialog.tsx`).
/// Scans local CLI transcripts via `UsageEngine` (or fetches remote host `usage:get` for remote Macs)
/// so every installed model & provider renders real tokens, estimated API costs, cache savings,
/// and smooth monotone area charts — shared between the Workbench panel and the Dashboard window.
struct UsagePanel: View {
    enum MetricMode: String, CaseIterable, Identifiable {
        case cost
        case tokens
        var id: String { rawValue }
        var label: LocalizedStringKey {
            switch self {
            case .cost: "Cost"
            case .tokens: "Tokens"
            }
        }
    }

    enum BreakdownTab: String, CaseIterable, Identifiable {
        case model
        case time
        var id: String { rawValue }
    }

    let computerName: String
    let session: ComputerSession?

    init(computerName: String, session: ComputerSession? = nil) {
        self.computerName = computerName
        self.session = session
    }

    init(session: ComputerSession) {
        self.computerName = session.profile.name
        self.session = session
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var window: UsageEngine.WindowPreset = .days7
    @State private var metric: MetricMode = .cost
    @State private var breakdown: BreakdownTab = .model
    @State private var hiddenProviders: Set<UsageEngine.ProviderKind> = []
    @State private var showingProviderFilter = false

    @State private var summary: UsageEngine.Summary? = nil
    @State private var scanning = false
    @State private var remoteError: String? = nil
    @State private var selectedModelDetail: UsageEngine.ModelTotals? = nil

    private var providerFilterLabel: String {
        let visible = UsageEngine.ProviderKind.allCases.filter { !hiddenProviders.contains($0) }
        if visible.count == UsageEngine.ProviderKind.allCases.count {
            return String(appLocalized: "All providers")
        }
        if visible.isEmpty { return String(appLocalized: "No providers") }
        if visible.count == 1 { return visible[0].label }
        return String(appLocalized: "\(visible.count) providers")
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().opacity(0.65)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let summary {
                        overviewContent(summary)
                    } else if let remoteError {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("Could not load usage statistics")
                                    .font(.callout.weight(.semibold))
                            }
                            Text(verbatim: remoteError)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Retry") {
                                Task { await loadUsage(force: true) }
                            }
                            .controlSize(.small)
                            .t3Tooltip("Reload usage statistics")
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        loadingSkeleton
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: "\(window.rawValue)-\(hiddenProviders.map(\.rawValue).sorted().joined(separator: ","))") {
            await loadUsage(force: false)
        }
        .sheet(item: $selectedModelDetail) { model in
            if let summary {
                UsageModelDetailSheet(
                    model: model,
                    summary: summary,
                    metric: metric
                )
            }
        }
    }

    // MARK: Top Header Bar (1:1 T3 Code UsagePage breadcrumb + Period/Metric segmented controls + Refresh)

    private var topHeaderBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                breadcrumbStrip
                Spacer(minLength: 6)
                headerControls
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    breadcrumbStrip
                    Spacer()
                    refreshButton
                }
                HStack(spacing: 8) {
                    periodPicker
                    metricPicker
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var breadcrumbStrip: some View {
        HStack(spacing: 5) {
            Text("Usage")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Text("/")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Text(computerName)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("/")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Button {
                showingProviderFilter.toggle()
            } label: {
                HStack(spacing: 3) {
                    Text(providerFilterLabel)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2.5)
                .background(showingProviderFilter ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .t3Tooltip("Filter AI providers", side: .bottom)
            .popover(isPresented: $showingProviderFilter, arrowEdge: .bottom) {
                providerFilterPopover
            }
        }
    }

    private var providerFilterPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            let allShown = hiddenProviders.isEmpty
            Button {
                hiddenProviders = allShown ? Set(UsageEngine.ProviderKind.allCases) : []
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: allShown ? "checkmark.square.fill" : "square")
                        .foregroundStyle(allShown ? Color.accentColor : Color.secondary)
                    Text("All providers").font(.callout.weight(.medium))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3PointerCursor()

            Divider().padding(.vertical, 2)

            ForEach(UsageEngine.ProviderKind.allCases) { p in
                let checked = !hiddenProviders.contains(p)
                Button {
                    if checked { hiddenProviders.insert(p) } else { hiddenProviders.remove(p) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                        AgentIconView(agent: p.agentKind, size: 14)
                        Text(p.label).font(.callout)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .t3PointerCursor()
            }
        }
        .padding(8)
        .frame(width: 210)
    }

    private var headerControls: some View {
        HStack(spacing: 6) {
            periodPicker
            metricPicker
            refreshButton
        }
    }

    private var periodPicker: some View {
        HStack(spacing: 1) {
            ForEach(UsageEngine.WindowPreset.allCases) { preset in
                let active = window == preset
                Button {
                    window = preset
                } label: {
                    Text(preset.shortLabel)
                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(active ? Color.primary.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .t3Tooltip(verbatim: String(appLocalized: "Time window: \(preset.shortLabel)"), side: .bottom)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var metricPicker: some View {
        HStack(spacing: 1) {
            ForEach(MetricMode.allCases) { m in
                let active = metric == m
                Button {
                    metric = m
                } label: {
                    Text(m.label)
                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(active ? Color.primary.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .t3Tooltip(m == .cost ? "View estimated API cost" : "View processed token counts", side: .bottom)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var refreshButton: some View {
        Button {
            Task {
                await loadUsage(force: true)
            }
        } label: {
            if scanning {
                TaoGeometricLoader(size: .mini).frame(width: 24, height: 24)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
        }
        .buttonStyle(.plain)
        .t3Tooltip("Refresh usage", side: .bottom)
        .disabled(scanning)
    }

    // MARK: UsageOverview (1:1 port of UsagePage.tsx UsageOverview)

    @ViewBuilder
    private func overviewContent(_ summary: UsageEngine.Summary) -> some View {
        let isTokens = metric == .tokens
        let rankedProviders = summary.providers.sorted {
            isTokens ? ($0.totalTokens > $1.totalTokens) : ($0.costUsd > $1.costUsd)
        }
        let activeProviderKinds = rankedProviders.map(\.provider)

        // Hero Section: Left KPI + Provider List | Right Smooth Monotone Area Chart
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                heroLeftColumn(summary: summary, rankedProviders: rankedProviders, isTokens: isTokens)
                    .frame(width: 240, alignment: .leading)
                heroRightChart(summary: summary, providers: activeProviderKinds, isTokens: isTokens)
                    .frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 20) {
                heroLeftColumn(summary: summary, rankedProviders: rankedProviders, isTokens: isTokens)
                heroRightChart(summary: summary, providers: activeProviderKinds, isTokens: isTokens)
            }
        }

        // Totals Section (5 metrics, matching UsagePage.tsx lines 837-868)
        VStack(alignment: .leading, spacing: 10) {
            Text("Totals")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 14)], alignment: .leading, spacing: 12) {
                metricCell(label: "Processed tokens", value: UsageEngine.formatTokens(summary.totalTokens))
                metricCell(label: "Cached input", value: UsageEngine.formatTokens(summary.tokens.cachedInputTokens))
                metricCell(label: "Uncached input", value: UsageEngine.formatTokens(summary.tokens.uncachedInputTokens))
                metricCell(label: "Output", value: UsageEngine.formatTokens(summary.tokens.outputTokens))
                metricCell(label: "Cache savings", value: UsageEngine.formatUsd(summary.cacheSavingsUsd))
            }
        }

        // Share Bar Section (exact UsageShareBar.tsx)
        if summary.totalTokens > 0 {
            if isTokens {
                T3UsageShareBar(
                    title: "Tokens by type",
                    segments: [
                        .init(label: String(appLocalized: "Input"), value: Double(summary.tokens.uncachedInputTokens), shade: 0.60),
                        .init(label: String(appLocalized: "Cache read"), value: Double(summary.tokens.cachedInputTokens), shade: 0.30),
                        .init(label: String(appLocalized: "Cache write"), value: Double(summary.tokens.cacheCreationTokens), shade: 0.72),
                        .init(label: String(appLocalized: "Output"), value: Double(summary.tokens.outputTokens), shade: 1.00),
                    ],
                    format: { UsageEngine.formatTokens(Int64($0.rounded())) }
                )
            } else {
                T3UsageShareBar(
                    title: "Cost by type",
                    segments: [
                        .init(label: String(appLocalized: "Input"), value: summary.categoryCost.input, shade: 0.60),
                        .init(label: String(appLocalized: "Cache read"), value: summary.categoryCost.cacheRead, shade: 0.30),
                        .init(label: String(appLocalized: "Cache write"), value: summary.categoryCost.cacheWrite, shade: 0.72),
                        .init(label: String(appLocalized: "Output"), value: summary.categoryCost.output, shade: 1.00),
                        .init(label: String(appLocalized: "Other"), value: summary.categoryCost.unsplit >= 0.005 ? summary.categoryCost.unsplit : 0, shade: 0.44),
                    ],
                    format: { UsageEngine.formatUsd($0) }
                )
            }
        }

        // Breakdown Section (Model | Day/Hour, exact UsagePage.tsx lines 900-1093)
        breakdownSection(summary: summary, activeProviders: activeProviderKinds, isTokens: isTokens)
    }

    private func heroLeftColumn(
        summary: UsageEngine.Summary,
        rankedProviders: [UsageEngine.ProviderTotals],
        isTokens: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isTokens ? UsageEngine.formatTokens(summary.totalTokens) : UsageEngine.formatUsd(summary.costUsd))
                    .font(.system(size: 34, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                HStack(spacing: 4) {
                    Text(String(appLocalized: "\(summary.sessions) sessions") + (isTokens ? "" : " · " + String(appLocalized: "API estimate")))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !isTokens && summary.unpricedShare > 0.005 {
                        Image(systemName: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .t3Tooltip(verbatim: String(appLocalized: "API estimate excludes \(UsageEngine.formatPercent(summary.unpricedShare)) unpriced records."))
                    }
                }
            }

            if rankedProviders.isEmpty {
                Text("No CLI usage recorded in this window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(rankedProviders) { p in
                        let share = isTokens ? p.tokenShare : p.costShare
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(Self.providerColor(p.provider, scheme: colorScheme))
                                    .frame(width: 7.5, height: 7.5)
                                AgentIconView(agent: p.provider.agentKind, size: 15)
                                Text(p.provider.label)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(String(appLocalized: "\(p.sessions) sessions"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(isTokens ? UsageEngine.formatTokens(p.totalTokens) : UsageEngine.formatUsd(p.costUsd))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .monospacedDigit()
                            }
                            Text(isTokens
                                 ? String(appLocalized: "\(UsageEngine.formatPercent(share)) of tokens · \(UsageEngine.formatUsd(p.costUsd))")
                                 : String(appLocalized: "\(UsageEngine.formatPercent(share)) of cost · \(UsageEngine.formatTokens(p.totalTokens)) tokens"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func heroRightChart(
        summary: UsageEngine.Summary,
        providers: [UsageEngine.ProviderKind],
        isTokens: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.isHourly
                 ? (isTokens ? "Hourly processed tokens" : "Hourly cost")
                 : (isTokens ? "Daily processed tokens" : "Daily cost"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)

            T3UsageProviderChart(
                periods: summary.periods,
                providers: providers,
                isHourly: summary.isHourly,
                isTokens: isTokens
            )
        }
    }

    private func metricCell(label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
    }

    // MARK: Breakdown Table (Model | Day/Hour)

    private func breakdownSection(
        summary: UsageEngine.Summary,
        activeProviders: [UsageEngine.ProviderKind],
        isTokens: Bool
    ) -> some View {
        let models = isTokens
            ? summary.models.sorted { $0.totalTokens > $1.totalTokens || ($0.totalTokens == $1.totalTokens && $0.costUsd > $1.costUsd) }
            : summary.models
        let peak: Double = models.reduce(0.0) { acc, m in
            max(acc, isTokens ? Double(m.totalTokens) : m.costUsd)
        }
        let reversedPeriods = Array(summary.periods.reversed())

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Breakdown")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 1) {
                    breakdownButton("Model", tab: .model)
                    breakdownButton(summary.isHourly ? "Hour" : "Day", tab: .time)
                }
                .padding(2)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if breakdown == .model {
                VStack(spacing: 0) {
                    // Header
                    HStack(spacing: 10) {
                        Text("#").frame(width: 24, alignment: .leading)
                        Text("Model").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Cost").frame(width: 72, alignment: .trailing)
                        Text("Share").frame(width: 48, alignment: .trailing)
                        Text("Tokens").frame(width: 68, alignment: .trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)

                    Divider()

                    if models.isEmpty {
                        Text("No activity in this window.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(Array(models.enumerated()), id: \.element.id) { index, item in
                            let val = isTokens ? Double(item.totalTokens) : item.costUsd
                            let ratio = (val > 0 && peak > 0) ? min(1, val / peak) : 0
                            let share = isTokens ? item.tokenShare : (item.isCostUnknown ? nil : item.costShare)
                            Button {
                                selectedModelDetail = item
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    Text("\(index + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 7) {
                                            AgentIconView(agent: item.provider.agentKind, size: 14)
                                            Text(item.model)
                                                .font(.system(size: 13))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                        if ratio > 0 {
                                            GeometryReader { g in
                                                Capsule()
                                                    .fill(Self.providerColor(item.provider, scheme: colorScheme))
                                                    .frame(width: max(8, min(192, g.size.width) * ratio), height: 2.5)
                                            }
                                            .frame(height: 3)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Group {
                                        if item.isCostUnknown {
                                            Text("Unpriced").foregroundStyle(.secondary)
                                        } else {
                                            Text(UsageEngine.formatUsd(item.costUsd)).foregroundStyle(.primary)
                                        }
                                    }
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .frame(width: 72, alignment: .trailing)

                                    Text(share.map(UsageEngine.formatPercent) ?? "")
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 48, alignment: .trailing)

                                    Text(UsageEngine.formatTokens(item.totalTokens))
                                        .font(.system(size: 12.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 68, alignment: .trailing)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(HoverRowButtonStyle())
                            .t3Tooltip("Inspect model usage breakdown")

                            Divider().opacity(0.45)
                        }
                    }
                }
            } else {
                // Day / Hour Breakdown Table
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text(summary.isHourly ? "Hour" : "Day")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(activeProviders) { p in
                            Text(p.label)
                                .lineLimit(1)
                                .frame(width: 72, alignment: .trailing)
                        }
                        Text("Total").frame(width: 72, alignment: .trailing)
                        Text("Tokens").frame(width: 68, alignment: .trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)

                    Divider()

                    let nonEmptyPeriods = reversedPeriods.filter { $0.totalTokens > 0 || $0.costUsd > 0 }
                    if nonEmptyPeriods.isEmpty {
                        Text("No activity in this window.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(nonEmptyPeriods) { period in
                            HStack(spacing: 8) {
                                Text(Self.formatPeriodLabel(period.date, isHourly: summary.isHourly))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                ForEach(activeProviders) { p in
                                    let val = period.byProvider[p]
                                    Text(isTokens
                                         ? UsageEngine.formatTokens(val?.totalTokens ?? 0)
                                         : UsageEngine.formatUsd(val?.costUsd ?? 0))
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 72, alignment: .trailing)
                                }
                                Text(UsageEngine.formatUsd(period.costUsd))
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .frame(width: 72, alignment: .trailing)
                                Text(UsageEngine.formatTokens(period.totalTokens))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 68, alignment: .trailing)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            Divider().opacity(0.45)
                        }
                    }
                }
            }
        }
    }

    private func breakdownButton(_ title: LocalizedStringKey, tab: BreakdownTab) -> some View {
        let active = breakdown == tab
        return Button { breakdown = tab } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(active ? Color.primary.opacity(0.11) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .t3Tooltip(tab == .model ? "Group breakdown by model" : "Group breakdown by time period")
    }

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                TaoGeometricLoader(size: .small)
                Text(session?.profile.kind == .remote ? "Loading remote CLI usage…" : "Scanning local CLI transcripts…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)
        }
    }

    // MARK: Data Loading

    private func loadUsage(force: Bool) async {
        scanning = true
        defer { scanning = false }
        let w = window
        let hidden = hiddenProviders
        if let session, session.profile.kind == .remote {
            do {
                let remote = try await session.usage.fetch(windowDays: w.rawValue, force: force)
                summary = UsageEngine.summary(from: remote, window: w, hiddenProviders: hidden)
                remoteError = nil
            } catch {
                remoteError = error.localizedDescription
            }
            return
        }
        remoteError = nil
        let result = await Task.detached(priority: .userInitiated) {
            UsageEngine.shared.readSummary(window: w, hiddenProviders: hidden, forceRescan: force)
        }.value
        summary = result
    }

    // MARK: Exact T3 Code Provider Presentation Colors (`usageProviders.ts`)

    static func providerColor(_ provider: UsageEngine.ProviderKind, scheme: ColorScheme) -> Color {
        switch provider {
        case .claude: Color(hex: 0xD97757)
        case .codex: scheme == .dark ? Color.white : Color.black
        case .antigravity: Color(hex: 0x8C7BD1)
        case .opencode: Color(hex: 0x5B9BBD)
        case .cursor: Color(hex: 0x8B8B8B)
        case .grok: (scheme == .dark ? Color.white : Color.black).opacity(0.72)
        case .gemini: Color(hex: 0x4285F4)
        case .kimi: Color(hex: 0x14B8A6)
        }
    }

    static func formatPeriodLabel(_ date: Date, isHourly: Bool) -> String {
        let f = DateFormatter()
        f.dateFormat = isHourly ? "HH:00" : "MMM d"
        return f.string(from: date)
    }
}

// MARK: - 1:1 Monotone Cubic Area Chart (`UsageProviderChart.tsx`)

struct T3UsageProviderChart: View {
    let periods: [UsageEngine.PeriodTotals]
    let providers: [UsageEngine.ProviderKind]
    let isHourly: Bool
    let isTokens: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoverIndex: Int? = nil
    @State private var hoverPoint: CGPoint = .zero

    private func format(_ v: Double) -> String {
        isTokens ? UsageEngine.formatTokens(Int64(v.rounded())) : UsageEngine.formatUsd(v)
    }

    private func periodValue(_ p: UsageEngine.PeriodTotals, provider: UsageEngine.ProviderKind) -> Double {
        guard let pv = p.byProvider[provider] else { return 0 }
        return isTokens ? Double(pv.totalTokens) : pv.costUsd
    }

    private func niceScaleMax() -> (max: Double, ticks: [Double], labeled: Bool) {
        var peak: Double = 0
        for p in periods {
            for prov in providers {
                peak = max(peak, periodValue(p, provider: prov))
            }
        }
        guard peak > 0 else { return (1, [0, 0.25, 0.5, 0.75, 1], false) }
        let rawStep = peak / 4.0
        let magnitude = pow(10.0, floor(log10(rawStep)))
        let norm = rawStep / magnitude
        let niceNorm: Double = norm <= 1 ? 1 : (norm <= 2 ? 2 : (norm <= 2.5 ? 2.5 : (norm <= 5 ? 5 : 10)))
        let step = niceNorm * magnitude
        let top = step * 4.0
        return (top, [0, step, step * 2, step * 3, top], true)
    }

    var body: some View {
        let scale = niceScaleMax()
        let plotHeight: CGFloat = 200
        let plotTop: CGFloat = 8

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                // Y-Axis ticks (w-14)
                ZStack(alignment: .trailing) {
                    if scale.labeled {
                        ForEach(Array(scale.ticks.enumerated()), id: \.offset) { _, tick in
                            let ratio = tick / max(scale.max, 1e-9)
                            let y = plotHeight - CGFloat(ratio) * (plotHeight - plotTop)
                            Text(tick == 0 ? "0" : format(tick))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .position(x: 24, y: y)
                        }
                    }
                }
                .frame(width: 48, height: plotHeight)

                // Plot Canvas + Hover Crosshair + Floating Glass Tooltip
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let stepX = periods.count < 2 ? 0 : w / CGFloat(periods.count - 1)

                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, size in
                            // Horizontal grid lines
                            for tick in scale.ticks {
                                let ratio = tick / max(scale.max, 1e-9)
                                let y = size.height - CGFloat(ratio) * (size.height - plotTop)
                                var grid = Path()
                                grid.move(to: CGPoint(x: 0, y: y))
                                grid.addLine(to: CGPoint(x: size.width, y: y))
                                ctx.stroke(grid, with: .color(Color.primary.opacity(0.08)), lineWidth: 1)
                            }

                            // Series ordered largest-total behind smallest
                            let ordered = providers.sorted { lhs, rhs in
                                let lSum = periods.reduce(0.0) { $0 + periodValue($1, provider: lhs) }
                                let rSum = periods.reduce(0.0) { $0 + periodValue($1, provider: rhs) }
                                return lSum > rSum
                            }

                            for prov in ordered {
                                let pts: [CGPoint] = periods.enumerated().map { idx, period in
                                    let val = periodValue(period, provider: prov)
                                    let ratio = min(1, max(0, val / max(scale.max, 1e-9)))
                                    let x = periods.count == 1 ? size.width / 2 : CGFloat(idx) * stepX
                                    let y = size.height - CGFloat(ratio) * (size.height - plotTop)
                                    return CGPoint(x: x, y: y)
                                }
                                guard pts.count >= 2 else { continue }
                                let color = UsagePanel.providerColor(prov, scheme: colorScheme)
                                let linePath = Self.monotoneSplinePath(pts)
                                var areaPath = linePath
                                areaPath.addLine(to: CGPoint(x: pts.last!.x, y: size.height))
                                areaPath.addLine(to: CGPoint(x: pts.first!.x, y: size.height))
                                areaPath.closeSubpath()

                                ctx.fill(areaPath, with: .color(color.opacity(0.12)))
                                ctx.stroke(linePath, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            }

                            // Vertical hover crosshair line
                            if let idx = hoverIndex, idx >= 0, idx < periods.count {
                                let x = periods.count == 1 ? size.width / 2 : CGFloat(idx) * stepX
                                var vline = Path()
                                vline.move(to: CGPoint(x: x, y: plotTop))
                                vline.addLine(to: CGPoint(x: x, y: size.height))
                                ctx.stroke(vline, with: .color(Color.secondary.opacity(0.6)), lineWidth: 1)
                            }
                        }

                        // Floating hover tooltip (exact UsageChartTooltip)
                        if let idx = hoverIndex, idx >= 0, idx < periods.count {
                            let period = periods[idx]
                            let tipW: CGFloat = 178
                            let tipH: CGFloat = CGFloat(54 + providers.count * 18)
                            let leftX = hoverPoint.x + 12 + tipW <= w ? hoverPoint.x + 12 : max(4, hoverPoint.x - 12 - tipW)
                            let topY = min(max(4, hoverPoint.y - tipH / 2), max(4, h - tipH - 4))

                            VStack(alignment: .leading, spacing: 4) {
                                Text(UsagePanel.formatPeriodLabel(period.date, isHourly: isHourly))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                ForEach(providers) { prov in
                                    HStack(spacing: 6) {
                                        AgentIconView(agent: prov.agentKind, size: 11)
                                        Text(prov.label)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(format(periodValue(period, provider: prov)))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.primary)
                                    }
                                }
                                Divider().opacity(0.6)
                                HStack {
                                    Text("Total").font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(format(isTokens ? Double(period.totalTokens) : period.costUsd))
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.primary)
                                }
                            }
                            .padding(9)
                            .frame(width: tipW)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(WorkbenchTheme.popoverSurface(for: colorScheme).opacity(0.96))
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.14), radius: 10, y: 3)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 0.9)
                            )
                            .offset(x: leftX, y: topY)
                            .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            guard !periods.isEmpty, w > 0 else { return }
                            hoverPoint = pt
                            let frac = max(0, min(1, pt.x / w))
                            let idx = Int((frac * CGFloat(max(0, periods.count - 1))).rounded())
                            hoverIndex = min(periods.count - 1, max(0, idx))
                        case .ended:
                            hoverIndex = nil
                        }
                    }
                }
                .frame(height: plotHeight)
            }

            // Bottom X-axis labels (start / mid / end)
            HStack {
                Text(periods.first.map { UsagePanel.formatPeriodLabel($0.date, isHourly: isHourly) } ?? "")
                Spacer()
                if periods.count > 2 {
                    Text(UsagePanel.formatPeriodLabel(periods[periods.count / 2].date, isHourly: isHourly))
                    Spacer()
                }
                Text(periods.last.map { UsagePanel.formatPeriodLabel($0.date, isHourly: isHourly) } ?? "")
            }
            .font(.system(size: 10))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .padding(.leading, 56)
        }
    }

    /// Fritsch–Carlson monotone cubic Hermite spline (1:1 port of `smoothCurve` in `UsageProviderChart.tsx`).
    static func monotoneSplinePath(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 1 else { return path }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        let n = points.count
        var dx = [CGFloat](repeating: 0, count: n - 1)
        var slope = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            dx[i] = max(0.001, points[i + 1].x - points[i].x)
            slope[i] = (points[i + 1].y - points[i].y) / dx[i]
        }
        var m = [CGFloat](repeating: 0, count: n)
        m[0] = slope[0]
        m[n - 1] = slope[n - 2]
        for i in 1..<(n - 1) {
            if slope[i - 1] * slope[i] <= 0 {
                m[i] = 0
            } else {
                m[i] = (slope[i - 1] + slope[i]) * 0.5
            }
        }
        // Monotonicity clamping (Fritsch–Carlson)
        for i in 0..<(n - 1) {
            if abs(slope[i]) < 1e-6 {
                m[i] = 0
                m[i + 1] = 0
            } else {
                let a = m[i] / slope[i]
                let b = m[i + 1] / slope[i]
                let s = a * a + b * b
                if s > 9 {
                    let t = 3.0 / sqrt(s)
                    m[i] = t * a * slope[i]
                    m[i + 1] = t * b * slope[i]
                }
            }
        }
        for i in 0..<(n - 1) {
            let h = dx[i]
            let c1 = CGPoint(x: points[i].x + h / 3, y: points[i].y + m[i] * h / 3)
            let c2 = CGPoint(x: points[i + 1].x - h / 3, y: points[i + 1].y - m[i + 1] * h / 3)
            path.addCurve(to: points[i + 1], control1: c1, control2: c2)
        }
        return path
    }
}

// MARK: - 1:1 UsageShareBar (`UsageShareBar.tsx`)

struct T3UsageShareBar: View {
    struct Segment: Identifiable {
        var id: String { label }
        let label: String
        let value: Double
        let shade: Double // ink opacity in foreground
    }

    let title: LocalizedStringKey
    let segments: [Segment]
    let format: (Double) -> String

    var body: some View {
        let visible = segments.filter { $0.value > 0 }
        let total = visible.reduce(0.0) { $0 + $1.value }
        if total > 0 {
            VStack(alignment: .leading, spacing: 9) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)

                GeometryReader { geo in
                    let gap: CGFloat = 2
                    let totalGap = gap * CGFloat(max(0, visible.count - 1))
                    let avail = max(1, geo.size.width - totalGap)
                    HStack(spacing: gap) {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { idx, seg in
                            let frac = seg.value / total
                            let w = max(4, avail * CGFloat(frac))
                            let isFirst = idx == 0
                            let isLast = idx == visible.count - 1
                            UnevenRoundedRectangle(
                                topLeadingRadius: isFirst ? 4 : 1.5,
                                bottomLeadingRadius: isFirst ? 4 : 1.5,
                                bottomTrailingRadius: isLast ? 4 : 1.5,
                                topTrailingRadius: isLast ? 4 : 1.5
                            )
                            .fill(Color.primary.opacity(seg.shade))
                            .frame(width: w, height: 8)
                            .t3Tooltip(verbatim: "\(seg.label) · \(format(seg.value)) · \(UsageEngine.formatPercent(frac))")
                        }
                    }
                }
                .frame(height: 8)

                // Legend
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], alignment: .leading, spacing: 5) {
                    ForEach(visible) { seg in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.primary.opacity(seg.shade))
                                .frame(width: 8, height: 8)
                            Text(seg.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(format(seg.value))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 1:1 Model Detail Modal (`UsageModelDialog.tsx`)

private struct UsageModelDetailSheet: View {
    let model: UsageEngine.ModelTotals
    let summary: UsageEngine.Summary
    let metric: UsagePanel.MetricMode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let isTokens = metric == .tokens
        let modelPeriods: [UsageEngine.PeriodTotals] = summary.periods.map { p in
            let pv = model.byPeriod[p.key] ?? UsageEngine.PeriodValue()
            return UsageEngine.PeriodTotals(
                key: p.key,
                date: p.date,
                totalTokens: pv.totalTokens,
                costUsd: pv.costUsd,
                byProvider: [model.provider: pv]
            )
        }

        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                AgentIconView(agent: model.provider.agentKind, size: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.model)
                        .font(.headline)
                    Text("\(model.provider.label) · \(model.sessions) sessions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .t3Tooltip("Close model details", shortcut: "Esc")
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], alignment: .leading, spacing: 10) {
                stat("Cost", model.isCostUnknown ? String(appLocalized: "Unpriced") : UsageEngine.formatUsd(model.costUsd))
                stat("Processed tokens", UsageEngine.formatTokens(model.totalTokens))
                stat("Cache savings", UsageEngine.formatUsd(model.cacheSavingsUsd))
                if let hit = model.cacheHitRate {
                    stat("Cache hit rate", UsageEngine.formatPercent(hit))
                }
                if let cpm = model.costPerMillionTokens {
                    stat("Effective / 1M", UsageEngine.formatUsd(cpm))
                }
            }

            T3UsageProviderChart(
                periods: modelPeriods,
                providers: [model.provider],
                isHourly: summary.isHourly,
                isTokens: isTokens
            )

            T3UsageShareBar(
                title: "Tokens by type",
                segments: [
                    .init(label: String(appLocalized: "Input"), value: Double(model.tokens.uncachedInputTokens), shade: 0.60),
                    .init(label: String(appLocalized: "Cache read"), value: Double(model.tokens.cachedInputTokens), shade: 0.30),
                    .init(label: String(appLocalized: "Cache write"), value: Double(model.tokens.cacheCreationTokens), shade: 0.72),
                    .init(label: String(appLocalized: "Output"), value: Double(model.tokens.outputTokens), shade: 1.00),
                ],
                format: { UsageEngine.formatTokens(Int64($0.rounded())) }
            )
        }
        .padding(20)
        .frame(width: 580)
    }

    private func stat(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit())
        }
    }
}

private struct HoverRowButtonStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovered || configuration.isPressed ? Color.primary.opacity(0.05) : Color.clear)
            .onHover { hovered = $0 }
    }
}
