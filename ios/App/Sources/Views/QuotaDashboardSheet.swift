import SwiftUI
import VibeTransport

/// Full Cost & Tokens AI usage statistics (`usage:get`) + host runtime status/control sheet,
/// matching the macOS Workbench and Dashboard Usage panels (Cost / Tokens, 24h / 7d / 30d / All,
/// smooth monotone area chart, Totals, Share bar, Model & Day/Hour breakdown).
struct QuotaDashboardSheet: View {
    enum WindowPreset: Int, CaseIterable, Identifiable {
        case day1 = 1
        case days7 = 7
        case days30 = 30
        case all = 3650

        var id: Int { rawValue }
        var shortLabel: String {
            switch self {
            case .day1: "24h"
            case .days7: "7d"
            case .days30: "30d"
            case .all: String(appLocalized: "All")
            }
        }
    }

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

    let initialSession: HostSession
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var selectedComputerID: UUID
    @State private var window: WindowPreset = .days7
    @State private var metric: MetricMode = .cost
    @State private var breakdown: BreakdownTab = .model

    @State private var summary: RemoteUsage.Summary?
    @State private var loading = false
    @State private var errorMessage: String?

    @State private var togglingArtifact = false
    @State private var confirmRestartHost = false
    @State private var hostActionNotice: String?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(initialSession: HostSession) {
        self.initialSession = initialSession
        _selectedComputerID = State(initialValue: initialSession.profile.id)
    }

    private var connectedSessions: [HostSession] {
        app.profiles.compactMap { p in
            guard let s = app.sessions[p.id], s.phase == .connected else { return nil }
            return s
        }
    }

    private var activeSession: HostSession {
        if let found = connectedSessions.first(where: { $0.profile.id == selectedComputerID }) {
            return found
        }
        return initialSession
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if connectedSessions.count > 1 {
                        computerPicker
                    }

                    usageControlsRow

                    usageContentSection

                    hostStatusSection
                }
                .padding(16)
            }
            .background(theme.swiftUIBackground)
            .navigationTitle("Usage & Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await loadUsage(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loading)
                    .accessibilityLabel("Refresh")
                    .accessibilityIdentifier("quota-refresh")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("quota-close")
                }
            }
            .confirmationDialog(
                "Restart TAO host on \(activeSession.profile.name)?",
                isPresented: $confirmRestartHost,
                titleVisibility: .visible
            ) {
                Button("Restart host", role: .destructive) {
                    do {
                        try activeSession.requestHostRestart()
                        hostActionNotice = String(appLocalized: "Restart requested — running terminals stay alive in the PTY daemon.")
                    } catch {
                        hostActionNotice = error.localizedDescription
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Restarts the TAO host process without closing your running PTY daemon terminals.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-dashboard-sheet")
        .task(id: "\(selectedComputerID.uuidString)-\(window.rawValue)") {
            await loadUsage(force: false)
        }
    }

    // MARK: - Computer & Filter Controls

    private var computerPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(connectedSessions, id: \.profile.id) { s in
                    let selected = s.profile.id == activeSession.profile.id
                    Button {
                        selectedComputerID = s.profile.id
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color.green).frame(width: 6, height: 6)
                            Text(verbatim: s.profile.name)
                                .font(.caption.weight(selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? .white : theme.swiftUIForeground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(selected ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: Capsule())
                        .overlay(Capsule().strokeBorder(selected ? Color.clear : theme.swiftUIBorder, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var usageControlsRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(WindowPreset.allCases) { preset in
                    let active = window == preset
                    Button {
                        window = preset
                    } label: {
                        Text(preset.shortLabel)
                            .font(.caption.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? theme.swiftUIForeground : theme.swiftUIMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(active ? theme.swiftUIForeground.opacity(0.11) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                ForEach(MetricMode.allCases) { mode in
                    let active = metric == mode
                    Button {
                        metric = mode
                    } label: {
                        Text(mode.label)
                            .font(.caption.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? theme.swiftUIForeground : theme.swiftUIMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(active ? theme.swiftUIForeground.opacity(0.11) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
        }
    }

    // MARK: - Cost & Tokens Statistics

    @ViewBuilder
    private var usageContentSection: some View {
        if let errorMessage, summary == nil {
            VStack(alignment: .leading, spacing: 6) {
                Label("Could not load usage statistics", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(verbatim: errorMessage)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
        } else if let summary {
            let isTokens = metric == .tokens
            let rankedProviders = summary.providers.sorted {
                isTokens ? ($0.totalTokens > $1.totalTokens) : ($0.costUsd > $1.costUsd)
            }
            let activeProviderIds = rankedProviders.map(\.provider)

            VStack(alignment: .leading, spacing: 14) {
                heroCard(summary: summary, rankedProviders: rankedProviders, isTokens: isTokens)
                trendChartCard(summary: summary, providers: activeProviderIds, isTokens: isTokens)
                totalsCard(summary: summary)
                if summary.totalTokens > 0 {
                    shareBarCard(summary: summary, isTokens: isTokens)
                }
                breakdownCard(summary: summary, isTokens: isTokens)
            }
        } else {
            HStack(spacing: 10) {
                TaoGeometricLoader(size: .small)
                Text("Scanning CLI usage on \(activeSession.profile.name)…")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
        }
    }

    private func heroCard(
        summary: RemoteUsage.Summary,
        rankedProviders: [RemoteUsage.ProviderTotals],
        isTokens: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isTokens ? RemoteUsage.formatTokens(summary.totalTokens) : RemoteUsage.formatUsd(summary.costUsd))
                        .font(.system(size: 30, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.swiftUIForeground)
                    Text(String(appLocalized: "\(summary.sessions) sessions") + (isTokens ? "" : " · " + String(appLocalized: "API estimate")))
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                }
                Spacer()
                if loading {
                    TaoGeometricLoader(size: .mini)
                } else {
                    Text(verbatim: Self.updatedLabel(summary.generatedAt))
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                }
            }

            if rankedProviders.isEmpty {
                Text("No CLI usage recorded in this window.")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(rankedProviders) { p in
                        let share = isTokens ? p.tokenShare : p.costShare
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(Self.providerColor(p.provider, isLight: theme.isLight))
                                    .frame(width: 7.5, height: 7.5)
                                providerIcon(p.provider, size: 15)
                                Text(verbatim: p.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.swiftUIForeground)
                                    .lineLimit(1)
                                Text(String(appLocalized: "\(p.sessions) sessions"))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(isTokens ? RemoteUsage.formatTokens(p.totalTokens) : RemoteUsage.formatUsd(p.costUsd))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(theme.swiftUIForeground)
                            }
                            Text(isTokens
                                 ? String(appLocalized: "\(RemoteUsage.formatPercent(share)) of tokens · \(RemoteUsage.formatUsd(p.costUsd))")
                                 : String(appLocalized: "\(RemoteUsage.formatPercent(share)) of cost · \(RemoteUsage.formatTokens(p.totalTokens)) tokens"))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                        .accessibilityIdentifier("quota-provider-\(p.provider)")
                    }
                }
            }
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private func trendChartCard(
        summary: RemoteUsage.Summary,
        providers: [String],
        isTokens: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.isHourly
                 ? (isTokens ? "Hourly processed tokens" : "Hourly cost")
                 : (isTokens ? "Daily processed tokens" : "Daily cost"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.swiftUIMuted)

            IOSUsageProviderChart(
                periods: summary.periods,
                providers: providers,
                isHourly: summary.isHourly,
                isTokens: isTokens,
                theme: theme
            )
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private func totalsCard(summary: RemoteUsage.Summary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Totals")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.swiftUIMuted)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], alignment: .leading, spacing: 12) {
                metricCell(label: "Processed tokens", value: RemoteUsage.formatTokens(summary.totalTokens))
                metricCell(label: "Cached input", value: RemoteUsage.formatTokens(summary.tokens.cachedInputTokens))
                metricCell(label: "Uncached input", value: RemoteUsage.formatTokens(summary.tokens.uncachedInputTokens))
                metricCell(label: "Output", value: RemoteUsage.formatTokens(summary.tokens.outputTokens))
                metricCell(label: "Cache savings", value: RemoteUsage.formatUsd(summary.cacheSavingsUsd))
            }
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private func metricCell(label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(theme.swiftUIMuted)
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.swiftUIForeground)
        }
    }

    private func shareBarCard(summary: RemoteUsage.Summary, isTokens: Bool) -> some View {
        let segments: [(label: String, value: Double, shade: Double)] = isTokens ? [
            (String(appLocalized: "Input"), Double(summary.tokens.uncachedInputTokens), 0.60),
            (String(appLocalized: "Cache read"), Double(summary.tokens.cachedInputTokens), 0.30),
            (String(appLocalized: "Cache write"), Double(summary.tokens.cacheCreationTokens), 0.72),
            (String(appLocalized: "Output"), Double(summary.tokens.outputTokens), 1.00),
        ] : [
            (String(appLocalized: "Input"), summary.categoryCost.input, 0.60),
            (String(appLocalized: "Cache read"), summary.categoryCost.cacheRead, 0.30),
            (String(appLocalized: "Cache write"), summary.categoryCost.cacheWrite, 0.72),
            (String(appLocalized: "Output"), summary.categoryCost.output, 1.00),
            (String(appLocalized: "Other"), summary.categoryCost.unsplit >= 0.005 ? summary.categoryCost.unsplit : 0, 0.44),
        ]
        let visible = segments.filter { $0.value > 0 }
        let total = visible.reduce(0.0) { $0 + $1.value }
        let format: (Double) -> String = isTokens
            ? { RemoteUsage.formatTokens(Int64($0.rounded())) }
            : { RemoteUsage.formatUsd($0) }

        return Group {
            if total > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Text(isTokens ? "Tokens by type" : "Cost by type")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIMuted)

                    GeometryReader { geo in
                        let gap: CGFloat = 2
                        let totalGap = gap * CGFloat(max(0, visible.count - 1))
                        let avail = max(1, geo.size.width - totalGap)
                        HStack(spacing: gap) {
                            ForEach(Array(visible.enumerated()), id: \.offset) { idx, seg in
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
                                .fill(theme.swiftUIForeground.opacity(seg.shade))
                                .frame(width: w, height: 8)
                            }
                        }
                    }
                    .frame(height: 8)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], alignment: .leading, spacing: 6) {
                        ForEach(Array(visible.enumerated()), id: \.offset) { _, seg in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(theme.swiftUIForeground.opacity(seg.shade))
                                    .frame(width: 8, height: 8)
                                Text(verbatim: seg.label)
                                    .font(.caption2)
                                    .foregroundStyle(theme.swiftUIMuted)
                                Text(verbatim: format(seg.value))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(theme.swiftUIForeground)
                            }
                        }
                    }
                }
                .padding(14)
                .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
            }
        }
    }

    private func breakdownCard(summary: RemoteUsage.Summary, isTokens: Bool) -> some View {
        let models = isTokens
            ? summary.models.sorted { $0.totalTokens > $1.totalTokens || ($0.totalTokens == $1.totalTokens && $0.costUsd > $1.costUsd) }
            : summary.models
        let peak: Double = models.reduce(0.0) { acc, m in
            max(acc, isTokens ? Double(m.totalTokens) : m.costUsd)
        }
        let nonEmptyPeriods = summary.periods.reversed().filter { $0.totalTokens > 0 || $0.costUsd > 0 }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Breakdown")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                Spacer()
                HStack(spacing: 2) {
                    breakdownButton("Model", tab: .model)
                    breakdownButton(summary.isHourly ? "Hour" : "Day", tab: .time)
                }
                .padding(2)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if breakdown == .model {
                if models.isEmpty {
                    Text("No activity in this window.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(models.prefix(15).enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                theme.swiftUIBorder.frame(height: 0.5)
                            }
                            let val = isTokens ? Double(item.totalTokens) : item.costUsd
                            let ratio = (val > 0 && peak > 0) ? min(1, val / peak) : 0
                            let share = isTokens ? item.tokenShare : (item.isCostUnknown ? nil : item.costShare)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 7) {
                                    Text(verbatim: "\(idx + 1)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(theme.swiftUIMuted)
                                        .frame(width: 18, alignment: .leading)
                                    providerIcon(item.provider, size: 14)
                                    Text(verbatim: item.model)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(theme.swiftUIForeground)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(item.isCostUnknown ? String(appLocalized: "Unpriced") : RemoteUsage.formatUsd(item.costUsd))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(item.isCostUnknown ? theme.swiftUIMuted : theme.swiftUIForeground)
                                }
                                HStack(spacing: 8) {
                                    GeometryReader { g in
                                        Capsule()
                                            .fill(Self.providerColor(item.provider, isLight: theme.isLight))
                                            .frame(width: max(6, g.size.width * ratio), height: 3)
                                    }
                                    .frame(height: 3)
                                    .padding(.leading, 25)
                                    Text(verbatim: [
                                        share.map(RemoteUsage.formatPercent),
                                        RemoteUsage.formatTokens(item.totalTokens)
                                    ].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(theme.swiftUIMuted)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            } else {
                if nonEmptyPeriods.isEmpty {
                    Text("No activity in this window.")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(nonEmptyPeriods.prefix(30).enumerated()), id: \.element.id) { idx, period in
                            if idx > 0 {
                                theme.swiftUIBorder.frame(height: 0.5)
                            }
                            HStack(spacing: 8) {
                                Text(verbatim: Self.formatPeriodLabel(period.date, isHourly: summary.isHourly))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(theme.swiftUIForeground)
                                Spacer()
                                Text(verbatim: RemoteUsage.formatUsd(period.costUsd))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(theme.swiftUIForeground)
                                Text(verbatim: RemoteUsage.formatTokens(period.totalTokens))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .frame(width: 60, alignment: .trailing)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
    }

    private func breakdownButton(_ title: LocalizedStringKey, tab: BreakdownTab) -> some View {
        let active = breakdown == tab
        return Button { breakdown = tab } label: {
            Text(title)
                .font(.caption2.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? theme.swiftUIForeground : theme.swiftUIMuted)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(active ? theme.swiftUIForeground.opacity(0.11) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Host Runtime Controls

    private var hostStatusSection: some View {
        let info = activeSession.hostServerInfo

        return VStack(alignment: .leading, spacing: 10) {
            Text("Host runtime")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.swiftUIMuted)

            VStack(spacing: 0) {
                infoRow(label: "Computer", value: activeSession.profile.name)
                theme.swiftUIBorder.frame(height: 0.5).padding(.leading, 14)
                infoRow(label: "Platform", value: info?.platformLabel ?? "—")
                theme.swiftUIBorder.frame(height: 0.5).padding(.leading, 14)
                infoRow(label: "Host version", value: info?.version.map { "v\($0)" } ?? "—")
                theme.swiftUIBorder.frame(height: 0.5).padding(.leading, 14)
                infoRow(label: "PTY daemon", value: (info?.daemonMode == true) ? String(appLocalized: "Persistent") : String(appLocalized: "Buffer"))

                if let info {
                    theme.swiftUIBorder.frame(height: 0.5).padding(.leading, 14)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Artifact MCP bridge")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.swiftUIForeground)
                            Text("Expose rich preview artifacts to installed AI CLIs on next launch.")
                                .font(.caption2)
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                        Spacer(minLength: 8)
                        if togglingArtifact {
                            TaoGeometricLoader(size: .mini)
                        } else {
                            Toggle("", isOn: Binding(
                                get: { info.artifactEnabled },
                                set: { next in
                                    Task {
                                        togglingArtifact = true
                                        defer { togglingArtifact = false }
                                        do {
                                            _ = try await activeSession.setArtifactEnabled(next)
                                        } catch {
                                            hostActionNotice = error.localizedDescription
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                            .tint(theme.swiftUIAccent)
                            .accessibilityLabel("Artifact MCP bridge")
                            .accessibilityIdentifier("host-artifact-toggle")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                theme.swiftUIBorder.frame(height: 0.5).padding(.leading, 14)
                Button {
                    confirmRestartHost = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Restart host agent")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("host-restart-button")
            }
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))

            if let hostActionNotice {
                Text(verbatim: hostActionNotice)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIAccent)
            }
        }
    }

    private func infoRow(label: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(theme.swiftUIForeground)
            Spacer()
            Text(verbatim: value)
                .font(.subheadline.monospaced())
                .foregroundStyle(theme.swiftUIMuted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Helpers

    @ViewBuilder
    private func providerIcon(_ provider: String, size: CGFloat) -> some View {
        let kind = AgentKind.from(agent: provider)
        if kind != .terminal {
            AgentIconView(kind: kind, size: size)
        } else {
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.8, weight: .semibold))
                .foregroundStyle(Self.providerColor(provider, isLight: theme.isLight))
                .frame(width: size, height: size)
        }
    }

    static func providerColor(_ provider: String, isLight: Bool) -> Color {
        switch provider.lowercased() {
        case "claude": Color(red: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0)
        case "codex": isLight ? .black : .white
        case "antigravity": Color(red: 0x8C / 255.0, green: 0x7B / 255.0, blue: 0xD1 / 255.0)
        case "opencode": Color(red: 0x5B / 255.0, green: 0x9B / 255.0, blue: 0xBD / 255.0)
        case "cursor": Color(red: 0x8B / 255.0, green: 0x8B / 255.0, blue: 0x8B / 255.0)
        case "grok": (isLight ? Color.black : Color.white).opacity(0.72)
        case "gemini": Color(red: 0x42 / 255.0, green: 0x85 / 255.0, blue: 0xF4 / 255.0)
        case "kimi": Color(red: 0x14 / 255.0, green: 0xB8 / 255.0, blue: 0xA6 / 255.0)
        default: .secondary
        }
    }

    static func formatPeriodLabel(_ date: Date, isHourly: Bool) -> String {
        let f = DateFormatter()
        f.dateFormat = isHourly ? "HH:00" : "MMM d"
        return f.string(from: date)
    }

    private func loadUsage(force: Bool) async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            summary = try await activeSession.usage.fetch(windowDays: window.rawValue, force: force)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func updatedLabel(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 10 { return String(appLocalized: "Just updated") }
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m"
    }
}

// MARK: - Smooth Monotone Area Chart (1:1 port of Mac T3UsageProviderChart)

private struct IOSUsageProviderChart: View {
    let periods: [RemoteUsage.PeriodTotals]
    let providers: [String]
    let isHourly: Bool
    let isTokens: Bool
    let theme: AppTheme

    @State private var selectedIndex: Int? = nil

    private func format(_ v: Double) -> String {
        isTokens ? RemoteUsage.formatTokens(Int64(v.rounded())) : RemoteUsage.formatUsd(v)
    }

    private func periodValue(_ p: RemoteUsage.PeriodTotals, provider: String) -> Double {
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
        let plotHeight: CGFloat = 156
        let plotTop: CGFloat = 8

        VStack(alignment: .leading, spacing: 6) {
            if let idx = selectedIndex, idx >= 0, idx < periods.count {
                let period = periods[idx]
                HStack(spacing: 8) {
                    Text(verbatim: QuotaDashboardSheet.formatPeriodLabel(period.date, isHourly: isHourly))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    Text(verbatim: format(isTokens ? Double(period.totalTokens) : period.costUsd))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(theme.swiftUIForeground)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            HStack(spacing: 6) {
                ZStack(alignment: .trailing) {
                    if scale.labeled {
                        ForEach(Array(scale.ticks.enumerated()), id: \.offset) { _, tick in
                            let ratio = tick / max(scale.max, 1e-9)
                            let y = plotHeight - CGFloat(ratio) * (plotHeight - plotTop)
                            Text(tick == 0 ? "0" : format(tick))
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(theme.swiftUIMuted)
                                .position(x: 21, y: y)
                        }
                    }
                }
                .frame(width: 42, height: plotHeight)

                GeometryReader { geo in
                    let w = geo.size.width
                    let stepX = periods.count < 2 ? 0 : w / CGFloat(periods.count - 1)

                    Canvas { ctx, size in
                        for tick in scale.ticks {
                            let ratio = tick / max(scale.max, 1e-9)
                            let y = size.height - CGFloat(ratio) * (size.height - plotTop)
                            var grid = Path()
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                            ctx.stroke(grid, with: .color(theme.swiftUIForeground.opacity(0.08)), lineWidth: 1)
                        }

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
                            let color = QuotaDashboardSheet.providerColor(prov, isLight: theme.isLight)
                            let linePath = Self.monotoneSplinePath(pts)
                            var areaPath = linePath
                            areaPath.addLine(to: CGPoint(x: pts.last!.x, y: size.height))
                            areaPath.addLine(to: CGPoint(x: pts.first!.x, y: size.height))
                            areaPath.closeSubpath()

                            ctx.fill(areaPath, with: .color(color.opacity(0.14)))
                            ctx.stroke(linePath, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        }

                        if let idx = selectedIndex, idx >= 0, idx < periods.count {
                            let x = periods.count == 1 ? size.width / 2 : CGFloat(idx) * stepX
                            var vline = Path()
                            vline.move(to: CGPoint(x: x, y: plotTop))
                            vline.addLine(to: CGPoint(x: x, y: size.height))
                            ctx.stroke(vline, with: .color(theme.swiftUIMuted.opacity(0.7)), lineWidth: 1)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard !periods.isEmpty, w > 0 else { return }
                                let frac = max(0, min(1, value.location.x / w))
                                let idx = Int((frac * CGFloat(max(0, periods.count - 1))).rounded())
                                selectedIndex = min(periods.count - 1, max(0, idx))
                            }
                            .onEnded { _ in
                                selectedIndex = nil
                            }
                    )
                }
                .frame(height: plotHeight)
            }

            HStack {
                Text(periods.first.map { QuotaDashboardSheet.formatPeriodLabel($0.date, isHourly: isHourly) } ?? "")
                Spacer()
                if periods.count > 2 {
                    Text(QuotaDashboardSheet.formatPeriodLabel(periods[periods.count / 2].date, isHourly: isHourly))
                    Spacer()
                }
                Text(periods.last.map { QuotaDashboardSheet.formatPeriodLabel($0.date, isHourly: isHourly) } ?? "")
            }
            .font(.system(size: 9.5))
            .textCase(.uppercase)
            .foregroundStyle(theme.swiftUIMuted)
            .padding(.leading, 48)
        }
    }

    private static func monotoneSplinePath(_ points: [CGPoint]) -> Path {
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
            m[i] = slope[i - 1] * slope[i] <= 0 ? 0 : (slope[i - 1] + slope[i]) * 0.5
        }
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
