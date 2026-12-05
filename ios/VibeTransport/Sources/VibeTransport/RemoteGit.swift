import Foundation

/// Git operations over the host's `GitHandler.js` socket events (`gitStatus`, `gitDiff`, `gitBranch`, `gitBranchList`,
/// `gitBranchCheckout`, `gitAdd`, `gitReset`, `gitCommit`, `gitPull`, `gitPush`, `gitLog`, `gitDiscard`, `gitScanRepos`).
/// Looks up the CURRENT `HostConnection` on every call so reconnects never leave stale sockets behind.
@MainActor
public struct RemoteGit {
    public enum FileStatus: String, Hashable, Sendable {
        case modified = "M"
        case added = "A"
        case deleted = "D"
        case renamed = "R"
        case untracked = "?"
        case copied = "C"
        case unmerged = "U"
        case unknown = "X"

        public init(wire: String) {
            let trimmed = wire.trimmingCharacters(in: .whitespacesAndNewlines)
            self = FileStatus(rawValue: trimmed) ?? .unknown
        }
    }

    public struct ChangedFile: Hashable, Sendable, Identifiable {
        public let status: FileStatus
        public let path: String
        public let added: Int
        public let deleted: Int
        public var id: String { "\(status.rawValue):\(path)" }

        public init(status: FileStatus, path: String, added: Int, deleted: Int) {
            self.status = status
            self.path = path
            self.added = added
            self.deleted = deleted
        }
    }

    public struct BranchInfo: Equatable, Sendable {
        public let name: String
        public let ahead: Int?
        public let behind: Int?

        public init(name: String, ahead: Int?, behind: Int?) {
            self.name = name
            self.ahead = ahead
            self.behind = behind
        }
    }

    public struct BranchEntry: Hashable, Sendable, Identifiable {
        public let name: String
        public let isCurrent: Bool
        public let isRemote: Bool
        public let upstream: String?
        public var id: String { "\(isRemote ? "r:" : "l:")\(name)" }

        public init(name: String, isCurrent: Bool, isRemote: Bool, upstream: String?) {
            self.name = name
            self.isCurrent = isCurrent
            self.isRemote = isRemote
            self.upstream = upstream
        }
    }

    public struct CommitEntry: Hashable, Sendable, Identifiable {
        public let hash: String
        public let message: String
        public var id: String { hash }

        public init(hash: String, message: String) {
            self.hash = hash
            self.message = message
        }
    }

    public struct RepoSummary: Hashable, Sendable, Identifiable {
        public let path: String
        public let name: String
        public let branch: String?
        public let changedCount: Int
        public var id: String { path }

        public init(path: String, name: String, branch: String?, changedCount: Int) {
            self.path = path
            self.name = name
            self.branch = branch
            self.changedCount = changedCount
        }
    }

    public enum GitError: Error, Equatable {
        case notConnected
        case notARepo
        case accessDenied
        case emptyMessage
        /// A working folder has more changes than the person agreed to lose.
        case folderHasChanges
        /// Publishing: the GitHub CLI is not installed, or not signed in, on that computer.
        case ghMissing
        case ghLoggedOut
        /// Publishing: the checkout is on no branch, or there is no remote (or several and none is `origin`).
        case detached
        case noRemote
        case host(String)
    }

    /// A pull request on GitHub, as the GitHub CLI on the computer reports it.
    public struct PullRequest: Equatable, Sendable {
        public var number: Int?
        public var url: URL
        /// OPEN, CLOSED or MERGED.
        public var state: String
        public var title: String

        public var isOpen: Bool { state.uppercased() == "OPEN" }

        public init(number: Int?, url: URL, state: String, title: String) {
            self.number = number
            self.url = url
            self.state = state
            self.title = title
        }
    }

    /// Whether a pull request can be opened from that computer, and the one the branch already has.
    public struct PullRequestStatus: Equatable, Sendable {
        public enum CLI: Equatable, Sendable { case missing, loggedOut, ready }
        public var cli: CLI
        public var branch: String?
        public var pullRequest: PullRequest?
        /// Why the lookup failed, when it was not simply "no pull request yet" (no GitHub remote, network...).
        public var problem: String?

        public init(cli: CLI, branch: String? = nil, pullRequest: PullRequest? = nil, problem: String? = nil) {
            self.cli = cli
            self.branch = branch
            self.pullRequest = pullRequest
            self.problem = problem
        }
    }

    let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    public func scanRepos(rootPath: String, force: Bool = false, timeout: TimeInterval = 15) async throws -> [RepoSummary] {
        let dict = try await ask("gitScanRepos", ["rootPath": rootPath, "force": force], timeout: timeout)
        guard let rows = dict["repos"] as? [[String: Any]] else { throw HostError.badReply("gitScanRepos: \(dict)") }
        return rows.compactMap { row in
            guard let path = row["path"] as? String, !path.isEmpty else { return nil }
            let name = (row["name"] as? String) ?? (path as NSString).lastPathComponent
            let branch = (row["branch"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let count = Self.int(row["changedCount"]) ?? 0
            return RepoSummary(path: path, name: name, branch: branch, changedCount: count)
        }
    }

    public func changedCount(repoPath: String, force: Bool = false, timeout: TimeInterval = 10) async throws -> Int {
        let dict = try await ask("gitChangedCount", ["repoPath": repoPath, "force": force], timeout: timeout)
        return Self.int(dict["count"]) ?? 0
    }

    public func status(repoPath: String, timeout: TimeInterval = 15) async throws -> [ChangedFile] {
        let dict = try await ask("gitStatus", ["repoPath": repoPath], timeout: timeout)
        guard let rows = dict["files"] as? [[String: Any]] else { throw HostError.badReply("gitStatus: \(dict)") }
        return rows.compactMap { row in
            guard let path = row["path"] as? String, !path.isEmpty else { return nil }
            let statusRaw = row["status"] as? String ?? "M"
            return ChangedFile(
                status: FileStatus(wire: statusRaw),
                path: path,
                added: Self.int(row["added"]) ?? 0,
                deleted: Self.int(row["deleted"]) ?? 0
            )
        }
    }

    public func branch(repoPath: String, timeout: TimeInterval = 10) async throws -> BranchInfo {
        let dict = try await ask("gitBranch", ["repoPath": repoPath], timeout: timeout)
        let name = (dict["branch"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BranchInfo(name: name, ahead: Self.int(dict["ahead"]), behind: Self.int(dict["behind"]))
    }

    public func diff(repoPath: String, file: String? = nil, status: FileStatus? = nil, timeout: TimeInterval = 15) async throws -> String {
        var payload: [String: Any] = ["repoPath": repoPath]
        if let file { payload["file"] = file }
        if let status { payload["status"] = status.rawValue }
        let dict = try await ask("gitDiff", payload, timeout: timeout)
        return dict["diff"] as? String ?? ""
    }

    public func stage(repoPath: String, files: [String]? = nil, timeout: TimeInterval = 15) async throws {
        var payload: [String: Any] = ["repoPath": repoPath]
        if let files, !files.isEmpty { payload["files"] = files }
        _ = try await ask("gitAdd", payload, timeout: timeout)
    }

    public func unstage(repoPath: String, files: [String]? = nil, timeout: TimeInterval = 15) async throws {
        var payload: [String: Any] = ["repoPath": repoPath]
        if let files, !files.isEmpty { payload["files"] = files }
        _ = try await ask("gitReset", payload, timeout: timeout)
    }

    public func commit(repoPath: String, message: String, timeout: TimeInterval = 20) async throws -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitError.emptyMessage }
        let dict = try await ask("gitCommit", ["repoPath": repoPath, "message": trimmed], timeout: timeout)
        return dict["output"] as? String ?? ""
    }

    public func pull(repoPath: String, timeout: TimeInterval = 30) async throws -> String {
        let dict = try await ask("gitPull", ["repoPath": repoPath], timeout: timeout)
        return dict["output"] as? String ?? ""
    }

    public func push(repoPath: String, timeout: TimeInterval = 30) async throws -> String {
        let dict = try await ask("gitPush", ["repoPath": repoPath], timeout: timeout)
        return dict["output"] as? String ?? ""
    }

    public func pullRequestStatus(repoPath: String, timeout: TimeInterval = 30) async throws -> PullRequestStatus {
        let dict = try await ask("gitPrStatus", ["repoPath": repoPath], timeout: timeout)
        return Self.parsePullRequestStatus(dict)
    }

    /// Pushes the branch (setting its upstream the first time) and opens a pull request. Without a title the GitHub CLI
    /// takes title and body from the commits. Returns the branch's open pull request when it already has one.
    public func createPullRequest(repoPath: String, title: String? = nil, body: String? = nil, base: String? = nil,
                                  draft: Bool = false, timeout: TimeInterval = 180) async throws -> (url: URL, existing: Bool) {
        var payload: [String: Any] = ["repoPath": repoPath, "draft": draft]
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { payload["title"] = title }
        if let body { payload["body"] = body }
        if let base { payload["base"] = base }
        let dict = try await ask("gitCreatePr", payload, timeout: timeout)
        guard let text = dict["url"] as? String, let url = URL(string: text), url.scheme == "https" || url.scheme == "http" else {
            throw HostError.badReply("gitCreatePr: \(dict)")
        }
        return (url, dict["existing"] as? Bool == true)
    }

    nonisolated static func parsePullRequestStatus(_ dict: [String: Any]) -> PullRequestStatus {
        let cli: PullRequestStatus.CLI = switch dict["gh"] as? String {
        case "ready": .ready
        case "loggedOut": .loggedOut
        default: .missing
        }
        var pr: PullRequest?
        if let row = dict["pr"] as? [String: Any], let text = row["url"] as? String, let url = URL(string: text),
           url.scheme == "https" || url.scheme == "http" {
            pr = PullRequest(number: int(row["number"]), url: url, state: row["state"] as? String ?? "", title: row["title"] as? String ?? "")
        }
        let branch = (dict["branch"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // For "not signed in" the CLI's own words: it also says so when it is offline or another account has a problem.
        let problem = ((dict["prError"] as? String) ?? (dict["detail"] as? String)).flatMap { $0.isEmpty ? nil : $0 }
        return PullRequestStatus(cli: cli, branch: branch, pullRequest: pr, problem: problem)
    }

    public func log(repoPath: String, limit: Int = 25, timeout: TimeInterval = 15) async throws -> [CommitEntry] {
        let dict = try await ask("gitLog", ["repoPath": repoPath, "limit": limit], timeout: timeout)
        guard let rows = dict["commits"] as? [[String: Any]] else { throw HostError.badReply("gitLog: \(dict)") }
        return rows.compactMap { row in
            guard let hash = row["hash"] as? String, !hash.isEmpty else { return nil }
            return CommitEntry(hash: hash, message: row["message"] as? String ?? "")
        }
    }

    public func discard(repoPath: String, file: String, status: FileStatus, timeout: TimeInterval = 15) async throws {
        _ = try await ask("gitDiscard", ["repoPath": repoPath, "file": file, "status": status.rawValue], timeout: timeout)
    }

    public func branches(repoPath: String, timeout: TimeInterval = 15) async throws -> [BranchEntry] {
        let dict = try await ask("gitBranchList", ["repoPath": repoPath], timeout: timeout)
        guard let rows = dict["branches"] as? [[String: Any]] else { throw HostError.badReply("gitBranchList: \(dict)") }
        return rows.compactMap { row in
            guard let name = row["name"] as? String, !name.isEmpty else { return nil }
            let isCurrent = (row["current"] as? Bool == true) || (row["isCurrent"] as? Bool == true)
            let isRemote = (row["remote"] as? Bool == true) || (row["isRemote"] as? Bool == true)
            let upstream = (row["upstream"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return BranchEntry(name: name, isCurrent: isCurrent, isRemote: isRemote, upstream: upstream)
        }
    }

    public func checkout(repoPath: String, branch: String, create: Bool = false, timeout: TimeInterval = 15) async throws {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitError.emptyMessage }
        _ = try await ask("gitBranchCheckout", ["repoPath": repoPath, "branch": trimmed, "create": create], timeout: timeout)
    }

    // MARK: helpers

    func ask(_ event: String, _ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        guard let conn = connection(), conn.state == .admitted else { throw GitError.notConnected }
        let reply: Any
        do {
            reply = try await conn.request(event, payload, timeout: timeout)
        } catch HostError.notAdmitted, HostError.connectionLost {
            throw GitError.notConnected
        }
        guard let dict = reply as? [String: Any] else { throw HostError.badReply("\(event): \(reply)") }
        guard dict["success"] as? Bool == true else {
            let msg = (dict["error"] as? String) ?? (dict["output"] as? String) ?? ""
            switch dict["code"] as? String {
            case "ghMissing": throw GitError.ghMissing
            case "ghLoggedOut": throw GitError.ghLoggedOut
            case "detached": throw GitError.detached
            case "noRemote": throw GitError.noRemote
            default: throw Self.mapError(msg)
            }
        }
        return dict
    }

    nonisolated static func mapError(_ message: String) -> GitError {
        let lower = message.lowercased()
        if lower.contains("not a git repository") { return .notARepo }
        if lower.contains("access denied") { return .accessDenied }
        if lower.contains("empty message") { return .emptyMessage }
        if lower.contains("use --force to delete") { return .folderHasChanges }
        return .host(message.isEmpty ? "Git request failed" : message)
    }

    nonisolated static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            if d.isFinite, d >= Double(Int.min), d <= Double(Int.max) { return Int(d) }
        }
        return nil
    }
}
