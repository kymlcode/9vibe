import Foundation
import VibeWorkspace

/// Each computer's workspace layout, one JSON file per computer next to the computer list. No secrets in here: block
/// kinds, terminal ids, folder paths, notes, port numbers and frames.
final class WorkspaceStore {
    let directory: URL
    init(directory: URL) { self.directory = directory }

    /// The folder beside a computer list file (`…/9Vibe/hosts.json` -> `…/9Vibe/workspaces`).
    convenience init(beside profiles: ProfileStore) {
        self.init(directory: profiles.url.deletingLastPathComponent().appendingPathComponent("workspaces", isDirectory: true))
    }

    func url(for computer: UUID) -> URL { directory.appendingPathComponent("\(computer.uuidString.lowercased()).json") }

    func syncURL(for computer: UUID) -> URL { directory.appendingPathComponent("\(computer.uuidString.lowercased()).sync.json") }

    /// Nil when there is none yet. A file that cannot be read (damaged, or written by a newer app) is moved aside as
    /// `.corrupt` (never deleted, never silently overwritten) and nil is returned, so the computer opens with a fresh layout.
    func load(for computer: UUID) -> Workspace? {
        let url = url(for: computer)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(Workspace.self, from: Data(contentsOf: url))
        } catch {
            let aside = url.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return nil
        }
    }

    func save(_ workspace: Workspace, for computer: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(workspace).write(to: url(for: computer), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Loads per-computer sync metadata (revision, per-block timestamps, tombstones). Falls back to an empty state if absent or damaged.
    func loadSyncState(for computer: UUID) -> WorkspaceSyncState {
        let url = syncURL(for: computer)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WorkspaceSyncState.self, from: data) else {
            return WorkspaceSyncState()
        }
        return decoded
    }

    func saveSyncState(_ state: WorkspaceSyncState, for computer: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: syncURL(for: computer), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The computer was removed from this phone.
    func remove(for computer: UUID) {
        try? FileManager.default.removeItem(at: url(for: computer))
        try? FileManager.default.removeItem(at: syncURL(for: computer))
    }
}
