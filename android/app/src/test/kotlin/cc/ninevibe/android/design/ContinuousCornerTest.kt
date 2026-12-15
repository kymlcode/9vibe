package cc.ninevibe.android.design

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/** The geometry of the iPhone-style continuous corner: the pieces join, stay inside the box and are symmetric. */
class ContinuousCornerTest {
    private class Recorder : CornerSink {
        val points = mutableListOf<Pair<Float, Float>>()
        val ops = mutableListOf<String>()
        override fun moveTo(x: Float, y: Float) { ops += "M"; points += x to y }
        override fun lineTo(x: Float, y: Float) { ops += "L"; points += x to y }
        override fun cubicTo(x1: Float, y1: Float, x2: Float, y2: Float, x3: Float, y3: Float) { ops += "C"; points += (x1 to y1); points += (x2 to y2); points += (x3 to y3) }
        override fun close() { ops += "Z" }
    }

    @Test fun theArcEndsWhereTheMirroredCubicStarts() {
        for (r in listOf(6.0, 10.0, 14.0, 24.0, 40.0)) {
            val p = ContinuousCorner.params(r)
            val e = ContinuousCorner.arcEnd(p)
            assertEquals("x at r=$r", p.extent - p.d, e[0], 1e-9)
            assertEquals("y at r=$r", p.extent - p.a - p.b - p.c, e[1], 1e-9)
            assertEquals("the pieces add up to the extent", p.extent, p.a + p.b + p.c + p.d + p.arcSection, 1e-9)
            assertEquals((1 + ContinuousCorner.SMOOTHING) * r, p.extent, 1e-9)
        }
    }

    @Test fun theOutlineStaysInsideTheBoxAndClosesWithFourCorners() {
        val rec = Recorder()
        ContinuousCorner.write(rec, 200f, 100f, 24f)
        assertEquals("M", rec.ops.first()); assertEquals("Z", rec.ops.last())
        assertEquals("three cubics per corner", 12, rec.ops.count { it == "C" })
        assertEquals("a line into each corner after the first", 3, rec.ops.count { it == "L" })
        assertTrue(rec.points.all { it.first in -0.001f..200.001f && it.second in -0.001f..100.001f })
        // The four straight edges meet the box's sides: the path touches every side.
        assertTrue(rec.points.any { abs(it.second) < 1e-3 }); assertTrue(rec.points.any { abs(it.second - 100f) < 1e-3 })
        assertTrue(rec.points.any { abs(it.first) < 1e-3 }); assertTrue(rec.points.any { abs(it.first - 200f) < 1e-3 })
    }

    @Test fun theOutlineIsSymmetricLeftAndRight() {
        val rec = Recorder()
        ContinuousCorner.write(rec, 160f, 160f, 20f)
        // The top-right corner starts at (w - extent, 0) and the top-left one ends at (extent, 0): the same distance from each side.
        val extent = ((1 + ContinuousCorner.SMOOTHING) * 20).toFloat()
        assertEquals(160f - extent, rec.points.first().first, 1e-3f)
        assertEquals(extent, rec.points.last().first, 1e-3f); assertEquals(0f, rec.points.last().second, 1e-3f)
        val maxX = rec.points.maxOf { it.first }; val minX = rec.points.minOf { it.first }
        assertEquals(160f, maxX, 1e-3f); assertEquals(0f, minX, 1e-3f)
    }

    @Test fun aRadiusTooBigForTheBoxIsReduced() {
        assertEquals(10f, ContinuousCorner.fit(40f, 32f), 1e-3f)       // 32 / 2 / 1.6
        assertEquals(6f, ContinuousCorner.fit(6f, 100f), 1e-6f)
        val rec = Recorder()
        ContinuousCorner.write(rec, 32f, 32f, 40f)
        assertTrue(rec.points.all { it.first in -0.001f..32.001f && it.second in -0.001f..32.001f })
    }

    @Test fun noRadiusIsAPlainRectangle() {
        val rec = Recorder()
        ContinuousCorner.write(rec, 10f, 20f, 0f)
        assertEquals(listOf("M", "L", "L", "L", "Z"), rec.ops)
    }
}
