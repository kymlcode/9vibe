import SwiftUI
import VibeTransport

/// Shared New Terminal / Agent CLI launcher sheet used identically across Workspaces Hub and Canvas:
/// - Top tabs: New terminal | History (resumes past Claude Code / Codex / OpenCode / Antigravity / tmux sessions)
/// - 2-column engine grid (Terminal, Claude Code, Codex, OpenCode, Antigravity, Gemini CLI)
/// - Optional skip-permissions checkbox for Claude Code / Codex / Antigravity
/// - Custom terminal name + full-width Cancel / Create buttons.
struct NewTerminalSheet: View {
    enum Tab { case create, history }
    enum Engine: String, CaseIterable, Identifiable {
        case terminal, claude, codex, opencode, antigravity, gemini
        var id: String { rawValue }
        var title: String {
            switch self {
            case .terminal: "Terminal"
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .opencode: "OpenCode"
            case .antigravity: "Antigravity"
            case .gemini: "Gemini CLI"
            }
        }
        var agentTag: String? { self == .terminal ? nil : rawValue }
        var skipFlag: String? {
            switch self {
            case .claude: "--dangerously-skip-permissions"
            case .codex: "--full-auto"
            case .antigravity: "--dangerously-skip-permissions"
            default: nil
            }
        }
        func launchCommand(skipPermissions: Bool) -> String? {
            switch self {
            case .terminal: return nil
            case .claude: return skipPermissions ? "claude --dangerously-skip-permissions" : "claude"
            case .codex: return skipPermissions ? "codex --full-auto" : "codex"
            case .opencode: return "opencode"
            case .antigravity: return skipPermissions ? "agy --dangerously-skip-permissions" : "agy"
            case .gemini: return "gemini"
            }
        }
    }

    let session: HostSession
    let workspaceName: String?
    let cwd: String?
    let nextNumber: Int
    let onCreate: (String?, String?, String?) async -> Void
    let onResumeHistory: (TerminalSession.AgentHistoryItem) async -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("newTerminalSkipPermissions") private var skipPermissions = false
    @State private var tab: Tab = .create
    @State private var engine: Engine = .claude
    @State private var name = ""
    @State private var creating = false
    @State private var history: [TerminalSession.AgentHistoryItem] = []
    @State private var loadingHistory = false

    private static let accent = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
    private static let sheetBg = Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255)

    private var placeholderName: String {
        switch engine {
        case .terminal: "Term \(nextNumber)"
        case .claude: "Claude \(nextNumber)"
        case .codex: "Codex \(nextNumber)"
        case .opencode: "OpenCode \(nextNumber)"
        case .antigravity: "Antigravity \(nextNumber)"
        case .gemini: "Gemini \(nextNumber)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top modal tab header
            HStack(spacing: 18) {
                modalTab(.create, symbol: "apple.terminal", title: "New terminal")
                modalTab(.history, symbol: "clock.arrow.circlepath", title: "History")
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("new-terminal-close")
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .overlay(alignment: .bottom) { Color.white.opacity(0.08).frame(height: 0.5) }

            if tab == .create {
                createBody
            } else {
                historyBody
            }
        }
        .background(Self.sheetBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("new-terminal-sheet")
        .task(id: tab) {
            guard tab == .history, history.isEmpty else { return }
            loadingHistory = true
            history = await session.listAgentSessions(cwd: cwd)
            loadingHistory = false
        }
    }

    private func modalTab(_ value: Tab, symbol: String, title: LocalizedStringKey) -> some View {
        let selected = tab == value
        return Button { tab = value } label: {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 13))
                    Text(title).font(.subheadline.weight(selected ? .semibold : .medium))
                }
                .foregroundStyle(selected ? .white : .secondary)
                (selected ? Self.accent : Color.clear).frame(height: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(value == .create ? "new-terminal-tab-create" : "new-terminal-tab-history")
    }

    private var createBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let workspaceName {
                        HStack(spacing: 8) {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: workspaceName).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                                if let cwd, !cwd.isEmpty {
                                    Text(verbatim: cwd).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    }

                    // 2-column engine grid
                    let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 10) {
                        ForEach(Engine.allCases) { item in
                            engineCell(item)
                        }
                    }

                    // Skip permissions toggle (for Claude Code / Codex / Antigravity)
                    if let flag = engine.skipFlag {
                        Button { skipPermissions.toggle() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: skipPermissions ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 18))
                                    .foregroundStyle(skipPermissions ? Self.accent : .secondary)
                                Text(verbatim: flag)
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.85))
                                Spacer()
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("new-terminal-skip-permissions")
                    }

                    // Optional name field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Name (optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(placeholderName, text: $name)
                            .font(.body)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            .accessibilityIdentifier("new-terminal-name")
                    }
                }
                .padding(18)
            }

            // Full-width Cancel / Create footer
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("new-terminal-cancel")

                Button {
                    creating = true
                    Task {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalName = trimmed.isEmpty ? placeholderName : trimmed
                        await onCreate(finalName, engine.agentTag, engine.launchCommand(skipPermissions: skipPermissions))
                        dismiss()
                    }
                } label: {
                    Group {
                        if creating { TaoGeometricLoader(size: .small, color: .white) }
                        else {
                            Text(engine == .terminal ? "Create" : "Let's TAO!")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Self.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(creating)
                .accessibilityIdentifier("new-terminal-confirm")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color.black.opacity(0.2))
        }
    }

    private func engineCell(_ item: Engine) -> some View {
        let selected = engine == item
        return Button { engine = item } label: {
            HStack(spacing: 9) {
                engineIcon(item)
                Text(verbatim: item.title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .white : .white.opacity(0.75))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Self.accent)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(selected ? Self.accent.opacity(0.14) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Self.accent.opacity(0.8) : Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("new-terminal-engine-\(item.rawValue)")
    }

    @ViewBuilder
    private func engineIcon(_ item: Engine) -> some View {
        switch item {
        case .terminal: AgentIconView(kind: .terminal, size: 18)
        case .claude: AgentIconView(kind: .claude, size: 18)
        case .codex: AgentIconView(kind: .codex, size: 18)
        case .opencode: AgentIconView(kind: .opencode, size: 18)
        case .antigravity: AgentIconView(kind: .antigravity, size: 18)
        case .gemini: AgentIconView(kind: .gemini, size: 18)
        }
    }

    private var historyBody: some View {
        let visibleHistory = history.filter { !session.isHistoryItemClaimed($0) }
        return Group {
            if loadingHistory {
                VStack { Spacer(); TaoGeometricLoader(size: .regular); Spacer() }
            } else if visibleHistory.isEmpty {
                ContentUnavailableView {
                    Label("No recent conversations", systemImage: "clock")
                } description: {
                    Text("Past Claude Code or Codex sessions in this folder appear here.")
                }
            } else {
                List(visibleHistory) { item in
                    let kind = AgentKind.from(agent: item.agent, title: item.title)
                    Button {
                        creating = true
                        Task {
                            await onResumeHistory(item)
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            AgentIconView(kind: kind, size: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let cwd = item.cwd {
                                    Text(verbatim: cwd).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                            Spacer()
                            Image(systemName: "arrow.uturn.forward")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .disabled((item.resume == nil && item.openSessionId == nil) || creating)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }
}
