import SwiftUI
import VibeTransport

// Working folders: a copy of the project on its own branch (a git worktree), so that several agents can change the same
// project at once. The host makes and deletes them; `RemoteGit` in VibeTransport has the calls.

struct WorkingFoldersTarget: Identifiable {
    let session: HostSession
    let project: String
    let title: String
    let workspaceId: String?
    var id: String { project }
}

/// A session about to be closed together with its own folder, and what that folder holds.
struct ClosingWithFolder: Identifiable {
    let session: HostSession
    let item: TerminalSession.Summary
    let folder: RemoteGit.Worktree
    let losses: RemoteGit.WorktreeLosses
    var id: String { item.id }
}

/// The branch of a session that has a folder of its own.
struct BranchLabel: View {
    let branch: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 9))
            Text(verbatim: branch).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Branch \(branch)"))
    }
}

/// Every working folder of a project: start an agent there, or delete the ones made for a task.
struct WorkingFoldersSheet: View {
    let target: WorkingFoldersTarget
    /// The sheet closes itself; the next one can open when it is gone.
    let onNewAgent: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folders: [RemoteGit.WorktreeEntry]?
    @State private var error: String?
    @State private var deleting: (entry: RemoteGit.WorktreeEntry, losses: RemoteGit.WorktreeLosses)?
    @State private var busy: String?

    private var git: RemoteGit { target.session.git }

    var body: some View {
        NavigationStack {
            Group {
                if let folders {
                    if folders.isEmpty {
                        ContentUnavailableView {
                            Label(error == nil ? "No working folders yet" : "Cannot show working folders", systemImage: "arrow.triangle.branch")
                        } description: {
                            if let error { Text(verbatim: error) } else { Text("Choose “Work in a separate folder” when you start an agent.") }
                        }
                    } else {
                        List {
                            Section { ForEach(folders) { row($0) } } footer: { if let error { Text(verbatim: error).foregroundStyle(.red) } }
                        }
                    }
                } else {
                    TaoGeometricLoader(size: .regular).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Working folders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("working-folders-sheet")
        .task { await load() }
        .confirmationDialog("Delete this working folder?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete folder", role: .destructive) { Task { await delete(item.entry, item.losses) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(verbatim: item.losses.text(branch: item.entry.branch))
        }
    }

    private func row(_ entry: RemoteGit.WorktreeEntry) -> some View {
        let names = target.session.terminals.filter { $0.git?.worktree?.path == entry.path }.map(\.name)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: entry.branch ?? String(appLocalized: "No branch")).font(.body).lineLimit(1).truncationMode(.middle)
                Text(verbatim: names.isEmpty ? entry.path : names.formatted())
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if busy == entry.id {
                TaoGeometricLoader(size: .small)
            } else {
                Menu {
                    Button { onNewAgent(entry.path); dismiss() } label: { Label("New agent here", systemImage: "plus") }
                    // The person's own working folders are theirs to delete.
                    if entry.isTask {
                        Button(role: .destructive) { Task { await ask(entry) } } label: { Label("Delete folder", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Folder actions")
            }
        }
    }

    private func load() async {
        do { folders = try await git.worktrees(repoPath: target.project).filter { !$0.isMain } } catch {
            folders = []
            self.error = GitModel.describe(error)
        }
    }

    private func ask(_ entry: RemoteGit.WorktreeEntry) async {
        error = nil
        busy = entry.id
        defer { busy = nil }
        do { deleting = (entry, try await git.losses(removing: entry.path, of: target.project)) } catch { self.error = GitModel.describe(error) }
    }

    private func delete(_ entry: RemoteGit.WorktreeEntry, _ losses: RemoteGit.WorktreeLosses) async {
        busy = entry.id
        defer { busy = nil }
        do {
            try await git.removeWorktree(entry.path, of: target.project, branch: entry.branch, agreedTo: losses)
            await target.session.refreshTerminals()
        } catch { self.error = GitModel.describe(error) }
        await load()
    }
}
