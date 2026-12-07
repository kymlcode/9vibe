import SwiftUI
import UIKit
import VibeTransport

/// Native Git Source Control panel (Stage 6):
/// - Repo switcher (when nested repos exist) + Branch switcher with create-branch
/// - Ahead/behind indicators + Pull / Push actions
/// - Changes list with status badges, +/- line stats, tap-to-view colorized unified Diff, Stage/Unstage/Discard
/// - Quick Commit composer + Commit History log.
struct GitView: View {
    enum SectionTab: String, CaseIterable {
        case changes
        case history
    }

    let session: HostSession
    let initialPath: String?

    @Environment(\.dismiss) private var dismiss
    @State private var model: GitModel
    @State private var tab: SectionTab = .changes
    @State private var commitMessage = ""
    @State private var viewingDiffFile: RemoteGit.ChangedFile?
    @State private var discardingFile: RemoteGit.ChangedFile?
    @State private var showingBranches = false
    @State private var newBranchName = ""
    @State private var activeMenuSheet: VibeMenuSpec?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(session: HostSession, initialPath: String? = nil) {
        self.session = session
        self.initialPath = initialPath
        _model = State(initialValue: GitModel(git: session.git, files: session.files))
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            if let banner = model.bannerMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Text(verbatim: banner)
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(2)
                    Spacer()
                    Button { model.bannerMessage = nil } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(theme.swiftUISurfaceElevated)
                .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
            }
            if let err = model.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(verbatim: err)
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(3)
                    Spacer()
                    Button { model.errorMessage = nil } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(theme.isLight ? 0.12 : 0.18))
                .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
            }

            if model.loading && model.branch == nil && model.files.isEmpty && !model.notARepo {
                VStack(spacing: 12) {
                    Spacer()
                    TaoGeometricLoader(size: .large)
                    Text("Loading repository…")
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.notARepo {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 34))
                        .foregroundStyle(theme.swiftUIMuted)
                    Text("Not a Git repository")
                        .font(.headline)
                        .foregroundStyle(theme.swiftUIForeground)
                    if let root = model.rootPath {
                        Text(verbatim: root)
                            .font(.caption.monospaced())
                            .foregroundStyle(theme.swiftUIMuted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    Button("Retry") { Task { await model.load(initialPath: initialPath) } }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.swiftUIAccent)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("git-not-a-repo")
            } else {
                branchToolbar
                Picker("", selection: $tab) {
                    Text("Changes (\(model.files.count))").tag(SectionTab.changes)
                    Text("History (\(model.commits.count))").tag(SectionTab.history)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .accessibilityIdentifier("git-section-picker")

                if tab == .changes {
                    changesBody
                } else {
                    historyBody
                }
            }
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .environment(\.colorScheme, theme.isLight ? .light : .dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("git-sheet")
        .task { await model.load(initialPath: initialPath) }
        .sheet(item: $viewingDiffFile) { file in
            GitDiffSheet(
                file: file,
                model: model,
                onStage: { Task { await model.stage(file) } },
                onDiscard: {
                    viewingDiffFile = nil
                    discardingFile = file
                }
            ).keepsLeftToRight()
        }
        .sheet(isPresented: $showingBranches) {
            branchPickerSheet
        }
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
        .confirmationDialog(
            discardingFile.map { String(appLocalized: "Discard changes in \"\($0.path)\"?") } ?? "",
            isPresented: Binding(get: { discardingFile != nil }, set: { if !$0 { discardingFile = nil } }),
            titleVisibility: .visible
        ) {
            if let file = discardingFile {
                Button("Discard changes", role: .destructive) {
                    discardingFile = nil
                    Task { await model.discard(file) }
                }
            }
            Button("Cancel", role: .cancel) { discardingFile = nil }
        } message: {
            Text("Uncommitted changes to this file will be permanently lost.")
        }
    }

    private var topHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.swiftUIAccent)

            if model.repos.count > 1 {
                Button {
                    let repoItems = model.repos.map { repo in
                        VibeMenuItem(
                            id: "git-repo-\(repo.path)",
                            title: repo.name,
                            subtitle: repo.branch,
                            symbol: "arrow.triangle.branch",
                            isSelected: repo.path == model.activeRepoPath
                        ) {
                            Task { await model.selectRepo(repo.path) }
                        }
                    }
                    activeMenuSheet = VibeMenuSpec(
                        title: String(appLocalized: "Switch repository"),
                        symbol: "arrow.triangle.branch",
                        accessibilityID: "git-repo-picker-sheet",
                        sections: [VibeMenuSection(items: repoItems)]
                    )
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: model.activeRepoName)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("git-repo-picker")
            } else {
                Text(verbatim: model.activeRepoName)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if model.busyAction != nil {
                TaoGeometricLoader(size: .small)
                    .padding(.trailing, 4)
            }

            Button { Task { await model.refresh() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(width: 30, height: 30)
                    .background(theme.swiftUISurfaceElevated, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.loading || model.busyAction != nil)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("git-refresh")

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 30, height: 30)
                    .background(theme.swiftUISurfaceElevated, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("git-close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(theme.swiftUISurface)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private var branchToolbar: some View {
        HStack(spacing: 8) {
            Button {
                showingBranches = true
                Task { await model.loadBranches() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                    Text(verbatim: model.branch?.name.isEmpty == false ? (model.branch?.name ?? "") : "HEAD")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if let ahead = model.branch?.ahead, ahead > 0 {
                        Text(verbatim: "↑\(ahead)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    if let behind = model.branch?.behind, behind > 0 {
                        Text(verbatim: "↓\(behind)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(theme.swiftUISurfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("git-branch-button")

            Spacer(minLength: 4)

            Button { Task { await model.pull() } } label: {
                Label("Pull", systemImage: "arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.swiftUISurfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .disabled(model.busyAction != nil)
            .accessibilityIdentifier("git-pull")

            Button { Task { await model.push() } } label: {
                Label("Push", systemImage: "arrow.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.swiftUIAccent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.busyAction != nil)
            .accessibilityIdentifier("git-push")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(theme.swiftUISurface.opacity(0.6))
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    private var changesBody: some View {
        VStack(spacing: 0) {
            // Commit composer
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Commit message…", text: $commitMessage)
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIForeground)
                        .padding(.horizontal, 11)
                        .frame(height: 38)
                        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))
                        .accessibilityIdentifier("git-commit-input")

                    Button {
                        let msg = commitMessage
                        Task {
                            if await model.commit(message: msg, stageAllFirst: true) {
                                commitMessage = ""
                            }
                        }
                    } label: {
                        Text("Commit")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 38)
                            .background(
                                theme.swiftUIAccent.opacity(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.files.isEmpty ? 0.45 : 1),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.files.isEmpty || model.busyAction != nil)
                    .accessibilityIdentifier("git-commit-button")
                }

                if !model.files.isEmpty {
                    HStack {
                        Text("\(model.files.count) changed files")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                        Spacer()
                        Button("Stage all") { Task { await model.stageAll() } }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                            .disabled(model.busyAction != nil)
                            .accessibilityIdentifier("git-stage-all")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            if model.files.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 32))
                        .foregroundStyle(.green.opacity(0.85))
                    Text("Working tree clean")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("git-clean")
            } else {
                List {
                    ForEach(model.files) { file in
                        changedFileRow(file)
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(theme.swiftUIBorder)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    discardingFile = file
                                } label: {
                                    Label("Discard", systemImage: "arrow.uturn.backward")
                                }
                                Button {
                                    Task { await model.unstage(file) }
                                } label: {
                                    Label("Unstage", systemImage: "minus.circle")
                                }
                                .tint(.orange)
                                Button {
                                    Task { await model.stage(file) }
                                } label: {
                                    Label("Stage", systemImage: "plus.circle")
                                }
                                .tint(.green)
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await model.refresh() }
                .accessibilityIdentifier("git-changes-list")
            }
        }
    }

    private func changedFileRow(_ file: RemoteGit.ChangedFile) -> some View {
        Button {
            viewingDiffFile = file
        } label: {
            HStack(spacing: 10) {
                Text(verbatim: file.status.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(statusColor(file.status), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: (file.path as NSString).lastPathComponent)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if file.path.contains("/") {
                        Text(verbatim: file.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if file.added > 0 {
                        Text(verbatim: "+\(file.added)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    if file.deleted > 0 {
                        Text(verbatim: "-\(file.deleted)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.6))
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("git-file-\(file.path)")
    }

    private var historyBody: some View {
        Group {
            if model.commits.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "clock")
                        .font(.title2)
                        .foregroundStyle(theme.swiftUIMuted)
                    Text("No commits yet")
                        .font(.subheadline)
                        .foregroundStyle(theme.swiftUIMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.commits) { commit in
                        Button {
                            UIPasteboard.general.string = commit.hash
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            model.bannerMessage = String(appLocalized: "Copied \(commit.hash)")
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(verbatim: String(commit.hash.prefix(7)))
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(theme.swiftUIAccent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(theme.swiftUIAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                Text(verbatim: commit.message)
                                    .font(.subheadline)
                                    .foregroundStyle(theme.swiftUIForeground)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(theme.swiftUIBorder)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await model.refresh() }
                .accessibilityIdentifier("git-history-list")
            }
        }
    }

    private var branchPickerSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("New branch name…", text: $newBranchName)
                        .font(.subheadline)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 11)
                        .frame(height: 38)
                        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))
                        .accessibilityIdentifier("git-new-branch-input")
                    Button("Create") {
                        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        Task {
                            if await model.checkout(name, create: true) {
                                newBranchName = ""
                                showingBranches = false
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.swiftUIAccent)
                    .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyAction != nil)
                    .accessibilityIdentifier("git-create-branch-button")
                }
                .padding(14)

                List {
                    let local = model.branches.filter { !$0.isRemote }
                    let remote = model.branches.filter { $0.isRemote }
                    if !local.isEmpty {
                        Section("Local branches") {
                            ForEach(local) { b in
                                branchRow(b)
                            }
                        }
                    }
                    if !remote.isEmpty {
                        Section("Remote branches") {
                            ForEach(remote) { b in
                                branchRow(b)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Branches")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingBranches = false }
                }
            }
        }
        .environment(\.colorScheme, theme.isLight ? .light : .dark)
        .presentationDetents([.medium, .large])
    }

    private func branchRow(_ b: RemoteGit.BranchEntry) -> some View {
        Button {
            Task {
                if await model.checkout(b.name, create: false) {
                    showingBranches = false
                }
            }
        } label: {
            HStack {
                Text(verbatim: b.name)
                    .font(.subheadline.weight(b.isCurrent ? .semibold : .regular))
                    .foregroundStyle(theme.swiftUIForeground)
                Spacer()
                if b.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.swiftUIAccent)
                }
            }
        }
        .disabled(b.isCurrent || model.busyAction != nil)
    }

    private func statusColor(_ status: RemoteGit.FileStatus) -> Color {
        switch status {
        case .added: .green
        case .deleted: .red
        case .modified: .orange
        case .renamed, .copied: .purple
        case .untracked: .blue
        case .unmerged: .pink
        case .unknown: .gray
        }
    }
}

/// Colorized unified Diff viewer sheet for a single changed file.
private struct GitDiffSheet: View {
    let file: RemoteGit.ChangedFile
    let model: GitModel
    let onStage: () -> Void
    let onDiscard: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var diffText = ""
    @State private var loading = true
    @State private var errorText: String?
    @State private var activeMenuSheet: VibeMenuSpec?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    TaoGeometricLoader(size: .large)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    VStack(spacing: 12) {
                        Text(verbatim: errorText).foregroundStyle(theme.swiftUIMuted)
                        Button("Retry") { Task { await loadDiff() } }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if diffText.isEmpty {
                    Text("No diff to display")
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            let lines = diffText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                diffLine(line)
                            }
                        }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityIdentifier("git-diff-body")
                }
            }
            .background(theme.swiftUIBackground)
            .navigationTitle((file.path as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("git-diff-close")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !diffText.isEmpty {
                        Button {
                            UIPasteboard.general.string = diffText
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .accessibilityLabel("Copy")
                    }
                    Button {
                        activeMenuSheet = VibeMenuSpec(
                            title: (file.path as NSString).lastPathComponent,
                            subtitle: file.path,
                            symbol: "doc.text",
                            accessibilityID: "git-diff-actions-sheet",
                            sections: [
                                VibeMenuSection(items: [
                                    VibeMenuItem(title: String(appLocalized: "Stage"), symbol: "plus.circle") {
                                        onStage()
                                        dismiss()
                                    },
                                    VibeMenuItem(
                                        title: String(appLocalized: "Discard"),
                                        symbol: "arrow.uturn.backward",
                                        isDestructive: true,
                                        deferAction: true
                                    ) {
                                        onDiscard()
                                    }
                                ])
                            ]
                        )
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More")
                }
            }
        }
        .environment(\.colorScheme, theme.isLight ? .light : .dark)
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
        .task { await loadDiff() }
    }

    private func loadDiff() async {
        loading = true
        errorText = nil
        do {
            diffText = try await model.diff(for: file)
        } catch {
            errorText = GitModel.describe(error)
        }
        loading = false
    }

    private func diffLine(_ line: String) -> some View {
        let isAdd = line.hasPrefix("+") && !line.hasPrefix("+++")
        let isDel = line.hasPrefix("-") && !line.hasPrefix("---")
        let isHunk = line.hasPrefix("@@")
        let bg: Color = if isAdd {
            Color.green.opacity(theme.isLight ? 0.14 : 0.20)
        } else if isDel {
            Color.red.opacity(theme.isLight ? 0.14 : 0.20)
        } else if isHunk {
            theme.swiftUIAccent.opacity(theme.isLight ? 0.10 : 0.16)
        } else {
            Color.clear
        }
        let fg: Color = if isAdd {
            theme.isLight ? Color(red: 0.05, green: 0.45, blue: 0.15) : Color(red: 0.55, green: 0.95, blue: 0.62)
        } else if isDel {
            theme.isLight ? Color(red: 0.72, green: 0.10, blue: 0.12) : Color(red: 1.0, green: 0.58, blue: 0.58)
        } else if isHunk {
            theme.swiftUIAccent
        } else {
            theme.swiftUIForeground
        }
        return Text(verbatim: line.isEmpty ? " " : line)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(fg)
            .padding(.horizontal, 12)
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(bg)
            .textSelection(.enabled)
    }
}
