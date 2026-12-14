package cc.ninevibe.workspace

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import kotlin.math.abs

/**
 * User-adjusted proportions for structured tiled layouts (stacked, grid, main and stack). Stored inside [Workspace] so
 * resized borders persist locally and sync across devices. A port of `VibeWorkspace/TiledEngine.swift`.
 */
data class TiledSizing(
    /** Relative height factor per row (1.0 = default equal slot height). */
    val rowUnits: List<Double> = emptyList(),
    /** Left-column share (0.25..0.75, default 0.5) per row in grid mode. */
    val columnRatios: List<Double> = emptyList(),
    /** Left-column share (0.28..0.72, default 0.5) of the main pane in main and stack mode. */
    val mainColumnRatio: Double = 0.5,
) {
    val isDefault: Boolean get() = rowUnits.isEmpty() && columnRatios.isEmpty() && abs(mainColumnRatio - 0.5) < 1e-6

    fun normalizedRowUnits(count: Int): List<Double> =
        if (count <= 0) emptyList() else List(count) { clampRowUnit(rowUnits.getOrElse(it) { 1.0 }) }

    fun normalizedColumnRatios(count: Int): List<Double> =
        if (count <= 0) emptyList() else List(count) { clampGridColumnRatio(columnRatios.getOrElse(it) { 0.5 }) }

    fun toJson(): JSONObject = JSONObject()
        .put("rowUnits", JSONArray(rowUnits)).put("columnRatios", JSONArray(columnRatios)).put("mainColumnRatio", mainColumnRatio)

    companion object {
        const val MIN_ROW_UNIT = 0.42
        const val MAX_ROW_UNIT = 2.40
        const val MIN_GRID_COLUMN_RATIO = 0.25
        const val MAX_GRID_COLUMN_RATIO = 0.75
        const val MIN_MAIN_COLUMN_RATIO = 0.28
        const val MAX_MAIN_COLUMN_RATIO = 0.72

        fun clampRowUnit(v: Double) = if (!v.isFinite()) 1.0 else minOf(maxOf(v, MIN_ROW_UNIT), MAX_ROW_UNIT)
        fun clampGridColumnRatio(v: Double) = if (!v.isFinite()) 0.5 else minOf(maxOf(v, MIN_GRID_COLUMN_RATIO), MAX_GRID_COLUMN_RATIO)
        fun clampMainRatio(v: Double) = if (!v.isFinite()) 0.5 else minOf(maxOf(v, MIN_MAIN_COLUMN_RATIO), MAX_MAIN_COLUMN_RATIO)

        fun fromJson(o: JSONObject): TiledSizing {
            fun list(key: String, clamp: (Double) -> Double): List<Double> =
                o.optJSONArray(key)?.let { a -> (0 until a.length()).map { clamp(a.getDouble(it)) } } ?: emptyList()
            return TiledSizing(
                list("rowUnits", ::clampRowUnit), list("columnRatios", ::clampGridColumnRatio),
                clampMainRatio(if (o.has("mainColumnRatio")) o.getDouble("mainColumnRatio") else 0.5),
            )
        }
    }
}

/** A draggable border inside a structured tiled layout (stacked, grid, or main and stack). */
data class StructuredDivider(
    val id: String,
    val role: Role,
    /** Split orientation (Vertical = a horizontal line splitting top and bottom; Horizontal = a vertical line splitting left and right). */
    val axis: Axis,
    /** Gap frame where the divider handle sits (canvas coordinates for pinned dividers, scroll-content coordinates for scrolling ones). */
    val frame: Rect,
    /** Default single-row slot height used to translate vertical drag points into row units. */
    val baseSlotHeight: Double,
    /** Usable width of the split container used to translate horizontal drag points into column ratios. */
    val containerWidth: Double,
    val gap: Double,
) {
    sealed class Role {
        /** Horizontal divider between row `index` and `index + 1` out of `rowCount` rows. */
        data class RowBoundary(val index: Int, val rowCount: Int) : Role()
        /** Vertical divider between the two columns of grid row `rowIndex` out of `rowCount` rows. */
        data class GridColumn(val rowIndex: Int, val rowCount: Int) : Role()
        /** Vertical divider separating the pinned left main pane from the right scrollable stack. */
        data object MainColumn : Role()
    }
}

/**
 * Complete, pure geometry for structured tiled modes: at most 3 rows per portrait screen when stacked and 4 in grid and
 * in the main-and-stack right column, vertical scrolling beyond that, and resizable borders in all three.
 */
data class StructuredTiledLayout(
    val arrangement: Workspace.Arrangement,
    /** Blocks pinned outside the scroll view (the left block in main and stack; none in stacked and grid). */
    val pinnedFrames: List<TiledLayout.Placement>,
    /** Dividers in canvas coordinates (the centre column divider in main and stack). */
    val pinnedDividers: List<StructuredDivider>,
    /** Viewport occupied by the scrollable region in canvas coordinates. */
    val scrollViewport: Rect,
    /** Total scrollable content size (the height grows beyond the viewport when rows overflow). */
    val scrollContentSize: Size,
    /** Blocks inside the viewport, in scroll-content coordinates (origin 0, 0). */
    val scrollFrames: List<TiledLayout.Placement>,
    /** Dividers inside the viewport, in scroll-content coordinates. */
    val scrollDividers: List<StructuredDivider>,
    /** Default height of a single row slot before user scaling. */
    val baseSlotHeight: Double,
    /** Number of rows stacked vertically in the scrollable region. */
    val rowCount: Int,
) {
    val isScrollable: Boolean get() = scrollContentSize.height > scrollViewport.height + 1
    val allIds: List<UUID> get() = pinnedFrames.map { it.id } + scrollFrames.map { it.id }
    fun frameOf(id: UUID): Rect? = pinnedFrames.firstOrNull { it.id == id }?.frame ?: scrollFrames.firstOrNull { it.id == id }?.frame
}

/** True when the tree matches the canonical main and stack shape: a left leaf and a vertical right stack. */
val SplitNode.isMainAndStackShape: Boolean
    get() {
        if (this !is SplitNode.Split || axis != Axis.Horizontal || first !is SplitNode.Leaf) return false
        return second.isAllVertical && second.leaves.size >= 2
    }

private fun SplitNode.isPair() = this is SplitNode.Split && axis == Axis.Horizontal && first is SplitNode.Leaf && second is SplitNode.Leaf

/** True when the tree matches the canonical 2-column grid: a vertical stack of one-or-two-leaf rows, at least one with two. */
val SplitNode.isGridShape: Boolean
    get() {
        fun rows(node: SplitNode): List<SplitNode>? = when {
            node is SplitNode.Leaf -> listOf(node)
            node.isPair() -> listOf(node)
            node is SplitNode.Split && node.axis == Axis.Vertical -> {
                val a = rows(node.first); val b = rows(node.second)
                if (a == null || b == null) null else a + b
            }
            else -> null
        }
        val list = rows(this) ?: return false
        return list.size >= 2 && list.any { it.isPair() }
    }

/**
 * The structured tiled arrangement active for this workspace, either chosen with `arrange` or inferred from the saved
 * split tree shape.
 */
val Workspace.activeTiledArrangement: Workspace.Arrangement?
    get() {
        if (mode != Workspace.Mode.Tiled || maximised != null || blocks.size <= 1) return null
        tiledArrangement?.let { if (it != Workspace.Arrangement.Columns) return it }
        val t = tree ?: return null
        if (t.isAllVertical) return Workspace.Arrangement.Rows
        if (t.isMainAndStackShape) return Workspace.Arrangement.MainAndStack
        if (t.isGridShape) return Workspace.Arrangement.Grid
        return null
    }

/**
 * A clean, evenly distributed, scrollable and resizable layout for stacked, grid, or main and stack. Null when not in a
 * structured tiled mode (tabs, windows, maximised, a single block, or a custom docked tree).
 */
fun Workspace.structuredTiledLayout(
    canvas: Rect,
    gap: Double = 10.0,
    margin: Double = 8.0,
    maxStackedRows: Int = Workspace.MAX_STACKED_VISIBLE_ROWS,
    maxDualColumnRows: Int = Workspace.MAX_DUAL_COLUMN_VISIBLE_ROWS,
): StructuredTiledLayout? {
    val arrangement = activeTiledArrangement ?: return null
    val ids = tree?.leaves ?: blocks.map { it.id }
    if (ids.size <= 1) return null
    val inner = Rect(canvas.minX + margin, canvas.minY + margin, maxOf(0.0, canvas.width - margin * 2), maxOf(0.0, canvas.height - margin * 2))
    return when (arrangement) {
        Workspace.Arrangement.Rows -> buildStacked(ids, canvas, inner, gap, margin, maxStackedRows)
        Workspace.Arrangement.Grid -> buildGrid(ids, canvas, inner, gap, margin, maxDualColumnRows)
        Workspace.Arrangement.MainAndStack -> buildMainAndStack(ids, canvas, inner, gap, margin, maxDualColumnRows)
        Workspace.Arrangement.Columns -> null
    }
}

/**
 * Applies a divider drag starting from `startSizing`. Synced: row dividers resize all rows uniformly with exact 1:1
 * finger tracking and grid column dividers align every row's split together. Not synced: only the two adjacent rows (or
 * that one grid row) change.
 */
fun Workspace.applyDividerDrag(divider: StructuredDivider, translationX: Double, translationY: Double, startSizing: TiledSizing, synced: Boolean) {
    val baseH = maxOf(divider.baseSlotHeight, 1.0)
    // Every card stays comfortably legible (at least 96 dp or the minimum row unit).
    val floorUnit = maxOf(TiledSizing.MIN_ROW_UNIT, 96.0 / baseH)
    when (val role = divider.role) {
        is StructuredDivider.Role.RowBoundary -> {
            val index = role.index; val rowCount = role.rowCount
            if (rowCount < 2 || index < 0 || index >= rowCount - 1) return
            var units = startSizing.normalizedRowUnits(rowCount)
            if (synced) {
                // Equalise all rows while tracking divider `index` 1:1 with no initial jump, even after earlier single-mode drags.
                val meanAbove = units.take(index + 1).sum() / (index + 1)
                val deltaUnit = translationY / ((index + 1) * baseH)
                val target = minOf(maxOf(meanAbove + deltaUnit, floorUnit), TiledSizing.MAX_ROW_UNIT)
                units = List(rowCount) { target }
            } else {
                val rawDelta = translationY / baseH
                val a0 = units[index]; val b0 = units[index + 1]
                val minDelta = maxOf(floorUnit - a0, b0 - TiledSizing.MAX_ROW_UNIT)
                val maxDelta = minOf(TiledSizing.MAX_ROW_UNIT - a0, b0 - floorUnit)
                val clamped = minOf(maxOf(rawDelta, minDelta), maxDelta)
                units = units.toMutableList().also { it[index] = a0 + clamped; it[index + 1] = b0 - clamped }
            }
            tiledSizing = tiledSizing.copy(rowUnits = units)
        }
        is StructuredDivider.Role.GridColumn -> {
            val rowIndex = role.rowIndex; val rowCount = role.rowCount
            if (rowCount < 1 || rowIndex < 0 || rowIndex >= rowCount) return
            val usableW = maxOf(divider.containerWidth - divider.gap, 1.0)
            var ratios = startSizing.normalizedColumnRatios(rowCount)
            val target = TiledSizing.clampGridColumnRatio(ratios[rowIndex] + translationX / usableW)
            ratios = if (synced) List(rowCount) { target } else ratios.toMutableList().also { it[rowIndex] = target }
            tiledSizing = tiledSizing.copy(columnRatios = ratios)
        }
        StructuredDivider.Role.MainColumn -> {
            val usableW = maxOf(divider.containerWidth - divider.gap, 1.0)
            tiledSizing = tiledSizing.copy(mainColumnRatio = TiledSizing.clampMainRatio(startSizing.mainColumnRatio + translationX / usableW))
        }
    }
}

/** Resets all customised border proportions back to equal defaults (double tap on a divider, or the menu action). */
fun Workspace.resetTiledSizing() { tiledSizing = TiledSizing() }

private fun Workspace.buildStacked(ids: List<UUID>, canvas: Rect, inner: Rect, gap: Double, margin: Double, maxVisible: Int): StructuredTiledLayout {
    val count = ids.size
    val visibleSlots = minOf(maxOf(maxVisible, 1), count)
    val rawSlotH = (inner.height - gap * (visibleSlots - 1)) / visibleSlots
    val baseSlotH = maxOf(if (count > 1) 112.0 else 1.0, rawSlotH)
    val heights = tiledSizing.normalizedRowUnits(count).map { baseSlotH * it }
    val frames = mutableListOf<TiledLayout.Placement>()
    val dividers = mutableListOf<StructuredDivider>()
    var y = margin
    ids.forEachIndexed { i, id ->
        val h = heights[i]
        frames.add(TiledLayout.Placement(id, Rect(margin, y, inner.width, h)))
        if (i < count - 1) {
            dividers.add(StructuredDivider("row-$i", StructuredDivider.Role.RowBoundary(i, count), Axis.Vertical,
                Rect(margin, y + h, inner.width, gap), baseSlotH, inner.width, gap))
        }
        y += h + if (i < count - 1) gap else 0.0
    }
    val contentHeight = maxOf(canvas.height, y + margin)
    return StructuredTiledLayout(Workspace.Arrangement.Rows, emptyList(), emptyList(), canvas, Size(canvas.width, contentHeight), frames, dividers, baseSlotH, count)
}

private fun Workspace.buildGrid(ids: List<UUID>, canvas: Rect, inner: Rect, gap: Double, margin: Double, maxVisibleRows: Int): StructuredTiledLayout {
    val rows = ids.chunked(2)
    val rowCount = rows.size
    val visibleRows = minOf(maxOf(maxVisibleRows, 1), rowCount)
    val rawSlotH = (inner.height - gap * (visibleRows - 1)) / visibleRows
    val baseSlotH = maxOf(if (rowCount > 1) 112.0 else 1.0, rawSlotH)
    val heights = tiledSizing.normalizedRowUnits(rowCount).map { baseSlotH * it }
    val colRatios = tiledSizing.normalizedColumnRatios(rowCount)
    val frames = mutableListOf<TiledLayout.Placement>()
    val dividers = mutableListOf<StructuredDivider>()
    var y = margin
    rows.forEachIndexed { r, row ->
        val h = heights[r]
        if (row.size == 2) {
            val leftW = maxOf(0.0, inner.width - gap) * colRatios[r]
            val rightW = maxOf(0.0, inner.width - gap - leftW)
            frames.add(TiledLayout.Placement(row[0], Rect(margin, y, leftW, h)))
            frames.add(TiledLayout.Placement(row[1], Rect(margin + leftW + gap, y, rightW, h)))
            dividers.add(StructuredDivider("col-$r", StructuredDivider.Role.GridColumn(r, rowCount), Axis.Horizontal,
                Rect(margin + leftW, y, gap, h), baseSlotH, inner.width, gap))
        } else {
            // A single trailing card on an odd count spans the full width, like `shape(Grid)`.
            frames.add(TiledLayout.Placement(row[0], Rect(margin, y, inner.width, h)))
        }
        if (r < rowCount - 1) {
            dividers.add(StructuredDivider("row-$r", StructuredDivider.Role.RowBoundary(r, rowCount), Axis.Vertical,
                Rect(margin, y + h, inner.width, gap), baseSlotH, inner.width, gap))
        }
        y += h + if (r < rowCount - 1) gap else 0.0
    }
    val contentHeight = maxOf(canvas.height, y + margin)
    return StructuredTiledLayout(Workspace.Arrangement.Grid, emptyList(), emptyList(), canvas, Size(canvas.width, contentHeight), frames, dividers, baseSlotH, rowCount)
}

private fun Workspace.buildMainAndStack(ids: List<UUID>, canvas: Rect, inner: Rect, gap: Double, margin: Double, maxVisibleRight: Int): StructuredTiledLayout {
    val mainId = ids[0]
    val rightIds = ids.drop(1)
    val rightCount = rightIds.size
    val mainRatio = TiledSizing.clampMainRatio(tiledSizing.mainColumnRatio)
    val leftW = maxOf(0.0, inner.width - gap) * mainRatio
    val rightW = maxOf(0.0, inner.width - gap - leftW)
    val mainFrame = Rect(inner.minX, inner.minY, leftW, inner.height)
    val centre = StructuredDivider("main-split", StructuredDivider.Role.MainColumn, Axis.Horizontal,
        Rect(mainFrame.maxX, inner.minY, gap, inner.height), inner.height, inner.width, gap)
    // The right column scrolls on its own while the main block stays pinned at full height on the left.
    val rightViewport = Rect(mainFrame.maxX + gap, canvas.minY, rightW + margin, canvas.height)
    val visibleSlots = minOf(maxOf(maxVisibleRight, 1), rightCount)
    val rawSlotH = (inner.height - gap * (visibleSlots - 1)) / visibleSlots
    val baseSlotH = maxOf(if (rightCount > 1) 112.0 else 1.0, rawSlotH)
    val heights = tiledSizing.normalizedRowUnits(rightCount).map { baseSlotH * it }
    val frames = mutableListOf<TiledLayout.Placement>()
    val dividers = mutableListOf<StructuredDivider>()
    var y = margin
    rightIds.forEachIndexed { i, id ->
        val h = heights[i]
        frames.add(TiledLayout.Placement(id, Rect(0.0, y, rightW, h)))
        if (i < rightCount - 1) {
            dividers.add(StructuredDivider("row-$i", StructuredDivider.Role.RowBoundary(i, rightCount), Axis.Vertical,
                Rect(0.0, y + h, rightW, gap), baseSlotH, rightW, gap))
        }
        y += h + if (i < rightCount - 1) gap else 0.0
    }
    val contentHeight = maxOf(rightViewport.height, y + margin)
    return StructuredTiledLayout(Workspace.Arrangement.MainAndStack, listOf(TiledLayout.Placement(mainId, mainFrame)), listOf(centre),
        rightViewport, Size(rightViewport.width, contentHeight), frames, dividers, baseSlotH, rightCount)
}
