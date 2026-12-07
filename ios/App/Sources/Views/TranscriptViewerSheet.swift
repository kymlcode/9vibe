import SwiftUI
import UIKit
import VibeTransport

/// Full searchable conversation transcript & terminal scrollback reader (Stage 6).
/// Displays structured AI turns (`user`, `assistant`, `thinking`, `tool`) when backed by an agent CLI transcript
/// store, or clean ANSI-stripped terminal log sections otherwise, with instant search, role filters, per-item copy,
/// and full plain-text sharing.
struct TranscriptViewerSheet: View {
    enum RoleFilter: String, CaseIterable, Identifiable {
        case all
        case user
        case assistant
        case tool
        case thinking

        var id: String { rawValue }
    }

    let pane: TerminalPane
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var transcript: TerminalSession.SessionTranscript?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchQuery = ""
    @State private var roleFilter: RoleFilter = .all
    @State private var expandedIDs: Set<Int> = []
    @State private var copiedItemID: Int?
    @State private var copyFlashTask: Task<Void, Never>?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var hasStructuredRoles: Bool {
        guard let items = transcript?.items else { return false }
        return items.contains { $0.role != .terminal }
    }

    private var filteredItems: [TerminalSession.TranscriptItem] {
        guard let items = transcript?.items else { return [] }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            switch roleFilter {
            case .all: break
            case .user: if item.role != .user { return false }
            case .assistant: if item.role != .assistant { return false }
            case .tool: if item.role != .tool { return false }
            case .thinking: if item.role != .thinking { return false }
            }
            guard !q.isEmpty else { return true }
            if item.text.localizedCaseInsensitiveContains(q) { return true }
            if let t = item.title, t.localizedCaseInsensitiveContains(q) { return true }
            if let d = item.detail, d.localizedCaseInsensitiveContains(q) { return true }
            return false
        }
    }

    private var exportPlainText: String {
        guard let transcript else { return "" }
        return transcript.items.map { item in
            let header: String = switch item.role {
            case .user: "[User]"
            case .assistant: "[Assistant]"
            case .thinking: "[Thinking]"
            case .tool: "[Tool\(item.title.map { ": \($0)" } ?? "")]"
            case .terminal: "[Terminal]"
            }
            var parts = [header]
            if !item.text.isEmpty { parts.append(item.text) }
            if let detail = item.detail, !detail.isEmpty { parts.append(detail) }
            return parts.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if loading {
                VStack(spacing: 12) {
                    Spacer()
                    TaoGeometricLoader(size: .large)
                    Text("Loading full transcript…")
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30))
                        .foregroundStyle(theme.swiftUIMuted)
                    Text(verbatim: errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("Retry") { Task { await loadTranscript() } }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.swiftUIAccent)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                searchAndFilterBar
                itemsBody
            }
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .environment(\.colorScheme, theme.isLight ? .light : .dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transcript-viewer-sheet")
        .task { await loadTranscript() }
        .onDisappear {
            copyFlashTask?.cancel()
            copyFlashTask = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: transcript?.title.isEmpty == false ? (transcript?.title ?? title) : title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let agent = transcript?.agent, !agent.isEmpty {
                        Text(verbatim: agent.capitalized)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(theme.swiftUIAccent.opacity(0.14), in: Capsule())
                    }
                    if let t = transcript {
                        Text(t.source == .transcript ? "Conversation transcript" : "Terminal scrollback")
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                        Text(verbatim: "· \(t.items.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                }
            }
            Spacer(minLength: 4)
            if !exportPlainText.isEmpty {
                ShareLink(item: exportPlainText, subject: Text(verbatim: title)) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .frame(width: 30, height: 30)
                        .background(theme.swiftUISurfaceElevated, in: Circle())
                }
                .accessibilityLabel("Share")
                .accessibilityIdentifier("transcript-share")
            }
            Button { Task { await loadTranscript() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(width: 30, height: 30)
                    .background(theme.swiftUISurfaceElevated, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("transcript-refresh")

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 30, height: 30)
                    .background(theme.swiftUISurfaceElevated, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("transcript-close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(theme.swiftUISurface)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private var searchAndFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(theme.swiftUIMuted)
                TextField("Search transcript…", text: $searchQuery)
                    .font(.subheadline)
                    .foregroundStyle(theme.swiftUIForeground)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("transcript-search-input")
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))

            if hasStructuredRoles {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip(.all, title: "All")
                        filterChip(.user, title: "User")
                        filterChip(.assistant, title: "Assistant")
                        filterChip(.tool, title: "Tools")
                        filterChip(.thinking, title: "Thinking")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.swiftUIBackground)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private func filterChip(_ value: RoleFilter, title: LocalizedStringKey) -> some View {
        let selected = roleFilter == value
        return Button { roleFilter = value } label: {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : theme.swiftUIForeground)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.clear : theme.swiftUIBorder, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transcript-filter-\(value.rawValue)")
    }

    @ViewBuilder
    private var itemsBody: some View {
        let items = filteredItems
        if items.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(theme.swiftUIMuted)
                Text(searchQuery.isEmpty ? "No transcript entries yet" : "No matching entries")
                    .font(.subheadline)
                    .foregroundStyle(theme.swiftUIMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if transcript?.truncated == true {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.caption)
                            Text("Showing the latest \(transcript?.items.count ?? 0) of \(transcript?.totalCount ?? 0) entries.")
                                .font(.caption)
                        }
                        .foregroundStyle(theme.swiftUIMuted)
                        .padding(.horizontal, 4)
                    }

                    ForEach(items) { item in
                        itemCard(item)
                    }
                }
                .padding(14)
            }
            .accessibilityIdentifier("transcript-list")
        }
    }

    private func itemCard(_ item: TerminalSession.TranscriptItem) -> some View {
        let isCollapsible = item.role == .thinking || (item.role == .tool && (item.detail?.isEmpty == false || item.text.count > 220))
        let isExpanded = !isCollapsible || expandedIDs.contains(item.id)
        let roleColor = color(for: item.role)
        let isCopied = copiedItemID == item.id

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon(for: item.role))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(roleColor)
                Text(label(for: item.role))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(roleColor)
                if let itemTitle = item.title, !itemTitle.isEmpty {
                    Text(verbatim: itemTitle)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isCollapsible {
                    Button {
                        if expandedIDs.contains(item.id) { expandedIDs.remove(item.id) }
                        else { expandedIDs.insert(item.id) }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    copyItem(item)
                } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isCopied ? theme.swiftUIAccent : theme.swiftUIMuted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy")
            }

            if isExpanded {
                if !item.text.isEmpty {
                    Text(verbatim: item.text)
                        .font(item.role == .terminal || item.role == .tool ? .system(.footnote, design: .monospaced) : .subheadline)
                        .foregroundStyle(item.role == .thinking ? theme.swiftUIMuted : theme.swiftUIForeground)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let detail = item.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(theme.swiftUIMuted)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            } else {
                Text(verbatim: item.text.isEmpty ? (item.detail ?? "") : item.text)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(cardBackground(for: item.role), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(item.role == .user ? theme.swiftUIAccent.opacity(0.35) : theme.swiftUIBorder, lineWidth: 0.9)
        )
    }

    private func cardBackground(for role: TerminalSession.TranscriptItem.Role) -> Color {
        switch role {
        case .user: theme.swiftUIAccent.opacity(theme.isLight ? 0.08 : 0.14)
        case .assistant: theme.swiftUISurfaceElevated
        case .thinking: theme.swiftUISurface
        case .tool: theme.swiftUISurface
        case .terminal: theme.swiftUISurfaceElevated
        }
    }

    private func color(for role: TerminalSession.TranscriptItem.Role) -> Color {
        switch role {
        case .user: theme.swiftUIAccent
        case .assistant: .green
        case .thinking: .purple
        case .tool: .orange
        case .terminal: theme.swiftUIMuted
        }
    }

    private func icon(for role: TerminalSession.TranscriptItem.Role) -> String {
        switch role {
        case .user: "person.fill"
        case .assistant: "sparkles"
        case .thinking: "brain"
        case .tool: "wrench.and.screwdriver"
        case .terminal: "terminal"
        }
    }

    private func label(for role: TerminalSession.TranscriptItem.Role) -> LocalizedStringKey {
        switch role {
        case .user: "User"
        case .assistant: "Assistant"
        case .thinking: "Thinking"
        case .tool: "Tool"
        case .terminal: "Terminal"
        }
    }

    private func copyItem(_ item: TerminalSession.TranscriptItem) {
        var parts: [String] = []
        if !item.text.isEmpty { parts.append(item.text) }
        if let detail = item.detail, !detail.isEmpty { parts.append(detail) }
        let payload = parts.joined(separator: "\n")
        guard !payload.isEmpty else { return }
        UIPasteboard.general.string = payload
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        copiedItemID = item.id
        copyFlashTask?.cancel()
        copyFlashTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            copiedItemID = nil
        }
    }

    private func loadTranscript() async {
        loading = true
        errorMessage = nil
        do {
            transcript = try await pane.fetchTranscript(maxItems: 500)
        } catch {
            errorMessage = String(appLocalized: "Couldn't load transcript.")
        }
        loading = false
    }
}
