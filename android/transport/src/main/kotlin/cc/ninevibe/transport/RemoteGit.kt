package cc.ninevibe.transport

/**
 * Git operations over the host's `GitHandler.js` socket events (`gitStatus`, `gitDiff`, `gitBranch`, `gitBranchList`,
 * `gitBranchCheckout`, `gitAdd`, `gitReset`, `gitCommit`, `gitPull`, `gitPush`, `gitLog`, `gitDiscard`, `gitScanRepos`, `gitPrStatus`,
 * `gitCreatePr` and the worktree events of [RemoteWorktrees.kt]): the port of the iPhone's `RemoteGit`. Looks up the CURRENT
 * [HostConnection] on every call so reconnects never leave stale sockets behind.
 */
class RemoteGit(internal val connection: () -> HostConnection?) {
    enum class FileStatus(val raw: String) {
        Modified("M"), Added("A"), Deleted("D"), Renamed("R"), Untracked("?"), Copied("C"), Unmerged("U"), Unknown("X");

        companion object {
            fun ofWire(wire: String): FileStatus = values().firstOrNull { it.raw == wire.trim() } ?: Unknown
        }
    }

    data class ChangedFile(val status: FileStatus, val path: String, val added: Int, val deleted: Int) {
        val id: String get() = "${status.raw}:$path"
    }

    data class BranchInfo(val name: String, val ahead: Int?, val behind: Int?)

    data class BranchEntry(val name: String, val isCurrent: Boolean, val isRemote: Boolean, val upstream: String?) {
        val id: String get() = "${if (isRemote) "r:" else "l:"}$name"
    }

    data class CommitEntry(val hash: String, val message: String)

    data class RepoSummary(val path: String, val name: String, val branch: String?, val changedCount: Int)

    sealed class GitError(message: String) : Exception(message) {
        object NotConnected : GitError("Not connected to the computer.")
        object NotARepo : GitError("not a git repository")
        object AccessDenied : GitError("access denied")
        object EmptyMessage : GitError("empty message")
        /** A working folder has more changes than the person agreed to lose. */
        object FolderHasChanges : GitError("folder has changes")
        /** Publishing: the GitHub CLI is not installed, or not signed in, on that computer. */
        object GhMissing : GitError("gh missing")
        object GhLoggedOut : GitError("gh logged out")
        /** Publishing: the checkout is on no branch, or there is no remote (or several and none is `origin`). */
        object Detached : GitError("detached")
        object NoRemote : GitError("no remote")
        class Host(val text: String) : GitError(text)
    }

    /** A pull request on GitHub, as the GitHub CLI on the computer reports it. [state] is OPEN, CLOSED or MERGED. */
    data class PullRequest(val number: Int?, val url: String, val state: String, val title: String) {
        val isOpen: Boolean get() = state.uppercase() == "OPEN"
    }

    /** Whether a pull request can be opened from that computer, and the one the branch already has. */
    data class PullRequestStatus(val cli: Cli, val branch: String? = null, val pullRequest: PullRequest? = null, val problem: String? = null) {
        enum class Cli { Missing, LoggedOut, Ready }
    }

    data class CreatedPullRequest(val url: String, val existing: Boolean)

    suspend fun scanRepos(rootPath: String, force: Boolean = false, timeoutMillis: Long = 15_000): List<RepoSummary> {
        val dict = ask("gitScanRepos", mapOf("rootPath" to rootPath, "force" to force), timeoutMillis)
        val rows = JsonMaps.rows(dict["repos"]) ?: throw HostError.BadReply("gitScanRepos: $dict")
        return rows.mapNotNull { row ->
            val path = (row["path"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val name = row["name"] as? String ?: path.substringAfterLast('/')
            RepoSummary(path, name, (row["branch"] as? String)?.takeIf { it.isNotEmpty() }, int(row["changedCount"]) ?: 0)
        }
    }

    suspend fun changedCount(repoPath: String, force: Boolean = false, timeoutMillis: Long = 10_000): Int =
        int(ask("gitChangedCount", mapOf("repoPath" to repoPath, "force" to force), timeoutMillis)["count"]) ?: 0

    suspend fun status(repoPath: String, timeoutMillis: Long = 15_000): List<ChangedFile> {
        val dict = ask("gitStatus", mapOf("repoPath" to repoPath), timeoutMillis)
        val rows = JsonMaps.rows(dict["files"]) ?: throw HostError.BadReply("gitStatus: $dict")
        return rows.mapNotNull { row ->
            val path = (row["path"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            ChangedFile(FileStatus.ofWire(row["status"] as? String ?: "M"), path, int(row["added"]) ?: 0, int(row["deleted"]) ?: 0)
        }
    }

    suspend fun branch(repoPath: String, timeoutMillis: Long = 10_000): BranchInfo {
        val dict = ask("gitBranch", mapOf("repoPath" to repoPath), timeoutMillis)
        return BranchInfo((dict["branch"] as? String)?.trim() ?: "", int(dict["ahead"]), int(dict["behind"]))
    }

    suspend fun diff(repoPath: String, file: String? = null, status: FileStatus? = null, timeoutMillis: Long = 15_000): String {
        val payload = linkedMapOf<String, Any?>("repoPath" to repoPath)
        if (file != null) payload["file"] = file
        if (status != null) payload["status"] = status.raw
        return ask("gitDiff", payload, timeoutMillis)["diff"] as? String ?: ""
    }

    suspend fun stage(repoPath: String, files: List<String>? = null, timeoutMillis: Long = 15_000) {
        ask("gitAdd", filesPayload(repoPath, files), timeoutMillis)
    }

    suspend fun unstage(repoPath: String, files: List<String>? = null, timeoutMillis: Long = 15_000) {
        ask("gitReset", filesPayload(repoPath, files), timeoutMillis)
    }

    private fun filesPayload(repoPath: String, files: List<String>?): Map<String, Any?> =
        linkedMapOf<String, Any?>("repoPath" to repoPath).also { if (!files.isNullOrEmpty()) it["files"] = files }

    suspend fun commit(repoPath: String, message: String, timeoutMillis: Long = 20_000): String {
        val trimmed = message.trim()
        if (trimmed.isEmpty()) throw GitError.EmptyMessage
        return ask("gitCommit", mapOf("repoPath" to repoPath, "message" to trimmed), timeoutMillis)["output"] as? String ?: ""
    }

    suspend fun pull(repoPath: String, timeoutMillis: Long = 30_000): String =
        ask("gitPull", mapOf("repoPath" to repoPath), timeoutMillis)["output"] as? String ?: ""

    suspend fun push(repoPath: String, timeoutMillis: Long = 30_000): String =
        ask("gitPush", mapOf("repoPath" to repoPath), timeoutMillis)["output"] as? String ?: ""

    suspend fun pullRequestStatus(repoPath: String, timeoutMillis: Long = 30_000): PullRequestStatus =
        parsePullRequestStatus(ask("gitPrStatus", mapOf("repoPath" to repoPath), timeoutMillis))

    /**
     * Pushes the branch (setting its upstream the first time) and opens a pull request. Without a title the GitHub CLI takes
     * title and body from the commits. Returns the branch's open pull request when it already has one.
     */
    suspend fun createPullRequest(
        repoPath: String, title: String? = null, body: String? = null, base: String? = null, draft: Boolean = false, timeoutMillis: Long = 180_000,
    ): CreatedPullRequest {
        val payload = linkedMapOf<String, Any?>("repoPath" to repoPath, "draft" to draft)
        title?.trim()?.takeIf { it.isNotEmpty() }?.let { payload["title"] = it }
        if (body != null) payload["body"] = body
        if (base != null) payload["base"] = base
        val dict = ask("gitCreatePr", payload, timeoutMillis)
        val url = (dict["url"] as? String)?.takeIf(::isWebLink) ?: throw HostError.BadReply("gitCreatePr: $dict")
        return CreatedPullRequest(url, dict["existing"] == true)
    }

    suspend fun log(repoPath: String, limit: Int = 25, timeoutMillis: Long = 15_000): List<CommitEntry> {
        val dict = ask("gitLog", mapOf("repoPath" to repoPath, "limit" to limit), timeoutMillis)
        val rows = JsonMaps.rows(dict["commits"]) ?: throw HostError.BadReply("gitLog: $dict")
        return rows.mapNotNull { row ->
            val hash = (row["hash"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            CommitEntry(hash, row["message"] as? String ?: "")
        }
    }

    suspend fun discard(repoPath: String, file: String, status: FileStatus, timeoutMillis: Long = 15_000) {
        ask("gitDiscard", mapOf("repoPath" to repoPath, "file" to file, "status" to status.raw), timeoutMillis)
    }

    suspend fun branches(repoPath: String, timeoutMillis: Long = 15_000): List<BranchEntry> {
        val dict = ask("gitBranchList", mapOf("repoPath" to repoPath), timeoutMillis)
        val rows = JsonMaps.rows(dict["branches"]) ?: throw HostError.BadReply("gitBranchList: $dict")
        return rows.mapNotNull { row ->
            val name = (row["name"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            BranchEntry(
                name,
                isCurrent = row["current"] == true || row["isCurrent"] == true,
                isRemote = row["remote"] == true || row["isRemote"] == true,
                upstream = (row["upstream"] as? String)?.takeIf { it.isNotEmpty() },
            )
        }
    }

    suspend fun checkout(repoPath: String, branch: String, create: Boolean = false, timeoutMillis: Long = 15_000) {
        val trimmed = branch.trim()
        if (trimmed.isEmpty()) throw GitError.EmptyMessage
        ask("gitBranchCheckout", mapOf("repoPath" to repoPath, "branch" to trimmed, "create" to create), timeoutMillis)
    }

    // helpers

    internal suspend fun ask(event: String, payload: Map<String, Any?>, timeoutMillis: Long): Map<String, Any?> {
        val conn = connection()?.takeIf { it.state == HostConnection.State.Admitted } ?: throw GitError.NotConnected
        val reply = try {
            conn.request(event, payload, timeoutMillis)
        } catch (e: HostError.NotAdmitted) {
            throw GitError.NotConnected
        } catch (e: HostError.ConnectionLost) {
            throw GitError.NotConnected
        }
        val dict = JsonMaps.mapOf(reply) ?: throw HostError.BadReply("$event: $reply")
        if (dict["success"] != true) {
            val msg = (dict["error"] as? String) ?: (dict["output"] as? String) ?: ""
            throw when (dict["code"] as? String) {
                "ghMissing" -> GitError.GhMissing
                "ghLoggedOut" -> GitError.GhLoggedOut
                "detached" -> GitError.Detached
                "noRemote" -> GitError.NoRemote
                else -> mapError(msg)
            }
        }
        return dict
    }

    companion object {
        const val TASK_BRANCH_PREFIX = "tao/"

        fun mapError(message: String): GitError {
            val lower = message.lowercase()
            return when {
                lower.contains("not a git repository") -> GitError.NotARepo
                lower.contains("access denied") -> GitError.AccessDenied
                lower.contains("empty message") -> GitError.EmptyMessage
                lower.contains("use --force to delete") -> GitError.FolderHasChanges
                else -> GitError.Host(message.ifEmpty { "Git request failed" })
            }
        }

        internal fun int(value: Any?): Int? = JsonMaps.exactInt(value)

        /** Only an http(s) link is shown or opened. */
        fun isWebLink(text: String): Boolean {
            val uri = try { java.net.URI(text) } catch (_: java.net.URISyntaxException) { return false }
            return (uri.scheme == "https" || uri.scheme == "http") && !uri.host.isNullOrEmpty()
        }

        fun parsePullRequestStatus(dict: Map<String, Any?>): PullRequestStatus {
            val cli = when (dict["gh"] as? String) {
                "ready" -> PullRequestStatus.Cli.Ready
                "loggedOut" -> PullRequestStatus.Cli.LoggedOut
                else -> PullRequestStatus.Cli.Missing
            }
            var pr: PullRequest? = null
            val row = JsonMaps.mapOf(dict["pr"])
            val url = row?.get("url") as? String
            if (row != null && url != null && isWebLink(url)) pr = PullRequest(int(row["number"]), url, row["state"] as? String ?: "", row["title"] as? String ?: "")
            val branch = (dict["branch"] as? String)?.takeIf { it.isNotEmpty() }
            // For "not signed in" the CLI's own words: it also says so when it is offline or another account has a problem.
            val problem = ((dict["prError"] as? String) ?: (dict["detail"] as? String))?.takeIf { it.isNotEmpty() }
            return PullRequestStatus(cli, branch, pr, problem)
        }
    }
}
