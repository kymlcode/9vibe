package cc.ninevibe.workspace

import cc.ninevibe.workspace.BlockKind.Desktop
import cc.ninevibe.workspace.BlockKind.Files
import cc.ninevibe.workspace.BlockKind.Note
import cc.ninevibe.workspace.BlockKind.Port
import cc.ninevibe.workspace.BlockKind.Terminal
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.UUID

/** The tests of `VibeWorkspace/Tests/WorkspaceTests.swift`, line for line where the Kotlin API allows. */
class WorkspaceTest {
    private val screen = Rect(0.0, 0.0, 1000.0, 600.0)

    private fun near(expected: Double, actual: Double, eps: Double = 0.001, message: String = "") =
        assertEquals(message, expected, actual, eps)

    /** Every block exactly once in the tree and once among the windows: what every operation must leave behind. */
    private fun assertConsistent(w: Workspace) {
        val ids = w.blocks.map { it.id }
        assertEquals("unique block ids", ids.size, ids.toSet().size)
        assertEquals("tree holds exactly the blocks", ids.map { it.toString() }.sorted(), (w.tree?.leaves ?: emptyList()).map { it.toString() }.sorted())
        assertEquals("windows hold exactly the blocks", ids.map { it.toString() }.sorted(), w.windows.map { it.id.toString() }.sorted())
        for ((_, group) in w.blocks.filter { it.kind.isDesktop }.groupBy { it.computerId }) assertTrue("at most one desktop per computer", group.size <= 1)
        val sessionPairs = w.blocks.mapNotNull { b -> b.kind.terminalSessionId?.let { "${b.computerId ?: "primary"}:$it" } }
        assertEquals("no terminal in two blocks on the same computer", sessionPairs.size, sessionPairs.toSet().size)
        fun ratios(node: SplitNode?): List<Double> = if (node is SplitNode.Split) listOf(node.ratio) + ratios(node.first) + ratios(node.second) else emptyList()
        for (r in ratios(w.tree)) assertTrue("ratio $r within limits", r >= Workspace.MIN_RATIO && r <= 1 - Workspace.MIN_RATIO)
        for (window in w.windows) {
            val f = window.frame
            assertTrue("window inside the workspace: $f", f.minX >= -1e-9 && f.minY >= -1e-9 && f.maxX <= 1 + 1e-9 && f.maxY <= 1 + 1e-9)
        }
    }

    private fun leaf(id: UUID) = SplitNode.Leaf(id)
    private fun split(axis: Axis, first: SplitNode, second: SplitNode, ratio: Double = 0.5) = SplitNode.Split(axis, ratio, first, second)

    // adding and removing

    @Test fun addingSplitsTheFocusedBlockAndFocusesTheNewOne() {
        val w = Workspace.starting(Terminal("s1"))
        val first = w.blocks[0].id
        val second = w.add(Files(null))!!
        assertEquals(second, w.focused)
        assertEquals(split(Axis.Horizontal, leaf(first), leaf(second)), w.tree)
        val third = w.add(Desktop, edge = DockEdge.Bottom)!!
        // The focused block (second) was split, not the first one.
        assertEquals(split(Axis.Horizontal, leaf(first), split(Axis.Vertical, leaf(second), leaf(third))), w.tree)
        assertConsistent(w)
    }

    @Test fun framesShareTheSpaceAndLeaveTheGap() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        val layout = w.tiledLayout(screen, gap = 10.0)
        assertEquals(Rect(0.0, 0.0, 495.0, 600.0), layout.frameOf(a))
        assertEquals(Rect(505.0, 0.0, 495.0, 600.0), layout.frameOf(b))
        assertEquals(1, layout.dividers.size)
        assertEquals(Rect(495.0, 0.0, 10.0, 600.0), layout.dividers[0].frame)
    }

    @Test fun aSecondDesktopAndTooManyBlocksAreRefused() {
        val w = Workspace.starting(Desktop)
        assertFalse(w.canAdd(Desktop))
        assertNull(w.add(Desktop))
        for (i in 1 until Workspace.MAX_BLOCKS) assertNotNull(w.add(Terminal(null)))
        assertNull("the limit", w.add(Terminal(null)))
        assertEquals(Workspace.MAX_BLOCKS, w.blocks.size)
        assertConsistent(w)
    }

    @Test fun removingABlockGivesItsSpaceToItsSibling() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        val c = w.add(Terminal(null), beside = b, edge = DockEdge.Bottom)!!
        w.toggleMaximised(c)
        w.remove(c)
        assertNull(w.maximised)
        assertNull(w.focused)
        assertEquals(split(Axis.Horizontal, leaf(a), leaf(b)), w.tree)
        w.remove(a)
        assertEquals(leaf(b), w.tree)
        assertEquals(screen, w.tiledLayout(screen).frameOf(b))
        w.remove(b)
        assertNull(w.tree)
        assertTrue(w.windows.isEmpty())
        assertConsistent(w)
    }

    @Test fun aTerminalIsNeverInTwoBlocks() {
        val w = Workspace.starting(Terminal("s1"))
        val a = w.blocks[0].id
        val b = w.add(Terminal("s1"))!!
        assertEquals("added empty, the app picks another", Terminal(null), w.block(b)?.kind)
        assertFalse(w.setTerminal(b, "s1"))
        assertTrue(w.setTerminal(b, "s2"))
        assertTrue("a block may be set to what it already shows", w.setTerminal(a, "s1"))
        assertTrue(w.setTerminal(a, null))
        assertTrue("free again", w.setTerminal(b, "s1"))
        assertEquals(b, w.holder("s1"))
        val files = w.add(Files(null))!!
        assertFalse("not a terminal block", w.setTerminal(files, "s9"))
        w.setFilesPath(files, "/tmp")
        assertEquals(Files("/tmp"), w.block(files)?.kind)
    }

    // tiled

    @Test fun draggingADividerChangesThatSplitOnlyAndIsClamped() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        val c = w.add(Terminal(null), beside = b, edge = DockEdge.Bottom)!!
        val inner = w.tiledLayout(screen, gap = 0.0).dividers.first { it.path == listOf(Branch.Second) }
        assertEquals(Axis.Vertical, inner.axis)
        // Drag the inner divider to y = 150 of the 600 high right column: a quarter.
        w.setRatio(inner.ratio(Point(700.0, 150.0)), inner.path)
        val layout = w.tiledLayout(screen, gap = 0.0)
        near(150.0, layout.frameOf(b)?.height ?: 0.0)
        near(150.0, layout.frameOf(c)?.minY ?: 0.0)
        near(500.0, layout.frameOf(a)?.width ?: 0.0, message = "the outer split is untouched")
        // Dragged past the edge: stops at the minimum share.
        w.setRatio(inner.ratio(Point(700.0, -500.0)), inner.path)
        near(600 * Workspace.MIN_RATIO, w.tiledLayout(screen, gap = 0.0).frameOf(b)?.height ?: 0.0)
        w.setRatio(Double.NaN, emptyList())
        near(500.0, w.tiledLayout(screen, gap = 0.0).frameOf(a)?.width ?: 0.0, message = "a NaN ratio becomes half")
    }

    @Test fun theDividerRatioAccountsForTheGap() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        w.add(Files(null))
        val divider = w.tiledLayout(screen, gap = 10.0).dividers[0]
        // A finger on the middle of the divider where it is now must not move it.
        near(0.5, divider.ratio(Point(divider.frame.midX, 300.0)), 1e-9)
        w.setRatio(divider.ratio(Point(300.0, 300.0)), emptyList())
        near(295.0, w.tiledLayout(screen, gap = 10.0).frameOf(a)?.maxX ?: 0.0, message = "divider centred on the finger")
    }

    @Test fun dockingMovesABlockToAnEdgeOfAnother() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        val c = w.add(Terminal(null), beside = b, edge = DockEdge.Bottom)!!
        w.dock(a, c, DockEdge.Bottom)
        assertEquals(split(Axis.Vertical, leaf(b), split(Axis.Vertical, leaf(c), leaf(a))), w.tree)
        val before = w.copy()
        w.dock(a, a, DockEdge.Top)
        assertEquals("dropped onto itself: nothing", before, w)
        w.dock(b, c, DockEdge.Leading)
        assertEquals(listOf(b, c, a), w.tree?.leaves)
        assertConsistent(w)
    }

    @Test fun theDropTargetIsTheNearestEdgeOfTheBlockUnderTheFinger() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        val layout = w.tiledLayout(screen, gap = 0.0)
        assertEquals(DockEdge.Leading, layout.dropTarget(Point(20.0, 300.0))?.second)
        assertEquals(DockEdge.Bottom, layout.dropTarget(Point(250.0, 580.0))?.second)
        assertEquals(a, layout.dropTarget(Point(250.0, 10.0))?.first)
        assertEquals(DockEdge.Trailing, layout.dropTarget(Point(990.0, 300.0))?.second)
        assertEquals(b, layout.dropTarget(Point(990.0, 300.0))?.first)
        assertNull(layout.dropTarget(Point(2000.0, 300.0)))
    }

    @Test fun arrangementsGiveEqualShares() {
        val w = Workspace(Workspace.Mode.Windows)
        val ids = (0 until 4).map { w.add(Terminal(null))!! }
        w.arrange(Workspace.Arrangement.Grid)
        assertEquals("an arrangement is a tiled layout", Workspace.Mode.Tiled, w.mode)
        var layout = w.tiledLayout(screen, gap = 0.0)
        assertEquals(Rect(0.0, 0.0, 500.0, 300.0), layout.frameOf(ids[0]))
        assertEquals(Rect(500.0, 300.0, 500.0, 300.0), layout.frameOf(ids[3]))
        w.arrange(Workspace.Arrangement.Columns)
        layout = w.tiledLayout(screen, gap = 0.0)
        ids.forEachIndexed { i, id -> near(i * 250.0, layout.frameOf(id)?.minX ?: -1.0) }
        w.arrange(Workspace.Arrangement.MainAndStack)
        layout = w.tiledLayout(screen, gap = 0.0)
        assertEquals(Rect(0.0, 0.0, 500.0, 600.0), layout.frameOf(ids[0]))
        near(200.0, layout.frameOf(ids[2])?.minY ?: -1.0)
        w.arrange(Workspace.Arrangement.Rows)
        near(450.0, w.tiledLayout(screen, gap = 0.0).frameOf(ids[3])?.minY ?: -1.0)
        // Five in a grid: the last row has one block, full width.
        w.add(Files(null))
        w.arrange(Workspace.Arrangement.Grid)
        assertEquals(1000.0, w.tiledLayout(screen, gap = 0.0).frameOf(w.tree!!.leaves.last())?.width)
        assertConsistent(w)
    }

    @Test fun anUprightPhoneStacksTheBlocksInOrder() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        val c = w.add(Desktop, beside = a, edge = DockEdge.Leading)!!
        val layout = w.tiledLayout(Rect(0.0, 0.0, 390.0, 700.0), gap = 10.0, stacked = true)
        assertEquals("the tree's reading order", listOf(c, a, b), layout.frames.map { it.id })
        layout.frames.forEach { near(226.66666666666666, it.frame.height, 1e-9) }
        near(700.0, layout.frames[2].frame.maxY)
        assertTrue(layout.dividers.isEmpty())
    }

    @Test fun aMaximisedBlockFillsTheWorkspaceInBothModes() {
        val w = Workspace.starting(Terminal(null))
        val b = w.add(Files(null))!!
        w.minimise(b)
        w.toggleMaximised(b)
        assertEquals("maximising a minimised window brings it back", false, w.window(b)?.minimised)
        assertEquals(listOf(TiledLayout.Placement(b, screen)), w.tiledLayout(screen).frames)
        w.mode = Workspace.Mode.Windows
        assertEquals(listOf(TiledLayout.Placement(b, screen)), w.windowLayout(screen))
        w.toggleMaximised(b)
        assertNull(w.maximised)
        assertEquals(2, w.windowLayout(screen).size)
    }

    // windows

    @Test fun windowsMoveAndResizeButStayInsideAndUsable() {
        val w = Workspace(Workspace.Mode.Windows)
        val a = w.add(Terminal(null))!!
        w.moveWindow(a, Point(0.9, -3.0))
        val moved = w.window(a)!!.frame
        near(1.0, moved.maxX, 1e-9, "pushed back inside")
        assertEquals(0.0, moved.minY, 0.0)
        w.moveWindow(a, Point(0.0, 0.0))
        w.resizeWindow(a, Size(0.01, 5.0), Size(0.3, 0.0))
        assertEquals("at least the minimum, at most the workspace", Size(0.3, 1.0), w.window(a)!!.frame.size)
        w.resizeWindow(a, Size(0.3, 0.3))
        w.moveWindow(a, Point(0.5, 0.5))
        w.resizeWindow(a, Size(0.9, 0.9))
        assertEquals("a resize does not cross the edge", Rect(0.5, 0.5, 0.5, 0.5), w.window(a)!!.frame)
        w.resizeWindow(a, Size(Double.NaN, Double.POSITIVE_INFINITY))
        assertEquals("garbage sizes change nothing", Rect(0.5, 0.5, 0.5, 0.5), w.window(a)!!.frame)
        val placed = w.windowLayout(Rect(0.0, 100.0, 1000.0, 600.0))
        assertEquals(listOf(TiledLayout.Placement(a, Rect(500.0, 400.0, 500.0, 300.0))), placed)
        assertConsistent(w)
    }

    @Test fun focusRaisesAndMinimisedWindowsGoToTheDock() {
        val w = Workspace(Workspace.Mode.Windows)
        val a = w.add(Terminal(null))!!
        val b = w.add(Files(null))!!
        assertEquals(listOf(a, b), w.windows.map { it.id })
        assertNotEquals("new windows are cascaded, not stacked exactly", w.window(a)!!.frame, w.window(b)!!.frame)
        w.focus(a)
        assertEquals("focused window on top", listOf(b, a), w.windows.map { it.id })
        w.minimise(a)
        assertNull(w.focused)
        assertEquals(listOf(a), w.minimisedIds)
        assertEquals(listOf(b), w.windowLayout(screen).map { it.id })
        w.restore(a)
        assertEquals(a, w.focused)
        assertEquals(a, w.windows.last().id)
        assertTrue(w.minimisedIds.isEmpty())
    }

    @Test fun focusInTiledModeDoesNotReorderWindows() {
        val w = Workspace()
        val a = w.add(Terminal(null))!!
        val b = w.add(Files(null))!!
        w.focus(a)
        assertEquals(listOf(a, b), w.windows.map { it.id })
        w.focus(UUID.randomUUID())
        assertEquals("an unknown id changes nothing", a, w.focused)
        w.focus(null)
        assertNull(w.focused)
    }

    @Test fun switchingModesKeepsBothLayouts() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        w.setRatio(0.3, emptyList())
        w.mode = Workspace.Mode.Windows
        w.moveWindow(b, Point(0.2, 0.2))
        w.mode = Workspace.Mode.Tiled
        near(300.0, w.tiledLayout(screen, gap = 0.0).frameOf(a)?.width ?: 0.0)
        w.mode = Workspace.Mode.Windows
        assertEquals(Point(0.2, 0.2), w.window(b)?.frame?.origin)
    }

    // file format

    private fun roundTrip(w: Workspace): Workspace = Workspace.fromJson(JSONObject(w.toJson().toString()))

    @Test fun savedAndReadBackUnchanged() {
        val w = Workspace.starting(Terminal("s1"))
        val b = w.add(Files("/Users/me"))!!
        w.add(Desktop, beside = b, edge = DockEdge.Top)
        w.setRatio(0.3, emptyList())
        w.mode = Workspace.Mode.Windows
        w.moveWindow(b, Point(0.25, 0.125))
        w.minimise(b)
        assertEquals(w, roundTrip(w))
    }

    @Test fun theSavedFormIsTheOneTheIPhoneWrites() {
        val w = Workspace(Workspace.Mode.Tabs)
        val t = w.add(Terminal(null), id = UUID.fromString("11111111-2222-3333-4444-555555555555"))!!
        val d = w.add(Desktop)!!
        val o = w.toJson()
        assertEquals(1, o.getInt("version"))
        val blocks = o.getJSONArray("blocks")
        assertEquals("11111111-2222-3333-4444-555555555555".uppercase(), blocks.getJSONObject(0).getString("id"))
        assertEquals("{\"terminal\":{}}", blocks.getJSONObject(0).getJSONObject("kind").toString())
        assertEquals("{\"desktop\":{}}", blocks.getJSONObject(1).getJSONObject("kind").toString())
        assertFalse("computerID only when set", blocks.getJSONObject(0).has("computerID"))
        assertFalse("sizing only when changed", o.has("tiledSizing"))
        assertEquals("tabs", o.getString("mode"))
        assertEquals(d.toString().uppercase(), o.getString("focused"))
        assertEquals(listOf(t, d), w.tree!!.leaves)
        val frame = o.getJSONArray("windows").getJSONObject(0).getJSONArray("frame")
        assertEquals(2, frame.length())
        assertEquals(2, frame.getJSONArray(0).length())
    }

    @Test fun aFileFromANewerAppIsNotRead() {
        try {
            Workspace.fromJson(JSONObject("""{"version": 99, "blocks": [], "windows": [], "mode": "tiled"}"""))
            fail("expected a refusal")
        } catch (e: NewerVersionException) {
            assertEquals(99, e.version)
        }
    }

    @Test fun aBlockOfAnUnknownKindIsSkippedNotFatal() {
        val a = UUID.randomUUID(); val n = UUID.randomUUID()
        val json = """
        {"version": 1, "mode": "tiled",
         "blocks": [{"id": "$a", "kind": {"terminal": {"sessionID": "s1"}}}, {"id": "$n", "kind": {"note": {"text": "hi"}}}],
         "tree": {"axis": "horizontal", "ratio": 0.5, "first": {"leaf": "$a"}, "second": {"leaf": "$n"}},
         "windows": []}
        """
        val w = Workspace.fromJson(JSONObject(json))
        assertEquals(listOf(a), w.blocks.map { it.id })
        assertEquals("the unknown block's leaf is gone too", leaf(a), w.tree)
        assertConsistent(w)
    }

    @Test fun aDamagedFileOpensAsTheNearestValidWorkspace() {
        val a = UUID.randomUUID(); val b = UUID.randomUUID(); val d1 = UUID.randomUUID(); val d2 = UUID.randomUUID(); val ghost = UUID.randomUUID()
        val json = """
        {"version": 1, "mode": "sideways", "maximised": "$ghost", "focused": "$ghost",
         "blocks": [
           {"id": "$a", "kind": {"terminal": {"sessionID": "s1"}}},
           {"id": "$a", "kind": {"files": {}}},
           {"id": "$b", "kind": {"terminal": {"sessionID": "s1"}}},
           {"id": "$d1", "kind": {"desktop": {}}},
           {"id": "$d2", "kind": {"desktop": {}}}],
         "tree": {"axis": "vertical", "ratio": 7, "first": {"leaf": "$a"},
                  "second": {"axis": "horizontal", "ratio": 0.5, "first": {"leaf": "$ghost"}, "second": {"leaf": "$b"}}},
         "windows": [{"id": "$a", "frame": [[-5, 0.9], [3, 0.5]], "minimised": false},
                     {"id": "$ghost", "frame": [[0, 0], [0.5, 0.5]], "minimised": false}]}
        """
        val w = Workspace.fromJson(JSONObject(json))
        assertEquals("repeated id and second desktop dropped", listOf(a, b, d1), w.blocks.map { it.id })
        assertEquals("the terminal already shown by a is emptied", Terminal(null), w.block(b)?.kind)
        assertEquals("an unknown mode falls back", Workspace.Mode.Tiled, w.mode)
        assertNull(w.maximised)
        assertNull(w.focused)
        assertEquals(a, w.tree?.leaves?.first())
        val root = w.tree as? SplitNode.Split ?: fail("a split").let { return }
        assertEquals(1 - Workspace.MIN_RATIO, root.ratio, 0.0)
        assertEquals(Rect(0.0, 0.5, 1.0, 0.5), w.window(a)?.frame)
        assertConsistent(w)
    }

    @Test fun maxBlocksEnforcedEvenFromAFile() {
        val ids = (0 until Workspace.MAX_BLOCKS + 3).map { UUID.randomUUID() }
        val blocks = ids.joinToString(",") { """{"id": "$it", "kind": {"terminal": {}}}""" }
        val w = Workspace.fromJson(JSONObject("""{"version": 1, "blocks": [$blocks], "windows": []}"""))
        assertEquals(ids.take(Workspace.MAX_BLOCKS), w.blocks.map { it.id })
        assertConsistent(w)
    }

    @Test fun tabsModeGivesActiveTabFullScreenAndKeepsOthersHiddenAtFullSize() {
        val w = Workspace(Workspace.Mode.Tabs)
        val a = w.add(Terminal("s1"))!!
        val b = w.add(Terminal("s2"))!!
        assertEquals(listOf(TiledLayout.Placement(b, screen)), w.tabLayout(screen))
        assertEquals(listOf(TiledLayout.Placement(a, screen)), w.hiddenPlacements(screen))
        w.focus(a)
        assertEquals(listOf(TiledLayout.Placement(a, screen)), w.tabLayout(screen))
        assertEquals(listOf(TiledLayout.Placement(b, screen)), w.hiddenPlacements(screen))
    }

    @Test fun hiddenBlocksKeepTheFrameTheyWouldHave() {
        val w = Workspace.starting(Terminal(null))
        val a = w.blocks[0].id
        val b = w.add(Files(null))!!
        assertTrue("nothing hidden", w.hiddenPlacements(screen, gap = 0.0).isEmpty())
        val before = w.tiledLayout(screen, gap = 0.0).frameOf(b)!!
        w.toggleMaximised(a)
        assertEquals("behind the maximised block, same size", listOf(TiledLayout.Placement(b, before)), w.hiddenPlacements(screen, gap = 0.0))
        w.toggleMaximised(a)
        w.mode = Workspace.Mode.Windows
        val window = w.windowLayout(screen).first { it.id == b }.frame
        w.minimise(b)
        assertEquals("minimised, at its window frame", listOf(TiledLayout.Placement(b, window)), w.hiddenPlacements(screen))
        w.toggleMaximised(a)
        assertEquals(setOf(b), w.hiddenPlacements(screen).map { it.id }.toSet())
    }

    // multiple computers in one workspace

    @Test fun multipleComputersCanEachHaveADesktopAndSameTerminalId() {
        val macB = "mac-b"; val linuxC = "linux-c"
        val w = Workspace.starting(Terminal("s1"))
        assertNotNull(w.add(Desktop))
        assertFalse("primary already has a desktop", w.canAdd(Desktop))
        assertTrue("second computer may have its own desktop", w.canAdd(Desktop, macB))
        assertNotNull(w.add(Desktop, macB))
        assertFalse("second desktop on macB refused", w.canAdd(Desktop, macB))
        val macBTerm = w.add(Terminal("s1"), macB)
        assertNotNull(macBTerm)
        assertEquals("same session id allowed on a different computer", Terminal("s1"), w.block(macBTerm!!)?.kind)
        assertEquals(w.blocks[0].id, w.holder("s1", null))
        assertEquals(macBTerm, w.holder("s1", macB))
        assertNotNull(w.add(Terminal("s1"), linuxC))
        val primary = "primary-computer"
        assertEquals(listOf(primary, macB, linuxC), w.distinctComputers(primary))
        assertConsistent(w)
        assertEquals("round trip keeps the computer ids", w, roundTrip(w))
        w.removeBlocks(macB)
        assertEquals(listOf(primary, linuxC), w.distinctComputers(primary))
        assertConsistent(w)
    }

    @Test fun switchingABlockComputerResetsSessionAndRespectsDesktopLimit() {
        val macB = "mac-b"
        val w = Workspace.starting(Terminal("s1"))
        val t = w.blocks[0].id
        val f = w.add(Files("/Users/me"))!!
        val d1 = w.add(Desktop)!!
        val d2 = w.add(Desktop, macB)!!
        assertTrue(w.setComputer(t, macB))
        assertEquals(macB, w.block(t)?.computerId)
        assertEquals("terminal session cleared on computer switch", Terminal(null), w.block(t)?.kind)
        assertTrue(w.setComputer(f, macB))
        assertEquals("files path cleared on computer switch", Files(null), w.block(f)?.kind)
        assertFalse("macB already has a desktop block", w.setComputer(d1, macB))
        assertNull(w.block(d1)?.computerId)
        assertEquals(macB, w.block(d2)?.computerId)
        assertConsistent(w)
    }

    // port pages and notes

    @Test fun portAndNoteBlocksUpdatePersistAndResetPortOnComputerSwitch() {
        val macB = "mac-b"
        val w = Workspace(Workspace.Mode.Tabs)
        val p = w.add(Port(3000, "/dashboard"))!!
        val n = w.add(Note("Deploy Checklist", "1. Run tests\n2. Ship"))!!
        assertTrue(w.block(n)?.kind?.isNote == true)
        w.setPort(p, 5173, "/app")
        assertEquals(Port(5173, "/app"), w.block(p)?.kind)
        w.setNote(n, title = "Release Notes", text = "All green")
        assertEquals(Note("Release Notes", "All green"), w.block(n)?.kind)
        assertEquals(w, roundTrip(w))
        assertTrue(w.setComputer(p, macB))
        assertEquals("port cleared when moving to another computer", Port(null, null), w.block(p)?.kind)
        assertConsistent(w)
    }

    @Test fun stackedScrollLayoutShowsThreePerScreenAndExpandsVerticallyForMore() {
        val w = Workspace(Workspace.Mode.Tiled)
        for (i in 1..5) w.add(Terminal("s$i"))
        w.arrange(Workspace.Arrangement.Rows)
        assertTrue(w.isVerticalStack)
        val viewport = Rect(3.0, 3.0, 387.0, 612.0)
        val (contentHeight, frames) = w.stackedScrollLayout(viewport, gap = 6.0, maxVisiblePerScreen = 3)
        assertEquals(5, frames.size)
        // Exactly 3 complete windows fill one screen: (612 - 12) / 3 = 200 each
        near(200.0, frames[0].frame.height, 0.5)
        near(viewport.maxY, frames[2].frame.maxY, 0.5)
        // The remaining 2 windows sit below the viewport.
        assertTrue(frames[3].frame.minY > viewport.maxY)
        assertTrue(contentHeight > viewport.height)
        // Grid is not a pure vertical stack.
        w.arrange(Workspace.Arrangement.Grid)
        assertFalse(w.isVerticalStack)
    }

    @Test fun structuredStackedLayoutKeepsDividersAndSupportsSyncedAndSingleResize() {
        val w = Workspace(Workspace.Mode.Tiled)
        for (i in 1..5) w.add(Terminal("s$i"))
        w.arrange(Workspace.Arrangement.Rows)
        assertEquals(Workspace.Arrangement.Rows, w.activeTiledArrangement)
        val canvas = Rect(0.0, 0.0, 390.0, 636.0)
        val initial = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        assertEquals(5, initial.scrollFrames.size)
        assertEquals("all 4 horizontal dividers preserved in scrollable stack", 4, initial.scrollDividers.size)
        assertTrue(initial.isScrollable)
        // Inner height = 636 - 16 = 620; 3 visible slots with 2 * 10 gap -> 200 per slot
        near(200.0, initial.scrollFrames[0].frame.height, 0.5)
        near(canvas.height - 8, initial.scrollFrames[2].frame.maxY, 0.5)

        // Synced drag: divider 0 down 40 grows ALL 5 rows uniformly from 200 to 240.
        val startSizing = w.tiledSizing
        val div0 = initial.scrollDividers[0]
        w.applyDividerDrag(div0, 0.0, 40.0, startSizing, synced = true)
        val afterSync = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        for (i in 0 until 5) near(240.0, afterSync.scrollFrames[i].frame.height, 0.5, "row $i resized synchronously")
        near(40.0, afterSync.scrollDividers[0].frame.midY - initial.scrollDividers[0].frame.midY, 0.5, "divider tracks finger 1:1")

        // Reset, then a single drag: divider 1 down 30 moves ONLY row 1 (+30) and row 2 (-30).
        w.resetTiledSizing()
        val reset = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        w.applyDividerDrag(reset.scrollDividers[1], 0.0, 30.0, w.tiledSizing, synced = false)
        val afterSingle = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        near(200.0, afterSingle.scrollFrames[0].frame.height, 0.5, "row 0 untouched")
        near(230.0, afterSingle.scrollFrames[1].frame.height, 0.5, "row 1 grew by 30")
        near(170.0, afterSingle.scrollFrames[2].frame.height, 0.5, "row 2 shrank by 30")
        near(200.0, afterSingle.scrollFrames[3].frame.height, 0.5, "row 3 untouched")

        // Back to synced and +20 on divider 1: all rows equalise with no jump and 1:1 tracking.
        val unevenSizing = w.tiledSizing
        val unevenDiv1 = afterSingle.scrollDividers[1]
        w.applyDividerDrag(unevenDiv1, 0.0, 20.0, unevenSizing, synced = true)
        val reSynced = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        near(20.0, reSynced.scrollDividers[1].frame.midY - unevenDiv1.frame.midY, 0.5, "zero-jump 1:1 finger tracking")
        val uniform = reSynced.scrollFrames[0].frame.height
        for (i in 1 until 5) near(uniform, reSynced.scrollFrames[i].frame.height, 0.5, "all rows equalised to the same height")
    }

    @Test fun windowsSpreadDisperseWithoutClumpingAndDetectLegacyClusters() {
        // 1. Adding 4 blocks one by one yields dispersed windows.
        val w = Workspace(Workspace.Mode.Windows)
        for (i in 1..4) w.add(Terminal("s$i"))
        assertFalse("newly added windows spread across the canvas", w.windowsAreClustered)
        assertConsistent(w)

        // 2. spreadWindows gives zero overlap for 2..8 windows.
        for (count in listOf(2, 3, 4, 5, 6, 7, 8)) {
            val s = Workspace(Workspace.Mode.Windows)
            for (i in 0 until count) s.add(Terminal("t$i"))
            s.spreadWindows()
            assertFalse("spreadWindows($count) must not be clustered", s.windowsAreClustered)
            val frames = s.windows.map { it.frame }
            for (i in frames.indices) for (j in i + 1 until frames.size) {
                val inter = frames[i].intersection(frames[j])
                val area = if (inter == null) 0.0 else inter.width * inter.height
                near(0.0, area, 1e-6, "count=$count windows $i & $j must not overlap")
            }
            assertTrue("count=$count spreads vertically", frames.maxOf { it.midY } - frames.minOf { it.midY } > 0.35)
            assertTrue("count=$count spreads horizontally", frames.maxOf { it.midX } - frames.minOf { it.midX } > 0.15)
            assertConsistent(s)
        }

        // 3. Legacy clustered frames are spread on enterWindowsMode.
        val legacy = Workspace(Workspace.Mode.Tabs)
        val ids = (0 until 4).map { legacy.add(Terminal("l$it"))!! }
        ids.forEachIndexed { idx, id ->
            legacy.moveWindow(id, Point(0.05 + 0.05 * idx, 0.05 + 0.05 * idx))
            legacy.resizeWindow(id, Size(0.70, 0.60))
        }
        legacy.toggleMaximised(ids[0])
        assertTrue("legacy cascaded windows detected as clustered", legacy.windowsAreClustered)
        legacy.enterWindowsMode()
        assertEquals(Workspace.Mode.Windows, legacy.mode)
        assertNull(legacy.maximised)
        assertFalse("enterWindowsMode auto-dispersed legacy clustered windows", legacy.windowsAreClustered)
        assertConsistent(legacy)

        // 4. Custom, non-clustered positions are kept when re-entering windows mode.
        val custom = Workspace(Workspace.Mode.Windows)
        val a = custom.add(Terminal("c1"))!!
        val b = custom.add(Files(null))!!
        custom.resizeWindow(a, Size(0.40, 0.40)); custom.moveWindow(a, Point(0.02, 0.02))
        custom.resizeWindow(b, Size(0.40, 0.40)); custom.moveWindow(b, Point(0.55, 0.55))
        custom.mode = Workspace.Mode.Tabs
        custom.enterWindowsMode()
        assertEquals("custom layout preserved", Point(0.02, 0.02), custom.window(a)?.frame?.origin)
        assertEquals("custom layout preserved", Point(0.55, 0.55), custom.window(b)?.frame?.origin)
    }

    @Test fun structuredGridLayoutSpreadsEvenlyCapsAtFourRowsPerScreenAndSyncsColumns() {
        val w = Workspace(Workspace.Mode.Tiled)
        for (i in 1..4) w.add(Terminal("s$i"))
        w.arrange(Workspace.Arrangement.Grid)
        // Adding blocks while in grid reflows them across 2 columns instead of clumping.
        for (i in 5..10) w.add(Terminal("s$i"))
        assertEquals(Workspace.Arrangement.Grid, w.activeTiledArrangement)

        val canvas = Rect(0.0, 0.0, 390.0, 646.0)
        val layout = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        assertEquals("10 blocks -> 5 rows of 2", 5, layout.rowCount)
        assertTrue("5 rows exceed the 4-row-per-screen cap and scroll vertically", layout.isScrollable)
        // Inner height = 646 - 16 = 630; 4 visible rows with 3 * 10 gap -> 150 per row
        near(150.0, layout.scrollFrames[0].frame.height, 0.5)
        near(layout.scrollFrames[0].frame.width, layout.scrollFrames[1].frame.width, 0.5, "even 2-column width")
        near(10.0, layout.scrollFrames[1].frame.minX - layout.scrollFrames[0].frame.maxX, 0.5, "consistent column gap")
        near(canvas.height - 8, layout.scrollFrames[7].frame.maxY, 0.5)
        assertTrue(layout.scrollFrames[8].frame.minY > canvas.height - 8)

        // Row 0's column divider in synced mode aligns all 5 rows' vertical borders.
        val colDiv0 = layout.scrollDividers.first { it.id == "col-0" }
        w.applyDividerDrag(colDiv0, 36.4, 0.0, w.tiledSizing, synced = true)
        val syncedGrid = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        val expectedLeftW = syncedGrid.scrollFrames[0].frame.width
        for (r in 0 until 5) near(expectedLeftW, syncedGrid.scrollFrames[r * 2].frame.width, 0.5, "row $r column synced")
        assertTrue(expectedLeftW > layout.scrollFrames[0].frame.width)

        // Single mode changes only row 2's column split.
        w.resetTiledSizing()
        val freshGrid = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        val colDiv2 = freshGrid.scrollDividers.first { it.id == "col-2" }
        w.applyDividerDrag(colDiv2, -40.0, 0.0, w.tiledSizing, synced = false)
        val singleCol = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        near(freshGrid.scrollFrames[0].frame.width, singleCol.scrollFrames[0].frame.width, 0.5, "row 0 unchanged")
        assertTrue("row 2 left column narrowed", singleCol.scrollFrames[4].frame.width < freshGrid.scrollFrames[4].frame.width)

        // The arrangement and the sizing survive the saved form.
        assertEquals(w, roundTrip(w))
        assertConsistent(w)
    }

    @Test fun mainAndStackPinsLeftMainAndCapsRightStackAtFourPerScreen() {
        val w = Workspace(Workspace.Mode.Tiled)
        for (i in 1..7) w.add(Terminal("s$i"))
        w.arrange(Workspace.Arrangement.MainAndStack)
        assertEquals(Workspace.Arrangement.MainAndStack, w.activeTiledArrangement)
        val canvas = Rect(0.0, 0.0, 390.0, 646.0)
        val layout = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        assertEquals("Main block pinned on left", 1, layout.pinnedFrames.size)
        near(canvas.height - 16, layout.pinnedFrames[0].frame.height, 0.5, "Main fills full height")
        assertEquals("centre vertical split divider present", 1, layout.pinnedDividers.size)
        assertEquals("remaining 6 blocks stacked on right", 6, layout.scrollFrames.size)
        assertEquals("5 horizontal dividers between right-stack blocks", 5, layout.scrollDividers.size)
        assertTrue("6 right-stack blocks exceed 4-per-screen cap and scroll vertically", layout.isScrollable)
        // 4 visible right-stack slots: (630 - 30) / 4 = 150 each
        near(150.0, layout.scrollFrames[0].frame.height, 0.5)
        near(canvas.height - 8, layout.scrollFrames[3].frame.maxY, 0.5)
        assertTrue(layout.scrollFrames[4].frame.minY > canvas.height - 8)
        // Dragging the centre divider widens the main pane.
        w.applyDividerDrag(layout.pinnedDividers[0], 40.0, 0.0, w.tiledSizing, synced = true)
        val widened = w.structuredTiledLayout(canvas, gap = 10.0, margin = 8.0)!!
        assertTrue(widened.pinnedFrames[0].frame.width > layout.pinnedFrames[0].frame.width)
        assertTrue(widened.scrollViewport.width < layout.scrollViewport.width)
    }
}
