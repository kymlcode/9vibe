package cc.ninevibe.workspace

import cc.ninevibe.workspace.BlockKind.Files
import cc.ninevibe.workspace.BlockKind.Note
import cc.ninevibe.workspace.BlockKind.Terminal
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files as NioFiles
import java.util.UUID

/** The tests of `VibeWorkspace/Tests/CloudWorkspaceSyncTests.swift`, plus the wire form and the id both apps must agree on. */
class CloudWorkspaceSyncTest {
    private val macKey = "sk-mac11111-aaaaaaaa"
    private val linuxKey = "sk-lnx22222-bbbbbbbb"

    @Test fun portableIdIsTheOneTheIphoneComputes() {
        // Values computed by the Swift implementation (CloudWorkspaceSync.portableComputerID) on the same input.
        assertEquals("AA6661C0-CEC5-5EF0-88CB-0ED1768D60DC", CloudWorkspaceSync.portableComputerId(macKey))
        assertEquals("0C5EBDD3-6D16-53BE-A635-1D9E7338217A", CloudWorkspaceSync.portableComputerId("SK-LNX22222-bbbbbbbb"))
        assertEquals("0414F3F7-F71B-5F3A-8600-2903BF895576", CloudWorkspaceSync.portableComputerId(""))
        assertEquals(CloudWorkspaceSync.portableComputerId("SK-LNX22222-BBBBBBBB"), CloudWorkspaceSync.portableComputerId("sk-lnx22222-bbbbbbbb"))
    }

    @Test fun crossComputerBlocksTranslateBetweenDifferentDeviceLocalIds() {
        val aLinux = UUID.randomUUID().toString(); val bLinux = UUID.randomUUID().toString()
        val ws = Workspace(Workspace.Mode.Tiled)
        ws.add(Terminal("s1"))!!
        val linuxTerm = ws.add(Terminal("lnx-1"), aLinux)!!
        val note = ws.add(Note("Deploy", "From Device A"))!!
        ws.arrange(Workspace.Arrangement.MainAndStack)
        val state = WorkspaceSyncState(1, 1000, emptyMap(), emptyMap(), true)
        val entry = CloudWorkspaceSync.exportEntry(ws, state, mapOf(aLinux to linuxKey), 1000)
        assertNotEquals(aLinux, entry.workspace.block(linuxTerm)?.computerId)
        assertEquals(CloudWorkspaceSync.portableComputerId(linuxKey), entry.workspace.block(linuxTerm)?.computerId)
        assertEquals(linuxKey, entry.secondaryComputerKeys[linuxTerm.toString().lowercase()])

        // Through JSON, as it travels inside the vault.
        val bundle = CloudWorkspaceBundle(updatedAt = 1000, updatedBy = "android-a", entries = mapOf(macKey to entry))
        val decoded = CloudWorkspaceBundle.fromJson(JSONObject(bundle.toJson().toString()))
        assertEquals(bundle, decoded)

        val (importedB, _) = CloudWorkspaceSync.importEntry(decoded.entries.getValue(macKey), mapOf(linuxKey to bLinux))
        assertEquals(3, importedB.blocks.size)
        assertEquals(bLinux, importedB.block(linuxTerm)?.computerId)
        assertEquals(Note("Deploy", "From Device A"), importedB.block(note)?.kind)
        assertEquals(Workspace.Arrangement.MainAndStack, importedB.tiledArrangement)

        // A phone that has not paired the Linux box shows the rest and loses nothing in the vault.
        val (importedC, stateC) = CloudWorkspaceSync.importEntry(decoded.entries.getValue(macKey), emptyMap())
        assertEquals(2, importedC.blocks.size); assertNull(importedC.block(linuxTerm))
        assertTrue(stateC.hasLocalEdits); assertEquals(0, stateC.revision)
        assertTrue(stateC.tombstones.isEmpty())
    }

    @Test fun exportLeavesOutBlocksOfAComputerThatIsGoneFromThePhone() {
        val gone = UUID.randomUUID().toString()
        val ws = Workspace(Workspace.Mode.Tabs)
        ws.add(Terminal("s1")); ws.add(Terminal("x"), gone)
        val entry = CloudWorkspaceSync.exportEntry(ws, WorkspaceSyncState(), emptyMap(), 5)
        assertEquals(1, entry.workspace.blocks.size)
        assertEquals(5L, entry.layoutUpdatedAt)
    }

    @Test fun bundleMergeCombinesConcurrentMultiComputerEditsAndKeepsOtherComputers() {
        val studioKey = "sk-stu33333-cccccccc"
        val localLinux = UUID.randomUUID().toString()
        val base = Workspace(Workspace.Mode.Tabs)
        val term = base.add(Terminal("s1"))!!
        val note = base.add(Note("Plan", "v1"))!!

        val wsA = base.copy(); wsA.setNote(note, "Plan", "v2 from A")
        val lnx = wsA.add(Terminal("l1"), localLinux)!!
        val entryA = CloudWorkspaceSync.exportEntry(wsA, WorkspaceSyncState(layoutUpdatedAt = 2000, blockTimestamps = mapOf(term to 1000L, note to 2000L, lnx to 2000L), hasLocalEdits = true), mapOf(localLinux to linuxKey), 2000)

        val wsB = base.copy(); val files = wsB.add(Files("/tmp"))!!
        val entryB = CloudWorkspaceSync.exportEntry(wsB, WorkspaceSyncState(layoutUpdatedAt = 1500, blockTimestamps = mapOf(term to 1000L, note to 1000L, files to 1500L), hasLocalEdits = true), emptyMap(), 1500)
        val studioWs = Workspace(Workspace.Mode.Windows); val studioNote = studioWs.add(Note("Studio", "Offline note"))!!
        val studioEntry = CloudWorkspaceSync.exportEntry(studioWs, WorkspaceSyncState(layoutUpdatedAt = 1800, blockTimestamps = mapOf(studioNote to 1800L), hasLocalEdits = true), emptyMap(), 1800)

        val a = CloudWorkspaceBundle(updatedAt = 2000, updatedBy = "a", entries = mapOf(macKey to entryA))
        val b = CloudWorkspaceBundle(updatedAt = 1800, updatedBy = "b", entries = mapOf(macKey to entryB, studioKey to studioEntry))
        val merged = CloudWorkspaceSync.merge(a, b, 2100)
        assertTrue("picked up Files and Studio from B", merged.changedLocally)
        assertTrue("A's newer note and Linux block must go back", merged.needsPush)
        val mac = merged.bundle.entries.getValue(macKey)
        assertEquals(4, mac.workspace.blocks.size)
        assertEquals(Note("Plan", "v2 from A"), mac.workspace.block(note)?.kind)
        assertNotNull(mac.workspace.block(files))
        assertEquals(linuxKey, mac.secondaryComputerKeys[lnx.toString().lowercase()])
        assertEquals(Note("Studio", "Offline note"), merged.bundle.entries.getValue(studioKey).workspace.block(studioNote)?.kind)
        // Merging again with itself changes nothing and pushes nothing.
        val again = CloudWorkspaceSync.merge(merged.bundle, merged.bundle, 2200)
        assertFalse(again.changedLocally); assertFalse(again.needsPush)
    }

    @Test fun aDeletedBlockStaysDeletedUnlessEditedLater() {
        val ws = Workspace(Workspace.Mode.Tabs)
        val note = ws.add(Note("n", "t"))!!
        val live = CloudWorkspaceSync.exportEntry(ws, WorkspaceSyncState(layoutUpdatedAt = 1000, blockTimestamps = mapOf(note to 1000L), hasLocalEdits = true), emptyMap(), 1000)
        val gone = CloudWorkspaceSync.exportEntry(Workspace(Workspace.Mode.Tabs), WorkspaceSyncState(layoutUpdatedAt = 2000, tombstones = mapOf(note to 2000L), hasLocalEdits = true), emptyMap(), 2000)
        assertEquals(0, CloudWorkspaceSync.mergeEntry(live, gone, 3000).workspace.blocks.size)
        val edited = CloudWorkspaceSync.exportEntry(ws, WorkspaceSyncState(layoutUpdatedAt = 2500, blockTimestamps = mapOf(note to 2500L), hasLocalEdits = true), emptyMap(), 2500)
        assertEquals(1, CloudWorkspaceSync.mergeEntry(edited, gone, 3000).workspace.blocks.size)
    }

    @Test fun computersMergeRenamesTombstonesAndTailsAndRedaction() {
        val oldBoxKey = "sk-old99999-zzzzzzzz"
        val localMac = CloudComputerRecord(macKey, "Mac Old", 1000, "https://relay.example", "xpub", "edpub", "https://9vibe.cc", "tail1234", 1000)
        val remoteMac = CloudComputerRecord(macKey, "Mac Studio Pro", 2500, "https://relay.example", "xpub", "edpub", "https://9vibe.cc", null, 1500)
        val deleted = CloudComputerRecord(oldBoxKey, "Old Box", 900, "http://10.0.0.9:2308", apiKeyTail = "oldtail1", updatedAt = 900)
        val local = CloudWorkspaceBundle(updatedAt = 1000, computers = mapOf(macKey to localMac, oldBoxKey to deleted))
        val remote = CloudWorkspaceBundle(updatedAt = 2500, computers = mapOf(macKey to remoteMac), computerTombstones = mapOf(oldBoxKey to 2000L))
        val merged = CloudWorkspaceSync.merge(local, remote, 3000)
        assertTrue(merged.changedLocally)
        assertEquals("Mac Studio Pro", merged.bundle.computers[macKey]?.name)
        assertEquals(2500L, merged.bundle.computers[macKey]?.nameUpdatedAt)
        assertEquals("tail1234", merged.bundle.computers[macKey]?.apiKeyTail)
        assertNull(merged.bundle.computers[oldBoxKey])
        assertEquals(2000L, merged.bundle.computerTombstones[oldBoxKey])
        val redacted = merged.bundle.redactingSecrets()
        assertNull(redacted.computers[macKey]?.apiKeyTail); assertEquals("Mac Studio Pro", redacted.computers[macKey]?.name)
        assertFalse(merged.bundle.computers.getValue(macKey).toString().contains("tail1234"))
        // A computer added again after its deletion wins.
        val readded = CloudWorkspaceBundle(computers = mapOf(oldBoxKey to deleted.copy(updatedAt = 2500, nameUpdatedAt = 2500)))
        assertNotNull(CloudWorkspaceSync.merge(readded, remote, 3000).bundle.computers[oldBoxKey])
        // Version 1 bundles have neither field.
        val v1 = CloudWorkspaceBundle.fromJson(JSONObject("""{"schemaVersion":1,"updatedAt":500,"entries":{}}"""))
        assertTrue(v1.computers.isEmpty() && v1.computerTombstones.isEmpty())
    }

    @Test fun oldTombstonesAreDroppedAndTheListIsCapped() {
        val many = (1..300).associate { "sk-$it" to 1_000_000_000L + it }
        val now = 1_000_000_000L + 400
        val merged = CloudWorkspaceSync.merge(CloudWorkspaceBundle(computerTombstones = many + ("sk-ancient" to 5L)), CloudWorkspaceBundle(), now)
        assertEquals(WorkspaceSync.MAX_TOMBSTONES, merged.bundle.computerTombstones.size)
        assertNull(merged.bundle.computerTombstones["sk-ancient"])
        assertNotNull(merged.bundle.computerTombstones["sk-300"]); assertNull(merged.bundle.computerTombstones["sk-1"])
    }

    @Test fun theBundleReadsWhatSwiftWrites() {
        // The shape of a Swift synthesized Codable encoding (optional fields absent, `serverURL` / `backendURL` / `computerID` capitals).
        val id = "AAAAAAAA-0000-4000-8000-000000000001"
        val text = """{"schemaVersion":2,"updatedAt":10,"updatedBy":"ios","computerTombstones":{"sk-x":4},
          "computers":{"$macKey":{"apiKeyHead":"$macKey","name":"Mac","nameUpdatedAt":3,"serverURL":"https://r.example","updatedAt":3}},
          "entries":{"$macKey":{"layoutUpdatedAt":7,"blockTimestamps":{"${id.lowercase()}":7},"tombstones":{},"secondaryComputerKeys":{},
            "workspace":{"version":1,"mode":"tiled","blocks":[{"id":"$id","kind":{"note":{"title":"t","text":"x"}}}],"windows":[]}}}}"""
        val b = CloudWorkspaceBundle.fromJson(JSONObject(text))
        assertEquals("ios", b.updatedBy); assertEquals("Mac", b.computers.getValue(macKey).name); assertNull(b.computers.getValue(macKey).apiKeyTail)
        assertEquals(1, b.entries.getValue(macKey).workspace.blocks.size)
        val out = b.computers.getValue(macKey).toJson()
        assertEquals("https://r.example", out.getString("serverURL")); assertFalse(out.has("backendURL"))
    }

    @Test fun theLocalCacheNeverHoldsATail() {
        val dir = NioFiles.createTempDirectory("cloudvault").toFile()
        try {
            val store = WorkspaceStore(dir)
            assertEquals(WorkspaceStore.CloudVaultMetadata(), store.loadCloudMetadata())
            val rec = CloudComputerRecord(macKey, "Mac", 1, "https://r", apiKeyTail = "SECRETTAIL", updatedAt = 1)
            store.saveCloudMetadata(WorkspaceStore.CloudVaultMetadata(4, 99, CloudWorkspaceBundle(computers = mapOf(macKey to rec))))
            assertFalse(File(dir, "cloud-vault.json").readText().contains("SECRETTAIL"))
            val back = store.loadCloudMetadata()
            assertEquals(4, back.revision); assertEquals(99L, back.lastSyncedAt); assertNull(back.bundle.computers.getValue(macKey).apiKeyTail)
            File(dir, "cloud-vault.json").writeText("not json")
            assertEquals(WorkspaceStore.CloudVaultMetadata(), store.loadCloudMetadata())
            store.removeCloudMetadata(); assertFalse(File(dir, "cloud-vault.json").exists())
        } finally { dir.deleteRecursively() }
    }
}
