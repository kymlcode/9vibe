package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope

/**
 * Source control for one folder: the repository (or several found under the folder), its branch, changes, history, and the
 * actions on them. The port of the iPhone's `GitModel`. Single-threaded like the other models; [onChange] is called after every
 * change of what is shown. The words in [errorMessage], [bannerMessage] and [busyAction] go through [AppText].
 */
class GitModel(private val git: RemoteGit, private val files: RemoteFiles? = null) {
    var rootPath: String? = null
        private set
    var activeRepoPath: String? = null
        private set
    var repos: List<RemoteGit.RepoSummary> = emptyList()
        private set
    var branch: RemoteGit.BranchInfo? = null
        private set
    var branches: List<RemoteGit.BranchEntry> = emptyList()
        private set
    var changedFiles: List<RemoteGit.ChangedFile> = emptyList()
        private set
    var commits: List<RemoteGit.CommitEntry> = emptyList()
        private set
    var loading = false
        private set
    var busyAction: String? = null
        private set
    var notARepo = false
        private set
    var errorMessage: String? = null
        set(value) { field = value; changed() }
    var bannerMessage: String? = null
        set(value) { field = value; changed() }

    /** The repository the rows of [changedFiles] were read from. Acts on a row go there, whatever repository is chosen meanwhile. */
    var rowsRepoPath: String? = null
        private set

    var onChange: (() -> Unit)? = null
    private fun changed() { onChange?.invoke() }

    /** Counts every load, refresh and choice of repository; a load that was overtaken by one of them drops its answer. */
    private var generation = 0
    private var refreshSeq = 0
    private var shownSeq = 0

    /** Loads and refreshes that are still waiting: the sheet is "loading" until the last one ends, however they overtake one another. */
    private var inFlight = 0
    private fun beginLoading() { inFlight++; loading = true }
    private fun endLoading() { inFlight--; loading = inFlight > 0 }

    val activeRepoName: String
        get() {
            val active = activeRepoPath
            if (active != null) {
                repos.firstOrNull { it.path == active }?.let { return it.name }
                if (active.isNotEmpty()) return active.trimEnd('/').substringAfterLast('/').ifEmpty { active }
            }
            return AppText.string("Repository")
        }

    /** Resolves [initialPath] (the home folder when null), discovers repositories, and loads status, branch and log. */
    suspend fun load(initialPath: String?) {
        val gen = ++generation
        beginLoading()
        errorMessage = null
        notARepo = false
        changed()
        try {
            var target = initialPath?.trim()
            if (target.isNullOrEmpty()) {
                target = try { files?.list(null)?.path } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            }
            if (target.isNullOrEmpty()) {
                errorMessage = AppText.string("Not connected to the computer.")
                return
            }
            rootPath = target

            // Try the folder itself as a repository first; the nested ones are looked up in parallel.
            val (scanned, direct) = coroutineScope {
                val scan = async { try { git.scanRepos(target, force = false) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() } }
                val direct = async { runCatchingNotCancel { git.branch(target) } }
                scan.await() to direct.await()
            }
            if (gen != generation) return
            repos = scanned
            val info = direct.getOrNull()
            if (info != null) {
                activeRepoPath = target
                branch = info
                refreshRepoContents(target)
            } else {
                val err = direct.exceptionOrNull()
                val first = scanned.firstOrNull()
                if (first != null) {
                    activeRepoPath = first.path
                    refreshRepoContents(first.path)
                } else if (err === RemoteGit.GitError.NotARepo) {
                    notARepo = true
                    activeRepoPath = null
                    branch = null
                    changedFiles = emptyList()
                    rowsRepoPath = null
                    commits = emptyList()
                } else {
                    errorMessage = describe(err ?: IllegalStateException())
                }
            }
        } finally {
            endLoading()
            changed()
        }
    }

    suspend fun selectRepo(repoPath: String) {
        generation++
        activeRepoPath = repoPath
        notARepo = false
        errorMessage = null
        beginLoading()
        changed()
        try { refreshRepoContents(repoPath) } finally { endLoading(); changed() }
    }

    suspend fun refresh() {
        val repo = activeRepoPath
        if (repo == null) { load(rootPath); return }
        generation++
        beginLoading()
        errorMessage = null
        changed()
        try { refreshRepoContents(repo) } finally { endLoading(); changed() }
    }

    /**
     * Reads the repository and shows it, unless another repository is chosen by now or a read that began later has been shown already
     * (answers may arrive in any order, and every action refreshes too).
     */
    private suspend fun refreshRepoContents(repoPath: String) {
        val seq = ++refreshSeq
        val (b, s, l) = coroutineScope {
            val b = async { runCatchingNotCancel { git.branch(repoPath) } }
            val s = async { runCatchingNotCancel { git.status(repoPath) } }
            val l = async { runCatchingNotCancel { git.log(repoPath, limit = 30) } }
            Triple(b.await(), s.await(), l.await())
        }
        if (repoPath != activeRepoPath || seq < shownSeq) return
        shownSeq = seq
        b.getOrNull()?.let { branch = it }
        s.fold({
            changedFiles = it
            rowsRepoPath = repoPath
            notARepo = false
        }, { err ->
            if (err === RemoteGit.GitError.NotARepo) { notARepo = true; changedFiles = emptyList(); rowsRepoPath = repoPath } else errorMessage = describe(err)
        })
        l.getOrNull()?.let { commits = it }
        changed()
    }

    suspend fun loadBranches() {
        val repo = activeRepoPath ?: return
        try {
            val list = git.branches(repo)
            if (repo != activeRepoPath) return
            branches = list
            changed()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errorMessage = describe(e)
        }
    }

    suspend fun diff(file: RemoteGit.ChangedFile): String {
        val repo = rowsRepoPath ?: activeRepoPath ?: throw RemoteGit.GitError.NotARepo
        return git.diff(repo, file.path, file.status)
    }

    suspend fun stageAll() {
        val repo = rowsRepoPath ?: activeRepoPath ?: return
        runBusy("Staging…") {
            git.stage(repo, null)
            bannerMessage = AppText.string("Staged all changes")
            refreshRepoContents(repo)
        }
    }

    suspend fun stage(file: RemoteGit.ChangedFile) {
        val repo = rowsRepoPath ?: activeRepoPath ?: return
        runBusy("Staging…") { git.stage(repo, listOf(file.path)); refreshRepoContents(repo) }
    }

    suspend fun unstage(file: RemoteGit.ChangedFile) {
        val repo = rowsRepoPath ?: activeRepoPath ?: return
        runBusy("Unstaging…") { git.unstage(repo, listOf(file.path)); refreshRepoContents(repo) }
    }

    suspend fun commit(message: String, stageAllFirst: Boolean = false): Boolean {
        val repo = rowsRepoPath ?: activeRepoPath ?: return false
        val trimmed = message.trim()
        if (trimmed.isEmpty()) { errorMessage = AppText.string("Enter a commit message."); return false }
        var succeeded = false
        runBusy("Committing…") {
            if (stageAllFirst) git.stage(repo, null)
            git.commit(repo, trimmed)
            bannerMessage = AppText.string("Committed changes")
            succeeded = true
            refreshRepoContents(repo)
        }
        return succeeded
    }

    suspend fun pull() {
        val repo = activeRepoPath ?: return
        runBusy("Pulling…") {
            val out = git.pull(repo).trim()
            bannerMessage = if (out.isEmpty()) AppText.string("Pulled latest changes") else out.take(120)
            refreshRepoContents(repo)
        }
    }

    suspend fun push() {
        val repo = activeRepoPath ?: return
        runBusy("Pushing…") {
            git.push(repo)
            bannerMessage = AppText.string("Pushed to remote")
            refreshRepoContents(repo)
        }
    }

    suspend fun discard(file: RemoteGit.ChangedFile) {
        val repo = rowsRepoPath ?: activeRepoPath ?: return
        runBusy("Discarding…") {
            git.discard(repo, file.path, file.status)
            bannerMessage = AppText.string("Discarded changes")
            refreshRepoContents(repo)
        }
    }

    suspend fun checkout(branchName: String, create: Boolean = false): Boolean {
        val repo = activeRepoPath ?: return false
        var ok = false
        runBusy("Switching branch…") {
            git.checkout(repo, branchName, create)
            bannerMessage = AppText.string("Switched to %s", branchName)
            ok = true
            refreshRepoContents(repo)
            loadBranches()
        }
        return ok
    }

    private suspend fun runBusy(label: String, work: suspend () -> Unit) {
        busyAction = AppText.string(label)
        errorMessage = null
        changed()
        try {
            work()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errorMessage = describe(e)
        } finally {
            busyAction = null
            changed()
        }
    }

    private inline fun <T> runCatchingNotCancel(block: () -> T): Result<T> =
        try { Result.success(block()) } catch (e: CancellationException) { throw e } catch (e: Exception) { Result.failure(e) }

    companion object {
        fun describe(error: Throwable): String = when (error) {
            RemoteGit.GitError.NotConnected -> AppText.string("Not connected to the computer.")
            RemoteGit.GitError.NotARepo -> AppText.string("This folder is not a Git repository.")
            RemoteGit.GitError.AccessDenied -> AppText.string("The computer refused access to this repository.")
            RemoteGit.GitError.EmptyMessage -> AppText.string("Enter a commit message.")
            RemoteGit.GitError.FolderHasChanges -> AppText.string("The folder has changes you have not seen yet. Look at it again before deleting it.")
            is RemoteGit.GitError.Host -> error.text
            else -> AppText.string("Git operation failed.")
        }
    }
}
