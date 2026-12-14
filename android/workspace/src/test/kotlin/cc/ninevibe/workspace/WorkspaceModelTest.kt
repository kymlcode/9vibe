package cc.ninevibe.workspace

import cc.ninevibe.workspace.BlockKind.Desktop
import cc.ninevibe.workspace.BlockKind.Files
import cc.ninevibe.workspace.BlockKind.Note
import cc.ninevibe.workspace.BlockKind.Terminal
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files as NioFiles
import java.util.UUID

/** The tests of the iPhone `WorkspaceModelTests` that concern the layout, plus the host sync and the folder scope. */
class WorkspaceModelTest {
    private lateinit var dir: File
    private val computer = UUID.randomUUID().toString()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    @Before fun setUp() { dir = NioFiles.createTempDirectory("ws-").toFile() }
    @After fun tearDown() { dir.deleteRecursively() }

    /** A computer the test scripts: its terminals, its folders, and the one workspace document it holds. */
    private class FakeHost(var connected: Boolean = true, override val deviceId: String = "android-test") : WorkspaceHost {
        var live = listOf<HostTerminal>()
        var folderList = listOf<HostFolder>()
        var stored: JSONObject? = null
        var revision = 0
        val pushes = mutableListOf<Pair<Int, JSONObject>>()
        val reordered = mutableListOf<List<String>>()
        var created = 0
        var failFetch: Exception? = null
        var failPush: Exception? = null
        override val isConnected get() = connected
        override val terminals get() = live
        override val folders get() = folderList
        override suspend fun fetch(): FetchedDocument {
            failFetch?.let { throw it }
            return FetchedDocument(stored != null, revision, stored)
        }
        override suspend fun push(baseRevision: Int, doc: JSONObject): PushedDocument {
            failPush?.let { throw it }
            pushes += baseRevision to doc
            revision++
            val canonical = JSONObject(doc.toString()).put("revision", revision)
            stored = canonical
            return PushedDocument(revision, canonical)
        }
        override suspend fun createTerminal(workspaceId: String?, folderPath: String?): String {
            created++
            val t = HostTerminal("new-$created", workspaceId, folderPath, folderPath)
            live = live + t
            return t.id
        }
        override suspend fun reorderTerminals(ids: List<String>) {
            reordered += ids
            // The host keeps the order it was given and tells the clients.
            live = live.sortedBy { ids.indexOf(it.id).let { i -> if (i < 0) Int.MAX_VALUE else i } }
        }
    }

    private fun model(host: FakeHost = FakeHost(), store: WorkspaceStore? = WorkspaceStore(File(dir, "workspaces")), scopes: ScopeStore? = null, debounce: Long = 0) =
        WorkspaceModel(computer, host, store, scope, scopes, defaultDisplayMode = WorkspaceModel.TerminalDisplayMode.Gui, syncDebounceMs = debounce)

    private fun terminals(vararg ids: String) = ids.map { HostTerminal(it) }

    // the file

    @Test fun aLayoutIsSavedPerComputerAndReadBack() {
        val store = WorkspaceStore(File(dir, "workspaces"))
        val w = Workspace.starting(Terminal("s1")); w.add(Files("/tmp"))
        store.save(w, computer)
        assertEquals(w, store.load(computer))
        assertNull("another computer has none", store.load(UUID.randomUUID().toString()))
        store.remove(computer)
        assertNull(store.load(computer))
    }

    @Test fun anUnreadableLayoutIsMovedAsideNotDeleted() {
        val store = WorkspaceStore(File(dir, "workspaces"))
        File(dir, "workspaces").mkdirs()
        store.file(computer).writeText("""{"version": 99, "blocks": []}""")
        assertNull("a file from a newer app opens as a fresh layout", store.load(computer))
        assertEquals("kept for inspection", 1, File(dir, "workspaces").list()!!.count { it.contains("corrupt") })
        assertFalse(store.file(computer).exists())
        store.file(computer).writeText("not json")
        assertNull(store.load(computer))
    }

    @Test fun theSyncStateIsKeptBesideTheLayoutAndAnUnreadableOneIsEmpty() {
        val store = WorkspaceStore(File(dir, "workspaces"))
        val id = UUID.randomUUID()
        val state = WorkspaceSyncState(3, 99, mapOf(id to 5L), mapOf(UUID.randomUUID() to 7L), true)
        store.saveSyncState(state, computer)
        assertEquals(state, store.loadSyncState(computer))
        store.syncFile(computer).writeText("###")
        assertEquals(WorkspaceSyncState(), store.loadSyncState(computer))
    }

    // the model

    @Test fun aComputerOpenedTheFirstTimeShowsOneTerminalAndRemembersWhichOne() {
        val host = FakeHost(connected = false)
        val store = WorkspaceStore(File(dir, "workspaces"))
        val m = model(host, store)
        assertEquals(listOf<BlockKind>(Terminal(null)), m.workspace.blocks.map { it.kind })
        host.connected = true
        host.live = terminals("session-1")
        m.syncWithHost(host.live)
        assertEquals(listOf<BlockKind>(Terminal("session-1")), m.workspace.blocks.map { it.kind })
        assertEquals("saved", listOf<BlockKind>(Terminal("session-1")), store.load(computer)?.blocks?.map { it.kind })
    }

    @Test fun aPlaceholderWithNothingLiveMakesATerminalOnTheComputer() = runBlocking {
        val host = FakeHost(); val m = model(host)
        m.fillPlaceholders(null)
        assertEquals(1, host.created)
        assertEquals(listOf<BlockKind>(Terminal("new-1")), m.workspace.blocks.map { it.kind })
    }

    @Test fun theNextVisitReopensTheSameTerminalsInTheSameBlocks() {
        val store = WorkspaceStore(File(dir, "workspaces"))
        val saved = Workspace.starting(Terminal("session-2"))
        val second = saved.add(Terminal("session-1"))!!
        store.save(saved, computer)
        val host = FakeHost(); host.live = terminals("session-2", "session-1")
        val m = model(host, store)
        m.syncWithHost(host.live)
        assertEquals("session-2", m.workspace.blocks[0].kind.terminalSessionId)
        assertEquals("session-1", m.workspace.block(second)?.kind?.terminalSessionId)
    }

    @Test fun aSavedTerminalThatEndedWhileAwayIsDroppedBeforeAnything() {
        val store = WorkspaceStore(File(dir, "workspaces"))
        val saved = Workspace.starting(Terminal("gone")); saved.add(Terminal("kept"))
        store.save(saved, computer)
        val host = FakeHost(); host.live = terminals("kept")
        val m = model(host, store)
        assertEquals(listOf("kept"), m.workspace.blocks.mapNotNull { it.kind.terminalSessionId })
    }

    @Test fun addingAndRemovingBlocks() {
        val host = FakeHost(); host.live = terminals("session-1", "session-2")
        val store = WorkspaceStore(File(dir, "workspaces"))
        val m = model(host, store)
        m.syncWithHost(host.live)
        // Both live terminals are on the canvas.
        assertEquals(2, m.workspace.blocks.size)
        assertEquals(m.workspace.blocks[0].id, m.workspace.holder("session-1"))
        assertEquals(m.workspace.blocks[1].id, m.workspace.holder("session-2"))
        assertTrue(m.add(Desktop))
        assertFalse("one remote desktop per workspace", m.add(Desktop))
        val second = m.workspace.blocks[1].id
        m.remove(second)
        assertNull(m.workspace.block(second))
        assertEquals(2, store.load(computer)?.blocks?.size)
        // A refresh does not bring back a terminal the user removed.
        m.syncWithHost(host.live)
        assertEquals(2, m.workspace.blocks.size)
        // Opening it again from the hub does.
        m.openTerminal("session-2")
        assertNotNull(m.workspace.holder("session-2"))
        assertEquals(m.workspace.holder("session-2"), m.workspace.focused)
    }

    @Test fun aFolderOpenedInAFilesBlockIsRemembered() {
        val store = WorkspaceStore(File(dir, "workspaces"))
        val m = model(store = store)
        m.add(Files(null))
        val files = m.workspace.blocks[1].id
        m.update { it.setFilesPath(files, "/Users/me/src") }
        assertEquals(Files("/Users/me/src"), store.load(computer)?.block(files)?.kind)
        m.update(save = false) { it.setFilesPath(files, "/elsewhere") }
        assertEquals("not saved mid-drag", Files("/Users/me/src"), store.load(computer)?.block(files)?.kind)
    }

    @Test fun openingTheLimitEvictsTheOldestUnfocusedTerminalBlock() {
        val host = FakeHost()
        val ids = (1..Workspace.MAX_BLOCKS).map { "t$it" }
        host.live = terminals(*ids.toTypedArray(), "extra")
        val m = model(host)
        ids.forEach { m.openTerminal(it) }
        m.workspace.blocks.firstOrNull { it.kind.terminalSessionId == null }?.let { m.remove(it.id) }
        assertEquals(Workspace.MAX_BLOCKS, m.workspace.blocks.size)
        m.openTerminal("extra")
        assertEquals(Workspace.MAX_BLOCKS, m.workspace.blocks.size)
        assertNotNull(m.workspace.holder("extra"))
        assertEquals(m.workspace.holder("extra"), m.workspace.focused)
    }

    @Test fun selectingTheNextBlockMovesFocusAndStopsAtTheEnds() {
        val m = model()
        m.add(Files(null)); m.add(Note("n", ""))
        val ids = m.workspace.blocks.map { it.id }
        m.update { it.focus(ids[0]) }
        assertTrue(m.selectAdjacentBlock(1)); assertEquals(ids[1], m.workspace.focused)
        assertTrue(m.selectAdjacentBlock(1)); assertEquals(ids[2], m.workspace.focused)
        assertFalse(m.selectAdjacentBlock(1))
        assertTrue(m.selectAdjacentBlock(-1)); assertEquals(ids[1], m.workspace.focused)
    }

    @Test fun reorderingATabSendsTheNewTerminalOrderToTheHost() = runBlocking {
        val host = FakeHost(); host.live = terminals("a", "b", "c")
        val m = model(host, debounce = 80)
        m.syncWithHost(host.live)
        val ids = m.workspace.blocks.map { it.id }
        m.reorderBlock(ids[2], ids[0])
        assertEquals(listOf(listOf("c", "a", "b")), host.reordered)
        kotlinx.coroutines.delay(300)
        assertEquals("the host's order, kept by the next sync", listOf("c", "a", "b"), m.workspace.blocks.mapNotNull { it.kind.terminalSessionId })
    }

    @Test fun anotherComputersBlocksAreKeptApartAndGoWhenItIsRemoved() {
        val m = model()
        val other = "other-computer"
        assertTrue(m.add(Terminal("x1"), other))
        assertTrue(m.add(Desktop, other))
        assertTrue(m.isMultiComputer)
        assertTrue(m.usesComputer(other))
        val t = m.workspace.blocks.first { it.computerId == other && it.kind is Terminal }
        m.syncSecondaryHost(other, listOf())
        assertNull("the ended terminal's block is gone", m.workspace.block(t.id))
        m.removeBlocks(other)
        assertFalse(m.usesComputer(other))
    }

    @Test fun switchingAComputerEmptiesTheBlockAndKeepsTheLimitOnDesktops() {
        val m = model()
        m.add(Desktop)
        m.add(Desktop, "b")
        val d = m.workspace.blocks.first { it.kind.isDesktop && it.computerId == null }
        assertFalse(m.switchComputer(d.id, "b"))
        val t = m.workspace.blocks.first { it.kind is Terminal }
        assertTrue(m.switchComputer(t.id, "b"))
        assertEquals("b", m.workspace.block(t.id)?.computerId)
    }

    // folder scope

    @Test fun aFolderScopeShowsOnlyItsTerminalsAndIsRemembered() {
        val prefs = mutableMapOf<String, String>()
        val scopes = object : ScopeStore { override fun get(key: String) = prefs[key]; override fun set(key: String, value: String) { prefs[key] = value } }
        val host = FakeHost()
        host.folderList = listOf(HostFolder("f1", "App", "/p/app"), HostFolder("f2", "Site", "/p/site"))
        host.live = listOf(HostTerminal("a", "f1"), HostTerminal("b", "f2"), HostTerminal("c", null), HostTerminal("d", null, null, "/p/app/src"))
        val m = model(host, scopes = scopes)
        m.syncWithHost(host.live)
        assertEquals("all of them while unscoped", 4, m.workspace.blocks.size)

        m.setFolderScope(WorkspaceModel.FolderScope.Folder("f1"))
        assertEquals(listOf("a", "d"), m.workspace.blocks.mapNotNull { it.kind.terminalSessionId }.sorted())
        assertEquals("App", m.activeFolderName("Other terminals"))
        assertEquals("/p/app", m.activeFolderPath)
        assertEquals("folder:f1", prefs["workspaceFolderScope.${computer.lowercase()}"])

        m.setFolderScope(WorkspaceModel.FolderScope.Folder(null))
        assertEquals("Other terminals", m.activeFolderName("Other terminals"))
        assertEquals("terminals in no folder, whatever their directory", listOf("c", "d"), m.workspace.blocks.mapNotNull { it.kind.terminalSessionId }.sorted())

        val again = model(host, scopes = scopes)
        assertEquals(WorkspaceModel.FolderScope.Folder(null), again.folderScope)
        m.setFolderScope(WorkspaceModel.FolderScope.All)
        assertEquals(4, m.workspace.blocks.size)
    }

    @Test fun aFolderThatWasDeletedOnTheComputerStopsHidingEverything() {
        val host = FakeHost()
        host.folderList = listOf(HostFolder("f2", "Site", null))
        host.live = listOf(HostTerminal("a", null))
        val m = model(host)
        m.setFolderScope(WorkspaceModel.FolderScope.Folder("gone"))
        assertEquals("nothing names the deleted folder: its scope shows what is left", listOf("a"), m.workspace.blocks.mapNotNull { it.kind.terminalSessionId })
    }

    @Test fun aNewTerminalFromTheCanvasLandsInTheActiveFolder() = runBlocking {
        val host = FakeHost(); host.folderList = listOf(HostFolder("f1", "App", "/p/app"))
        val m = model(host)
        m.setFolderScope(WorkspaceModel.FolderScope.Folder("f1"))
        m.createTerminalInActiveScope()
        val made = host.live.single()
        assertEquals("f1", made.workspaceId); assertEquals("/p/app", made.workspacePath)
        assertNotNull(m.workspace.holder(made.id))
    }

    // host sync

    @Test fun anEmptyHostGetsOurDocumentAndTheReplyIsTakenAsCanonical() = runBlocking {
        val host = FakeHost(connected = false); val m = model(host)
        m.add(Note("Todo", "milk"))
        host.connected = true
        m.syncNow()
        assertEquals(1, host.pushes.size)
        assertEquals("the base revision is what we last knew", 0, host.pushes[0].first)
        assertEquals("android-test", host.pushes[0].second.getString("updatedBy"))
        assertEquals(WorkspaceModel.SyncStatus.Synced(1), m.syncStatus)
        assertEquals(1, m.syncState.revision)
    }

    @Test fun twoSyncsAtOnceMakeOneRound() = runBlocking {
        val host = FakeHost(connected = false); val m = model(host)
        host.connected = true
        val a = scope.launch { m.syncNow() }; val b = scope.launch { m.syncNow() }
        a.join(); b.join()
        assertEquals(1, host.pushes.size)
    }

    @Test fun aHostWithoutWorkspaceSyncKeepsTheLocalFileWorking() = runBlocking {
        val host = FakeHost(); host.failFetch = HostSyncFailure.Refused("no such event")
        val m = model(host)
        m.syncNow()
        assertEquals(WorkspaceModel.SyncStatus.LocalOnly, m.syncStatus)
        assertTrue(m.add(Files(null)))
    }

    @Test fun aRefusedPushShowsItsReason() = runBlocking {
        val host = FakeHost(); host.failPush = HostSyncFailure.Refused("workspace too large")
        val m = model(host)
        m.syncNow()
        assertEquals(WorkspaceModel.SyncStatus.Error("workspace too large"), m.syncStatus)
    }

    @Test fun aFreshPhoneTakesTheHostsWorkspaceInsteadOfItsOwnPlaceholder() = runBlocking {
        val other = Workspace(Workspace.Mode.Tabs)
        val t = other.add(Terminal("s1"))!!; val n = other.add(Note("Ops", "from the iPhone"))!!
        val host = FakeHost(); host.live = terminals("s1")
        val stamp = { id: UUID -> id.toString().lowercase() to 1000L }
        host.stored = WorkspaceSyncDocument(revision = 3, updatedBy = "iphone", layoutUpdatedAt = 1000,
            blockTimestamps = mapOf(stamp(t), stamp(n)), tombstones = emptyMap(), workspace = other).toJson()
        host.revision = 3
        val m = model(host)
        m.syncNow()
        assertEquals(setOf<BlockKind>(Terminal("s1"), Note("Ops", "from the iPhone")), m.workspace.blocks.map { it.kind }.toSet())
        assertEquals(n, m.workspace.focused)
        assertEquals(3, m.syncState.revision)
        assertTrue("nothing of ours to send back", host.pushes.isEmpty())
    }

    @Test fun aNoteEditedHereIsPushedAfterTheDebounce() = runBlocking {
        val host = FakeHost(); val m = model(host, debounce = 20)
        m.syncNow()
        m.addNote("T", "x")
        val note = m.workspace.blocks.first { it.kind.isNote }.id
        m.update { it.setNote(note, text = "edited") }
        kotlinx.coroutines.delay(300)
        val doc = WorkspaceSyncDocument.fromJson(host.stored!!)
        assertEquals(Note("T", "edited"), doc.workspace.block(note)?.kind)
    }

    @Test fun aBroadcastFromAnotherDeviceMergesButOurOwnEchoIsIgnored() = runBlocking {
        val host = FakeHost(); val m = model(host); m.syncNow()
        val remote = m.workspace.copy()
        val id = remote.add(Note("Remote", "hi"))!!
        val doc = WorkspaceSync.extractPrimaryDocument(remote, WorkspaceSyncState(blockTimestamps = mapOf(id to 9_000_000_000_000L), layoutUpdatedAt = 9_000_000_000_000L), "ipad", 9_000_000_000_001L)
        m.applyRemoteUpdate(5, "ipad", doc.toJson())
        assertEquals(Note("Remote", "hi"), m.workspace.block(id)?.kind)
        val before = m.workspace.copy()
        m.applyRemoteUpdate(m.syncState.revision, "android-test", doc.toJson())
        assertEquals("an echo of our own push", before, m.workspace)
        m.applyRemoteUpdate(9, "ipad", JSONObject("""{"nonsense": true}"""))
        assertEquals("a document that cannot be read changes nothing", before, m.workspace)
    }

    @Test fun whileScopedToAFolderAMergedUpdateDoesNotEchoBackAPush() = runBlocking {
        val host = FakeHost(); host.live = listOf(HostTerminal("a", "f1"), HostTerminal("b", null)); host.folderList = listOf(HostFolder("f1", "App", null))
        val m = model(host); m.syncNow()
        m.setFolderScope(WorkspaceModel.FolderScope.Folder("f1"))
        host.pushes.clear()
        val remote = m.workspace.copy(); remote.add(Note("n", ""))
        val doc = WorkspaceSync.extractPrimaryDocument(remote, WorkspaceSyncState(layoutUpdatedAt = 9_000_000_000_000L, blockTimestamps = remote.blocks.associate { it.id to 9_000_000_000_000L }), "ipad", 9_000_000_000_001L)
        m.applyRemoteUpdate(8, "ipad", doc.toJson())
        kotlinx.coroutines.delay(100)
        assertTrue(host.pushes.isEmpty())
    }
}
