package cc.ninevibe.transport

import org.json.JSONArray
import org.json.JSONObject

/** A rectangle in percent of the computer's screen (the host's numbers) or in points. */
data class DesktopRect(val x: Double, val y: Double, val width: Double, val height: Double) {
    val midX get() = x + width / 2
    val midY get() = y + height / 2

    companion object {
        /** `{x, y, w, h}` from the host. A window may reach over the edge of the screen; nothing is much larger than it. */
        fun wire(any: Any?): DesktopRect? {
            val d = any as? JSONObject ?: return null
            val x = WireNumber.double(d.opt("x"), -1000.0..1000.0) ?: return null
            val y = WireNumber.double(d.opt("y"), -1000.0..1000.0) ?: return null
            val w = WireNumber.double(d.opt("w"), 0.0..1000.0) ?: return null
            val h = WireNumber.double(d.opt("h"), 0.0..1000.0) ?: return null
            return DesktopRect(x, y, w, h)
        }
    }
}

/**
 * How the picture of a large screen is moved and enlarged on a small one, so that what matters can be hit and read. All
 * sizes are points (dp) on this device, except where they say "computer": points of the computer's screen.
 */
data class DesktopZoom(val computer: Size, val view: Size) {
    data class Size(val width: Double, val height: Double)
    data class Point(val x: Double, val y: Double)

    private val isValid get() = listOf(computer.width, computer.height, view.width, view.height).all { it.isFinite() && it > 0 }

    /** What a click sends along: the size below which the computer asks to zoom first, in percent of its screen. */
    fun smallestTarget(scale: Double): Size? {
        if (!isValid || !scale.isFinite() || scale <= 0 || scale >= 1) return null
        return Size(SMALLEST_TARGET / scale / computer.width * 100, SMALLEST_TARGET / scale / computer.height * 100)
    }

    /** The scale that makes a target (percent; null when unknown) easy to hit. */
    fun scaleForTarget(target: DesktopRect?, current: Double): Double {
        var size = USUAL_CONTROL
        if (target != null && isValid) size = maxOf(minOf(target.width / 100 * computer.width, target.height / 100 * computer.height), 1.0)
        return maxOf(minOf(GOOD_TARGET / size, LARGEST_SCALE), current, 1.0)
    }

    /** The scale that makes a line of text (percent) readable; the one there is, when it already does. */
    fun scaleForLine(line: DesktopRect, current: Double): Double {
        if (!isValid) return current
        val height = line.height / 100 * computer.height
        val points = if (height in 4.0..HIGHEST_LINE) height else USUAL_LINE
        if (points * current >= READABLE_LINE) return current
        return maxOf(minOf(GOOD_LINE / points, LARGEST_TYPING_SCALE), current)
    }

    /** The scale at which a window (percent) fills the view, not larger than 1 and not smaller than the whole screen. */
    fun scaleForWindow(window: DesktopRect): Double {
        if (!isValid || window.width <= 0 || window.height <= 0) return 0.0
        val fit = minOf(view.width / computer.width, view.height / computer.height)
        return maxOf(minOf(view.width / (window.width / 100 * computer.width), view.height / (window.height / 100 * computer.height), 1.0), fit)
    }

    /** The corner of the picture at the corner of the view, so that `point` (percent) lies at `anchor` in the view. */
    fun offset(point: Point, anchor: Point, scale: Double): Point {
        if (!isValid || !scale.isFinite() || scale <= 0) return Point(0.0, 0.0)
        fun along(percent: Double, anchor: Double, picture: Double, view: Double) =
            minOf(maxOf(percent / 100 * picture - anchor, 0.0), maxOf(picture - view, 0.0))
        return Point(along(point.x, anchor.x, computer.width * scale, view.width), along(point.y, anchor.y, computer.height * scale, view.height))
    }

    /** The same for the place where somebody types: nothing moves while it is well inside the view, then only as needed. */
    fun offsetFollowing(caret: DesktopRect, now: Point, scale: Double): Point {
        if (!isValid || !scale.isFinite() || scale <= 0) return now
        val isLine = caret.height / 100 * computer.height <= HIGHEST_LINE
        val left = caret.x / 100 * computer.width * scale
        val top = caret.y / 100 * computer.height * scale
        val width = if (isLine) caret.width / 100 * computer.width * scale else 0.0
        val height = (if (isLine) caret.height / 100 * computer.height else USUAL_LINE) * scale
        fun along(start: Double, length: Double, now: Double, view: Double, picture: Double, before: Double, after: Double): Double {
            var offset = now
            if (start < offset + view * before) offset = start - view * before
            if (start + length > offset + view * (1 - after)) offset = start + length - view * (1 - after)
            return minOf(maxOf(offset, 0.0), maxOf(picture - view, 0.0))
        }
        return Point(along(left, width, now.x, view.width, computer.width * scale, 0.15, 0.2),
            along(top, height, now.y, view.height, computer.height * scale, 0.2, 0.3))
    }

    companion object {
        /** What is smaller than this is missed by a finger too often. */
        const val SMALLEST_TARGET = 14.0
        const val GOOD_TARGET = 30.0
        const val LARGEST_SCALE = 1.6
        const val USUAL_CONTROL = 22.0
        const val GOOD_LINE = 15.0
        const val READABLE_LINE = 11.0
        const val LARGEST_TYPING_SCALE = 1.2
        const val USUAL_LINE = 18.0
        const val HIGHEST_LINE = 60.0
    }
}

/** A window on the computer, in the order they lie on its screen, front first. */
data class DesktopWindow(val id: Int, val app: String, val bundle: String = "", val title: String, val isMinimized: Boolean = false) {
    companion object {
        const val MAX_COUNT = 80
        /** Our own app on the computer. */
        const val OWN_BUNDLE = "cc.9vibe.mac"

        fun list(any: Any?): List<DesktopWindow>? {
            val rows = any as? JSONArray ?: return null
            return (0 until minOf(rows.length(), MAX_COUNT)).mapNotNull { i ->
                val row = rows.optJSONObject(i) ?: return@mapNotNull null
                val id = WireNumber.int(row.opt("id"), 0..Int.MAX_VALUE) ?: return@mapNotNull null
                val app = row.opt("app") as? String ?: return@mapNotNull null
                DesktopWindow(id, app.take(100), (row.opt("bundle") as? String ?: "").take(200),
                    (row.opt("title") as? String ?: "").take(200), row.opt("minimized") == true)
            }
        }

        /** The windows that belong to a project: their title has the name of one of its folders as a word of its own. */
        fun belonging(folders: List<String>, windows: List<DesktopWindow>): List<DesktopWindow> {
            val names = folders.map { it.trimEnd('/').substringAfterLast('/').lowercase() }.filter { it.length > 1 && it != "~" }
            return windows.withIndex().mapNotNull { (index, window) ->
                if (window.bundle == OWN_BUNDLE) return@mapNotNull null
                val name = names.indexOfFirst { contains(it, window.title.lowercase()) }.takeIf { it >= 0 } ?: return@mapNotNull null
                Triple(name * 2 + if (window.isMinimized) 1 else 0, index, window)
            }.sortedWith(compareBy({ it.first }, { it.second })).map { it.third }
        }

        private fun contains(name: String, title: String): Boolean {
            fun isPart(c: Char?) = c != null && ((c.code < 128 && c.isLetterOrDigit()) || c == '_' || c == '-')
            var from = 0
            while (true) {
                val found = title.indexOf(name, from)
                if (found < 0) return false
                val before = if (found > 0) title[found - 1] else null
                val after = if (found + name.length < title.length) title[found + name.length] else null
                if (!isPart(before) && !isPart(after)) return true
                from = found + 1
            }
        }
    }
}
