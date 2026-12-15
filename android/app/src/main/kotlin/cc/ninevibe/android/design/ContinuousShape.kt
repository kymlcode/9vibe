package cc.ninevibe.android.design

import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/** Where a corner path is written: [Path] in the app, a recorder in the tests. */
interface CornerSink {
    fun moveTo(x: Float, y: Float)
    fun lineTo(x: Float, y: Float)
    fun cubicTo(x1: Float, y1: Float, x2: Float, y2: Float, x3: Float, y3: Float)
    fun close()
}

/**
 * The corner of SwiftUI's `RoundedRectangle(cornerRadius:style: .continuous)`: not a circular arc but a curve that leaves the straight
 * edge gently (curvature grows from zero), which reads as a softer corner. Built the way the common "60 percent corner smoothing"
 * (Figma's, matched to iOS) does: a cubic into a short circular arc, then a cubic out; the corner reaches [extent] along each edge.
 */
object ContinuousCorner {
    const val SMOOTHING = 0.6

    /** The numbers of one corner of radius [radius]; every length is along the edge or the arc. */
    class Params(val a: Double, val b: Double, val c: Double, val d: Double, val arcSection: Double, val extent: Double, val radius: Double, val arcDegrees: Double)

    fun params(radius: Double, smoothing: Double = SMOOTHING): Params {
        val extent = (1 + smoothing) * radius
        val arcDegrees = 90 * (1 - smoothing)
        val arcSection = sin(Math.toRadians(arcDegrees / 2)) * radius * sqrt(2.0)
        val angleAlpha = (90 - arcDegrees) / 2
        val p3ToP4 = radius * tan(Math.toRadians(angleAlpha / 2))
        val angleBeta = 45 * smoothing
        val c = p3ToP4 * cos(Math.toRadians(angleBeta))
        val d = c * tan(Math.toRadians(angleBeta))
        val b = (extent - arcSection - c - d) / 3
        return Params(2 * b, b, c, d, arcSection, extent, radius, arcDegrees)
    }

    /** The largest radius that leaves room for the smoothing on a box whose shorter side is [shortSide]. */
    fun fit(radius: Float, shortSide: Float, smoothing: Double = SMOOTHING): Float = min(radius, (shortSide / 2 / (1 + smoothing)).toFloat())

    /** Writes the outline of a [width] by [height] box with [radius] on every corner, clockwise from the top edge. */
    fun write(sink: CornerSink, width: Float, height: Float, radius: Float, smoothing: Double = SMOOTHING) {
        val r = fit(radius, min(width, height), smoothing)
        if (r <= 0f) {
            sink.moveTo(0f, 0f); sink.lineTo(width, 0f); sink.lineTo(width, height); sink.lineTo(0f, height); sink.close()
            return
        }
        val p = params(r.toDouble(), smoothing)
        val w = width.toDouble()
        val h = height.toDouble()
        // Per corner: the corner point V, the unit vector u of the edge that comes in and the unit vector v of the edge that goes out.
        // A corner starts at V - u * extent and ends at V + v * extent.
        val corners = arrayOf(
            doubleArrayOf(w, 0.0, 1.0, 0.0, 0.0, 1.0),
            doubleArrayOf(w, h, 0.0, 1.0, -1.0, 0.0),
            doubleArrayOf(0.0, h, -1.0, 0.0, 0.0, -1.0),
            doubleArrayOf(0.0, 0.0, 0.0, -1.0, 1.0, 0.0),
        )
        corners.forEachIndexed { i, k ->
            val sx = (k[0] - k[2] * p.extent).toFloat()
            val sy = (k[1] - k[3] * p.extent).toFloat()
            if (i == 0) sink.moveTo(sx, sy) else sink.lineTo(sx, sy)
            corner(sink, p, sx.toDouble(), sy.toDouble(), k[2], k[3], k[4], k[5])
        }
        sink.close()
    }

    /** One corner in its own frame (X along the incoming edge, Y along the outgoing one), from (0, 0) to (extent, extent). */
    private fun corner(sink: CornerSink, p: Params, sx: Double, sy: Double, ux: Double, uy: Double, vx: Double, vy: Double) {
        fun x(fx: Double, fy: Double) = (sx + ux * fx + vx * fy).toFloat()
        fun y(fx: Double, fy: Double) = (sy + uy * fx + vy * fy).toFloat()
        val a = p.a; val b = p.b; val c = p.c; val d = p.d; val e = p.extent
        sink.cubicTo(x(a, 0.0), y(a, 0.0), x(a + b, 0.0), y(a + b, 0.0), x(a + b + c, d), y(a + b + c, d))
        // The circular arc, as one cubic, from heading beta (towards the outgoing edge) to beta + the arc's sweep.
        val beta = Math.toRadians(45 * SMOOTHING_OF(p))
        val sweep = Math.toRadians(p.arcDegrees)
        val k = 4.0 / 3.0 * tan(sweep / 4) * p.radius
        val qx = a + b + c
        val qy = d
        val cx = qx + p.radius * cos(beta + PI / 2)
        val cy = qy + p.radius * sin(beta + PI / 2)
        val end = beta + sweep
        val ex = cx + p.radius * cos(end - PI / 2)
        val ey = cy + p.radius * sin(end - PI / 2)
        sink.cubicTo(
            x(qx + k * cos(beta), qy + k * sin(beta)), y(qx + k * cos(beta), qy + k * sin(beta)),
            x(ex - k * cos(end), ey - k * sin(end)), y(ex - k * cos(end), ey - k * sin(end)),
            x(ex, ey), y(ex, ey),
        )
        // The mirror image of the first cubic, into the outgoing edge.
        sink.cubicTo(x(e, e - a - b), y(e, e - a - b), x(e, e - a), y(e, e - a), x(e, e), y(e, e))
    }

    /** The smoothing a [Params] was made with. */
    private fun SMOOTHING_OF(p: Params) = p.extent / p.radius - 1

    /** The point the arc of a corner ends at, in the corner's frame; equals (extent - d, extent - a - b - c) when the numbers are right. */
    fun arcEnd(p: Params): DoubleArray {
        val beta = Math.toRadians(45 * SMOOTHING_OF(p))
        val sweep = Math.toRadians(p.arcDegrees)
        val cx = p.a + p.b + p.c + p.radius * cos(beta + PI / 2)
        val cy = p.d + p.radius * sin(beta + PI / 2)
        val end = beta + sweep
        return doubleArrayOf(cx + p.radius * cos(end - PI / 2), cy + p.radius * sin(end - PI / 2))
    }
}

/** A rounded rectangle with iOS's continuous corners (`RoundedRectangle(cornerRadius:style: .continuous)`), the shape the iPhone uses almost everywhere. */
class ContinuousShape(private val radius: Dp) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val r = with(density) { radius.toPx() }
        // A pill or a circle (the radius reaches half the short side), and corners too small to see the difference: the plain arc.
        if (r * 2 >= min(size.width, size.height) || radius <= 2.dp) return Outline.Rounded(RoundRect(0f, 0f, size.width, size.height, CornerRadius(r.coerceAtMost(min(size.width, size.height) / 2))))
        val path = Path()
        ContinuousCorner.write(PathSink(path), size.width, size.height, r)
        return Outline.Generic(path)
    }

    override fun equals(other: Any?) = other is ContinuousShape && other.radius == radius
    override fun hashCode() = radius.hashCode()
}

private class PathSink(private val path: Path) : CornerSink {
    override fun moveTo(x: Float, y: Float) = path.moveTo(x, y)
    override fun lineTo(x: Float, y: Float) = path.lineTo(x, y)
    override fun cubicTo(x1: Float, y1: Float, x2: Float, y2: Float, x3: Float, y3: Float) = path.cubicTo(x1, y1, x2, y2, x3, y3)
    override fun close() = path.close()
}

/** `RoundedRectangle(cornerRadius: r, style: .continuous)`. */
fun continuous(radius: Dp): Shape = ContinuousShape(radius)
