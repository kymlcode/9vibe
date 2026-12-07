import Foundation

/// A folder and branch of its own for one task (a git worktree), so several agents can change the same project at once.
/// The host chooses the folder and the branch name (`gitTaskWorktreeAdd`); deleting asks first what would be lost.
extension RemoteGit {
    /// Where a session's folder stands in git, as the session list reports it.
    public struct Checkout: Codable, Hashable, Sendable {
        /// nil on a detached HEAD.
        public var branch: String?
        /// Set when the folder is a working copy of another one.
        public var worktree: Worktree?

        public init(branch: String? = nil, worktree: Worktree? = nil) {
            self.branch = branch
            self.worktree = worktree
        }

        /// The branch as a row shows it: ours without the prefix they all have.
        public var shortBranch: String? { branch.map { $0.hasPrefix(taskBranchPrefix) ? String($0.dropFirst(taskBranchPrefix.count)) : $0 } }
    }

    nonisolated static let taskBranchPrefix = "tao/"

    public struct Worktree: Codable, Hashable, Sendable {
        public var path: String
        /// The project it belongs to.
        public var main: String
        /// Made by us for a task. Only these are offered for deletion together with their session.
        public var isTask: Bool

        public init(path: String, main: String, isTask: Bool) {
            self.path = path
            self.main = main
            self.isTask = isTask
        }
    }

    /// One row of `worktrees(repoPath:)`.
    public struct WorktreeEntry: Hashable, Sendable, Identifiable {
        public var path: String
        public var branch: String?
        public var isMain: Bool
        public var isTask: Bool
        public var id: String { path }
    }

    public struct NewTaskFolder: Equatable, Sendable {
        /// The working folder itself.
        public var path: String
        /// Where the session starts: the same folder inside the project as the one that was asked for.
        public var cwd: String
        public var branch: String
    }

    /// What deleting a working folder takes with it.
    public struct WorktreeLosses: Equatable, Sendable {
        /// Changes that are in no commit (files, and submodule commits that were not pushed). nil when the host could not tell.
        public var changedFiles: Int?
        /// Commits no other branch and no remote has. They are not lost: their branch stays, and the host makes one when they are on none.
        public var ownCommits: Int?
        /// Sessions that run in the folder and end with it.
        public var sessions: [Session]

        public struct Session: Equatable, Sendable, Identifiable {
            public var id: String
            public var name: String
        }

        /// What goes when the folder goes, for the question before deleting it. `besides` is the session that is being closed
        /// anyway. The translations are in the apps' string catalogs (`AppText`).
        public func text(branch: String?, besides sessionID: String? = nil) -> String {
            var lines: [String] = []
            switch changedFiles {
            case nil: lines.append(AppText.string("The computer could not tell whether the folder has changes. It is only deleted when it has none."))
            case 0?: lines.append(AppText.string("All changes in the folder are committed. Files git ignores, like .env, are deleted too."))
            case let n?: lines.append(AppText.string("Changes that are in no commit and will be lost: \(n). Files git ignores, like .env, are deleted too."))
            }
            if let ownCommits, ownCommits > 0 {
                lines.append(branch.map { AppText.string("Commits that exist only on the branch \($0): \(ownCommits). The branch stays.") }
                    ?? AppText.string("Commits that are on no branch: \(ownCommits). They are kept on a new branch."))
            }
            let others = sessions.filter { $0.id != sessionID }.map(\.name)
            if !others.isEmpty { lines.append(AppText.string("These sessions also run in the folder and end: \(others.formatted(.list(type: .and).locale(AppText.locale)))")) }
            return lines.joined(separator: "\n\n")
        }
    }

    /// What can be chosen when a new session is to work in a folder of its own.
    public struct TaskFolderOffer: Equatable, Sendable {
        /// Checked out in the project now; the base when nothing is chosen.
        public var current: String?
        /// Other branches to start from, the local ones first.
        public var others: [String]
        /// The folder already is a task's own one. Another session there usually means the same task.
        public var isInTaskFolder: Bool
    }

    /// nil when `folder` is in no git repository, or the host is too old to make such folders. Throws when that is not known,
    /// because the connection is gone or the answer did not come.
    public func taskFolderOffer(for folder: String) async throws -> TaskFolderOffer? {
        let rows: [[String: Any]], branches: [BranchEntry]
        do {
            rows = try await ask("gitWorktreeList", ["repoPath": folder], timeout: 15)["worktrees"] as? [[String: Any]] ?? []
            guard rows.first?["isTask"] != nil else { return nil }
            branches = try await self.branches(repoPath: folder)
        } catch let error as GitError where error != .notConnected {
            return nil
        }
        let current = branches.first(where: \.isCurrent)?.name
        let others = branches.filter { !$0.isCurrent }
        let isInTaskFolder = rows.contains { row in
            guard row["isTask"] as? Bool == true, let path = row["path"] as? String else { return false }
            return folder == path || folder.hasPrefix(path + "/")
        }
        return TaskFolderOffer(current: current, others: (others.filter { !$0.isRemote } + others.filter(\.isRemote)).map(\.name), isInTaskFolder: isInTaskFolder)
    }

    /// Makes a folder for the task and starts something in it. When that fails or was cancelled, the folder goes away again.
    public func withTaskFolder<T: Sendable>(of project: String, name: String, base: String?,
                                            start: @MainActor (NewTaskFolder) async throws -> T) async throws -> T {
        let folder = try await addTaskWorktree(repoPath: project, name: name, base: base)
        do {
            try Task.checkCancellation()
            return try await start(folder)
        } catch {
            _ = try? await removeWorktree(folder.path, of: project, branch: folder.branch, agreedTo: nil)
            throw error
        }
    }

    /// Makes the folder. Takes as long as git needs to check the project out.
    public func addTaskWorktree(repoPath: String, name: String, base: String? = nil, timeout: TimeInterval = 180) async throws -> NewTaskFolder {
        var payload: [String: Any] = ["repoPath": repoPath, "name": name]
        if let base { payload["base"] = base }
        let dict = try await ask("gitTaskWorktreeAdd", payload, timeout: timeout)
        guard let path = dict["path"] as? String, let branch = dict["branch"] as? String else { throw HostError.badReply("gitTaskWorktreeAdd: \(dict)") }
        return NewTaskFolder(path: path, cwd: dict["cwd"] as? String ?? path, branch: branch)
    }

    public func worktrees(repoPath: String, timeout: TimeInterval = 15) async throws -> [WorktreeEntry] {
        let dict = try await ask("gitWorktreeList", ["repoPath": repoPath], timeout: timeout)
        guard let rows = dict["worktrees"] as? [[String: Any]] else { throw HostError.badReply("gitWorktreeList: \(dict)") }
        return rows.compactMap { row in
            guard let path = row["path"] as? String, !path.isEmpty, row["bare"] as? Bool != true else { return nil }
            return WorktreeEntry(path: path, branch: row["branch"] as? String, isMain: row["isMain"] as? Bool == true, isTask: row["isTask"] as? Bool == true)
        }
    }

    /// Changes nothing.
    public func losses(removing path: String, of repoPath: String, timeout: TimeInterval = 20) async throws -> WorktreeLosses {
        let dict = try await ask("gitWorktreeRemove", ["repoPath": repoPath, "worktreePath": path, "probe": true], timeout: timeout)
        let sessions = (dict["sessions"] as? [[String: Any]] ?? []).compactMap { row -> WorktreeLosses.Session? in
            guard let id = row["id"] as? String else { return nil }
            return .init(id: id, name: row["name"] as? String ?? id)
        }
        return WorktreeLosses(changedFiles: Self.int(dict["changedCount"]), ownCommits: Self.int(dict["ownCommits"]), sessions: sessions)
    }

    /// Ends the sessions in the folder and deletes it. The host refuses, with the sessions still running, when there is more to
    /// lose than `agreedTo`, which is what the person was shown.
    /// - Returns: whether the branch stayed, because it has commits that are nowhere else.
    @discardableResult
    public func removeWorktree(_ path: String, of repoPath: String, branch: String?, agreedTo losses: WorktreeLosses?, timeout: TimeInterval = 60) async throws -> Bool {
        let changes = losses?.changedFiles ?? 0
        var payload: [String: Any] = ["repoPath": repoPath, "worktreePath": path, "confirmed": true, "force": changes > 0]
        if changes > 0 { payload["seenChanges"] = changes }
        // A branch of the person's own that is checked out in there is not part of the task.
        if let branch, branch.hasPrefix(Self.taskBranchPrefix) { payload["deleteBranch"] = branch }
        return try await ask("gitWorktreeRemove", payload, timeout: timeout)["branchKept"] as? Bool == true
    }

    /// The `git` field of a session in `getSessions`.
    nonisolated static func checkout(from value: Any?) -> Checkout? {
        guard let dict = value as? [String: Any] else { return nil }
        var worktree: Worktree?
        if let row = dict["worktree"] as? [String: Any], let path = row["path"] as? String, let main = row["main"] as? String {
            worktree = Worktree(path: path, main: main, isTask: row["isTask"] as? Bool == true)
        }
        return Checkout(branch: dict["branch"] as? String, worktree: worktree)
    }
}
