import Foundation
import VibeTransport

/// Each computer's last known sessions and folders, so the window shows them at once while the connection is on its way.
/// Names and paths only: no keys, no conversation text. Losing the file costs nothing.
public struct SessionListCache: Sendable {
    public struct Lists: Equatable, Sendable {
        public var terminals: [TerminalSession.Summary]
        public var workspaces: [TerminalSession.HostWorkspace]

        public init(terminals: [TerminalSession.Summary], workspaces: [TerminalSession.HostWorkspace]) {
            self.terminals = terminals
            self.workspaces = workspaces
        }
    }

    private struct Stored: Codable {
        struct Terminal: Codable {
            let id: String
            let name: String
            let cwd: String?
            let workspaceId: String?
            let workspacePath: String?
            let agent: String?
            let agentsUsed: [String]
            let createdAt: Double?
            let shellLabel: String?
            let git: RemoteGit.Checkout?
        }
        struct Workspace: Codable {
            let id: String
            let name: String
            let path: String?
            let createdAt: Double?
        }
        let terminals: [Terminal]
        let workspaces: [Workspace]
    }

    private let directory: URL

    public init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("cc.9vibe.mac.sessions", isDirectory: true)) {
        self.directory = directory
    }

    private func url(for computer: UUID) -> URL { directory.appendingPathComponent("\(computer.uuidString.lowercased()).json") }

    public func load(for computer: UUID) -> Lists? {
        guard let data = try? Data(contentsOf: url(for: computer)), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return Lists(
            terminals: stored.terminals.map {
                .init(id: $0.id, name: $0.name, cwd: $0.cwd, workspaceId: $0.workspaceId, workspacePath: $0.workspacePath, agent: $0.agent,
                      agentsUsed: $0.agentsUsed, createdAt: $0.createdAt, shellLabel: $0.shellLabel, git: $0.git)
            },
            workspaces: stored.workspaces.map { .init(id: $0.id, name: $0.name, path: $0.path, createdAt: $0.createdAt) })
    }

    public func save(_ lists: Lists, for computer: UUID) {
        let stored = Stored(
            terminals: lists.terminals.map {
                .init(id: $0.id, name: $0.name, cwd: $0.cwd, workspaceId: $0.workspaceId, workspacePath: $0.workspacePath, agent: $0.agent,
                      agentsUsed: $0.agentsUsed, createdAt: $0.createdAt, shellLabel: $0.shellLabel, git: $0.git)
            },
            workspaces: lists.workspaces.map { .init(id: $0.id, name: $0.name, path: $0.path, createdAt: $0.createdAt) })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: url(for: computer), options: .atomic)
    }

    public func remove(for computer: UUID) { try? FileManager.default.removeItem(at: url(for: computer)) }
}
