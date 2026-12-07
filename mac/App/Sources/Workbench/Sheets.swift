import AppKit
import SwiftUI
import VibeTransport
import WorkbenchCore

/// Start an agent (or a shell) in a folder on one of the connected computers, or resume a past conversation there.
struct NewAgentSheet: View {
    let model: WorkbenchModel
    var preset: NewAgentPreset? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var computerID: UUID?
    @State private var agent: AgentKind = .claude
    @State private var folder = ""
    @State private var workspaceId: String?
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?
    @State private var history: [TerminalSession.AgentHistoryItem] = []
    @State private var loadingHistory = false
    /// Asked for `offerKey`; nil while that is not answered, and when the folder is in no repository.
    @State private var offer: RemoteGit.TaskFolderOffer?
    @State private var offerKey: String?
    @State private var creation: Task<Void, Never>?
    @State private var separate: Bool?
    @State private var base: String?
    @AppStorage("newAgentSeparateFolder") private var separateLastTime = false

    private var connected: [ComputerProfile] {
        model.computers.filter { model.session(for: $0.id)?.isConnected ?? false }
    }

    private var session: ComputerSession? { model.session(for: computerID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Agent").font(.title2.weight(.semibold))
            if connected.isEmpty {
                Text("No computer is connected yet.").foregroundStyle(.secondary)
            } else {
                Form {
                    Picker("Computer", selection: $computerID) {
                        ForEach(connected) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .t3PointerCursor()
                    LabeledContent("Agent") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                            ForEach(AgentKind.all) { kind in
                                Button { agent = kind } label: {
                                    HStack(spacing: 6) {
                                        AgentBadge(agent: kind, size: 20)
                                        Text(kind.displayName).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8).padding(.vertical, 6)
                                    .background(agent == kind ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(agent == kind ? Color.accentColor : .clear))
                                }
                                .buttonStyle(.plain)
                                .t3Tooltip(verbatim: kind.displayName)
                            }
                        }
                    }
                    LabeledContent("Folder") {
                        HStack {
                            TextField("Default folder", text: $folder)
                                .t3IBeamCursor()
                            if let ws = session?.workspaces, !ws.isEmpty {
                                Menu("Workspaces") {
                                    ForEach(ws) { w in
                                        Button(w.name) { folder = w.path ?? ""; workspaceId = w.id }
                                    }
                                }
                                .fixedSize()
                                .t3Tooltip("Choose an existing workspace folder")
                            }
                            if session?.profile.kind == .thisMac {
                                Button("Choose…") { chooseFolder() }
                                    .t3Tooltip("Browse local folders in Finder")
                            }
                        }
                    }
                    if let offer, offerKey == folderKey {
                        TaskFolderControls(offer: offer, separate: Binding(get: { isSeparate(offer) }, set: { separate = $0; separateLastTime = $0 }), base: $base)
                    }
                    TextField("Name", text: $name, prompt: Text(agent.displayName))
                        .t3IBeamCursor()
                }
                .formStyle(.grouped)
                .disabled(busy)
                .task(id: folderKey) {
                    // The folder is being typed; after that, until the computer answers.
                    var pause = Duration.milliseconds(300)
                    while (try? await Task.sleep(for: pause)) != nil, (try? await loadOffer()) == nil, offerKey != folderKey { pause = .seconds(1) }
                }
                .onChange(of: folder) { _, _ in Task { await loadHistory() } }

                if agent != .shell {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Or continue a past conversation").font(.callout.weight(.semibold))
                            if loadingHistory { TaoGeometricLoader(size: .mini) }
                        }
                        if history.isEmpty && !loadingHistory {
                            Text("No past conversations found for this folder.").font(.caption).foregroundStyle(.secondary)
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(history) { item in
                                    Button { resume(item) } label: {
                                        HStack {
                                            AgentBadge(agent: AgentKind.resolve(item.agent), size: 18)
                                            Text(item.title).lineLimit(1)
                                            Spacer()
                                            if item.isLive { Text("Open").font(.caption2).foregroundStyle(.green) }
                                            if let t = item.updatedAt {
                                                Text(Date(timeIntervalSince1970: t > 1e11 ? t / 1000 : t), style: .relative)
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .t3Tooltip("Resume this past conversation")
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .frame(maxHeight: 150)
                    }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .t3Tooltip("Cancel", shortcut: "Esc")
                Button {
                    create()
                } label: {
                    if busy { TaoGeometricLoader(size: .small) } else { Text("Start") }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .t3Tooltip("Launch agent session", shortcut: "⏎")
                .disabled(busy || computerID == nil)
            }
        }
        .padding(22)
        .frame(width: 620)
        .onAppear {
            computerID = preset?.computerID ?? model.selection?.computerID ?? connected.first?.id
            workspaceId = preset?.workspaceId
            if let cwd = preset?.cwd, !cwd.isEmpty {
                folder = cwd
            } else if let folder = model.selectedRow?.folder {
                self.folder = folder
            }
            Task { await loadHistory() }
        }
        // Closed while a folder is being made: it goes away again instead of starting an agent nobody waits for.
        .onDisappear { creation?.cancel() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { folder = url.path; workspaceId = nil }
    }

    private func loadHistory() async {
        guard let session, agent != .shell else { history = []; return }
        loadingHistory = true
        defer { loadingHistory = false }
        let cwd = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let fetched = (try? await session.agentHistory(cwd: cwd.isEmpty ? nil : cwd, fresh: true)) ?? []
        history = fetched.filter { !session.isHistoryItemOpen($0) }
    }

    private var folderPath: String { folder.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var folderKey: String { "\(computerID?.uuidString ?? "")|\(folderPath)" }

    private func isSeparate(_ offer: RemoteGit.TaskFolderOffer) -> Bool { separate ?? (separateLastTime && !offer.isInTaskFolder) }

    private func loadOffer() async throws -> RemoteGit.TaskFolderOffer? {
        let key = folderKey
        if offerKey == key { return offer }
        let found = try await folderPath.isEmpty ? nil : session?.git.taskFolderOffer(for: folderPath)
        if key == folderKey { (offer, offerKey, base) = (found, key, nil) }
        return found
    }

    private func create() {
        guard let computerID else { return }
        busy = true
        error = nil
        let cwd = folderPath
        creation = Task {
            do {
                // Asked again when the answer is not there yet: an agent must not land in the project because Start was quick.
                let offer = try await (separate ?? separateLastTime) ? loadOffer() : nil
                try Task.checkCancellation()
                let place: WorkbenchModel.AgentPlace = offer.map(isSeparate) == true ? .taskFolder(of: cwd, base: base) : .folder(cwd.isEmpty ? nil : cwd)
                try await model.newAgent(on: computerID, agent: agent, in: place, workspaceId: workspaceId, name: name)
                dismiss()
            } catch {
                self.error = WorkbenchModel.describe(error)
            }
            busy = false
        }
    }

    private func resume(_ item: TerminalSession.AgentHistoryItem) {
        guard let computerID else { return }
        busy = true
        Task {
            do {
                try await model.resume(item, on: computerID)
                dismiss()
            } catch {
                self.error = WorkbenchModel.describe(error)
            }
            busy = false
        }
    }
}

/// Pair another computer with the one-time code (or link) shown on it.
struct AddComputerSheet: View {
    let model: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        )
                    Image("TaoMark")
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                }
                .frame(width: 30, height: 30)
                Text("Add a Computer").font(.title2.weight(.semibold))
            }
            Text("On the other computer, open TAO and make a pairing code. Paste the 10-character code or the whole link here. The computer's keys are checked against the code before anything is sent.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Pairing code or link", text: $code)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .t3IBeamCursor()
            TextField("Name (optional)", text: $name)
                .textFieldStyle(.roundedBorder)
                .t3IBeamCursor()
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .t3Tooltip("Cancel", shortcut: "Esc")
                Button {
                    busy = true
                    error = nil
                    Task {
                        do {
                            try await model.addRemote(code: code, name: name)
                            dismiss()
                        } catch {
                            self.error = WorkbenchModel.describe(error)
                        }
                        busy = false
                    }
                } label: {
                    if busy { TaoGeometricLoader(size: .small) } else { Text("Pair") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .t3Tooltip("Pair with this computer", shortcut: "⏎")
                .disabled(busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

/// ⌘K: jump to any session or run an action, keyboard first.
struct CommandPalette: View {
    let model: WorkbenchModel
    let host: HostModel
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let symbol: String
        let run: @MainActor () -> Void
    }

    private var items: [Item] {
        var out: [Item] = []
        for row in SessionGrouping.filter(model.allRows, query: query) where model.session(for: row.computerID)?.isConnected == true {
            let computer = model.session(for: row.computerID)?.profile.name ?? ""
            out.append(Item(id: row.id, title: row.summary.name,
                            subtitle: [computer, row.folder.map { ($0 as NSString).lastPathComponent }].compactMap { $0 }.joined(separator: " · "),
                            symbol: row.section == .needsInput ? "exclamationmark.bubble" : "bubble.left") {
                model.selection = SessionSelection(computerID: row.computerID, terminalID: row.terminalID)
            })
        }
        let actions: [Item] = [
            Item(id: "a.new", title: String(appLocalized: "New Agent…"), subtitle: nil, symbol: "plus.bubble") { model.presentNewAgent() },
            Item(id: "a.conv", title: String(appLocalized: "Show as Conversation"), subtitle: "⌘1", symbol: "bubble.left.and.text.bubble.right") { model.centerMode = .conversation },
            Item(id: "a.term", title: String(appLocalized: "Show as Terminal"), subtitle: "⌘2", symbol: "terminal") { model.centerMode = .terminal },
            Item(id: "a.diff", title: String(appLocalized: "Code Diff"), subtitle: "D", symbol: "doc.badge.plus") { model.openInspectorPanel(.diff) },
            Item(id: "a.files", title: String(appLocalized: "Browse Files"), subtitle: "F", symbol: "folder") { model.openInspectorPanel(.files) },
            Item(id: "a.review", title: String(appLocalized: "Git & Review"), subtitle: "G", symbol: "arrow.triangle.branch") { model.openInspectorPanel(.review) },
            Item(id: "a.desktop", title: String(appLocalized: "Remote Desktop"), subtitle: "R", symbol: "display") { model.openInspectorPanel(.desktop) },
            Item(id: "a.quota", title: String(appLocalized: "Usage"), subtitle: "Q", symbol: "chart.xyaxis.line") { model.openInspectorPanel(.quota) },
            Item(id: "a.add", title: String(appLocalized: "Add a Computer…"), subtitle: nil, symbol: "plus") { model.showingAddComputer = true },
            Item(id: "a.host", title: String(appLocalized: "Settings & Host Dashboard"), subtitle: "⌘,", symbol: "gearshape") { MainWindow.show() },
        ]
        let q = query.trimmingCharacters(in: .whitespaces)
        out += q.isEmpty ? actions : actions.filter { $0.title.localizedCaseInsensitiveContains(q) }
        return out
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { model.showingPalette = false }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search sessions and actions", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($focused)
                        .t3IBeamCursor()
                        .onSubmit { runHighlighted() }
                }
                .padding(14)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let list = items
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                                HStack(spacing: 10) {
                                    Image(systemName: item.symbol).frame(width: 20).foregroundStyle(.secondary)
                                    Text(item.title).lineLimit(1)
                                    Spacer()
                                    if let s = item.subtitle { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(index == highlighted ? Color.accentColor.opacity(0.2) : .clear)
                                .contentShape(Rectangle())
                                .t3PointerCursor()
                                .onTapGesture { item.run(); model.showingPalette = false }
                                .id(index)
                            }
                        }
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: highlighted) { _, i in proxy.scrollTo(i) }
                }
            }
            .frame(width: 600)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 24, y: 8)
            .padding(.top, 70)
        }
        .onAppear { focused = true; highlighted = 0 }
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(items.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
        .onKeyPress(.escape) { model.showingPalette = false; return .handled }
    }

    private func runHighlighted() {
        let list = items
        guard list.indices.contains(highlighted) else { return }
        list[highlighted].run()
        model.showingPalette = false
    }
}
