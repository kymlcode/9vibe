package cc.ninevibe.transport

import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/*
 * A folder and branch of its own for one task (a git worktree), so several agents can change the same project at once. The host
 * chooses the folder and the branch name (`gitTaskWorktreeAdd`); deleting asks first what would be lost. The port of the iPhone's
 * `RemoteWorktrees.swift` (shared/protocol.md 10a).
 */

/** Where a session's folder stands in git, as the session list reports it. */
data class GitCheckout(
    /** Null on a detached HEAD. */
    val branch: String? = null,
    /** Set when the folder is a working copy of another one. */
    val worktree: GitWorktree? = null,
) {
    /** The branch as a row shows it: ours without the prefix they all have. */
    val shortBranch: String? get() = branch?.let { if (it.startsWith(RemoteGit.TASK_BRANCH_PREFIX)) it.substring(RemoteGit.TASK_BRANCH_PREFIX.length) else it }
}

data class GitWorktree(
    val path: String,
    /** The project it belongs to. */
    val main: String,
    /** Made by us for a task. Only these are offered for deletion together with their session. */
    val isTask: Boolean,
)

/** One row of [RemoteGit.worktrees]. */
data class WorktreeEntry(val path: String, val branch: String?, val isMain: Boolean, val isTask: Boolean) {
    val id: String get() = path
}

data class NewTaskFolder(
    /** The working folder itself. */
    val path: String,
    /** Where the session starts: the same folder inside the project as the one that was asked for. */
    val cwd: String,
    val branch: String,
)

/** What deleting a working folder takes with it. */
data class WorktreeLosses(
    /** Changes that are in no commit (files, and submodule commits that were not pushed). Null when the host could not tell. */
    val changedFiles: Int?,
    /** Commits no other branch and no remote has. They are not lost: their branch stays, and the host makes one when they are on none. */
    val ownCommits: Int?,
    /** Sessions that run in the folder and end with it. */
    val sessions: List<Session>,
) {
    data class Session(val id: String, val name: String)

    /**
     * What goes when the folder goes, for the question before deleting it. [besides] is the session that is being closed anyway.
     * The translations are in the app's text table ([AppText]).
     */
    fun text(branch: String?, besides: String? = null): String {
        val lines = ArrayList<String>()
        when (val n = changedFiles) {
            null -> lines += AppText.string("The computer could not tell whether the folder has changes. It is only deleted when it has none.")
            0 -> lines += AppText.string("All changes in the folder are committed. Files git ignores, like .env, are deleted too.")
            else -> lines += AppText.string("Changes that are in no commit and will be lost: %s. Files git ignores, like .env, are deleted too.", n)
        }
        if (ownCommits != null && ownCommits > 0) {
            lines += if (branch != null) AppText.string("Commits that exist only on the branch %s: %s. The branch stays.", branch, ownCommits)
            else AppText.string("Commits that are on no branch: %s. They are kept on a new branch.", ownCommits)
        }
        val others = sessions.filter { it.id != besides }.map { it.name }
        if (others.isNotEmpty()) lines += AppText.string("These sessions also run in the folder and end: %s", joinList(others))
        return lines.joinToString("\n\n")
    }

    companion object {
        /** "A, B, and C" in English, "A、B和C" in Chinese (the iPhone's list formatter). */
        fun joinList(items: List<String>): String {
            val zh = AppText.languageTag.startsWith("zh")
            return when {
                items.size <= 1 -> items.firstOrNull() ?: ""
                zh -> items.dropLast(1).joinToString("、") + "和" + items.last()
                items.size == 2 -> "${items[0]} and ${items[1]}"
                else -> items.dropLast(1).joinToString(", ") + ", and " + items.last()
            }
        }
    }
}

/** What can be chosen when a new session is to work in a folder of its own. */
data class TaskFolderOffer(
    /** Checked out in the project now; the base when nothing is chosen. */
    val current: String?,
    /** Other branches to start from, the local ones first. */
    val others: List<String>,
    /** The folder already is a task's own one. Another session there usually means the same task. */
    val isInTaskFolder: Boolean,
)

/**
 * Null when [folder] is in no git repository, or the host is too old to make such folders. Throws when that is not known,
 * because the connection is gone or the answer did not come.
 */
suspend fun RemoteGit.taskFolderOffer(folder: String): TaskFolderOffer? {
    val rows: List<Map<String, Any?>>
    val branches: List<RemoteGit.BranchEntry>
    try {
        rows = JsonMaps.rows(ask("gitWorktreeList", mapOf("repoPath" to folder), 15_000)["worktrees"]) ?: emptyList()
        if (rows.firstOrNull()?.get("isTask") == null) return null
        branches = branches(folder)
    } catch (e: RemoteGit.GitError) {
        if (e === RemoteGit.GitError.NotConnected) throw e
        return null
    }
    val current = branches.firstOrNull { it.isCurrent }?.name
    val others = branches.filter { !it.isCurrent }
    val isInTaskFolder = rows.any { row ->
        val path = row["path"] as? String
        row["isTask"] == true && path != null && (folder == path || folder.startsWith("$path/"))
    }
    return TaskFolderOffer(current, (others.filter { !it.isRemote } + others.filter { it.isRemote }).map { it.name }, isInTaskFolder)
}

/** Makes a folder for the task and starts something in it. When that fails or was cancelled, the folder goes away again. */
suspend fun <T> RemoteGit.withTaskFolder(project: String, name: String, base: String?, start: suspend (NewTaskFolder) -> T): T {
    val folder = addTaskWorktree(project, name, base)
    try {
        currentCoroutineContext().ensureActive()
        return start(folder)
    } catch (e: Throwable) {
        // Even when the work was cancelled the folder has to go: the cleanup is not cancellable.
        withContext(NonCancellable) { try { removeWorktree(folder.path, project, folder.branch, null) } catch (_: Exception) {} }
        throw e
    }
}

/** Makes the folder. Takes as long as git needs to check the project out. */
suspend fun RemoteGit.addTaskWorktree(repoPath: String, name: String, base: String? = null, timeoutMillis: Long = 180_000): NewTaskFolder {
    val payload = linkedMapOf<String, Any?>("repoPath" to repoPath, "name" to name)
    if (base != null) payload["base"] = base
    val dict = ask("gitTaskWorktreeAdd", payload, timeoutMillis)
    val path = dict["path"] as? String
    val branch = dict["branch"] as? String
    if (path == null || branch == null) throw HostError.BadReply("gitTaskWorktreeAdd: $dict")
    return NewTaskFolder(path, dict["cwd"] as? String ?: path, branch)
}

suspend fun RemoteGit.worktrees(repoPath: String, timeoutMillis: Long = 15_000): List<WorktreeEntry> {
    val dict = ask("gitWorktreeList", mapOf("repoPath" to repoPath), timeoutMillis)
    val rows = JsonMaps.rows(dict["worktrees"]) ?: throw HostError.BadReply("gitWorktreeList: $dict")
    return rows.mapNotNull { row ->
        val path = (row["path"] as? String)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
        if (row["bare"] == true) return@mapNotNull null
        WorktreeEntry(path, row["branch"] as? String, row["isMain"] == true, row["isTask"] == true)
    }
}

/** Changes nothing. */
suspend fun RemoteGit.losses(removing: String, repoPath: String, timeoutMillis: Long = 20_000): WorktreeLosses {
    val dict = ask("gitWorktreeRemove", mapOf("repoPath" to repoPath, "worktreePath" to removing, "probe" to true), timeoutMillis)
    val sessions = (JsonMaps.rows(dict["sessions"]) ?: emptyList()).mapNotNull { row ->
        val id = row["id"] as? String ?: return@mapNotNull null
        WorktreeLosses.Session(id, row["name"] as? String ?: id)
    }
    return WorktreeLosses(RemoteGit.int(dict["changedCount"]), RemoteGit.int(dict["ownCommits"]), sessions)
}

/**
 * Ends the sessions in the folder and deletes it. The host refuses, with the sessions still running, when there is more to lose
 * than [agreedTo], which is what the person was shown. Returns whether the branch stayed, because it has commits that are
 * nowhere else.
 */
suspend fun RemoteGit.removeWorktree(path: String, repoPath: String, branch: String?, agreedTo: WorktreeLosses?, timeoutMillis: Long = 60_000): Boolean {
    val changes = agreedTo?.changedFiles ?: 0
    val payload = linkedMapOf<String, Any?>("repoPath" to repoPath, "worktreePath" to path, "confirmed" to true, "force" to (changes > 0))
    if (changes > 0) payload["seenChanges"] = changes
    // A branch of the person's own that is checked out in there is not part of the task.
    if (branch != null && branch.startsWith(RemoteGit.TASK_BRANCH_PREFIX)) payload["deleteBranch"] = branch
    return ask("gitWorktreeRemove", payload, timeoutMillis)["branchKept"] == true
}

/** The `git` field of a session in `getSessions`. */
fun checkoutFrom(value: Any?): GitCheckout? {
    val dict = JsonMaps.mapOf(value) ?: return null
    var worktree: GitWorktree? = null
    val row = JsonMaps.mapOf(dict["worktree"])
    val path = row?.get("path") as? String
    val main = row?.get("main") as? String
    if (row != null && path != null && main != null) worktree = GitWorktree(path, main, row["isTask"] == true)
    return GitCheckout(dict["branch"] as? String, worktree)
}
