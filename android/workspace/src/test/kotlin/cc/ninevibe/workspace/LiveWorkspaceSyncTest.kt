package cc.ninevibe.workspace

import cc.ninevibe.transport.Credentials
import cc.ninevibe.transport.DeviceIdentity
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.HostEndpoint
import cc.ninevibe.transport.RemoteWorkspaceSync
import cc.ninevibe.transport.TerminalSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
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
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.URI
import java.nio.file.Files
import java.util.UUID

/**
 * The workspace model against a REAL host in a sandbox, as two phones: one writes a note, the other reads it and then
 * follows a live edit; and the host's folders and terminal moves the hub uses.
 *   node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :workspace:test'
 * Without the VIBE_* variables the test is skipped.
 */
class LiveWorkspaceSyncTest {
    private val http = OkHttpClient()

    private suspend fun api(url: URI, method: String, path: String, body: JSONObject? = null): JSONObject? = withContext(Dispatchers.IO) {
        val req = Request.Builder().url(url.toString().trimEnd('/') + "/" + path)
            .method(method, (body ?: if (method == "POST") JSONObject() else null)?.toString()?.toRequestBody("application/json".toMediaType())).build()
        runCatching { http.newCall(req).execute().use { JSONObject(it.body!!.string()) } }.getOrNull()
    }

    private suspend fun approve(url: URI, deviceId: String): Boolean {
        val end = System.currentTimeMillis() + 15_000
        while (System.currentTimeMillis() < end) {
            val list = api(url, "GET", "api/device/pending")?.optJSONArray("pending")
            for (i in 0 until (list?.length() ?: 0)) {
                val e = list!!.getJSONObject(i)
                if (e.optString("deviceId") == deviceId)
                    return api(url, "POST", "api/device/approve", JSONObject().put("socketId", e.getString("socketId")))?.optBoolean("ok") == true
            }
            delay(150)
        }
        return false
    }

    /** One more phone: connected, approved, and what the model needs of its computer. */
    private class Phone(val conn: HostConnection, override val deviceId: String) : WorkspaceHost {
        private val sync = RemoteWorkspaceSync { conn }
        var rows = listOf<HostTerminal>()
        override val isConnected get() = conn.state == HostConnection.State.Admitted
        override val terminals get() = rows
        override val folders = emptyList<HostFolder>()
        override suspend fun fetch() = sync.fetch().let { FetchedDocument(it.exists, it.revision, it.doc) }
        override suspend fun push(baseRevision: Int, doc: JSONObject) = sync.push(doc, baseRevision).let { PushedDocument(it.revision, it.doc) }
        override suspend fun createTerminal(workspaceId: String?, folderPath: String?): String = TerminalSession.create(conn, "junit", folderPath, workspaceId).id
        override suspend fun reorderTerminals(ids: List<String>) = TerminalSession.reorder(conn, ids)
    }

    private suspend fun phone(scope: CoroutineScope, url: URI, head: String, tail: String, x25519: String): Phone {
        val id = DeviceIdentity.fresh("junit-${UUID.randomUUID().toString().take(8)}")
        val conn = HostConnection(HostEndpoint(url), id, Credentials(head, tail, x25519))
        val approver = scope.async(Dispatchers.IO) { approve(url, id.deviceId) }
        conn.open(30_000)
        assertTrue("the host took the approval", approver.await())
        return Phone(conn, id.deviceId)
    }

    @Test fun aNoteWrittenOnOnePhoneReachesTheOtherAndFollowsLiveEdits() = runBlocking {
        val e = System.getenv()
        val url = e["VIBE_HOST_URL"]; val head = e["VIBE_HEAD"]; val tail = e["VIBE_TAIL"]; val x = e["VIBE_HOST_X25519"]
        assumeTrue("needs a sandboxed host: run through shared/tools/run-with-host.mjs", url != null && head != null && tail != null && x != null)
        val u = URI(url!!)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        val a = phone(this, u, head!!, tail!!, x!!); val b = phone(this, u, head, tail, x)
        val dirA = Files.createTempDirectory("lws-a").toFile(); val dirB = Files.createTempDirectory("lws-b").toFile()
        try {
            val primary = UUID.randomUUID().toString()
            val modelA = WorkspaceModel(primary, a, WorkspaceStore(dirA), scope, syncDebounceMs = 50)
            modelA.syncNow()
            modelA.addNote("Plan", "first line")
            modelA.pushNow()
            assertTrue("the host holds it: ${modelA.syncStatus}", modelA.syncStatus is WorkspaceModel.SyncStatus.Synced)
            val revA = (modelA.syncStatus as WorkspaceModel.SyncStatus.Synced).revision
            assertTrue(revA >= 1)

            // The other phone starts empty, pulls the host's document and shows the note.
            val modelB = WorkspaceModel(primary, b, WorkspaceStore(dirB), scope, syncDebounceMs = 50)
            b.conn.on("workspace:updated") { items -> RemoteWorkspaceSync.parseUpdate(items)?.let { modelB.applyRemoteUpdate(it.revision, it.originDeviceId, it.doc) } }
            modelB.syncNow()
            val noteB = modelB.workspace.blocks.map { it.kind }.filterIsInstance<BlockKind.Note>().singleOrNull()
            assertEquals("Plan", noteB?.title); assertEquals("first line", noteB?.text)

            // A live edit on A reaches B without B asking.
            val noteId = modelA.workspace.blocks.first { it.kind is BlockKind.Note }.id
            modelA.update { it.setNote(noteId, "Plan", "second line") }
            val end = System.currentTimeMillis() + 10_000
            while (System.currentTimeMillis() < end && (modelB.workspace.blocks.map { it.kind }.filterIsInstance<BlockKind.Note>().singleOrNull()?.text) != "second line") delay(100)
            assertEquals("second line", modelB.workspace.blocks.map { it.kind }.filterIsInstance<BlockKind.Note>().single().text)
        } finally {
            a.conn.close(); b.conn.close(); dirA.deleteRecursively(); dirB.deleteRecursively()
        }
    }
}
