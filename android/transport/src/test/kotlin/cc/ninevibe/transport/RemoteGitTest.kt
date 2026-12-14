package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

private fun rowsOf(vararg rows: JSONObject) = JSONArray(rows.toList())

class RemoteGitTest {
    private suspend fun git(reply: (String, Map<*, *>) -> JSONObject?): Triple<RemoteGit, FakeWire, HostConnection> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items -> reply(event, items.firstOrNull() as? Map<*, *> ?: emptyMap<Any, Any>())?.let { listOf(it) } }
        return Triple(RemoteGit { conn }, wire, conn)
    }

    private fun success() = JSONObject().put("success", true)

    @Test fun theBasicRoundTripsReadWhatTheHostSays() = runBlocking<Unit> {
        val (git, wire, _) = git { event, payload ->
            when (event) {
                "gitBranch" -> success().put("branch", "main").put("ahead", 2).put("behind", 1)
                "gitStatus" -> success().put("files", rowsOf(JSONObject().put("status", "M").put("path", "Sources/App.swift").put("added", 5).put("deleted", 2), JSONObject().put("status", "?").put("path", "n.txt"), JSONObject().put("status", "Z").put("path", "odd")))
                "gitDiff" -> success().put("diff", "@@ -1,2 +1,2 @@\n-old\n+new")
                "gitCommit" -> { assertEquals("feat: stage 6", payload["message"]); success().put("output", "[main abc1234] feat: stage 6") }
                "gitLog" -> success().put("commits", rowsOf(JSONObject().put("hash", "abc1234").put("message", "feat: stage 6"), JSONObject().put("message", "no hash")))
                "gitBranchList" -> success().put("branches", rowsOf(JSONObject().put("name", "main").put("current", true).put("remote", false), JSONObject().put("name", "origin/main").put("isRemote", true).put("upstream", "")))
                "gitChangedCount" -> success().put("count", 7)
                "gitScanRepos" -> success().put("repos", rowsOf(JSONObject().put("path", "/r/a").put("name", "a").put("branch", "dev").put("changedCount", 3), JSONObject().put("path", "/r/b"), JSONObject().put("name", "no path")))
                else -> success()
            }
        }
        assertEquals(RemoteGit.BranchInfo("main", 2, 1), git.branch("/repo"))
        val status = git.status("/repo")
        assertEquals(listOf(RemoteGit.FileStatus.Modified, RemoteGit.FileStatus.Untracked, RemoteGit.FileStatus.Unknown), status.map { it.status })
        assertEquals(RemoteGit.ChangedFile(RemoteGit.FileStatus.Modified, "Sources/App.swift", 5, 2), status[0])
        assertEquals("M:Sources/App.swift", status[0].id)
        assertTrue(git.diff("/repo", "Sources/App.swift", RemoteGit.FileStatus.Modified).contains("+new"))
        assertEquals(mapOf("repoPath" to "/repo", "file" to "Sources/App.swift", "status" to "M"), wire.emitted("gitDiff").first().first())
        assertEquals(listOf(RemoteGit.CommitEntry("abc1234", "feat: stage 6")), git.log("/repo"))
        val branches = git.branches("/repo")
        assertEquals(listOf(RemoteGit.BranchEntry("main", true, false, null), RemoteGit.BranchEntry("origin/main", false, true, null)), branches)
        assertEquals("l:main", branches[0].id); assertEquals("r:origin/main", branches[1].id)
        assertEquals(7, git.changedCount("/repo"))
        assertEquals(listOf(RemoteGit.RepoSummary("/r/a", "a", "dev", 3), RemoteGit.RepoSummary("/r/b", "b", null, 0)), git.scanRepos("/r", force = true))
        assertEquals(mapOf("rootPath" to "/r", "force" to true), wire.emitted("gitScanRepos").first().first())
        assertTrue(git.commit("/repo", "  feat: stage 6 \n").contains("abc1234"))
    }

    @Test fun anEmptyCommitMessageOrBranchNameNeverReachesTheHost() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ -> success() }
        try { git.commit("/repo", "   "); fail() } catch (e: RemoteGit.GitError.EmptyMessage) {}
        try { git.checkout("/repo", "  "); fail() } catch (e: RemoteGit.GitError.EmptyMessage) {}
        assertTrue(wire.emitted("gitCommit").isEmpty() && wire.emitted("gitBranchCheckout").isEmpty())
    }

    @Test fun stagingSendsTheFilesOnlyWhenThereAreSome() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ -> success() }
        git.stage("/repo"); git.stage("/repo", listOf("a", "b")); git.unstage("/repo", emptyList()); git.unstage("/repo", listOf("c"))
        assertEquals(listOf(mapOf("repoPath" to "/repo"), mapOf("repoPath" to "/repo", "files" to listOf("a", "b"))), wire.emitted("gitAdd").map { it.first() })
        assertEquals(listOf(mapOf("repoPath" to "/repo"), mapOf("repoPath" to "/repo", "files" to listOf("c"))), wire.emitted("gitReset").map { it.first() })
        git.discard("/repo", "x.txt", RemoteGit.FileStatus.Untracked)
        assertEquals(mapOf("repoPath" to "/repo", "file" to "x.txt", "status" to "?"), wire.emitted("gitDiscard").first().first())
        git.checkout("/repo", " feature ", create = true)
        assertEquals(mapOf("repoPath" to "/repo", "branch" to "feature", "create" to true), wire.emitted("gitBranchCheckout").first().first())
    }

    @Test fun hostRefusalsBecomeTypedErrors() = runBlocking<Unit> {
        val table = listOf(
            "fatal: not a git repository (or any of the parent directories)" to RemoteGit.GitError.NotARepo,
            "Access denied" to RemoteGit.GitError.AccessDenied,
            "Empty message" to RemoteGit.GitError.EmptyMessage,
            "'/w/menu' contains modified or untracked files, use --force to delete it" to RemoteGit.GitError.FolderHasChanges,
        )
        for ((text, expected) in table) {
            val (git, _, _) = git { _, _ -> JSONObject().put("success", false).put("error", text) }
            try { git.status("/repo"); fail(text) } catch (e: RemoteGit.GitError) { assertTrue(text, e === expected) }
        }
        val (git, _, _) = git { _, _ -> JSONObject().put("success", false).put("output", "rejected (fetch first)") }
        try { git.push("/repo"); fail() } catch (e: RemoteGit.GitError.Host) { assertEquals("rejected (fetch first)", e.text) }
        val (empty, _, _) = git { _, _ -> JSONObject().put("success", false) }
        try { empty.pull("/repo"); fail() } catch (e: RemoteGit.GitError.Host) { assertEquals("Git request failed", e.text) }
    }

    @Test fun malformedAnswersAreBadRepliesNotCrashes() = runBlocking<Unit> {
        val (git, _, _) = git { _, _ -> success().put("files", "not a list").put("commits", 5).put("branches", JSONObject.NULL).put("repos", "x") }
        for (call in listOf<suspend () -> Any?>({ git.status("/r") }, { git.log("/r") }, { git.branches("/r") }, { git.scanRepos("/r") })) {
            try { call(); fail() } catch (e: HostError.BadReply) {}
        }
    }

    @Test fun absurdNumbersAreNoNumbers() = runBlocking<Unit> {
        val (git, _, _) = git { event, _ ->
            if (event == "gitBranch") success().put("branch", " main ").put("ahead", 1e300).put("behind", "3")
            else success().put("files", rowsOf(JSONObject().put("status", "A").put("path", "p").put("added", 9e18).put("deleted", -4)))
        }
        assertEquals(RemoteGit.BranchInfo("main", null, null), git.branch("/r"))
        assertEquals(RemoteGit.ChangedFile(RemoteGit.FileStatus.Added, "p", 0, -4), git.status("/r").single())
    }

    @Test fun noConnectionAndALostLinkAreNotConnected() = runBlocking<Unit> {
        try { RemoteGit { null }.status("/r"); fail() } catch (e: RemoteGit.GitError.NotConnected) {}
        val (git, wire, _) = git { _, _ -> null }
        val job = async(start = CoroutineStart.UNDISPATCHED) { runCatching { git.status("/r") } }
        wire.drop()
        assertTrue(job.await().exceptionOrNull() === RemoteGit.GitError.NotConnected)
        try { git.status("/r"); fail() } catch (e: RemoteGit.GitError.NotConnected) {}
    }

    // publishing (shared/protocol.md 10b)

    @Test fun statusReadsTheOpenPullRequestAndTheCliState() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ ->
            success().put("gh", "ready").put("branch", "tao/x").put("pr", JSONObject().put("number", 12).put("url", "https://github.com/o/r/pull/12").put("state", "OPEN").put("title", "Fix"))
        }
        val status = git.pullRequestStatus("/repo")
        assertEquals(1, wire.emitted("gitPrStatus").size)
        assertEquals(RemoteGit.PullRequestStatus.Cli.Ready, status.cli); assertEquals("tao/x", status.branch)
        assertEquals(12, status.pullRequest?.number); assertTrue(status.pullRequest!!.isOpen); assertNull(status.problem)
    }

    @Test fun statusParsingCoversMissingSignedOutAndAProblem() {
        fun parse(o: JSONObject) = RemoteGit.parsePullRequestStatus(JsonMaps.mapOf(o)!!)
        assertEquals(RemoteGit.PullRequestStatus.Cli.Missing, parse(success().put("gh", "missing")).cli)
        assertEquals(RemoteGit.PullRequestStatus.Cli.Missing, parse(success()).cli)
        val out = parse(success().put("gh", "loggedOut").put("detail", "error connecting to api.github.com"))
        assertEquals(RemoteGit.PullRequestStatus.Cli.LoggedOut, out.cli); assertEquals("error connecting to api.github.com", out.problem)
        val s = parse(success().put("gh", "ready").put("branch", "main").put("pr", JSONObject.NULL).put("prError", "no known GitHub host"))
        assertNull(s.pullRequest); assertEquals("no known GitHub host", s.problem)
        assertFalse(RemoteGit.PullRequest(1, "https://x/y", "MERGED", "t").isOpen)
    }

    @Test fun createSendsTrimmedTitleAndReturnsTheLink() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ -> success().put("existing", false).put("url", "https://github.com/o/r/pull/3") }
        val made = git.createPullRequest("/repo", title = "  Add split view \n", base = "main", draft = true)
        assertEquals("https://github.com/o/r/pull/3", made.url); assertFalse(made.existing)
        assertEquals(mapOf("repoPath" to "/repo", "draft" to true, "title" to "Add split view", "base" to "main"), wire.emitted("gitCreatePr").first().first())
    }

    @Test fun createWithoutTitleLeavesItToTheCommits() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ -> success().put("existing", true).put("url", "https://github.com/o/r/pull/9") }
        assertTrue(git.createPullRequest("/repo", title = "   ").existing)
        assertFalse((wire.emitted("gitCreatePr").first().first() as Map<*, *>).containsKey("title"))
    }

    @Test fun hostReasonCodesBecomeTypedErrors() = runBlocking<Unit> {
        for ((code, expected) in listOf("ghMissing" to RemoteGit.GitError.GhMissing, "ghLoggedOut" to RemoteGit.GitError.GhLoggedOut, "detached" to RemoteGit.GitError.Detached, "noRemote" to RemoteGit.GitError.NoRemote)) {
            val (git, _, _) = git { _, _ -> JSONObject().put("success", false).put("code", code).put("error", "x") }
            try { git.createPullRequest("/repo"); fail(code) } catch (e: RemoteGit.GitError) { assertTrue(code, e === expected) }
        }
        val (git, _, _) = git { _, _ -> JSONObject().put("success", false).put("code", "pushFailed").put("error", "rejected (fetch first)") }
        try { git.push("/repo"); fail() } catch (e: RemoteGit.GitError.Host) { assertEquals("rejected (fetch first)", e.text) }
    }

    @Test fun aNonWebLinkIsRefused() = runBlocking<Unit> {
        val (git, _, _) = git { _, _ -> success().put("url", "file:///etc/passwd") }
        try { git.createPullRequest("/repo"); fail() } catch (e: HostError.BadReply) {}
        val status = RemoteGit.parsePullRequestStatus(JsonMaps.mapOf(success().put("gh", "ready").put("branch", "b").put("pr", JSONObject().put("number", 1).put("url", "file:///Applications/X.app").put("state", "OPEN")))!!)
        assertNull(status.pullRequest)
        assertFalse(RemoteGit.isWebLink("javascript:alert(1)")); assertFalse(RemoteGit.isWebLink("https://")); assertFalse(RemoteGit.isWebLink("not a url"))
        assertTrue(RemoteGit.isWebLink("http://github.com/o/r"))
    }
}

/** Working folders for tasks against a scripted host (host/test/taskWorktree.test.mjs has the shapes). */
class RemoteWorktreesTest {
    private suspend fun git(reply: (String, Map<*, *>) -> JSONObject?): Triple<RemoteGit, FakeWire, HostConnection> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items -> reply(event, items.firstOrNull() as? Map<*, *> ?: emptyMap<Any, Any>())?.let { listOf(it) } }
        return Triple(RemoteGit { conn }, wire, conn)
    }

    private val made get() = JSONObject().put("success", true).put("path", "/h/.tao/worktrees/shop/menu").put("cwd", "/h/.tao/worktrees/shop/menu/web").put("branch", "tao/menu")
    private val branchList get() = JSONObject().put("success", true).put("branches", rowsOf(
        JSONObject().put("name", "origin/main").put("isRemote", true).put("isCurrent", false),
        JSONObject().put("name", "main").put("isRemote", false).put("isCurrent", true),
        JSONObject().put("name", "release").put("isRemote", false).put("isCurrent", false),
    ))

    @Test fun offerNamesTheBranchesAndIsMissingForAnOlderHostOrAPlainFolder() = runBlocking<Unit> {
        val rows = rowsOf(JSONObject().put("path", "/shop").put("branch", "main").put("isMain", true).put("isTask", false), JSONObject().put("path", "/w/menu").put("branch", "tao/menu").put("isMain", false).put("isTask", true))
        val (git, _, _) = git { event, _ -> if (event == "gitWorktreeList") JSONObject().put("success", true).put("worktrees", rows) else branchList }
        assertEquals(TaskFolderOffer("main", listOf("release", "origin/main"), false), git.taskFolderOffer("/shop"))
        for ((folder, inside) in listOf("/w/menu" to true, "/w/menu/web" to true, "/w/menu-2" to false)) assertEquals(folder, inside, git.taskFolderOffer(folder)?.isInTaskFolder)

        val (older, _, _) = git { event, _ ->
            if (event == "gitWorktreeList") JSONObject().put("success", true).put("worktrees", rowsOf(JSONObject().put("path", "/shop").put("branch", "main").put("isMain", true))) else branchList
        }
        assertNull("a host without isTask cannot make task folders", older.taskFolderOffer("/shop"))
        val (plain, _, _) = git { _, _ -> JSONObject().put("success", false).put("error", "Not a git repository") }
        assertNull(plain.taskFolderOffer("/tmp"))
        // Not known is not the same as not offered: the person may have chosen a separate folder.
        val (lost, wire, _) = git { _, _ -> null }
        wire.drop()
        try { lost.taskFolderOffer("/shop"); fail() } catch (e: RemoteGit.GitError.NotConnected) {}
    }

    @Test fun aFolderIsMadeAndGivenToWhatStartsInIt() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ -> made }
        val cwd = git.withTaskFolder("/shop/web", "Menu", "release") { it.cwd }
        assertEquals("/h/.tao/worktrees/shop/menu/web", cwd)
        assertEquals(mapOf("repoPath" to "/shop/web", "name" to "Menu", "base" to "release"), wire.emitted("gitTaskWorktreeAdd").first().first())
        assertTrue(wire.emitted("gitWorktreeRemove").isEmpty())
        git.withTaskFolder("/shop", "Menu", null) { it.branch }
        assertEquals(mapOf("repoPath" to "/shop", "name" to "Menu"), wire.emitted("gitTaskWorktreeAdd").last().first())
    }

    @Test fun aFolderNothingCouldStartInGoesAwayAgainAndTheReasonIsKept() = runBlocking<Unit> {
        class NoSession : Exception()
        val (git, wire, _) = git { _, _ -> made }
        try { git.withTaskFolder("/shop", "Menu", null) { throw NoSession() }; fail() } catch (e: NoSession) {}
        assertEquals(
            mapOf("repoPath" to "/shop", "worktreePath" to "/h/.tao/worktrees/shop/menu", "confirmed" to true, "force" to false, "deleteBranch" to "tao/menu"),
            wire.emitted("gitWorktreeRemove").first().first(),
        )
    }

    @Test fun aFolderMadeForASheetThatWasClosedGoesAwayAgain() = runBlocking<Unit> {
        val (git, wire, _) = git { _, _ -> made }
        var started = false
        val job = async(start = CoroutineStart.UNDISPATCHED) {
            git.withTaskFolder("/shop", "Menu", null) { started = true; kotlinx.coroutines.awaitCancellation() }
        }
        job.cancel()
        try { job.await(); fail() } catch (e: CancellationException) {}
        assertTrue(started)
        assertEquals(1, wire.emitted("gitWorktreeRemove").size)
    }

    @Test fun theHostsReasonReachesThePerson() = runBlocking<Unit> {
        val (git, _, _) = git { _, _ -> JSONObject().put("success", false).put("code", "no-commit").put("error", "The repository has no commit yet") }
        try { git.addTaskWorktree("/shop", "x"); fail() } catch (e: RemoteGit.GitError.Host) { assertEquals("The repository has no commit yet", e.text) }
        val (bad, _, _) = git { _, _ -> JSONObject().put("success", true).put("path", "/x") }
        try { bad.addTaskWorktree("/shop", "x"); fail() } catch (e: HostError.BadReply) {}
    }

    @Test fun lossesAndRemoval() = runBlocking<Unit> {
        val (git, wire, _) = git { _, payload ->
            if (payload["probe"] == true) JSONObject().put("success", true).put("probe", true).put("branchMerged", JSONObject.NULL).put("changedCount", 3).put("ownCommits", 1)
                .put("sessions", rowsOf(JSONObject().put("id", "s1").put("name", "Claude").put("chat", false)))
            else JSONObject().put("success", true).put("branchKept", true)
        }
        val losses = git.losses("/w/menu", "/shop")
        assertEquals(WorktreeLosses(3, 1, listOf(WorktreeLosses.Session("s1", "Claude"))), losses)
        assertTrue(git.removeWorktree("/w/menu", "/shop", "tao/menu", losses))
        assertEquals(
            mapOf("repoPath" to "/shop", "worktreePath" to "/w/menu", "confirmed" to true, "force" to true, "seenChanges" to 3, "deleteBranch" to "tao/menu"),
            wire.emitted("gitWorktreeRemove").last().first(),
        )
        // The person's own branch, checked out in the folder, is not deleted with it.
        git.removeWorktree("/w/menu", "/shop", "my-feature", WorktreeLosses(0, 0, emptyList()))
        assertEquals(mapOf("repoPath" to "/shop", "worktreePath" to "/w/menu", "confirmed" to true, "force" to false), wire.emitted("gitWorktreeRemove").last().first())

        val (grown, _, _) = git { _, _ -> JSONObject().put("success", false).put("changedCount", 9).put("error", "'/w/menu' contains modified or untracked files, use --force to delete it") }
        try { grown.removeWorktree("/w/menu", "/shop", null, losses); fail() } catch (e: RemoteGit.GitError.FolderHasChanges) {}
        val (unknown, _, _) = git { _, _ -> JSONObject().put("success", true).put("changedCount", JSONObject.NULL).put("ownCommits", JSONObject.NULL).put("sessions", JSONArray()) }
        assertEquals(WorktreeLosses(null, null, emptyList()), unknown.losses("/w/gone", "/shop"))
    }

    @Test fun theQuestionBeforeDeletingNamesOnlyWhatIsThere() {
        val s1 = WorktreeLosses.Session("s1", "Claude")
        val clean = WorktreeLosses(0, 0, listOf(s1))
        assertEquals("All changes in the folder are committed. Files git ignores, like .env, are deleted too.", clean.text("tao/menu", besides = "s1"))
        val full = WorktreeLosses(3, 2, listOf(s1, WorktreeLosses.Session("s2", "Tests")))
        val lines = full.text("tao/menu", besides = "s1").split("\n\n")
        assertEquals(3, lines.size)
        assertTrue(lines.toString(), lines[0].contains("lost: 3.") && lines[1].contains("tao/menu: 2") && lines[2].endsWith(": Tests"))
        assertTrue(WorktreeLosses(0, 2, emptyList()).text(null).contains("on no branch: 2"))
        assertFalse(WorktreeLosses(null, null, emptyList()).text(null).contains("committed"))
        assertEquals("A, B, and C", WorktreeLosses.joinList(listOf("A", "B", "C")))
        assertEquals("A and B", WorktreeLosses.joinList(listOf("A", "B")))
        assertEquals("A", WorktreeLosses.joinList(listOf("A")))
    }

    @Test fun listHidesABareRepository() = runBlocking<Unit> {
        val rows = rowsOf(
            JSONObject().put("path", "/shop.git").put("bare", true).put("isMain", true),
            JSONObject().put("path", "/w/menu").put("branch", "tao/menu").put("isTask", true).put("isMain", false),
            JSONObject().put("path", "/w/mine").put("branch", JSONObject.NULL).put("isTask", false).put("isMain", false),
        )
        val (git, _, _) = git { _, _ -> JSONObject().put("success", true).put("worktrees", rows) }
        assertEquals(listOf(WorktreeEntry("/w/menu", "tao/menu", false, true), WorktreeEntry("/w/mine", null, false, false)), git.worktrees("/w/menu"))
    }

    @Test fun theSessionListCarriesBranchAndFolder() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        val sessions = JSONArray(listOf(
            JSONObject().put("id", "a").put("name", "Task").put("cwd", "/w/menu").put("git", JSONObject().put("branch", "tao/menu").put("worktree", JSONObject().put("path", "/w/menu").put("main", "/shop").put("isTask", true))),
            JSONObject().put("id", "b").put("name", "Main").put("cwd", "/shop").put("git", JSONObject().put("branch", "main").put("worktree", JSONObject.NULL)),
            JSONObject().put("id", "c").put("name", "Detached").put("git", JSONObject().put("branch", JSONObject.NULL).put("worktree", JSONObject.NULL)),
            JSONObject().put("id", "d").put("name", "Plain").put("git", JSONObject.NULL),
            JSONObject().put("id", "e").put("name", "Older host"),
        ))
        wire.ackReply = { _, _ -> listOf(sessions) }
        val list = TerminalSession.list(conn)
        assertEquals(listOf(GitCheckout("tao/menu", GitWorktree("/w/menu", "/shop", true)), GitCheckout("main"), GitCheckout(), null, null), list.map { it.git })
        assertEquals("menu", list[0].git?.shortBranch); assertEquals("main", list[1].git?.shortBranch); assertNull(list[2].git?.shortBranch)
    }
}
