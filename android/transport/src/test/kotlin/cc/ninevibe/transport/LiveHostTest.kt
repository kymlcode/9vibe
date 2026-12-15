package cc.ninevibe.transport

import cc.ninevibe.protocol.HostFingerprint
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.URI
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

/**
 * Drives the transport against a REAL host in a sandbox:
 *   node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'
 * Without the VIBE_* variables every test here is skipped, so a plain run stays offline.
 */
class LiveHostTest {
    private class Host(val url: URI, val head: String, val tail: String, val x25519: String, val ed25519: String, val workdir: String, val backend: URI?)

    private fun host(): Host {
        val e = System.getenv()
        val u = e["VIBE_HOST_URL"]; val head = e["VIBE_HEAD"]; val tail = e["VIBE_TAIL"]; val x = e["VIBE_HOST_X25519"]; val wd = e["VIBE_WORKDIR"]
        assumeTrue("needs a sandboxed host: run through shared/tools/run-with-host.mjs", u != null && head != null && tail != null && x != null && wd != null)
        return Host(URI(u!!), head!!, tail!!, x!!, e["VIBE_HOST_ED25519"] ?: "", wd!!, e["VIBE_BACKEND_URL"]?.let(::URI))
    }

    private val http = OkHttpClient()
    private fun newDevice() = DeviceIdentity.fresh("junit-${UUID.randomUUID().toString().take(8)}")
    private fun creds(h: Host, tail: String = h.tail, pin: Boolean = true, sealInfo: String? = null) =
        if (sealInfo != null) Credentials(h.head, tail, h.x25519, sealInfo = sealInfo) else Credentials(h.head, tail, if (pin) h.x25519 else null)
    private fun connection(h: Host, id: DeviceIdentity, c: Credentials, url: URI = h.url) = HostConnection(HostEndpoint(url), id, c)

    private suspend fun api(h: Host, method: String, path: String, body: JSONObject? = null): JSONObject? = withContext(Dispatchers.IO) {
        val url = h.url.toString().trimEnd('/') + "/" + path
        val req = Request.Builder().url(url).method(method, (body ?: if (method == "POST") JSONObject() else null)?.toString()?.toRequestBody("application/json".toMediaType())).build()
        runCatching { http.newCall(req).execute().use { JSONObject(it.body!!.string()) } }.getOrNull()
    }

    /** What the host's own UI does when its user taps "allow": find our pending device, approve it. */
    private suspend fun approve(deviceId: String, h: Host): Boolean {
        val end = System.currentTimeMillis() + 15_000
        while (System.currentTimeMillis() < end) {
            val list = api(h, "GET", "api/device/pending")?.optJSONArray("pending")
            for (i in 0 until (list?.length() ?: 0)) {
                val entry = list!!.getJSONObject(i)
                if (entry.optString("deviceId") == deviceId)
                    return api(h, "POST", "api/device/approve", JSONObject().put("socketId", entry.getString("socketId")))?.optBoolean("ok") == true
            }
            delay(150)
        }
        return false
    }

    private class Box { val data = ByteArrayOutputStream(); @Volatile var resets = 0
        val text: String get() = synchronized(this) { data.toString(Charsets.UTF_8) }
        fun add(b: ByteArray) = synchronized(this) { data.write(b) } }

    private suspend fun waitFor(needle: String, box: Box, seconds: Int = 12): Boolean {
        val end = System.currentTimeMillis() + seconds * 1000
        while (System.currentTimeMillis() < end) { if (box.text.contains(needle)) return true; delay(50) }
        return box.text.contains(needle)
    }

    private suspend fun refusal(c: HostConnection, timeout: Long = 20_000): HostError? =
        runCatching { c.open(timeout) }.exceptionOrNull()?.let { it as? HostError ?: throw it }
    private suspend fun rejection(c: HostConnection): RejectReason? = (refusal(c) as? HostError.Rejected)?.reason

    // admission

    @Test fun aWrongTailIsRejectedWithMismatch() = runBlocking {
        val h = host(); val c = connection(h, newDevice(), creds(h, tail = "zzzzzzzz"))
        assertEquals(RejectReason.Mismatch, rejection(c))
        assertEquals(HostConnection.State.Rejected(RejectReason.Mismatch), c.state)
    }

    @Test fun aSealWithTheWrongInfoIsRefusedAsUnreadable() = runBlocking {
        val h = host()
        assertEquals(RejectReason.SealUnreadable, rejection(connection(h, newDevice(), creds(h, sealInfo = "9remote-tail-seal-v1"))))
    }

    @Test fun anUnsealedTailIsAcceptedToo() = runBlocking {
        val h = host(); val id = newDevice(); val c = connection(h, id, creds(h, pin = false))
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        c.open(30_000)
        assertTrue(approver.await()); assertEquals(HostConnection.State.Admitted, c.state); c.close()
    }

    @Test fun openingTimesOutWhenTheHostsUserNeverAnswers() = runBlocking {
        val h = host(); val c = connection(h, newDevice(), creds(h))
        val seen = mutableListOf<HostConnection.State>(); c.onStateChange = { synchronized(seen) { seen += it } }
        assertEquals(HostError.Timeout, refusal(c, 3_000))
        assertTrue("states: $seen", synchronized(seen) { HostConnection.State.AwaitingHostApproval in seen })
        // The real wire reports its own teardown, so the state does not stay "awaiting approval".
        repeat(40) { if (c.state !is HostConnection.State.Closed) delay(50) }
        assertTrue("state after the timeout: ${c.state}", c.state is HostConnection.State.Closed)
    }

    // the whole journey

    @Test fun firstConnectApprovalTerminalReconnectAndReplay() = runBlocking {
        val h = host(); val id = newDevice()
        val conn = connection(h, id, creds(h))
        val states = mutableListOf<HostConnection.State>(); conn.onStateChange = { synchronized(states) { states += it } }
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        conn.open(30_000)
        assertTrue("the host listed us as pending and took the approval", approver.await())
        assertEquals(listOf(HostConnection.State.Connecting, HostConnection.State.AwaitingHostApproval, HostConnection.State.Admitted), states)

        assertTrue(TerminalSession.list(conn).isEmpty())
        val term = TerminalSession.create(conn, "junit", h.workdir)
        val box = Box(); term.onData = box::add; term.onReset = { box.resets++ }
        val seqs = mutableListOf<Int>()
        val spy = conn.on("output") { items ->
            val d = items.firstOrNull() as? JSONObject
            if (d != null && !d.optBoolean("replay") && d.opt("seq") is Number) synchronized(seqs) { seqs += d.getInt("seq") }
        }
        val info = term.join(100, 30)
        assertTrue(info.total >= 0); assertEquals("reset once before the replay", 1, box.resets)
        fun contiguous() = synchronized(seqs) { seqs.zipWithNext().all { (a, b) -> b == a + 1 } }

        term.input("echo JU_$((6*7))\n")
        assertTrue("output: ${box.text.takeLast(200)}", waitFor("JU_42", box))
        assertTrue(seqs.isNotEmpty()); assertTrue("contiguous: $seqs", contiguous())

        term.input("head -c 60000 /dev/zero | tr '\\0' 'y'; echo; echo JU_BIG_DONE\n")
        assertTrue(waitFor("JU_BIG_DONE", box, 20))
        assertTrue("no byte lost in the burst", box.text.count { it == 'y' } >= 60_000)
        assertTrue("still contiguous after the burst", contiguous())

        term.resize(90, 25)
        assertTrue(term.livePosition() >= synchronized(seqs) { seqs.max() })
        spy.cancel()

        // drop the connection; the PTY survives on the host
        term.detach(); conn.close(); delay(600)

        // the same device again: already approved, so no waiting this time
        val conn2 = connection(h, id, creds(h))
        val states2 = mutableListOf<HostConnection.State>(); conn2.onStateChange = { synchronized(states2) { states2 += it } }
        conn2.open(20_000)
        assertEquals("an approved device is not asked again", listOf(HostConnection.State.Connecting, HostConnection.State.Admitted), states2)
        assertTrue(TerminalSession.list(conn2).any { it.id == term.id })

        val again = TerminalSession.attach(term.id, conn2)
        val box2 = Box(); again.onData = box2::add; again.onReset = { box2.resets++ }
        val info2 = again.join(100, 30)
        assertTrue(info2.replaySize > 0)
        assertTrue("scrollback replayed: ${box2.text.takeLast(160)}", waitFor("JU_42", box2))
        assertEquals(1, box2.resets)
        delay(300)
        assertEquals("the scrollback is replayed once", 1, box2.text.split("JU_42").size - 1)

        again.input("echo JU_AFTER_$((1+1))\n")
        assertTrue(waitFor("JU_AFTER_2", box2))
        delay(300)
        assertEquals("typed once, shown once", 1, box2.text.split("JU_AFTER_2").size - 1)

        again.destroy()
        assertFalse(TerminalSession.list(conn2).any { it.id == term.id })
        conn2.close()
    }

    @Test fun olderScrollbackIsLoadedInFrontOfTheReplayAgainstTheRealHost() = runBlocking {
        val h = host(); val id = newDevice()
        val conn = connection(h, id, creds(h))
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        conn.open(30_000)
        assertTrue(approver.await())
        val term = TerminalSession.create(conn, "junit-history", h.workdir)
        val box = Box(); term.onData = box::add
        term.join(100, 30)
        term.input("echo HIST_FIRST; seq 1 80000; echo HIST_LAST\n")
        assertTrue(waitFor("HIST_LAST", box, 40))

        // join again: the host replays only the tail, the older part stays on the host
        val replayed = Box(); term.onReplayData = replayed::add
        val full = mutableListOf<ByteArray>(); term.onHistoryReplay = { synchronized(full) { full += it } }
        val info = term.join(100, 30)
        assertTrue("a replay smaller than the scrollback: ${info.replaySize} of ${info.total}", info.total > info.replaySize + 64)
        assertTrue(term.hasMoreHistory)
        assertFalse("the first line is not in the tail replay", replayed.text.contains("HIST_FIRST"))

        assertTrue(term.requestOlderHistory())
        assertFalse(term.hasMoreHistory); assertFalse(term.isFetchingHistory)
        val whole = String(synchronized(full) { full.single() }, Charsets.UTF_8)
        assertTrue("the whole buffer starts with the older output", whole.contains("HIST_FIRST"))
        assertTrue(whole.contains("HIST_LAST"))
        val first = whole.indexOf("HIST_FIRST"); val middle = whole.indexOf("\n40000\r"); val last = whole.lastIndexOf("HIST_LAST")
        assertTrue("in order: first=$first middle=$middle last=$last size=${whole.length}", first in 0 until middle && middle < last)
        assertFalse("nothing more to load", term.requestOlderHistory())
        term.destroy(); conn.close()
    }

    // pairing with a one-time code (needs --backend)

    private fun backendHost(): Pair<Host, BackendClient> {
        val h = host()
        assumeTrue("needs run-with-host.mjs --backend", h.backend != null)
        return h to BackendClient(h.backend!!)
    }

    /** What the host's own screen shows: its UI asks the host for a one-time code. */
    private suspend fun mintCode(h: Host): String {
        val reply = api(h, "POST", "api/key/one-time")
        val code = reply?.optString("oneTimeKey")?.takeIf { it.isNotEmpty() } ?: run { fail("host answered $reply"); "" }
        assertEquals("6 temp key + 2 tail + 2 check", 10, code.length)
        assertEquals(code.takeLast(2), reply!!.optString("fp2"))
        return code
    }

    @Test fun pairWithTheCodeThenLogInWithoutIt() = runBlocking {
        val (h, backend) = backendHost()
        val code = mintCode(h)
        val paired = PairingFlow.pair(code, backend)
        assertEquals(h.x25519, paired.hostKeys.x25519); assertEquals(h.ed25519, paired.hostKeys.ed25519)
        assertEquals(h.head, paired.apiKeyHead)
        assertEquals(h.url.toString().trimEnd('/'), paired.address.toString().trimEnd('/'))
        assertEquals("the real host mints the keyed check", code,
            paired.tempKey + paired.codeTail + HostFingerprint.pairingCheck(paired.codeTail, h.ed25519, h.x25519))

        val id = newDevice()
        val first = connection(h, id, Credentials(paired.apiKeyHead, paired.codeTail, paired.hostKeys.x25519, tempKey = paired.tempKey), paired.address)
        var issued: String? = null; first.onKeyIssued = { issued = it }
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        first.open(30_000)
        assertTrue("the host's user was asked", approver.await())
        assertEquals(HostConnection.State.Admitted, first.state)
        repeat(60) { if (issued == null) delay(50) }
        assertEquals("the host hands over the long-term tail", h.tail, issued)
        first.close()

        val again = backend.resolveHead(paired.apiKeyHead)
        PairingFlow.confirmPinned(again, paired.hostKeys)
        val second = connection(h, id, Credentials(paired.apiKeyHead, issued!!, paired.hostKeys.x25519), again.address)
        val approver2 = async(Dispatchers.IO) { approve(id.deviceId, h) }
        second.open(30_000); approver2.cancel()
        assertEquals(HostConnection.State.Admitted, second.state)
        second.close()
    }

    @Test fun aWrongCodeTailBurnsTheCode() = runBlocking {
        val (h, backend) = backendHost()
        val code = mintCode(h)
        val paired = PairingFlow.pair(code, backend)
        val wrong = if (paired.codeTail == "AA") "BB" else "AA"
        val bad = connection(h, newDevice(), Credentials(paired.apiKeyHead, wrong, paired.hostKeys.x25519, tempKey = paired.tempKey), paired.address)
        assertEquals(RejectReason.Mismatch, rejection(bad))
        val retry = connection(h, newDevice(), Credentials(paired.apiKeyHead, paired.codeTail, paired.hostKeys.x25519, tempKey = paired.tempKey), paired.address)
        assertTrue("the code was burned", refusal(retry) is HostError.Rejected)
        val e = runCatching { PairingFlow.pair(code, backend) }.exceptionOrNull()
        assertTrue("the backend dropped it: $e", e is PairingError.Backend && e.error == BackendError.InvalidCode)
    }

    @Test fun theRealCodeRefusesSwappedKeysAndMistypedChecks() = runBlocking {
        val (h, backend) = backendHost()
        val code = mintCode(h)
        val input = cc.ninevibe.protocol.PairingInput.parse(code)!!
        val real = backend.resolve(input.tempKey)
        PairingFlow.verify(input, real)
        val rnd = SecureRandom(); val b64 = Base64.getEncoder()
        var attacker: HostKeys
        do { attacker = HostKeys(b64.encodeToString(ByteArray(32).also(rnd::nextBytes)), b64.encodeToString(ByteArray(32).also(rnd::nextBytes))) }
        while (HostFingerprint.pairingCheck(input.tail!!, attacker.ed25519, attacker.x25519) == input.fp2)
        val e = runCatching { PairingFlow.verify(input, real.copy(hostKeys = attacker)) }.exceptionOrNull()
        assertEquals(PairingError.CheckMismatch, e)
        val alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        val typo = code.dropLast(2) + alphabet.first { it != input.fp2!![0] } + input.fp2!![1]
        assertEquals(PairingError.CheckMismatch, runCatching { PairingFlow.pair(typo, backend) }.exceptionOrNull())
        assertNotNull(real.hostKeys)
    }

    @Test fun workspaceFoldersRenamesAndMovesAgainstTheRealHost() = runBlocking {
        val h = host(); val id = newDevice()
        val conn = connection(h, id, creds(h))
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        conn.open(30_000)
        assertTrue(approver.await())
        val folder = TerminalSession.createWorkspace(conn, "junit-folder", h.workdir)
        assertTrue(TerminalSession.listWorkspaces(conn).any { it.id == folder.id && it.name == "junit-folder" })
        val term = TerminalSession.create(conn, "junit-ws", h.workdir, folder.id)
        assertEquals(folder.id, TerminalSession.list(conn).first { it.id == term.id }.workspaceId)
        TerminalSession.renameSession(conn, term.id, "renamed")
        assertEquals("renamed", TerminalSession.list(conn).first { it.id == term.id }.name)
        TerminalSession.moveSession(conn, term.id, null)
        assertEquals(null, TerminalSession.list(conn).first { it.id == term.id }.workspaceId)
        TerminalSession.moveSession(conn, term.id, folder.id)
        TerminalSession.renameWorkspace(conn, folder.id, "junit-renamed")
        assertTrue(TerminalSession.listWorkspaces(conn).any { it.id == folder.id && it.name == "junit-renamed" })
        // Deleting the folder ends the terminals in it.
        TerminalSession.deleteWorkspace(conn, folder.id)
        assertTrue(TerminalSession.listWorkspaces(conn).none { it.id == folder.id })
        assertTrue(TerminalSession.list(conn).none { it.id == term.id })
        conn.close()
    }

    private fun git(dir: java.io.File, vararg args: String): String {
        val p = ProcessBuilder(listOf("git", "-c", "user.name=junit", "-c", "user.email=junit@9vibe.invalid") + args).directory(dir).redirectErrorStream(true).start()
        val out = p.inputStream.bufferedReader().readText()
        assertEquals("git ${args.toList()}: $out", 0, p.waitFor())
        return out
    }

    /** The files and Git calls of stage A9 against the real host: browse, change, search, download, and a repository's life. */
    @Test fun filesAndGitAgainstTheRealHost() = runBlocking {
        val h = host(); val id = newDevice()
        val gitAvailable = runCatching { ProcessBuilder("git", "--version").start().waitFor() == 0 }.getOrDefault(false)
        assumeTrue("needs git on the test machine", gitAvailable)
        val conn = connection(h, id, creds(h))
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        conn.open(30_000)
        assertTrue(approver.await())
        val files = RemoteFiles { conn }; val gitClient = RemoteGit { conn }
        val dir = java.io.File(h.workdir, "a9-live-${UUID.randomUUID().toString().take(6)}").also { it.mkdirs() }
        val root = dir.canonicalPath
        try {
            // files: create, write, read, list, rename, search, download, delete
            files.createItem("$root/notes.txt", false)
            files.writeText("$root/notes.txt", "alpha\nneedle_A9 here\n")
            assertEquals("alpha\nneedle_A9 here\n", files.readText("$root/notes.txt").content)
            files.createItem("$root/sub", true)
            val listing = files.list(root)
            assertEquals(root, listing.path)
            assertEquals(listOf("notes.txt", "sub").toSet(), listing.entries.map { it.name }.toSet())
            files.renameItem("$root/notes.txt", "$root/renamed.txt")
            assertTrue(files.list(root).entries.any { it.name == "renamed.txt" })
            assertTrue(files.searchFiles(root, "renamed").any { it.name == "renamed.txt" })
            assertTrue(files.searchInFiles(root, "needle_A9").any { it.path.endsWith("renamed.txt") })
            val dl = files.download("$root/renamed.txt")
            assertEquals("alpha\nneedle_A9 here\n", String(dl.data))
            val onDisk = java.io.File.createTempFile("a9-live", ".bin")
            try {
                files.downloadToFile("$root/renamed.txt", onDisk)
                assertEquals("alpha\nneedle_A9 here\n", onDisk.readText())
            } finally { onDisk.delete() }
            val model = FilesModel(files) { throw IllegalStateException("no pictures here") }
            model.open(root)
            assertTrue(model.folder is FilesModel.FolderState.Loaded)
            files.deleteItem("$root/sub")
            assertTrue(files.list(root).entries.none { it.name == "sub" })

            // git: not a repository first, then init (done on the test machine, like a person would), status, stage, commit, branches
            // The real host answers `{success:false}` with no text for a folder in no repository (host/features/fileExplorer/handlers/GitHandler.js), so this
            // is a plain refusal and the model shows its error banner, not the "Not a Git repository" page: the same as on the iPhone.
            assertTrue(runCatching { gitClient.branch(root) }.exceptionOrNull() is RemoteGit.GitError)
            val probe = GitModel(gitClient, files); probe.load(root)
            assertTrue(probe.notARepo || probe.errorMessage != null)
            git(dir, "init", "-q", "-b", "main")
            files.writeText("$root/base.txt", "one\n")
            git(dir, "add", "-A"); git(dir, "commit", "-q", "-m", "first")
            files.writeText("$root/base.txt", "one\ntwo\n")
            files.createItem("$root/fresh.txt", false)
            val gm = GitModel(gitClient, files)
            gm.load(root)
            assertEquals("main", gm.branch?.name)
            assertEquals(setOf("base.txt", "fresh.txt"), gm.changedFiles.map { it.path }.toSet())
            assertEquals(1, gm.commits.size)
            assertTrue(gm.diff(gm.changedFiles.first { it.path == "base.txt" }).contains("+two"))
            gm.stageAll()
            assertTrue(gm.changedFiles.isNotEmpty())
            assertTrue(gm.commit("second", stageAllFirst = true))
            assertTrue(gm.changedFiles.isEmpty()); assertEquals(2, gm.commits.size)
            assertTrue(gm.checkout("feature/a9", create = true))
            assertEquals("feature/a9", gm.branch?.name)
            gm.loadBranches()
            assertTrue(gm.branches.any { it.name == "main" } && gm.branches.any { it.name == "feature/a9" && it.isCurrent })
            // discard: an edit goes back
            files.writeText("$root/base.txt", "scribble\n")
            gm.refresh()
            gm.discard(gm.changedFiles.first { it.path == "base.txt" })
            assertEquals("one\ntwo\n", files.readText("$root/base.txt").content)

            // working folders: a task folder is offered, made, listed, and removed with its losses
            val offer = gitClient.taskFolderOffer(root)
            assertNotNull(offer)
            val made = gitClient.addTaskWorktree(root, "a9 live")
            assertTrue(made.branch.startsWith(RemoteGit.TASK_BRANCH_PREFIX))
            assertTrue(gitClient.worktrees(root).any { it.path == made.path && it.isTask })
            val losses = gitClient.losses(made.path, root)
            assertEquals(0, losses.changedFiles)
            assertFalse("the branch had nothing of its own, so it goes with the folder", gitClient.removeWorktree(made.path, root, made.branch, losses))
            assertTrue(gitClient.worktrees(root).none { it.path == made.path })
        } finally {
            runCatching { files.deleteItem(root) }
            conn.close()
        }
    }

    /** The port page of stage A10 against the real host: allow-list, forwarded requests, redirect rules, and the proxy on top. */
    @Test fun portForwardingAgainstTheRealHost() = runBlocking {
        val h = host(); val id = newDevice()
        val conn = connection(h, id, creds(h))
        val approver = async(Dispatchers.IO) { approve(id.deviceId, h) }
        conn.open(30_000)
        assertTrue(approver.await())
        val server = com.sun.net.httpserver.HttpServer.create(java.net.InetSocketAddress(java.net.InetAddress.getByName("127.0.0.1"), 0), 0)
        fun reply(ex: com.sun.net.httpserver.HttpExchange, status: Int, type: String, body: String, location: String? = null) {
            ex.responseHeaders.add("Content-Type", type); location?.let { ex.responseHeaders.add("Location", it) }
            val bytes = body.toByteArray(); ex.sendResponseHeaders(status, if (ex.requestMethod == "HEAD") -1 else bytes.size.toLong())
            if (ex.requestMethod != "HEAD") ex.responseBody.use { it.write(bytes) } else ex.close()
        }
        server.createContext("/") { ex ->
            when (ex.requestURI.path) {
                "/" -> reply(ex, 200, "text/html; charset=utf-8", "<h1>live a10</h1>")
                "/redir" -> reply(ex, 302, "text/plain", "", "/target?x=1")
                "/target" -> reply(ex, 200, "text/plain", "target ${ex.requestURI.query}")
                "/out" -> reply(ex, 302, "text/plain", "", "http://example.com/")
                "/echo" -> reply(ex, 200, "text/plain", "${ex.requestMethod} ${ex.requestHeaders.getFirst("X-Test")}")
                "/body" -> {
                    val sent = ex.requestBody.readBytes()
                    reply(ex, 200, "text/plain", "${ex.requestMethod} ${ex.requestURI.rawQuery} [${ex.requestHeaders.getFirst("Content-Type")}] ${String(sent)} id=${ex.requestHeaders.getFirst("X-9vibe-Body")}")
                }
                else -> reply(ex, 404, "text/plain", "no")
            }
        }
        server.start()
        val port = server.address.port
        val ports = RemotePort { conn }
        val blocked = mutableListOf<String>()
        try {
            assumeTrue("the test server needs an unprivileged port", RemotePort.isValidPort(port))
            // Before it is allowed the computer refuses to forward anything.
            try { ports.fetch(port, "/"); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("Port is not in the allow-list", e.message) }
            // Its own control port is never forwarded.
            val own = h.url.port
            if (RemotePort.isValidPort(own)) try { ports.allow(own); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("Host control port cannot be forwarded", e.message) }

            assertTrue(port in ports.allow(port))
            val list = ports.list()
            assertTrue(port in list.allowed); assertTrue(list.statuses.first { it.port == port }.listening)
            assertEquals(own.takeIf { it > 0 }, list.hostPort)

            val page = ports.fetch(port, "/")
            assertEquals(200, page.status); assertEquals("<h1>live a10</h1>", String(page.body)); assertEquals("text/html; charset=utf-8", page.contentType)
            assertEquals("GET x1", String(ports.fetch(port, "/echo", "GET", mapOf("X-Test" to "x1")).body))
            assertEquals(404, ports.fetch(port, "/nothing").status)
            val redirect = ports.fetch(port, "/redir")
            assertEquals(302, redirect.status); assertEquals("/target?x=1", redirect.redirectPath)
            try { ports.fetch(port, "/out"); fail() } catch (e: RemotePort.PortError.BlockedRedirect) { assertEquals("Off-machine redirect blocked", e.message) }
            assertEquals("a path that starts with // is made a plain path, never a host", 404, ports.fetch(port, "//evil.com/x").status)

            // The proxy on top: a page navigation that is redirected moves on, a subresource is followed, an off-machine redirect is a card.
            val bodies = BodyStore()
            val proxy = PortProxy(ports, { TEST_SCOPE }, { port }, { blocked += it }, bodies)
            val url = { path: String -> "https://port-$port.testscope1.9vibe.invalid$path" }
            val moved = proxy.handle(PortRequest(url("/redir"), "GET", emptyMap(), true))
            assertTrue(String(moved.body).contains(url("/target?x=1")))
            assertEquals("target x=1", String(proxy.handle(PortRequest(url("/redir"), "GET", emptyMap(), false)).body))
            val out = proxy.handle(PortRequest(url("/out"), "GET", emptyMap(), true))
            assertEquals(502, out.status); assertEquals(listOf("Off-machine redirect blocked"), blocked)
            assertEquals(403, proxy.handle(PortRequest("https://example.com/", "GET", emptyMap(), false)).status)

            // A body the page's script recorded reaches the server, without the id and with the recorded type (a fetch, then a form).
            val bid = "0123456789abcdef0123"
            bodies.put(bid, "application/json", java.util.Base64.getEncoder().encodeToString("{\"k\":\"v\"}".toByteArray()))
            val posted = proxy.handle(PortRequest(url("/body?q=1"), "POST", mapOf("x-9vibe-body" to bid, "Content-Type" to "text/plain"), false))
            assertEquals("POST q=1 [application/json] {\"k\":\"v\"} id=null", String(posted.body))
            val fid = "fedcba9876543210fedc"
            bodies.put(fid, "application/x-www-form-urlencoded", java.util.Base64.getEncoder().encodeToString("a=1&b=%C3%A9".toByteArray()))
            val form = proxy.handle(PortRequest(url("/body?q=2&__9vibe_body=$fid"), "POST", emptyMap(), true))
            assertEquals("POST q=2 [application/x-www-form-urlencoded] a=1&b=%C3%A9 id=null", String(form.body))
            // Without a recorded body the request is refused, not sent empty.
            assertEquals(501, proxy.handle(PortRequest(url("/body"), "POST", emptyMap(), false)).status)

            // The page model on top of it.
            val picks = mutableListOf<Pair<Int?, String?>>()
            val model = PortPageModel(ports, null, null) { p, q -> picks += p to q }
            model.refreshPorts()
            assertTrue(model.allowedStatuses.any { it.port == port }); assertNull(model.errorMessage)
            model.selectPort(port)
            assertTrue(model.showsPage); assertEquals(listOf<Pair<Int?, String?>>(port to "/"), picks)
            ports.discoverLocalSites()      // the scanner answers (its list may be empty: it looks at well-known ports)

            // Taking it off the list closes the door again.
            assertTrue(port !in ports.disallow(port))
            try { ports.fetch(port, "/"); fail() } catch (e: RemotePort.PortError.HostRefused) { assertEquals("Port is not in the allow-list", e.message) }
        } finally {
            try { ports.disallow(port) } catch (_: Exception) {}
            server.stop(0)
            conn.close()
        }
    }
}
