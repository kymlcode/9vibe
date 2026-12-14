package cc.ninevibe.workspace

import cc.ninevibe.workspace.BlockKind.Note
import cc.ninevibe.workspace.BlockKind.Port
import cc.ninevibe.workspace.BlockKind.Terminal
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

/** The tests of `VibeWorkspace/Tests/WorkspaceSyncTests.swift`, plus the wire form of the document. */
class WorkspaceSyncTest {
    private fun key(id: UUID) = id.toString().lowercase()

    @Test fun recordChangesTracksEditsTombstonesAndLayout() {
        var state = WorkspaceSyncState()
        val w1 = Workspace(Workspace.Mode.Tabs)
        val termId = w1.add(Terminal("s1"))!!
        val noteId = w1.add(Note("v1", "hello"))!!

        state = WorkspaceSync.recordChanges(Workspace(Workspace.Mode.Tabs), w1, state, 1000)
        assertEquals(1000L, state.blockTimestamps[termId])
        assertEquals(1000L, state.blockTimestamps[noteId])
        assertEquals(1000L, state.layoutUpdatedAt)
        assertTrue(state.tombstones.isEmpty())

        // Editing the note only bumps the note's timestamp.
        val w2 = w1.copy()
        w2.setNote(noteId, title = "v2", text = "updated")
        state = WorkspaceSync.recordChanges(w1, w2, state, 2000)
        assertEquals(2000L, state.blockTimestamps[noteId])
        assertEquals(1000L, state.blockTimestamps[termId])
        assertEquals(1000L, state.layoutUpdatedAt)

        // Deleting the note records a tombstone and drops the live timestamp.
        val w3 = w2.copy()
        w3.remove(noteId)
        state = WorkspaceSync.recordChanges(w2, w3, state, 3000)
        assertEquals(3000L, state.tombstones[noteId])
        assertNull(state.blockTimestamps[noteId])
        assertEquals(3000L, state.layoutUpdatedAt)
    }

    @Test fun perBlockLwwMergeCombinesConcurrentDevicesAndPreservesSecondaryComputerBlocks() {
        val secondaryComputer = "secondary"
        val local = Workspace(Workspace.Mode.Tabs)
        val termId = local.add(Terminal("s1"))!!
        val noteId = local.add(Note("Shared", "older local"))!!
        val localOnlyNoteId = local.add(Note("Local offline", "keep me"))!!
        val secondaryTermId = local.add(Terminal("linux-1"), secondaryComputer)!!
        val localState = WorkspaceSyncState(1, 2000, mapOf(termId to 1000L, noteId to 2000L, localOnlyNoteId to 2500L), emptyMap())

        // The other device edited the shared note LATER (3000), switched to tiled mode (3000) and added a port page (2800).
        val remote = Workspace(Workspace.Mode.Tiled)
        remote.add(Terminal("s1"), id = termId)
        remote.add(Note("Shared", "newer from iPad"), id = noteId)
        val remotePortId = remote.add(Port(5173, "/dash"))!!
        val remoteDoc = WorkspaceSyncDocument(
            revision = 2, updatedBy = "ipad-b", layoutUpdatedAt = 3000,
            blockTimestamps = mapOf(key(termId) to 1000L, key(noteId) to 3000L, key(remotePortId) to 2800L),
            tombstones = emptyMap(), workspace = remote,
        )

        val merged = WorkspaceSync.merge(local, localState, remoteDoc, 3500)
        assertTrue(merged.changedLocally)
        assertTrue("local-only offline note won and should be pushed back to host", merged.needsPush)
        assertEquals(2, merged.state.revision)
        assertEquals("newer remote layout mode wins", Workspace.Mode.Tiled, merged.workspace.mode)
        assertEquals(Note("Shared", "newer from iPad"), merged.workspace.block(noteId)?.kind)
        assertEquals(Note("Local offline", "keep me"), merged.workspace.block(localOnlyNoteId)?.kind)
        assertEquals(Port(5173, "/dash"), merged.workspace.block(remotePortId)?.kind)
        // The secondary-computer block stays intact locally.
        assertEquals(secondaryComputer, merged.workspace.block(secondaryTermId)?.computerId)
        assertEquals(Terminal("linux-1"), merged.workspace.block(secondaryTermId)?.kind)
        // The extracted document never leaks a secondary-computer block to the host.
        val extracted = WorkspaceSync.extractPrimaryDocument(merged.workspace, merged.state, now = 3500)
        assertNull(extracted.workspace.block(secondaryTermId))
        assertEquals(4, extracted.workspace.blocks.size)
    }

    @Test fun remoteTombstoneDeletesOlderLocalBlockAndConvergesWithoutPush() {
        val local = Workspace(Workspace.Mode.Tabs)
        val termId = local.add(Terminal("s1"))!!
        val noteId = local.add(Note("Old", "stale"))!!
        val localState = WorkspaceSyncState(1, 1000, mapOf(termId to 1000L, noteId to 1200L), emptyMap())
        val remote = Workspace(Workspace.Mode.Tabs)
        remote.add(Terminal("s1"), id = termId)
        val remoteDoc = WorkspaceSyncDocument(
            revision = 2, updatedBy = "ipad-b", layoutUpdatedAt = 2000,
            blockTimestamps = mapOf(key(termId) to 1000L), tombstones = mapOf(key(noteId) to 2000L), workspace = remote,
        )
        val merged = WorkspaceSync.merge(local, localState, remoteDoc, 2500)
        assertTrue(merged.changedLocally)
        assertFalse("remote already holds the canonical merged state", merged.needsPush)
        assertNull(merged.workspace.block(noteId))
        assertEquals(2000L, merged.state.tombstones[noteId])
    }

    @Test fun pristineDeviceAdoptsRemoteWorkspaceWithoutDuplicatePlaceholderOrStaleFocus() {
        val pristine = Workspace(Workspace.Mode.Tabs)
        val placeholderId = pristine.add(Terminal("s1"))!!
        val pristineState = WorkspaceSyncState(0, 9999, mapOf(placeholderId to 9999L), emptyMap(), false)

        val remote = Workspace(Workspace.Mode.Tabs)
        val termId = remote.add(Terminal("s1"))!!
        val noteId = remote.add(Note("Synced Ops", "From Device 1"))!!
        val remoteDoc = WorkspaceSyncDocument(
            revision = 3, updatedBy = "iphone-1", layoutUpdatedAt = 1000,
            blockTimestamps = mapOf(key(termId) to 1000L, key(noteId) to 1000L), tombstones = emptyMap(), workspace = remote,
        )
        val merged = WorkspaceSync.merge(pristine, pristineState, remoteDoc, 10_000)
        assertTrue(merged.changedLocally)
        assertFalse(merged.needsPush)
        assertEquals("no ghost placeholder terminal left behind", 2, merged.workspace.blocks.size)
        assertEquals("adopts remote active tab", noteId, merged.workspace.focused)
        assertEquals(Note("Synced Ops", "From Device 1"), merged.workspace.block(noteId)?.kind)
        assertEquals(3, merged.state.revision)
    }

    @Test fun theDocumentAndTheStateSurviveTheirSavedForms() {
        val w = Workspace(Workspace.Mode.Tabs)
        val t = w.add(Terminal("s1"))!!
        val state = WorkspaceSyncState(4, 1500, mapOf(t to 1500L), mapOf(UUID.randomUUID() to 900L), true)
        val doc = WorkspaceSync.extractPrimaryDocument(w, state, deviceId = "android-1", now = 2000)
        val back = WorkspaceSyncDocument.fromJson(JSONObject(doc.toJson().toString()))
        assertEquals(doc, back)
        assertEquals("android-1", back.updatedBy)
        assertEquals(1500L, back.blockTimestamps[key(t)])
        assertEquals(state, WorkspaceSyncState.fromJson(JSONObject(state.toJson().toString())))
    }

    @Test fun tombstonesExpireAfterThirtyDaysAndAreCapped() {
        val now = WorkspaceSync.TOMBSTONE_TTL_MS * 3
        val old = UUID.randomUUID()
        val fresh = (0 until 250).associate { UUID.randomUUID() to now - 1000 + it }
        val state = WorkspaceSyncState(1, 1, emptyMap(), fresh + (old to now - WorkspaceSync.TOMBSTONE_TTL_MS - 1), true)
        val doc = WorkspaceSync.extractPrimaryDocument(Workspace(), state, now = now)
        assertEquals(WorkspaceSync.MAX_TOMBSTONES, doc.tombstones.size)
        assertFalse(doc.tombstones.containsKey(key(old)))
    }

    @Test fun aMalformedTimestampCostsOnlyItsOwnEntry() {
        val w = Workspace(Workspace.Mode.Tabs).also { it.add(Terminal("s1")) }
        val good = UUID.randomUUID(); val other = UUID.randomUUID()
        val doc = WorkspaceSyncDocument(1, 3, "ios", 500, mapOf(key(good) to 700L), mapOf(key(other) to 800L), w).toJson()
        // Strings, nulls, nested values and ids that are no UUID sit among the good rows.
        doc.getJSONObject("blockTimestamps").put("bad-text", "soon").put(key(UUID.randomUUID()), "oops").put(key(UUID.randomUUID()), JSONObject.NULL)
        doc.getJSONObject("tombstones").put(key(UUID.randomUUID()), JSONObject().put("x", 1))
        val parsed = WorkspaceSyncDocument.fromJson(doc)
        assertEquals(700L, parsed.blockTimestamps[key(good)])
        assertEquals(800L, parsed.tombstones[key(other)])
        assertEquals("only the readable row is kept", 1, parsed.blockTimestamps.size)
        assertEquals(1, parsed.tombstones.size)
        assertEquals(3, parsed.revision)

        val stateJson = WorkspaceSyncState(2, 10, mapOf(good to 5L), mapOf(other to 6L)).toJson()
        stateJson.getJSONObject("blockTimestamps").put(key(UUID.randomUUID()), "x").put("not-a-uuid", 1)
        stateJson.getJSONObject("tombstones").put(key(UUID.randomUUID()), JSONObject.NULL)
        val state = WorkspaceSyncState.fromJson(stateJson)
        assertEquals(mapOf(good to 5L), state.blockTimestamps)
        assertEquals(mapOf(other to 6L), state.tombstones)
    }
}
