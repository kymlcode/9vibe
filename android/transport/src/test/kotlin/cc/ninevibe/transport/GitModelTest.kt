package cc.ninevibe.transport

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class GitModelTest {
    private fun rows(vararg o: JSONObject) = JSONArray(o.toList())
    private fun payload(items: List<Any?>) = items.firstOrNull() as? Map<*, *> ?: emptyMap<Any, Any>()

    private class Host(var isRepo: Boolean = true, var files: JSONArray = JSONArray(), val failOn: MutableMap<String, String> = mutableMapOf())

    private suspend fun model(host: Host = Host(), withFiles: Boolean = true): Triple<GitModel, FakeWire, Host> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items ->
            host.failOn[event]?.let { return@let listOf(JSONObject().put("success", false).put("error", it)) } ?: listOf(when (event) {
                "getFiles" -> JSONObject().put("success", true).put("currentPath", "/home/me").put("parentPath", "/home").put("truncated", false).put("files", JSONArray())
                "gitScanRepos" -> JSONObject().put("success", true).put("repos", if (host.isRepo) rows(JSONObject().put("path", "/repo").put("name", "repo").put("branch", "main").put("changedCount", 1)) else JSONArray())
                "gitBranch" -> if (host.isRepo) JSONObject().put("success", true).put("branch", "main").put("ahead", 1).put("behind", 0) else JSONObject().put("success", false).put("error", "Not a git repository")
                "gitStatus" -> if (host.isRepo) JSONObject().put("success", true).put("files", rows(JSONObject().put("status", "M").put("path", "README.md").put("added", 3).put("deleted", 1))) else JSONObject().put("success", false).put("error", "Not a git repository")
                "gitLog" -> JSONObject().put("success", true).put("commits", rows(JSONObject().put("hash", "1234567").put("message", "initial commit")))
                "gitBranchList" -> JSONObject().put("success", true).put("branches", rows(JSONObject().put("name", "main").put("current", true), JSONObject().put("name", "dev")))
                "gitPull" -> JSONObject().put("success", true).put("output", "  Already up to date.  ")
                "gitAdd", "gitCommit", "gitPush", "gitDiscard", "gitReset", "gitBranchCheckout" -> JSONObject().put("success", true).put("output", "ok")
                else -> JSONObject().put("success", true)
            })
        }
        return Triple(GitModel(RemoteGit { conn }, if (withFiles) RemoteFiles { conn } else null), wire, host)
    }

    @Test fun loadsRepoStatusCommitsAndHandlesANonRepo() = runBlocking<Unit> {
        val (m, wire, host) = model()
        m.load("/repo")
        assertFalse(m.notARepo)
        assertEquals("main", m.branch?.name); assertEquals(1, m.changedFiles.size); assertEquals(1, m.commits.size)
        assertEquals("repo", m.activeRepoName)
        assertEquals(30, (wire.emitted("gitLog").first().first() as Map<*, *>)["limit"])

        assertFalse(m.commit("   "))
        assertNotNull(m.errorMessage)
        assertTrue(m.commit("ship stage 6", stageAllFirst = true))
        assertEquals(1, wire.emitted("gitAdd").size)
        assertEquals("ship stage 6", (wire.emitted("gitCommit").single().first() as Map<*, *>)["message"])
        assertEquals("Committed changes", m.bannerMessage)

        host.isRepo = false
        m.load("/tmp/plain")
        assertTrue(m.notARepo); assertNull(m.activeRepoPath); assertNull(m.branch); assertTrue(m.changedFiles.isEmpty())
        assertFalse(m.loading)
    }

    @Test fun withoutAPathItStartsAtTheHomeFolder() = runBlocking<Unit> {
        val (m, wire, _) = model()
        m.load(null)
        assertEquals("/home/me", m.rootPath)
        assertEquals("/home/me", (wire.emitted("gitBranch").first().first() as Map<*, *>)["repoPath"])
        val (offline, _, _) = model(withFiles = false)
        offline.load("  ")
        assertEquals("Not connected to the computer.", offline.errorMessage)
    }

    @Test fun aFolderWithRepositoriesInsideShowsTheFirst() = runBlocking<Unit> {
        val (m, _, host) = model()
        host.failOn["gitBranch"] = "Not a git repository"
        m.load("/projects")
        assertEquals("/repo", m.activeRepoPath)
        assertEquals(listOf("repo"), m.repos.map { it.name })
        m.selectRepo("/other")
        assertEquals("/other", m.activeRepoPath)
        assertEquals("a path without a scanned name falls back to its last part", "other", m.activeRepoName)
    }

    @Test fun otherFailuresShowTheirReasonAndKeepWhatWasLoaded() = runBlocking<Unit> {
        val (m, _, host) = model()
        m.load("/repo")
        host.failOn["gitStatus"] = "fatal: something broke"
        m.refresh()
        assertEquals("fatal: something broke", m.errorMessage)
        assertEquals("the old list is still there", 1, m.changedFiles.size)
        host.failOn.clear(); host.failOn["gitStatus"] = "Access denied"
        m.load("/repo")
        assertEquals("The computer refused access to this repository.", m.errorMessage)
    }

    @Test fun stagingUnstagingAndDiscardingSendTheFileAndRefresh() = runBlocking<Unit> {
        val (m, wire, _) = model()
        m.load("/repo")
        val file = m.changedFiles.single()
        m.stage(file); m.unstage(file); m.discard(file); m.stageAll()
        assertEquals(listOf(mapOf("repoPath" to "/repo", "files" to listOf("README.md")), mapOf("repoPath" to "/repo")), wire.emitted("gitAdd").map { it.first() })
        assertEquals(mapOf("repoPath" to "/repo", "files" to listOf("README.md")), wire.emitted("gitReset").single().first())
        assertEquals(mapOf("repoPath" to "/repo", "file" to "README.md", "status" to "M"), wire.emitted("gitDiscard").single().first())
        assertEquals("Staged all changes", m.bannerMessage)
        assertEquals(5, wire.emitted("gitStatus").size)
        assertNull(m.busyAction)
    }

    @Test fun pullPushAndCheckoutReportWhatHappened() = runBlocking<Unit> {
        val (m, wire, host) = model()
        m.load("/repo")
        m.pull(); assertEquals("Already up to date.", m.bannerMessage)
        m.push(); assertEquals("Pushed to remote", m.bannerMessage)
        assertTrue(m.checkout("dev", create = true))
        assertEquals("Switched to dev", m.bannerMessage)
        assertEquals(listOf("main", "dev"), m.branches.map { it.name })
        assertEquals(mapOf("repoPath" to "/repo", "branch" to "dev", "create" to true), wire.emitted("gitBranchCheckout").single().first())
        host.failOn["gitPush"] = "rejected (fetch first)"
        m.push()
        assertEquals("rejected (fetch first)", m.errorMessage)
        host.failOn["gitBranchCheckout"] = "error: pathspec 'x' did not match"
        assertFalse(m.checkout("x"))
    }

    @Test fun aLongPullMessageIsCut() = runBlocking<Unit> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, _ -> listOf(when (event) { "gitPull" -> JSONObject().put("success", true).put("output", "x".repeat(300)); "gitBranch" -> JSONObject().put("success", true).put("branch", "m"); "gitStatus" -> JSONObject().put("success", true).put("files", JSONArray()); "gitLog" -> JSONObject().put("success", true).put("commits", JSONArray()); else -> JSONObject().put("success", true).put("repos", JSONArray()) }) }
        val m = GitModel(RemoteGit { conn })
        m.load("/r"); m.pull()
        assertEquals(120, m.bannerMessage?.length)
    }

    @Test fun diffAndActionsWithoutARepoAreRefused() = runBlocking<Unit> {
        val (m, wire, _) = model()
        m.stageAll(); m.pull(); assertFalse(m.commit("x")); assertFalse(m.checkout("x"))
        assertTrue(wire.emitted("gitAdd").isEmpty() && wire.emitted("gitPull").isEmpty())
        try { m.diff(RemoteGit.ChangedFile(RemoteGit.FileStatus.Modified, "a", 0, 0)); org.junit.Assert.fail() } catch (e: RemoteGit.GitError.NotARepo) {}
        m.load("/repo")
        assertEquals("@@ -1 +1 @@", run {
            val w2 = FakeWire(); val c2 = admittedOn(w2)
            w2.ackReply = { _, _ -> listOf(JSONObject().put("success", true).put("diff", "@@ -1 +1 @@")) }
            val g = GitModel(RemoteGit { c2 }); g.load("/repo"); g.diff(g.changedFiles.firstOrNull() ?: RemoteGit.ChangedFile(RemoteGit.FileStatus.Modified, "a", 0, 0))
        })
    }

    @Test fun describeCoversEveryTypedError() {
        assertEquals("Not connected to the computer.", GitModel.describe(RemoteGit.GitError.NotConnected))
        assertEquals("This folder is not a Git repository.", GitModel.describe(RemoteGit.GitError.NotARepo))
        assertEquals("Enter a commit message.", GitModel.describe(RemoteGit.GitError.EmptyMessage))
        assertEquals("boom", GitModel.describe(RemoteGit.GitError.Host("boom")))
        assertEquals("Git operation failed.", GitModel.describe(HostError.Timeout))
    }

    // Out-of-order answers: a repository's slow reply never replaces what a later choice shows, and acts on a row go to the repository it came from.

    private fun reply(event: String, repo: String): JSONObject = when (event) {
        "gitBranch" -> JSONObject().put("success", true).put("branch", "main-of-$repo")
        "gitStatus" -> JSONObject().put("success", true).put("files", rows(JSONObject().put("status", "M").put("path", "from-${repo.trim('/')}.txt").put("added", 1).put("deleted", 0)))
        "gitLog" -> JSONObject().put("success", true).put("commits", rows(JSONObject().put("hash", "abc1234").put("message", "commit of $repo")))
        "gitScanRepos" -> JSONObject().put("success", true).put("repos", JSONArray())
        else -> JSONObject().put("success", true).put("output", "ok")
    }

    /** A host that answers every repository at once except "/slow", whose reads wait in `wire.acks` until the test lets them go. */
    private suspend fun slowHost(): Pair<GitModel, FakeWire> {
        val wire = FakeWire(); val conn = admittedOn(wire)
        wire.ackReply = { event, items ->
            val repo = payload(items)["repoPath"] as? String ?: payload(items)["rootPath"] as? String ?: "/"
            if (repo == "/slow" && event in setOf("gitBranch", "gitStatus", "gitLog")) null else listOf(reply(event, repo))
        }
        return GitModel(RemoteGit { conn }, null) to wire
    }

    private fun releaseSlow(wire: FakeWire) {
        val waiting = wire.acks.toList(); wire.acks.clear()
        // The newest question is answered first.
        waiting.reversed().forEach { (event, items, done) -> done(listOf(reply(event, payload(items)["repoPath"] as String))) }
    }

    @Test fun aLateAnswerForAnOlderRepositoryDoesNotOverwriteTheOneChosenSince() = runBlocking<Unit> { withTimeout(10_000) {
        val (m, wire) = slowHost()
        m.load("/repo")
        val slow = async(start = CoroutineStart.UNDISPATCHED) { m.selectRepo("/slow") }
        yield()
        if (wire.acks.size != 3) { slow.cancel(); fail("the slow reads are waiting: ${wire.acks.map { it.first }}") }
        assertTrue(m.loading)
        m.selectRepo("/fast")
        assertEquals("fast", m.changedFiles.single().path.removePrefix("from-").removeSuffix(".txt"))
        assertTrue("the first choice is still waiting", m.loading)
        releaseSlow(wire)
        slow.await()
        assertEquals("/fast", m.activeRepoPath)
        assertEquals("from-fast.txt", m.changedFiles.single().path)
        assertEquals("main-of-/fast", m.branch?.name)
        assertEquals("commit of /fast", m.commits.single().message)
        assertFalse("the last answer ends loading", m.loading)
    } }

    @Test fun aLateLoadDoesNotOverwriteANewerLoad() = runBlocking<Unit> { withTimeout(10_000) {
        val (m, wire) = slowHost()
        val slow = async(start = CoroutineStart.UNDISPATCHED) { m.load("/slow") }
        yield()
        m.load("/repo")
        assertEquals("/repo", m.activeRepoPath)
        releaseSlow(wire)
        slow.await()
        assertEquals("/repo", m.activeRepoPath)
        assertEquals("from-repo.txt", m.changedFiles.single().path)
        assertFalse(m.loading)
    } }

    @Test fun actsOnARowGoToTheRepositoryTheRowsCameFromEvenWhileAnotherIsLoading() = runBlocking<Unit> { withTimeout(10_000) {
        val (m, wire) = slowHost()
        m.load("/repo")
        val row = m.changedFiles.single()
        val slow = async(start = CoroutineStart.UNDISPATCHED) { m.selectRepo("/slow") }
        yield()
        assertEquals("/slow", m.activeRepoPath); assertEquals("/repo", m.rowsRepoPath)
        m.discard(row); m.stage(row); m.unstage(row)
        assertEquals("/repo", (wire.emitted("gitDiscard").single().first() as Map<*, *>)["repoPath"])
        assertEquals("/repo", (wire.emitted("gitAdd").single().first() as Map<*, *>)["repoPath"])
        assertEquals("/repo", (wire.emitted("gitReset").single().first() as Map<*, *>)["repoPath"])
        releaseSlow(wire)
        slow.await()
        assertEquals("the rows now belong to the chosen repository", "/slow", m.rowsRepoPath)
        val again = async(start = CoroutineStart.UNDISPATCHED) { m.discard(m.changedFiles.single()) }
        yield()
        assertEquals("/slow", (wire.emitted("gitDiscard").last().first() as Map<*, *>)["repoPath"])
        releaseSlow(wire)
        again.await()
    } }
}
