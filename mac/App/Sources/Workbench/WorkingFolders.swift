import SwiftUI
import VibeTransport
import WorkbenchCore

// Working folders: a copy of the project on its own branch (a git worktree), so that several agents can change the same
// project at once. The host makes and deletes them; `RemoteGit` in VibeTransport has the calls.

/// The choice in the new-session sheet. Shown only when the folder is in a git repository.
struct TaskFolderControls: View {
    let offer: RemoteGit.TaskFolderOffer
    @Binding var separate: Bool
    @Binding var base: String?

    var body: some View {
        Toggle(isOn: $separate) {
            Text("Work in a separate folder")
            Text("A copy of the project on its own branch, so several agents can work at the same time. Files git ignores, like .env or node_modules, are not copied.")
        }
        if separate {
            Picker("Start from", selection: $base) {
                Text(offer.current ?? String(appLocalized: "Current state")).tag(String?.none)
                ForEach(offer.others, id: \.self) { Text($0).tag(Optional($0)) }
            }
            .t3PointerCursor()
        }
    }
}

/// A session about to be closed, and what its own folder holds.
struct ClosingSession: Identifiable {
    var row: SessionRow
    var folder: (worktree: RemoteGit.Worktree, losses: RemoteGit.WorktreeLosses)?
    var id: String { row.id }
}

struct WorkingFoldersTarget: Identifiable {
    let session: ComputerSession
    let project: String
    let title: String
    let workspaceId: String?
    var id: String { project }
}

/// Every working folder of a project: start an agent there, or delete the ones made for a task.
struct WorkingFoldersSheet: View {
    let target: WorkingFoldersTarget
    /// The sheet closes itself; the next one can open when it is gone.
    let onNewAgent: (NewAgentPreset) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [RemoteGit.WorktreeEntry]?
    @State private var error: String?
    @State private var deleting: (entry: RemoteGit.WorktreeEntry, losses: RemoteGit.WorktreeLosses)?
    @State private var busy: String?

    private var git: RemoteGit { target.session.git }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Working Folders").font(.title2.weight(.semibold))
                Text(verbatim: target.title).font(.callout).foregroundStyle(.secondary)
            }
            content
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    .t3Tooltip("Done", shortcut: "⏎")
            }
        }
        .padding(22)
        .frame(width: 560)
        .task { await load() }
        .confirmationDialog("Delete this working folder?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete Folder", role: .destructive) { Task { await delete(item.entry, item.losses) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(verbatim: item.losses.text(branch: item.entry.branch))
        }
    }

    @ViewBuilder
    private var content: some View {
        if let folders {
            if folders.isEmpty {
                Text("No working folders yet. Choose “Work in a separate folder” when you start an agent.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(folders) { entry in
                            row(entry)
                            if entry.id != folders.last?.id { Divider().opacity(0.5) }
                        }
                    }
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            TaoGeometricLoader(size: .regular).frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private func row(_ entry: RemoteGit.WorktreeEntry) -> some View {
        let names = target.session.rows.filter { $0.summary.git?.worktree?.path == entry.path }.map(\.summary.name)
        return HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.branch ?? String(appLocalized: "No branch")).font(.callout.weight(.medium)).lineLimit(1)
                Text(verbatim: names.isEmpty ? entry.path : names.formatted())
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(entry.path)
            Spacer(minLength: 8)
            if busy == entry.id {
                TaoGeometricLoader(size: .small)
            } else {
                Button("New Agent Here") {
                    onNewAgent(NewAgentPreset(computerID: target.session.profile.id, workspaceId: target.workspaceId,
                                              workspaceName: target.title, cwd: entry.path))
                    dismiss()
                }
                .t3Tooltip("Start an agent in this folder")
                // The person's own working folders are theirs to delete.
                if entry.isTask {
                    Button(role: .destructive) { Task { await ask(entry) } } label: { Image(systemName: "trash") }
                        .t3Tooltip("Delete this working folder")
                        .accessibilityLabel("Delete this working folder")
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func load() async {
        do { folders = try await git.worktrees(repoPath: target.project).filter { !$0.isMain } } catch {
            folders = []
            self.error = WorkbenchModel.describe(error)
        }
    }

    private func ask(_ entry: RemoteGit.WorktreeEntry) async {
        error = nil
        busy = entry.id
        defer { busy = nil }
        do { deleting = (entry, try await git.losses(removing: entry.path, of: target.project)) } catch { self.error = WorkbenchModel.describe(error) }
    }

    private func delete(_ entry: RemoteGit.WorktreeEntry, _ losses: RemoteGit.WorktreeLosses) async {
        busy = entry.id
        defer { busy = nil }
        do {
            try await git.removeWorktree(entry.path, of: target.project, branch: entry.branch, agreedTo: losses)
            await target.session.refreshTerminals()
        } catch { self.error = WorkbenchModel.describe(error) }
        await load()
    }
}
