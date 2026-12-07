import Foundation
import Observation
import VibeTransport

/// Observable Source Control model driving `GitView` over `RemoteGit` (Stage 6).
@MainActor @Observable
final class GitModel {
    private(set) var rootPath: String?
    private(set) var activeRepoPath: String?
    private(set) var repos: [RemoteGit.RepoSummary] = []
    private(set) var branch: RemoteGit.BranchInfo?
    private(set) var branches: [RemoteGit.BranchEntry] = []
    private(set) var files: [RemoteGit.ChangedFile] = []
    private(set) var commits: [RemoteGit.CommitEntry] = []
    private(set) var loading = false
    private(set) var busyAction: String?
    private(set) var notARepo = false
    var errorMessage: String?
    var bannerMessage: String?

    @ObservationIgnored private let git: RemoteGit
    @ObservationIgnored private let filesClient: RemoteFiles?

    init(git: RemoteGit, files: RemoteFiles? = nil) {
        self.git = git
        self.filesClient = files
    }

    var activeRepoName: String {
        if let active = activeRepoPath,
           let matched = repos.first(where: { $0.path == active }) {
            return matched.name
        }
        if let active = activeRepoPath, !active.isEmpty {
            return (active as NSString).lastPathComponent
        }
        return String(appLocalized: "Repository")
    }

    /// Resolves `initialPath` (falling back to home folder if nil), discovers repos, and loads status/branch/log.
    func load(initialPath: String?) async {
        loading = true
        errorMessage = nil
        notARepo = false
        defer { loading = false }

        var target = initialPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if target == nil || target?.isEmpty == true {
            if let filesClient, let listing = try? await filesClient.list(nil) {
                target = listing.path
            }
        }
        guard let resolvedRoot = target, !resolvedRoot.isEmpty else {
            errorMessage = String(appLocalized: "Not connected to the computer.")
            return
        }
        rootPath = resolvedRoot

        // Try treating resolvedRoot directly as a Git repo first; also scan nested repos in parallel.
        async let scanTask = try? git.scanRepos(rootPath: resolvedRoot, force: false)
        async let directBranchTask: Result<RemoteGit.BranchInfo, Error> = {
            do { return .success(try await git.branch(repoPath: resolvedRoot)) }
            catch { return .failure(error) }
        }()

        let scanned = await scanTask ?? []
        let directBranch = await directBranchTask
        repos = scanned

        switch directBranch {
        case .success(let info):
            activeRepoPath = resolvedRoot
            branch = info
            await refreshRepoContents(repoPath: resolvedRoot)
        case .failure(let err):
            if let first = scanned.first {
                activeRepoPath = first.path
                await refreshRepoContents(repoPath: first.path)
            } else if case RemoteGit.GitError.notARepo = err {
                notARepo = true
                activeRepoPath = nil
                branch = nil
                files = []
                commits = []
            } else {
                errorMessage = Self.describe(err)
            }
        }
    }

    func selectRepo(_ repoPath: String) async {
        activeRepoPath = repoPath
        notARepo = false
        errorMessage = nil
        loading = true
        await refreshRepoContents(repoPath: repoPath)
        loading = false
    }

    func refresh() async {
        guard let repo = activeRepoPath else {
            await load(initialPath: rootPath)
            return
        }
        loading = true
        errorMessage = nil
        await refreshRepoContents(repoPath: repo)
        loading = false
    }

    private func refreshRepoContents(repoPath: String) async {
        async let branchReq = try? git.branch(repoPath: repoPath)
        async let statusReq: Result<[RemoteGit.ChangedFile], Error> = {
            do { return .success(try await git.status(repoPath: repoPath)) }
            catch { return .failure(error) }
        }()
        async let logReq = try? git.log(repoPath: repoPath, limit: 30)

        let b = await branchReq
        let s = await statusReq
        let l = await logReq

        if let b { branch = b }
        switch s {
        case .success(let list):
            files = list
            notARepo = false
        case .failure(let err):
            if case RemoteGit.GitError.notARepo = err {
                notARepo = true
                files = []
            } else {
                errorMessage = Self.describe(err)
            }
        }
        if let l { commits = l }
    }

    func loadBranches() async {
        guard let repo = activeRepoPath else { return }
        do {
            branches = try await git.branches(repoPath: repo)
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func diff(for file: RemoteGit.ChangedFile) async throws -> String {
        guard let repo = activeRepoPath else { throw RemoteGit.GitError.notARepo }
        return try await git.diff(repoPath: repo, file: file.path, status: file.status)
    }

    func stageAll() async {
        guard let repo = activeRepoPath else { return }
        await runBusy("Staging…") {
            try await git.stage(repoPath: repo, files: nil)
            bannerMessage = String(appLocalized: "Staged all changes")
            await refreshRepoContents(repoPath: repo)
        }
    }

    func stage(_ file: RemoteGit.ChangedFile) async {
        guard let repo = activeRepoPath else { return }
        await runBusy("Staging…") {
            try await git.stage(repoPath: repo, files: [file.path])
            await refreshRepoContents(repoPath: repo)
        }
    }

    func unstage(_ file: RemoteGit.ChangedFile) async {
        guard let repo = activeRepoPath else { return }
        await runBusy("Unstaging…") {
            try await git.unstage(repoPath: repo, files: [file.path])
            await refreshRepoContents(repoPath: repo)
        }
    }

    @discardableResult
    func commit(message: String, stageAllFirst: Bool = false) async -> Bool {
        guard let repo = activeRepoPath else { return false }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(appLocalized: "Enter a commit message.")
            return false
        }
        var succeeded = false
        await runBusy("Committing…") {
            if stageAllFirst {
                try await git.stage(repoPath: repo, files: nil)
            }
            _ = try await git.commit(repoPath: repo, message: trimmed)
            bannerMessage = String(appLocalized: "Committed changes")
            succeeded = true
            await refreshRepoContents(repoPath: repo)
        }
        return succeeded
    }

    func pull() async {
        guard let repo = activeRepoPath else { return }
        await runBusy("Pulling…") {
            let out = try await git.pull(repoPath: repo)
            bannerMessage = out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(appLocalized: "Pulled latest changes")
                : String(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
            await refreshRepoContents(repoPath: repo)
        }
    }

    func push() async {
        guard let repo = activeRepoPath else { return }
        await runBusy("Pushing…") {
            _ = try await git.push(repoPath: repo)
            bannerMessage = String(appLocalized: "Pushed to remote")
            await refreshRepoContents(repoPath: repo)
        }
    }

    func discard(_ file: RemoteGit.ChangedFile) async {
        guard let repo = activeRepoPath else { return }
        await runBusy("Discarding…") {
            try await git.discard(repoPath: repo, file: file.path, status: file.status)
            bannerMessage = String(appLocalized: "Discarded changes")
            await refreshRepoContents(repoPath: repo)
        }
    }

    @discardableResult
    func checkout(_ branchName: String, create: Bool = false) async -> Bool {
        guard let repo = activeRepoPath else { return false }
        var ok = false
        await runBusy("Switching branch…") {
            try await git.checkout(repoPath: repo, branch: branchName, create: create)
            bannerMessage = String(appLocalized: "Switched to \(branchName)")
            ok = true
            await refreshRepoContents(repoPath: repo)
            await loadBranches()
        }
        return ok
    }

    private func runBusy(_ label: String, work: () async throws -> Void) async {
        busyAction = label
        errorMessage = nil
        defer { busyAction = nil }
        do {
            try await work()
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case RemoteGit.GitError.notConnected:
            return String(appLocalized: "Not connected to the computer.")
        case RemoteGit.GitError.notARepo:
            return String(appLocalized: "This folder is not a Git repository.")
        case RemoteGit.GitError.accessDenied:
            return String(appLocalized: "The computer refused access to this repository.")
        case RemoteGit.GitError.emptyMessage:
            return String(appLocalized: "Enter a commit message.")
        case RemoteGit.GitError.folderHasChanges:
            return String(appLocalized: "The folder has changes you have not seen yet. Look at it again before deleting it.")
        case RemoteGit.GitError.host(let msg):
            return msg
        default:
            return String(appLocalized: "Git operation failed.")
        }
    }
}
