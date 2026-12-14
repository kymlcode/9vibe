package cc.ninevibe.workspace

import org.json.JSONObject
import java.util.UUID

/** Which way a split divides its space. */
enum class Axis(val wire: String) {
    /** Side by side: the first child on the left. */
    Horizontal("horizontal"),
    /** Stacked: the first child on top. */
    Vertical("vertical");

    companion object { fun of(wire: String?) = entries.firstOrNull { it.wire == wire } }
}

/** The side of a block another block is docked against. */
enum class DockEdge(val wire: String) {
    Leading("leading"), Trailing("trailing"), Top("top"), Bottom("bottom");

    val axis: Axis get() = if (this == Leading || this == Trailing) Axis.Horizontal else Axis.Vertical
    /** The docked block becomes the first child (left or top). */
    val placesFirst: Boolean get() = this == Leading || this == Top
}

/** One step down a split tree: into the first (left/top) or the second (right/bottom) child. */
enum class Branch { First, Second }

/** The tiled layout: a binary tree whose leaves are blocks. Each split gives `ratio` of its space to the first child. */
sealed class SplitNode {
    data class Leaf(val id: UUID) : SplitNode()
    data class Split(val axis: Axis, val ratio: Double, val first: SplitNode, val second: SplitNode) : SplitNode()

    /** Blocks in reading order (left to right, top to bottom within each split). */
    val leaves: List<UUID>
        get() = when (this) {
            is Leaf -> listOf(id)
            is Split -> first.leaves + second.leaves
        }

    /** True when every split in this subtree is vertical (a pure top-to-bottom stack). */
    val isAllVertical: Boolean
        get() = when (this) {
            is Leaf -> true
            is Split -> axis == Axis.Vertical && first.isAllVertical && second.isAllVertical
        }

    /** The same shape with every leaf id replaced through `map`. */
    fun mapLeaves(map: (UUID) -> UUID): SplitNode = when (this) {
        is Leaf -> Leaf(map(id))
        is Split -> Split(axis, ratio, first.mapLeaves(map), second.mapLeaves(map))
    }

    /** The tree without `id`; its sibling takes the parent's place. Null when `id` was the only block. */
    fun removing(id: UUID): SplitNode? = when (this) {
        is Leaf -> if (this.id == id) null else this
        is Split -> {
            val a = first.removing(id); val b = second.removing(id)
            when {
                a == null && b == null -> null
                b == null -> a
                a == null -> b
                else -> Split(axis, ratio, a, b)
            }
        }
    }

    /** The tree with `target`'s leaf split in half, `id` on the given edge of it. Unchanged when `target` is not a leaf here. */
    fun inserting(id: UUID, beside: UUID, edge: DockEdge): SplitNode = when (this) {
        is Leaf -> if (this.id != beside) this else {
            val new = Leaf(id)
            if (edge.placesFirst) Split(edge.axis, 0.5, new, this) else Split(edge.axis, 0.5, this, new)
        }
        is Split -> Split(axis, ratio, first.inserting(id, beside, edge), second.inserting(id, beside, edge))
    }

    /** The split at `path` with a new ratio. Unchanged when the path does not lead to a split. */
    fun settingRatio(newRatio: Double, path: List<Branch>): SplitNode {
        if (this !is Split) return this
        val step = path.firstOrNull() ?: return Split(axis, newRatio, first, second)
        val rest = path.drop(1)
        return if (step == Branch.First) Split(axis, ratio, first.settingRatio(newRatio, rest), second)
        else Split(axis, ratio, first, second.settingRatio(newRatio, rest))
    }

    /** The same tree with leaves not in `keep`, and every repeat of a leaf, removed; null when nothing is left. */
    fun pruned(keep: Set<UUID>): SplitNode? {
        val seen = mutableSetOf<UUID>()
        fun walk(node: SplitNode): SplitNode? = when (node) {
            is Leaf -> if (node.id in keep && seen.add(node.id)) node else null
            is Split -> {
                val a = walk(node.first); val b = walk(node.second)
                when {
                    a == null && b == null -> null
                    b == null -> a
                    a == null -> b
                    else -> Split(node.axis, Workspace.clampRatio(node.ratio), a, b)
                }
            }
        }
        return walk(this)
    }

    internal fun layout(rect: Rect, gap: Double, path: List<Branch>, into: TiledLayout) {
        when (this) {
            is Leaf -> into.frames.add(TiledLayout.Placement(id, rect))
            is Split -> {
                val a: Rect; val b: Rect; val line: Rect
                when (axis) {
                    Axis.Horizontal -> {
                        val w = maxOf(0.0, rect.width - gap) * ratio
                        a = Rect(rect.minX, rect.minY, w, rect.height)
                        line = Rect(a.maxX, rect.minY, gap, rect.height)
                        b = Rect(line.maxX, rect.minY, maxOf(0.0, rect.maxX - line.maxX), rect.height)
                    }
                    Axis.Vertical -> {
                        val h = maxOf(0.0, rect.height - gap) * ratio
                        a = Rect(rect.minX, rect.minY, rect.width, h)
                        line = Rect(rect.minX, a.maxY, rect.width, gap)
                        b = Rect(rect.minX, line.maxY, rect.width, maxOf(0.0, rect.maxY - line.maxY))
                    }
                }
                into.dividers.add(TiledLayout.Divider(path, axis, line, rect, gap))
                first.layout(a, gap, path + Branch.First, into)
                second.layout(b, gap, path + Branch.Second, into)
            }
        }
    }

    fun toJson(): JSONObject = when (this) {
        is Leaf -> JSONObject().put("leaf", id.wire())
        is Split -> JSONObject().put("axis", axis.wire).put("ratio", ratio).put("first", first.toJson()).put("second", second.toJson())
    }

    companion object {
        /** Throws when the object is neither a leaf nor a complete split (the whole file is then not read). */
        fun fromJson(o: JSONObject): SplitNode {
            val leaf = o.opt("leaf") as? String
            if (leaf != null) return Leaf(uuidOf(leaf) ?: throw IllegalArgumentException("leaf id"))
            val axis = Axis.of(o.optString("axis", null)) ?: throw IllegalArgumentException("axis")
            val ratio = (o.opt("ratio") as? Number)?.toDouble() ?: throw IllegalArgumentException("ratio")
            return Split(axis, ratio, fromJson(o.getJSONObject("first")), fromJson(o.getJSONObject("second")))
        }
    }
}

/** Where each visible block goes on screen in tiled mode, and the dividers between them. */
class TiledLayout(
    val frames: MutableList<Placement> = mutableListOf(),
    val dividers: MutableList<Divider> = mutableListOf(),
) {
    data class Placement(val id: UUID, val frame: Rect)

    /** A line between the two halves of a split. Dragging it changes that split's ratio ([ratio]). */
    data class Divider(val path: List<Branch>, val axis: Axis, val frame: Rect, val container: Rect, val gap: Double) {
        /** The ratio that puts the divider at `point` (a finger dragging it), clamped to the allowed range. */
        fun ratio(point: Point): Double {
            val span = if (axis == Axis.Horizontal) container.width - gap else container.height - gap
            if (span <= 0) return 0.5
            val offset = if (axis == Axis.Horizontal) point.x - container.minX - gap / 2 else point.y - container.minY - gap / 2
            return Workspace.clampRatio(offset / span)
        }
    }

    fun frameOf(id: UUID): Rect? = frames.firstOrNull { it.id == id }?.frame

    /** The block under `point`, and which of its edges the point is nearest to: where a dragged block would dock. */
    fun dropTarget(point: Point): Pair<UUID, DockEdge>? {
        val hit = frames.firstOrNull { it.frame.contains(point) } ?: return null
        val f = hit.frame
        if (f.width <= 0 || f.height <= 0) return null
        // Distance to each edge as a share of the block's size, so a tall narrow block docks sideways as readily as a wide one.
        val candidates = listOf(
            DockEdge.Leading to (point.x - f.minX) / f.width, DockEdge.Trailing to (f.maxX - point.x) / f.width,
            DockEdge.Top to (point.y - f.minY) / f.height, DockEdge.Bottom to (f.maxY - point.y) / f.height,
        )
        return hit.id to candidates.minBy { it.second }.first
    }
}

/** Swift's `uuidString`: upper case. The host keeps ids as sent and lower-cases only its timestamp maps. */
internal fun UUID.wire(): String = toString().uppercase()

internal fun uuidOf(text: String?): UUID? = try { text?.let { UUID.fromString(it) } } catch (_: IllegalArgumentException) { null }
