package cc.ninevibe.transport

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
import java.net.URI

/** Host-held workspace sync, workspace folders and terminal order against a scripted host. */
class RemoteWorkspaceSyncTest {
    private suspend fun admitted(wire: FakeWire): HostConnection = kotlinx.coroutines.coroutineScope {
        val conn = HostConnection(HostEndpoint(URI("http://127.0.0.1:2308")), DeviceIdentity("d", "d:p"), Credentials("sk-abcd1234-qrstuvwx", "mnpqrstu"), wire)
        val open = async(start = CoroutineStart.UNDISPATCHED) { conn.open() }
        wire.up(); wire.host("device:approved"); wire.host("terminal:ready"); open.await()
        conn
    }

    @Test fun fetchReadsTheDocumentOrItsAbsence() = runBlocking {
        val wire = FakeWire(); val conn = admitted(wire)
        val sync = RemoteWorkspaceSync { conn }
        wire.ackReply = { _, _ -> listOf(JSONObject().put("ok", true).put("exists", false).put("revision", 0)) }
        val none = sync.fetch()
        assertFalse(none.exists); assertNull(none.doc)
        wire.ackReply = { _, _ -> listOf(JSONObject().put("ok", true).put("exists", true).put("revision", 7).put("doc", JSONObject().put("revision", 7))) }
        val found = sync.fetch()
        assertTrue(found.exists); assertEquals(7, found.revision); assertEquals(7, found.doc?.getInt("revision"))
    }

    @Test fun pushSendsTheBaseRevisionAndTheDocumentAndReturnsTheCanonicalOne() = runBlocking {
        val wire = FakeWire(); val conn = admitted(wire)
        val sync = RemoteWorkspaceSync { conn }
        wire.ackReply = { _, _ -> listOf(JSONObject().put("ok", true).put("changed", true).put("merged", true).put("revision", 4).put("doc", JSONObject().put("revision", 4))) }
        val sent = JSONObject().put("revision", 3)
        val r = sync.push(sent, baseRevision = 3)
        assertEquals(4, r.revision); assertTrue(r.merged); assertEquals(4, r.doc.getInt("revision"))
        val payload = wire.emitted("workspace:set").single().first() as Map<*, *>
        assertEquals(3, payload["baseRevision"]); assertEquals(sent, payload["doc"])
    }

    @Test fun aRefusalAndAMissingConnectionAreTellable() = runBlocking {
        val wire = FakeWire(); val conn = admitted(wire)
        wire.ackReply = { _, _ -> listOf(JSONObject().put("ok", false).put("error", "too big")) }
        try { RemoteWorkspaceSync { conn }.push(JSONObject(), 0); fail() } catch (e: RemoteWorkspaceSync.SyncError.HostRefused) { assertEquals("too big", e.message) }
        try { RemoteWorkspaceSync { null }.fetch(); fail() } catch (e: RemoteWorkspaceSync.SyncError.NotConnected) {}
    }

    @Test fun aLiveUpdateIsParsedAndAnEmptyOneIsNot() {
        val update = RemoteWorkspaceSync.parseUpdate(listOf(JSONObject().put("revision", 9).put("originDeviceId", "ios-1").put("doc", JSONObject().put("a", 1))))
        assertEquals(9, update?.revision); assertEquals("ios-1", update?.originDeviceId)
        assertNull(RemoteWorkspaceSync.parseUpdate(listOf(JSONObject().put("revision", 9))))
        assertNull(RemoteWorkspaceSync.parseUpdate(emptyList()))
    }

    @Test fun terminalsCarryTheirWorkspaceFolderAndFoldersAreListed() = runBlocking {
        val wire = FakeWire(); val conn = admitted(wire)
        wire.ackReply = { event, _ ->
            when (event) {
                "getSessions" -> listOf(JSONArray()
                    .put(JSONObject().put("id", "a").put("name", "A").put("workspaceId", "w1").put("workspacePath", "/p").put("createdAt", 12))
                    .put(JSONObject().put("id", "b").put("groupId", "w2").put("agent", JSONObject().put("id", "claude")))
                    .put(JSONObject().put("id", "c").put("companionOf", "")))
                "getWorkspaces" -> listOf(JSONArray().put(JSONObject().put("id", "w1").put("name", "App").put("path", "/p")).put(JSONObject().put("name", "no id")))
                "reorderSession" -> listOf(JSONObject().put("success", true))
                "createSession" -> listOf(JSONObject().put("success", true).put("sessionId", "s9"))
                else -> null
            }
        }
        val rows = TerminalSession.list(conn)
        assertEquals("w1", rows[0].workspaceId); assertEquals("/p", rows[0].workspacePath); assertEquals(12.0, rows[0].createdAt)
        assertEquals("the older groupId is read too", "w2", rows[1].workspaceId); assertEquals("claude", rows[1].agent)
        assertNull("an empty companion id is none", rows[2].companionOf)
        assertEquals(listOf(TerminalSession.HostWorkspace("w1", "App", "/p")), TerminalSession.listWorkspaces(conn))
        TerminalSession.reorder(conn, listOf("b", "a"))
        assertEquals(mapOf("orderedIds" to listOf("b", "a")), wire.emitted("reorderSession").single().first())
        assertEquals("s9", TerminalSession.create(conn, "n", workspaceId = "w1").id)
        assertEquals(mapOf("name" to "n", "workspaceId" to "w1"), wire.emitted("createSession").single().first())
    }

    @Test fun workspaceFoldersAndSessionNamesAreManagedByTheHostEvents() = runBlocking {
        val wire = FakeWire(); val conn = admitted(wire)
        wire.ackReply = { event, _ ->
            when (event) {
                "createWorkspace" -> listOf(JSONObject().put("success", true).put("workspace", JSONObject().put("id", "ws-1").put("name", "App").put("path", "/p")))
                "renameWorkspace", "deleteWorkspace", "renameSession", "moveSession" -> listOf(JSONObject().put("success", true))
                else -> null
            }
        }
        assertEquals(TerminalSession.HostWorkspace("ws-1", "App", "/p"), TerminalSession.createWorkspace(conn, "App", "/p"))
        assertEquals(mapOf("name" to "App", "path" to "/p"), wire.emitted("createWorkspace").single().first())
        TerminalSession.renameWorkspace(conn, "ws-1", "New")
        assertEquals(mapOf("workspaceId" to "ws-1", "name" to "New"), wire.emitted("renameWorkspace").single().first())
        TerminalSession.deleteWorkspace(conn, "ws-1")
        assertEquals(mapOf("workspaceId" to "ws-1"), wire.emitted("deleteWorkspace").single().first())
        TerminalSession.renameSession(conn, "s1", "Build")
        assertEquals(mapOf("sessionId" to "s1", "name" to "Build"), wire.emitted("renameSession").single().first())
        TerminalSession.moveSession(conn, "s1", null)
        val moved = wire.emitted("moveSession").single().first() as JSONObject
        assertEquals("s1", moved.getString("sessionId")); assertTrue(moved.isNull("workspaceId"))
        wire.ackReply = { _, _ -> listOf(JSONObject().put("success", false).put("error", "Path is not a directory")) }
        try { TerminalSession.createWorkspace(conn, "x", "/nope"); fail() } catch (e: HostError.BadReply) { assertTrue(e.message!!.contains("Path is not a directory")) }
    }
}
