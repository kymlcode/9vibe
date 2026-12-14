package cc.ninevibe.workspace

/** Plain geometry in doubles, the counterparts of CoreGraphics' point, size and rectangle that `VibeWorkspace` uses. */
data class Point(val x: Double, val y: Double)

data class Size(val width: Double, val height: Double) {
    companion object { val ZERO = Size(0.0, 0.0) }
}

data class Rect(val x: Double, val y: Double, val width: Double, val height: Double) {
    val minX get() = x
    val minY get() = y
    val maxX get() = x + width
    val maxY get() = y + height
    val midX get() = x + width / 2
    val midY get() = y + height / 2
    val origin get() = Point(x, y)
    val size get() = Size(width, height)

    /** Half open, like CGRect.contains: the right and bottom edges are outside. */
    fun contains(p: Point) = p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY

    /** The shared part, or null when the two do not meet (rectangles that only touch share a zero-sized part). */
    fun intersection(o: Rect): Rect? {
        val l = maxOf(minX, o.minX); val r = minOf(maxX, o.maxX)
        val t = maxOf(minY, o.minY); val b = minOf(maxY, o.maxY)
        return if (r < l || b < t) null else Rect(l, t, r - l, b - t)
    }

    fun insetBy(dx: Double, dy: Double) = Rect(x + dx, y + dy, width - 2 * dx, height - 2 * dy)

    companion object { val ZERO = Rect(0.0, 0.0, 0.0, 0.0) }
}
