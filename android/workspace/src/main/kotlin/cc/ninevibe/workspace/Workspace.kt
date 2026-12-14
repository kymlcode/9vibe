package cc.ninevibe.workspace

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * What a block shows. Each block is one live view of the computer. A port of `VibeWorkspace/Workspace.swift`; the saved
 * form is the one the iPhone app writes, so a layout synced from there reads here and the other way round.
 */
sealed class BlockKind {
    /** A terminal on the computer. `sessionId` is the host's terminal id, null until one is picked; two blocks never show the same terminal. */
    data class Terminal(val sessionId: String?) : BlockKind()
    /** The file browser, at a folder (null: the computer's starting folder). */
    data class Files(val path: String?) : BlockKind()
    /** The computer's screen. At most one per workspace per computer: the host streams one picture per client. */
    data object Desktop : BlockKind()
    /** A forwarded HTTP preview page for a loopback port on the computer (`number` null until a port is chosen). */
    data class Port(val number: Int?, val path: String?) : BlockKind()
    /** A local note stored right inside the workspace layout file (works even offline). */
    data class Note(val title: String, val text: String) : BlockKind()

    val isDesktop get() = this is Desktop
    val isNote get() = this is Note
    val terminalSessionId: String? get() = (this as? Terminal)?.sessionId

    fun toJson(): JSONObject = when (this) {
        is Terminal -> JSONObject().put("terminal", JSONObject().also { o -> sessionId?.let { o.put("sessionID", it) } })
        is Files -> JSONObject().put("files", JSONObject().also { o -> path?.let { o.put("path", it) } })
        Desktop -> JSONObject().put("desktop", JSONObject())
        is Port -> JSONObject().put("port", JSONObject().also { o -> number?.let { o.put("number", it) }; path?.let { o.put("path", it) } })
        is Note -> JSONObject().put("note", JSONObject().put("title", title).put("text", text))
    }

    companion object {
        /** Null for a kind this app does not know (written by a newer version). */
        fun fromJson(o: JSONObject): BlockKind? {
            o.optJSONObject("terminal")?.let { return Terminal(it.optStringOrNull("sessionID")) }
            o.optJSONObject("files")?.let { return Files(it.optStringOrNull("path")) }
            o.optJSONObject("desktop")?.let { return Desktop }
            o.optJSONObject("port")?.let { return Port(if (it.has("number") && !it.isNull("number")) it.getInt("number") else null, it.optStringOrNull("path")) }
            o.optJSONObject("note")?.let { return if (it.has("title") && it.has("text")) Note(it.getString("title"), it.getString("text")) else null }
            return null
        }
    }
}

internal fun JSONObject.optStringOrNull(key: String): String? = if (has(key) && !isNull(key)) get(key) as? String else null

data class Block(val id: UUID, val kind: BlockKind, val computerId: String? = null) {
    fun toJson(): JSONObject = JSONObject().put("id", id.wire()).put("kind", kind.toJson()).also { o -> computerId?.let { o.put("computerID", it) } }

    companion object {
        fun fromJson(o: JSONObject): Block? {
            val id = uuidOf(o.optStringOrNull("id")) ?: return null
            val kind = BlockKind.fromJson(o.optJSONObject("kind") ?: return null) ?: return null
            return Block(id, kind, o.optStringOrNull("computerID"))
        }
    }
}

/** A file written by a newer app (a higher `version`) is not read. */
class NewerVersionException(val version: Int) : Exception("workspace file version $version")

/**
 * One computer's workspace: its blocks, laid out two ways at once. The tiled tree and the floating windows always hold
 * the same blocks, so switching modes keeps everything where it was in that mode.
 *
 * Window frames are in unit coordinates (0..1 of the workspace's width and height), so a rotation or a different screen
 * keeps them on screen. Every change goes through a method here, and every method leaves the value valid: each block is
 * exactly once in the tree and once among the windows, at most one desktop, no terminal in two blocks.
 */
class Workspace(mode: Mode = Mode.Tiled) {
    enum class Mode(val wire: String) {
        Tabs("tabs"), Tiled("tiled"), Windows("windows");

        companion object { fun of(wire: String?) = entries.firstOrNull { it.wire == wire } }
    }

    data class Window(val id: UUID, val frame: Rect, val minimised: Boolean) {
        fun toJson(): JSONObject = JSONObject().put("id", id.wire())
            .put("frame", JSONArray().put(JSONArray().put(frame.x).put(frame.y)).put(JSONArray().put(frame.width).put(frame.height)))
            .put("minimised", minimised)

        companion object {
            fun fromJson(o: JSONObject): Window {
                val id = uuidOf(o.getString("id")) ?: throw IllegalArgumentException("window id")
                val f = o.getJSONArray("frame")
                val origin = f.getJSONArray(0); val size = f.getJSONArray(1)
                return Window(id, Rect(origin.getDouble(0), origin.getDouble(1), size.getDouble(0), size.getDouble(1)), o.getBoolean("minimised"))
            }
        }
    }

    /** Ready-made tiled shapes, applied to the blocks in their current order. */
    enum class Arrangement(val wire: String) {
        /** All side by side. */
        Columns("columns"),
        /** All stacked. */
        Rows("rows"),
        /** The first block on the left, the others stacked on the right. */
        MainAndStack("mainAndStack"),
        /** Rows of two. */
        Grid("grid");

        companion object { fun of(wire: String?) = entries.firstOrNull { it.wire == wire } }
    }

    var blocks: List<Block> = emptyList(); private set
    var tree: SplitNode? = null; private set
    /** Back to front: the last one is on top. */
    var windows: List<Window> = emptyList(); private set
    var mode: Mode = mode
    /** Active structured tiled arrangement (rows, mainAndStack, grid), if chosen via [arrange]. */
    var tiledArrangement: Arrangement? = null; private set
    /** User-adjusted border proportions for structured tiled layouts (persisted and synced). */
    var tiledSizing: TiledSizing = TiledSizing()
    /** A block shown alone, over the whole workspace, in either mode. */
    var maximised: UUID? = null; private set
    /** The block that takes touches: a desktop block controls the computer only while focused. */
    var focused: UUID? = null; private set

    fun copy(): Workspace = Workspace(mode).also {
        it.blocks = blocks; it.tree = tree; it.windows = windows; it.tiledArrangement = tiledArrangement
        it.tiledSizing = tiledSizing; it.maximised = maximised; it.focused = focused
    }

    override fun equals(other: Any?) = other is Workspace && blocks == other.blocks && tree == other.tree && windows == other.windows &&
        mode == other.mode && tiledArrangement == other.tiledArrangement && tiledSizing == other.tiledSizing &&
        maximised == other.maximised && focused == other.focused

    override fun hashCode() = blocks.hashCode() * 31 + (tree?.hashCode() ?: 0)

    fun block(id: UUID): Block? = blocks.firstOrNull { it.id == id }
    fun window(id: UUID): Window? = windows.firstOrNull { it.id == id }
    val hasDesktop: Boolean get() = hasDesktop(null)

    /** Whether the given computer (null = primary computer) already has a remote desktop block in this workspace. */
    fun hasDesktop(computerId: String?): Boolean = blocks.any { it.kind.isDesktop && it.computerId == computerId }

    fun canAdd(kind: BlockKind, computerId: String? = null): Boolean =
        blocks.size < MAX_BLOCKS && !(kind.isDesktop && hasDesktop(computerId))

    /** Distinct computers represented across all blocks (null resolves to `defaultComputerId`), in order of first appearance. */
    fun distinctComputers(defaultComputerId: String): List<String> = blocks.map { it.computerId ?: defaultComputerId }.distinct()

    // blocks

    /**
     * Adds a block next to `beside` (default: the focused block, else the last one) and focuses it. Returns its id, or
     * null when refused (too many blocks, or a second desktop on that computer). A terminal already shown in another
     * block on the same computer is added empty.
     */
    fun add(kind: BlockKind, computerId: String? = null, id: UUID = UUID.randomUUID(), beside: UUID? = null, edge: DockEdge = DockEdge.Trailing): UUID? {
        if (!canAdd(kind, computerId) || block(id) != null) return null
        var kind = kind
        kind.terminalSessionId?.let { if (holder(it, computerId) != null) kind = BlockKind.Terminal(null) }
        blocks = blocks + Block(id, kind, computerId)
        val t = tree
        if (t != null) {
            val arr = tiledArrangement
            if (beside == null && mode == Mode.Tiled && arr != null && arr != Arrangement.Columns) {
                tree = shape(t.leaves + id, arr)
            } else {
                val anchor = beside?.takeIf { it in t.leaves } ?: focused?.takeIf { it in t.leaves } ?: t.leaves.last()
                tree = t.inserting(id, anchor, edge)
            }
        } else {
            tree = SplitNode.Leaf(id)
        }
        windows = windows + Window(id, nextWindowFrame(), false)
        maximised = null   // the new block must be visible
        focused = id
        return id
    }

    fun remove(id: UUID) {
        if (block(id) == null) return
        blocks = blocks.filter { it.id != id }
        tree = tree?.removing(id)
        val arr = tiledArrangement
        val leaves = tree?.leaves
        if (arr != null && arr != Arrangement.Columns && !leaves.isNullOrEmpty()) tree = shape(leaves, arr)
        windows = windows.filter { it.id != id }
        if (maximised == id) maximised = null
        if (focused == id) focused = null
    }

    /** Moves `sourceId` to the position of `targetId` in the block list (the tab bar's drag to reorder). */
    fun moveBlock(sourceId: UUID, before: UUID): Boolean {
        if (sourceId == before) return false
        val from = blocks.indexOfFirst { it.id == sourceId }
        val to = blocks.indexOfFirst { it.id == before }
        if (from < 0 || to < 0) return false
        val list = blocks.toMutableList()
        val item = list.removeAt(from)
        list.add(to, item)
        blocks = list
        return true
    }

    /**
     * Reorders primary-computer terminal blocks so their relative order matches `orderedTerminalIds` (the host's
     * `sessionOrder`), leaving other blocks and secondary-computer blocks in their slots.
     */
    fun alignPrimaryTerminalOrder(orderedTerminalIds: List<String>): Boolean {
        if (orderedTerminalIds.isEmpty()) return false
        val rank = orderedTerminalIds.withIndex().associate { it.value to it.index }
        val slots = blocks.indices.filter { blocks[it].computerId == null && blocks[it].kind.terminalSessionId != null }
        if (slots.size <= 1) return false
        val current = slots.map { blocks[it] }
        val sorted = current.withIndex().sortedWith(compareBy<IndexedValue<Block>>({ rank[it.value.kind.terminalSessionId] ?: Int.MAX_VALUE }, { it.index })).map { it.value }
        if (sorted.map { it.id } == current.map { it.id }) return false
        val list = blocks.toMutableList()
        slots.zip(sorted).forEach { (slot, block) -> list[slot] = block }
        blocks = list
        return true
    }

    /** Removes every block tied to a specific secondary computer (when that computer is deleted). */
    fun removeBlocks(on: String) {
        blocks.filter { it.computerId == on }.map { it.id }.forEach { remove(it) }
    }

    /**
     * Switches which computer a block belongs to. Refused (false) if this is a desktop block and the target computer
     * already has a desktop block. Switching computers clears any computer-specific terminal id or folder path.
     */
    fun setComputer(id: UUID, computerId: String?): Boolean {
        val index = blocks.indexOfFirst { it.id == id }
        if (index < 0) return false
        val b = blocks[index]
        if (b.computerId == computerId) return true
        if (b.kind.isDesktop && hasDesktop(computerId)) return false
        val kind = when (b.kind) {
            is BlockKind.Terminal -> BlockKind.Terminal(null)
            is BlockKind.Files -> BlockKind.Files(null)
            is BlockKind.Port -> BlockKind.Port(null, null)
            BlockKind.Desktop, is BlockKind.Note -> b.kind
        }
        replaceBlock(index, Block(id, kind, computerId))
        return true
    }

    /** Shows another terminal in a terminal block. Refused (false) when another block on the same computer already shows it. */
    fun setTerminal(id: UUID, sessionId: String?): Boolean {
        val index = blocks.indexOfFirst { it.id == id }
        if (index < 0 || blocks[index].kind !is BlockKind.Terminal) return false
        if (sessionId != null) {
            val other = holder(sessionId, blocks[index].computerId)
            if (other != null && other != id) return false
        }
        replaceBlock(index, blocks[index].copy(kind = BlockKind.Terminal(sessionId)))
        return true
    }

    fun setFilesPath(id: UUID, path: String?) {
        val index = blocks.indexOfFirst { it.id == id }
        if (index < 0 || blocks[index].kind !is BlockKind.Files) return
        replaceBlock(index, blocks[index].copy(kind = BlockKind.Files(path)))
    }

    fun setPort(id: UUID, number: Int?, path: String?) {
        val index = blocks.indexOfFirst { it.id == id }
        if (index < 0 || blocks[index].kind !is BlockKind.Port) return
        replaceBlock(index, blocks[index].copy(kind = BlockKind.Port(number, path)))
    }

    fun setNote(id: UUID, title: String? = null, text: String? = null) {
        val index = blocks.indexOfFirst { it.id == id }
        val cur = blocks.getOrNull(index)?.kind as? BlockKind.Note ?: return
        replaceBlock(index, blocks[index].copy(kind = BlockKind.Note(title ?: cur.title, text ?: cur.text)))
    }

    private fun replaceBlock(index: Int, b: Block) { blocks = blocks.toMutableList().also { it[index] = b } }

    /** The block showing this terminal on the given computer (null = primary computer), if any. */
    fun holder(sessionId: String, computerId: String? = null): UUID? =
        blocks.firstOrNull { it.kind.terminalSessionId == sessionId && it.computerId == computerId }?.id

    // focus and maximise

    /** Focuses a block; in window mode it also comes to the front. */
    fun focus(id: UUID?) {
        if (id == null) { focused = null; return }
        if (block(id) == null) return
        focused = id
        if (mode == Mode.Windows) raise(id)
    }

    fun toggleMaximised(id: UUID) {
        if (block(id) == null) return
        if (maximised == id) { maximised = null; return }
        maximised = id
        val i = windows.indexOfFirst { it.id == id }
        if (i >= 0) replaceWindow(i, windows[i].copy(minimised = false))
        focused = id
    }

    // tiled

    fun setRatio(ratio: Double, path: List<Branch>) { tree = tree?.settingRatio(clampRatio(ratio), path) }

    /** Moves a block to an edge of another one (dragged onto it). Nothing happens when dropped onto itself. */
    fun dock(id: UUID, onto: UUID, edge: DockEdge) {
        val t = tree ?: return
        if (id == onto || id !in t.leaves || onto !in t.leaves) return
        val rest = t.removing(id) ?: return
        tree = rest.inserting(id, onto, edge)
        tiledArrangement = null
        maximised = null
    }

    fun arrange(arrangement: Arrangement) {
        val order = tree?.leaves
        if (order.isNullOrEmpty()) return
        tree = shape(order, arrangement)
        mode = Mode.Tiled
        tiledArrangement = arrangement
        tiledSizing = TiledSizing()
        maximised = null
    }

    /**
     * Where the blocks go in tiled mode. `stacked` (a phone held upright) puts them one above the other in tree order,
     * in equal shares, without dividers: side by side would be too narrow for a terminal.
     */
    fun tiledLayout(rect: Rect, gap: Double = 6.0, stacked: Boolean = false): TiledLayout {
        val layout = TiledLayout()
        maximised?.let { layout.frames.add(TiledLayout.Placement(it, rect)); return layout }
        val t = tree ?: return layout
        if (stacked) {
            val ids = t.leaves
            val h = maxOf(0.0, rect.height - gap * (ids.size - 1)) / ids.size
            ids.forEachIndexed { i, id -> layout.frames.add(TiledLayout.Placement(id, Rect(rect.minX, rect.minY + i * (h + gap), rect.width, h))) }
            return layout
        }
        t.layout(rect, gap, emptyList(), layout)
        return layout
    }

    /** True when the workspace is in tiled mode arranged as a pure top-to-bottom stack (for example after `arrange(Rows)`). */
    val isVerticalStack: Boolean get() = mode == Mode.Tiled && maximised == null && blocks.size > 1 && tree?.isAllVertical == true

    /** Scrollable vertical stack: each pane sized so at most `maxVisiblePerScreen` complete panes fit in one viewport height. */
    fun stackedScrollLayout(viewport: Rect, gap: Double = 6.0, maxVisiblePerScreen: Int = 3): Pair<Double, List<TiledLayout.Placement>> {
        val ids = tree?.leaves ?: blocks.map { it.id }
        if (ids.isEmpty()) return viewport.height to emptyList()
        val visibleSlots = minOf(maxOf(maxVisiblePerScreen, 1), ids.size)
        val slotHeight = maxOf(0.0, (viewport.height - gap * (visibleSlots - 1)) / visibleSlots)
        val frames = ids.mapIndexed { index, id ->
            TiledLayout.Placement(id, Rect(viewport.minX, viewport.minY + index * (slotHeight + gap), viewport.width, slotHeight))
        }
        val contentHeight = viewport.minY * 2 + ids.size * slotHeight + maxOf(0, ids.size - 1) * gap
        return contentHeight to frames
    }

    /** The single block shown full-screen in tabs mode. */
    val activeTabId: UUID?
        get() {
            maximised?.let { if (block(it) != null) return it }
            focused?.let { if (block(it) != null) return it }
            return blocks.firstOrNull()?.id
        }

    /** In tabs mode only the active tab occupies the workspace; the tab strip switches between blocks. */
    fun tabLayout(rect: Rect): List<TiledLayout.Placement> = activeTabId?.let { listOf(TiledLayout.Placement(it, rect)) } ?: emptyList()

    /**
     * Blocks that are not on screen right now (inactive tabs, behind a maximised block, or minimised), at the frame they
     * would have if shown. The app keeps their views alive there, invisible, so a terminal is neither torn down nor resized.
     */
    fun hiddenPlacements(rect: Rect, gap: Double = 6.0, stacked: Boolean = false): List<TiledLayout.Placement> {
        val unhidden = copy()
        unhidden.maximised = null
        unhidden.windows = unhidden.windows.map { it.copy(minimised = false) }
        val shown: List<TiledLayout.Placement>
        val all: List<TiledLayout.Placement>
        when (mode) {
            Mode.Tabs -> { shown = tabLayout(rect); all = blocks.map { TiledLayout.Placement(it.id, rect) } }
            Mode.Tiled -> { shown = tiledLayout(rect, gap, stacked).frames; all = unhidden.tiledLayout(rect, gap, stacked).frames }
            Mode.Windows -> { shown = windowLayout(rect); all = unhidden.windowLayout(rect) }
        }
        val visible = shown.map { it.id }.toSet()
        return all.filter { it.id !in visible }
    }

    // windows

    /** The windows on screen, back to front, in the workspace's coordinates. Minimised ones are left out ([minimisedIds]). */
    fun windowLayout(rect: Rect): List<TiledLayout.Placement> {
        maximised?.let { return listOf(TiledLayout.Placement(it, rect)) }
        return windows.filter { !it.minimised }.map { w ->
            TiledLayout.Placement(w.id, Rect(rect.minX + w.frame.minX * rect.width, rect.minY + w.frame.minY * rect.height,
                w.frame.width * rect.width, w.frame.height * rect.height))
        }
    }

    val minimisedIds: List<UUID> get() = windows.filter { it.minimised }.map { it.id }

    /** Moves a window so its top-left corner is at `origin` (unit coordinates); it stays wholly inside the workspace. */
    fun moveWindow(id: UUID, origin: Point) {
        val i = windows.indexOfFirst { it.id == id }
        if (i < 0) return
        val f = windows[i].frame
        replaceWindow(i, windows[i].copy(frame = clampFrame(Rect(origin.x, origin.y, f.width, f.height), MIN_WINDOW_SIZE)))
    }

    /** Resizes a window from its bottom-right corner. Never smaller than `minimum` (or the minimum window size), never past the edge. */
    fun resizeWindow(id: UUID, size: Size, minimum: Size = Size.ZERO) {
        val i = windows.indexOfFirst { it.id == id }
        if (i < 0) return
        val floor = Size(maxOf(minimum.width, MIN_WINDOW_SIZE.width), maxOf(minimum.height, MIN_WINDOW_SIZE.height))
        val f = windows[i].frame
        val w = finite(size.width, f.width); val h = finite(size.height, f.height)
        val resized = Rect(f.x, f.y, minOf(maxOf(w, floor.width), 1 - f.minX), minOf(maxOf(h, floor.height), 1 - f.minY))
        replaceWindow(i, windows[i].copy(frame = clampFrame(resized, floor)))
    }

    fun raise(id: UUID) {
        val i = windows.indexOfFirst { it.id == id }
        if (i < 0) return
        windows = windows.toMutableList().also { val w = it.removeAt(i); it.add(w) }
    }

    fun minimise(id: UUID) {
        val i = windows.indexOfFirst { it.id == id }
        if (i < 0) return
        replaceWindow(i, windows[i].copy(minimised = true))
        if (focused == id) focused = null
        if (maximised == id) maximised = null
    }

    fun restore(id: UUID) {
        val i = windows.indexOfFirst { it.id == id }
        if (i < 0) return
        replaceWindow(i, windows[i].copy(minimised = false))
        raise(id)
        focused = id
    }

    private fun replaceWindow(i: Int, w: Window) { windows = windows.toMutableList().also { it[i] = w } }

    /** True when at least two visible floating windows are piled tightly on top of each other. */
    val windowsAreClustered: Boolean
        get() {
            val visible = windows.filter { !it.minimised }
            if (visible.size < 2) return false
            val cx = visible.map { it.frame.midX }
            val cy = visible.map { it.frame.midY }
            if (cx.max() - cx.min() < 0.22 && cy.max() - cy.min() < 0.22) return true
            // Any pair that hides more than 20% of the smaller window's area.
            for (i in visible.indices) {
                val a = visible[i].frame
                val areaA = maxOf(a.width * a.height, 1e-6)
                for (j in i + 1 until visible.size) {
                    val b = visible[j].frame
                    val overlap = a.intersection(b) ?: continue
                    if (overlap.width <= 0 || overlap.height <= 0) continue
                    val areaB = maxOf(b.width * b.height, 1e-6)
                    if (overlap.width * overlap.height / minOf(areaA, areaB) > 0.20) return true
                }
            }
            return false
        }

    /** Switches into floating windows mode, exits maximise, and spreads the windows if they are clustered. */
    fun enterWindowsMode() {
        mode = Mode.Windows
        maximised = null
        if (windowsAreClustered) spreadWindows()
    }

    /** Disperses all visible (non-minimised) windows across the canvas so every one is clearly visible. */
    fun spreadWindows() {
        val visible = windows.indices.filter { !windows[it].minimised }
        if (visible.isEmpty()) return
        val frames = dispersedWindowFrames(visible.size)
        val list = windows.toMutableList()
        visible.forEachIndexed { slot, index -> list[index] = list[index].copy(frame = clampFrame(frames[slot], MIN_WINDOW_SIZE)) }
        windows = list
    }

    /** A dispersed, least-overlapping floating frame for a newly added block. */
    private fun nextWindowFrame(): Rect {
        val existing = windows.filter { !it.minimised }.map { it.frame }
        val candidates = listOf(
            Rect(0.025, 0.03, 0.46, 0.30), Rect(0.515, 0.05, 0.46, 0.30),
            Rect(0.025, 0.355, 0.46, 0.30), Rect(0.515, 0.375, 0.46, 0.30),
            Rect(0.025, 0.68, 0.46, 0.30), Rect(0.515, 0.68, 0.46, 0.30),
            Rect(0.27, 0.20, 0.46, 0.30), Rect(0.27, 0.52, 0.46, 0.30),
        )
        var best = candidates[0]
        var bestOverlap = Double.POSITIVE_INFINITY
        for (cand in candidates) {
            var total = 0.0
            for (frame in existing) {
                val inter = cand.intersection(frame)
                if (inter != null && inter.width > 0 && inter.height > 0) total += inter.width * inter.height
            }
            if (total < bestOverlap - 1e-6) {
                bestOverlap = total
                best = cand
                if (total <= 1e-6) break
            }
        }
        return clampFrame(best, MIN_WINDOW_SIZE)
    }

    // rules

    /**
     * Brings a value read from disk back within the rules: a damaged or hand-edited file opens as the nearest valid
     * workspace instead of failing. Repeated ids, a second desktop on the same computer, a terminal in two blocks on the
     * same computer, and blocks past the limit are dropped or emptied; the tree and windows hold the rest.
     */
    internal fun repair() {
        val seen = mutableSetOf<UUID>(); val sessions = mutableSetOf<Pair<String?, String>>()
        val desktops = mutableSetOf<String?>(); val kept = mutableListOf<Block>()
        for (original in blocks) {
            if (kept.size >= MAX_BLOCKS || !seen.add(original.id)) continue
            var b = original
            if (b.kind.isDesktop && !desktops.add(b.computerId)) continue
            b.kind.terminalSessionId?.let { if (!sessions.add(b.computerId to it)) b = b.copy(kind = BlockKind.Terminal(null)) }
            kept.add(b)
        }
        blocks = kept
        val ids = kept.map { it.id }.toSet()
        tree = tree?.pruned(ids)
        for (b in kept) {
            val t = tree
            if (t == null) tree = SplitNode.Leaf(b.id)
            else if (b.id !in t.leaves) tree = t.inserting(b.id, t.leaves.last(), DockEdge.Trailing)
        }
        val seenWindows = mutableSetOf<UUID>()
        windows = windows.filter { it.id in ids && seenWindows.add(it.id) }.map { it.copy(frame = clampFrame(it.frame, MIN_WINDOW_SIZE)) }
        for (b in kept) if (b.id !in seenWindows) windows = windows + Window(b.id, nextWindowFrame(), false)
        maximised?.let { m -> if (m !in ids || window(m)?.minimised == true) maximised = null }
        focused?.let { if (it !in ids) focused = null }
    }

    /** Used by `WorkspaceSync.merge` to assemble a merged layout and restore all invariants via [repair]. */
    internal fun replaceContents(
        blocks: List<Block>, tree: SplitNode?, windows: List<Window>, maximised: UUID?, focused: UUID?,
        tiledArrangement: Arrangement? = null, tiledSizing: TiledSizing = TiledSizing(),
    ) {
        this.blocks = blocks; this.tree = tree; this.windows = windows; this.maximised = maximised; this.focused = focused
        this.tiledArrangement = tiledArrangement; this.tiledSizing = tiledSizing
        repair()
    }

    // file format

    fun toJson(): JSONObject {
        val o = JSONObject().put("version", FORMAT_VERSION)
        o.put("blocks", JSONArray().also { a -> blocks.forEach { a.put(it.toJson()) } })
        tree?.let { o.put("tree", it.toJson()) }
        o.put("windows", JSONArray().also { a -> windows.forEach { a.put(it.toJson()) } })
        o.put("mode", mode.wire)
        tiledArrangement?.let { o.put("tiledArrangement", it.wire) }
        if (!tiledSizing.isDefault) o.put("tiledSizing", tiledSizing.toJson())
        maximised?.let { o.put("maximised", it.wire()) }
        focused?.let { o.put("focused", it.wire()) }
        return o
    }

    companion object {
        /** Version of the saved form. A file written by a newer app (a higher number) is not read. */
        const val FORMAT_VERSION = 1
        /** Upper bound on open blocks in one workspace. */
        const val MAX_BLOCKS = 24
        /** No split gives either side less than this share of its space. */
        const val MIN_RATIO = 0.15
        /** Smallest window, unit coordinates, whatever the caller asks for. */
        val MIN_WINDOW_SIZE = Size(0.15, 0.15)
        internal val NEW_WINDOW_SIZE = Size(0.46, 0.32)
        const val MAX_STACKED_VISIBLE_ROWS = 3
        const val MAX_DUAL_COLUMN_VISIBLE_ROWS = 4

        /** A workspace with one block, the way the app opens a computer the first time. */
        fun starting(kind: BlockKind): Workspace = Workspace().also { it.add(kind) }

        /** Reads the saved form. Throws [NewerVersionException] for a newer file, and another exception for one that is not a workspace. */
        fun fromJson(o: JSONObject): Workspace {
            val version = o.getInt("version")
            if (version > FORMAT_VERSION) throw NewerVersionException(version)
            val w = Workspace()
            val blockArray = o.getJSONArray("blocks")
            // A block of a kind this app does not know is skipped instead of failing the whole file.
            w.blocks = (0 until blockArray.length()).mapNotNull { i -> blockArray.optJSONObject(i)?.let { Block.fromJson(it) } }
            w.tree = o.optJSONObject("tree")?.let { SplitNode.fromJson(it) }
            w.windows = o.optJSONArray("windows")?.let { a -> (0 until a.length()).map { Window.fromJson(a.getJSONObject(it)) } } ?: emptyList()
            w.mode = Mode.of(o.optStringOrNull("mode")) ?: Mode.Tiled
            w.tiledArrangement = Arrangement.of(o.optStringOrNull("tiledArrangement"))
            w.tiledSizing = o.optJSONObject("tiledSizing")?.let { runCatching { TiledSizing.fromJson(it) }.getOrNull() } ?: TiledSizing()
            w.maximised = o.optStringOrNull("maximised")?.let { uuidOf(it) ?: throw IllegalArgumentException("maximised") }
            w.focused = o.optStringOrNull("focused")?.let { uuidOf(it) ?: throw IllegalArgumentException("focused") }
            w.repair()
            return w
        }

        fun clampRatio(ratio: Double): Double =
            if (!ratio.isFinite()) 0.5 else minOf(maxOf(ratio, MIN_RATIO), 1 - MIN_RATIO)

        internal fun finite(value: Double, fallback: Double) = if (value.isFinite()) value else fallback

        /** A frame of at least `minimum` and at most the whole workspace, wholly inside it. */
        fun clampFrame(frame: Rect, minimum: Size): Rect {
            val w = minOf(maxOf(finite(frame.width, NEW_WINDOW_SIZE.width), minimum.width), 1.0)
            val h = minOf(maxOf(finite(frame.height, NEW_WINDOW_SIZE.height), minimum.height), 1.0)
            val x = minOf(maxOf(finite(frame.minX, 0.0), 0.0), 1 - w)
            val y = minOf(maxOf(finite(frame.minY, 0.0), 0.0), 1 - h)
            return Rect(x, y, w, h)
        }

        fun shape(ids: List<UUID>, arrangement: Arrangement): SplitNode {
            fun chain(list: List<UUID>, axis: Axis): SplitNode =
                if (list.size <= 1) SplitNode.Leaf(list.first())
                // Equal shares: the first takes 1/n, the rest share the remainder the same way.
                else SplitNode.Split(axis, 1.0 / list.size, SplitNode.Leaf(list.first()), chain(list.drop(1), axis))
            return when (arrangement) {
                Arrangement.Columns -> chain(ids, Axis.Horizontal)
                Arrangement.Rows -> chain(ids, Axis.Vertical)
                Arrangement.MainAndStack ->
                    if (ids.size <= 1) SplitNode.Leaf(ids[0])
                    else SplitNode.Split(Axis.Horizontal, 0.5, SplitNode.Leaf(ids[0]), chain(ids.drop(1), Axis.Vertical))
                Arrangement.Grid -> {
                    val rows = ids.chunked(2).map { chain(it, Axis.Horizontal) }
                    fun stack(list: List<SplitNode>): SplitNode =
                        if (list.size <= 1) list.first() else SplitNode.Split(Axis.Vertical, 1.0 / list.size, list.first(), stack(list.drop(1)))
                    stack(rows)
                }
            }
        }

        fun dispersedWindowFrames(count: Int): List<Rect> = when {
            count <= 0 -> emptyList()
            count == 1 -> listOf(Rect(0.06, 0.08, 0.88, 0.68))
            count == 2 -> listOf(Rect(0.03, 0.03, 0.72, 0.44), Rect(0.25, 0.51, 0.72, 0.44))
            count == 3 -> listOf(Rect(0.03, 0.025, 0.68, 0.295), Rect(0.29, 0.350, 0.68, 0.295), Rect(0.03, 0.675, 0.68, 0.295))
            count == 4 -> listOf(Rect(0.025, 0.03, 0.46, 0.42), Rect(0.515, 0.06, 0.46, 0.42), Rect(0.025, 0.51, 0.46, 0.42), Rect(0.515, 0.54, 0.46, 0.42))
            count == 5 || count == 6 -> {
                val rows = listOf(0.025, 0.350, 0.675)
                List(count) { i ->
                    val isLastOdd = count == 5 && i == 4
                    val x = if (isLastOdd) 0.27 else if (i % 2 == 0) 0.025 else 0.515
                    Rect(x, rows[i / 2], 0.46, 0.295)
                }
            }
            count == 7 || count == 8 -> {
                val rows = listOf(0.02, 0.265, 0.51, 0.755)
                List(count) { i ->
                    val isLastOdd = count == 7 && i == 6
                    val x = if (isLastOdd) 0.27 else if (i % 2 == 0) 0.025 else 0.515
                    Rect(x, rows[i / 2], 0.46, 0.22)
                }
            }
            else -> {
                // 9 or more: spread over the 8 zones above with a small staggered offset per cycle.
                val base = dispersedWindowFrames(8)
                List(count) { i ->
                    val slot = base[i % 8]
                    val layer = (i / 8).toDouble()
                    val dx = (if (i % 2 == 0) 1 else -1) * minOf(layer * 0.03, 0.09)
                    val dy = minOf(layer * 0.025, 0.075)
                    clampFrame(Rect(slot.minX + dx, slot.minY + dy, slot.width, slot.height), MIN_WINDOW_SIZE)
                }
            }
        }
    }
}
