import SwiftUI
import VibeTransport

/// Global search sheet across live terminals and all-project AI agent conversations (`searchAgentSessions`)
/// on every connected computer.
struct GlobalSessionSearchSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var remoteHits: [RemoteHit] = []
    @State private var truncated = false
    @State private var searching = false
    @State private var searchError: String?
    @State private var resumingID: String?
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private struct LiveHit: Identifiable {
        var id: String { "\(profile.id.uuidString):\(terminal.id)" }
        let profile: HostProfile
        let session: HostSession
        let terminal: TerminalSession.Summary
    }

    private struct RemoteHit: Identifiable {
        var id: String { "\(profile.id.uuidString):\(item.id)" }
        let profile: HostProfile
        let session: HostSession
        let item: TerminalSession.AgentHistoryItem
    }

    private var connectedPairs: [(profile: HostProfile, session: HostSession)] {
        app.profiles.compactMap { profile in
            guard let session = app.sessions[profile.id], session.phase == .connected else { return nil }
            return (profile, session)
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var liveMatches: [LiveHit] {
        let needle = trimmedQuery.lowercased()
        guard !needle.isEmpty else { return [] }
        var out: [LiveHit] = []
        for (profile, session) in connectedPairs {
            for t in session.terminals {
                let title = HostSession.displayTitle(hostName: t.name, oscTitle: nil, agent: t.agent)
                if title.lowercased().contains(needle)
                    || (t.cwd?.lowercased().contains(needle) == true)
                    || (t.workspacePath?.lowercased().contains(needle) == true)
                    || (t.agent?.lowercased().contains(needle) == true) {
                    out.append(LiveHit(profile: profile, session: session, terminal: t))
                }
            }
        }
        return out
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                Divider().overlay(theme.swiftUIBorder)
                content
            }
            .background(theme.swiftUIBackground)
            .navigationTitle("Search sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("global-search-close")
                }
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                fieldFocused = true
            }
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
        .onChange(of: query) { _, newValue in
            scheduleSearch(for: newValue)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.swiftUIMuted)
            TextField("Search conversations & terminals…", text: $query)
                .font(.system(size: 15))
                .foregroundStyle(theme.swiftUIForeground)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($fieldFocused)
                .onSubmit { triggerSearchNow(for: query) }
                .accessibilityIdentifier("global-search-input")
            if !query.isEmpty {
                Button {
                    query = ""
                    remoteHits = []
                    truncated = false
                    searchError = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.swiftUIMuted)
                }
                .buttonStyle(.plain)
            }
            if searching {
                TaoGeometricLoader(size: .small)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.swiftUISurface)
    }

    @ViewBuilder
    private var content: some View {
        if connectedPairs.isEmpty {
            emptyPlaceholder(
                symbol: "desktopcomputer",
                title: "No connected computer",
                detail: String(appLocalized: "Connect to a computer first to search sessions across projects.")
            )
        } else if trimmedQuery.isEmpty {
            emptyPlaceholder(
                symbol: "text.magnifyingglass",
                title: "Search across all projects",
                detail: String(appLocalized: "Find live terminals and past Claude, Codex, Antigravity or OpenCode conversations by topic, prompt, or folder.")
            )
        } else if trimmedQuery.count < 2 && liveMatches.isEmpty {
            emptyPlaceholder(
                symbol: "character.cursor.ibeam",
                title: "Type at least 2 characters",
                detail: String(appLocalized: "Keep typing to search transcripts across every project directory.")
            )
        } else if !searching && liveMatches.isEmpty && remoteHits.isEmpty {
            emptyPlaceholder(
                symbol: "magnifyingglass",
                title: "No matching sessions",
                detail: searchError ?? String(appLocalized: "Try another keyword from the conversation or folder name.")
            )
        } else {
            List {
                if !liveMatches.isEmpty {
                    Section("Live terminals") {
                        ForEach(liveMatches) { hit in
                            liveRow(hit)
                        }
                    }
                    .listRowBackground(theme.swiftUISurfaceElevated)
                }

                if !remoteHits.isEmpty {
                    Section {
                        ForEach(remoteHits) { hit in
                            remoteRow(hit)
                        }
                    } header: {
                        HStack {
                            Text("All project conversations")
                            Spacer()
                            if truncated {
                                Text("Top matches")
                                    .font(.caption2)
                                    .foregroundStyle(theme.swiftUIMuted)
                            }
                        }
                    }
                    .listRowBackground(theme.swiftUISurfaceElevated)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("global-search-results")
        }
    }

    private func emptyPlaceholder(symbol: String, title: LocalizedStringKey, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(theme.swiftUIMuted)
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.swiftUIForeground)
            Text(detail)
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func liveRow(_ hit: LiveHit) -> some View {
        let status = hit.session.agentStatus(for: hit.terminal.id)
        let title = HostSession.displayTitle(hostName: hit.terminal.name, oscTitle: nil, agent: hit.terminal.agent)
        let kind = AgentKind.from(agent: hit.terminal.agent ?? status?.tool, title: hit.terminal.name)

        return Button {
            dismiss()
            app.openTerminal(hit.terminal.id, on: hit.profile, workspaceFolderID: hit.terminal.workspaceId)
        } label: {
            HStack(spacing: 10) {
                AgentStatusDot(state: status?.state, size: 7)
                AgentIconView(kind: kind, size: 17)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if connectedPairs.count > 1 {
                            Text(verbatim: hit.profile.name)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.swiftUIAccent)
                        }
                        if let path = Self.shortPath(hit.terminal.cwd ?? hit.terminal.workspacePath) {
                            Text(verbatim: path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(theme.swiftUIMuted)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                AgentStatusBadge(state: status?.state, compact: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("global-search-live-\(hit.terminal.id)")
    }

    private func remoteRow(_ hit: RemoteHit) -> some View {
        let item = hit.item
        let kind = AgentKind.from(agent: item.agent, title: item.title)
        let isBusy = resumingID == hit.id
        let isTmux = item.agent == "tmux"

        return Button {
            guard !isBusy else { return }
            resumingID = hit.id
            Task {
                defer { resumingID = nil }
                let matchingWorkspace = hit.session.workspaces.first { ws in
                    guard let wsPath = ws.path, let cwd = item.cwd else { return false }
                    return cwd == wsPath || cwd.hasPrefix(wsPath + "/")
                }
                if let opened = await hit.session.resumeHistoryItem(
                    item,
                    workspaceId: matchingWorkspace?.id,
                    cwd: item.cwd ?? matchingWorkspace?.path
                ) {
                    dismiss()
                    app.openTerminal(opened, on: hit.profile, workspaceFolderID: matchingWorkspace?.id)
                }
            }
        } label: {
            HStack(spacing: 10) {
                AgentIconView(kind: kind, size: 17)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        if connectedPairs.count > 1 {
                            Text(verbatim: hit.profile.name)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.swiftUIAccent)
                        }
                        Text(verbatim: isTmux ? "tmux" : item.agent)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(item.isLive ? Color.cyan : theme.swiftUIAccent)
                        if let path = Self.shortPath(item.cwd) {
                            Text(verbatim: "· \(path)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(theme.swiftUIMuted)
                                .lineLimit(1)
                        }
                        if let time = Self.relativeTime(from: item.updatedAt) {
                            Text(verbatim: "· \(time)")
                                .font(.system(size: 10))
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                    }
                }
                Spacer(minLength: 4)
                if isBusy {
                    TaoGeometricLoader(size: .mini)
                } else {
                    Text(item.openSessionId != nil ? "Open" : (isTmux ? "Attach" : "Resume"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(theme.swiftUIAccent.opacity(0.12), in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled((item.resume == nil && item.openSessionId == nil) || isBusy)
        .accessibilityIdentifier("global-search-remote-\(item.sessionId)")
    }

    private func scheduleSearch(for raw: String) {
        searchTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            remoteHits = []
            truncated = false
            searching = false
            searchError = nil
            return
        }
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            await performRemoteSearch(q)
        }
    }

    private func triggerSearchNow(for raw: String) {
        searchTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        searchTask = Task { @MainActor in
            await performRemoteSearch(q)
        }
    }

    private func performRemoteSearch(_ q: String) async {
        let targets = connectedPairs
        guard !targets.isEmpty else { return }
        searching = true
        searchError = nil
        defer { searching = false }

        var collected: [RemoteHit] = []
        var anyTruncated = false
        var firstErr: String?
        for (profile, session) in targets {
            guard !Task.isCancelled else { return }
            do {
                let res = try await session.searchAgentSessions(query: q)
                if res.truncated { anyTruncated = true }
                for item in res.sessions where !session.isHistoryItemClaimed(item) {
                    collected.append(RemoteHit(profile: profile, session: session, item: item))
                }
            } catch {
                if firstErr == nil { firstErr = error.localizedDescription }
            }
        }
        guard !Task.isCancelled else { return }
        collected.sort { ($0.item.updatedAt ?? 0) > ($1.item.updatedAt ?? 0) }
        remoteHits = collected
        truncated = anyTruncated
        searchError = collected.isEmpty ? firstErr : nil
    }

    private static func shortPath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let parts = path.split(separator: "/")
        if parts.count <= 2 { return path }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }

    private static func relativeTime(from epochMs: Double?) -> String? {
        guard let epochMs, epochMs > 0 else { return nil }
        let date = Date(timeIntervalSince1970: epochMs > 1e12 ? epochMs / 1000 : epochMs)
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return String(appLocalized: "Just now") }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd"
        return fmt.string(from: date)
    }
}
