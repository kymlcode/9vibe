package cc.ninevibe.android.design

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.unit.dp

/**
 * The icons Material has no close match for, drawn for this app in the style of the iPhone's symbols (a 1.7 stroke with round ends on a
 * 24 unit grid, or filled shapes). They are our own geometry, not a copy of Apple's artwork, which is Apple-licensed.
 */
object CustomIcons {
    private val ink = SolidColor(Color.Black)

    private fun icon(name: String, block: ImageVector.Builder.() -> Unit) =
        ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f).apply(block).build()

    private fun ImageVector.Builder.stroke(width: Float = 1.7f, block: PathBuilder.() -> Unit) =
        path(fill = null, stroke = ink, strokeLineWidth = width, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round, pathBuilder = block)

    private fun ImageVector.Builder.fill(evenOdd: Boolean = false, block: PathBuilder.() -> Unit) =
        path(fill = ink, pathFillType = if (evenOdd) PathFillType.EvenOdd else PathFillType.NonZero, pathBuilder = block)

    /** A rounded rectangle from (x, y) to (x2, y2). */
    private fun PathBuilder.box(x: Float, y: Float, x2: Float, y2: Float, r: Float) {
        moveTo(x + r, y); lineTo(x2 - r, y); quadTo(x2, y, x2, y + r); lineTo(x2, y2 - r); quadTo(x2, y2, x2 - r, y2)
        lineTo(x + r, y2); quadTo(x, y2, x, y2 - r); lineTo(x, y + r); quadTo(x, y, x + r, y); close()
    }

    private fun PathBuilder.circle(cx: Float, cy: Float, r: Float) {
        moveTo(cx - r, cy); arcToRelative(r, r, 0f, true, true, 2 * r, 0f); arcToRelative(r, r, 0f, true, true, -2 * r, 0f); close()
    }

    private fun PathBuilder.seg(x1: Float, y1: Float, x2: Float, y2: Float) { moveTo(x1, y1); lineTo(x2, y2) }

    val ellipsisCircle = icon("ellipsisCircle") {
        stroke { circle(12f, 12f, 9f) }
        fill { circle(8f, 12f, 1.1f); circle(12f, 12f, 1.1f); circle(16f, 12f, 1.1f) }
    }
    val splitTwoByTwo = icon("splitTwoByTwo") { stroke { box(3.5f, 4f, 20.5f, 20f, 3f); seg(12f, 4f, 12f, 20f); seg(3.5f, 12f, 20.5f, 12f) } }
    val splitTwoByOne = icon("splitTwoByOne") { stroke { box(3.5f, 4f, 20.5f, 20f, 3f); seg(12f, 4f, 12f, 20f) } }
    val threeGroup = icon("threeGroup") {
        stroke { box(3.5f, 4f, 10.5f, 20f, 2f); box(13.5f, 4f, 20.5f, 10.5f, 2f); box(13.5f, 13.5f, 20.5f, 20f, 2f) }
    }
    val rectangleOnRectangle = icon("rectangleOnRectangle") {
        stroke { box(8.5f, 3.5f, 20.5f, 15.5f, 2.5f); box(3.5f, 8.5f, 15.5f, 20.5f, 2.5f) }
    }
    val plusRectangleOnRectangle = icon("plusRectangleOnRectangle") {
        stroke { box(8.5f, 3.5f, 20.5f, 15.5f, 2.5f); box(3.5f, 8.5f, 15.5f, 20.5f, 2.5f); seg(9.5f, 11.5f, 9.5f, 17.5f); seg(6.5f, 14.5f, 12.5f, 14.5f) }
    }
    val macwindow = icon("macwindow") {
        stroke { box(3.5f, 4.5f, 20.5f, 19.5f, 3f); seg(3.5f, 9f, 20.5f, 9f) }
        fill { circle(6.6f, 6.8f, 0.8f); circle(9.2f, 6.8f, 0.8f) }
    }
    val macwindowOnRectangle = icon("macwindowOnRectangle") {
        stroke { moveTo(7.5f, 7.5f); lineTo(7.5f, 5f); quadTo(7.5f, 3.5f, 9f, 3.5f); lineTo(19f, 3.5f); quadTo(20.5f, 3.5f, 20.5f, 5f); lineTo(20.5f, 13f); quadTo(20.5f, 14.5f, 19f, 14.5f); lineTo(17.5f, 14.5f) }
        stroke { box(3.5f, 8f, 17.5f, 20.5f, 2.5f); seg(3.5f, 12f, 17.5f, 12f) }
    }
    val displayTwo = icon("displayTwo") {
        stroke { box(2.5f, 5f, 14.5f, 15f, 2f); seg(8.5f, 15f, 8.5f, 19f); seg(5.5f, 19f, 11.5f, 19f); box(17f, 8f, 21.5f, 16f, 1.6f) }
    }
    val exclamationBubble = icon("exclamationBubble") {
        stroke { moveTo(6.5f, 4f); lineTo(17.5f, 4f); quadTo(20.5f, 4f, 20.5f, 7f); lineTo(20.5f, 12.5f); quadTo(20.5f, 15.5f, 17.5f, 15.5f); lineTo(11f, 15.5f); lineTo(6.5f, 19.5f); lineTo(6.5f, 15.5f); quadTo(3.5f, 15.5f, 3.5f, 12.5f); lineTo(3.5f, 7f); quadTo(3.5f, 4f, 6.5f, 4f); close() }
        stroke { seg(12f, 7.5f, 12f, 10.7f) }
        fill { circle(12f, 13f, 0.9f) }
    }
    val exclamationBubbleFilled = icon("exclamationBubbleFilled") {
        fill(evenOdd = true) {
            moveTo(6.5f, 3.5f); lineTo(17.5f, 3.5f); quadTo(21f, 3.5f, 21f, 7f); lineTo(21f, 12.5f); quadTo(21f, 16f, 17.5f, 16f); lineTo(11.2f, 16f); lineTo(6.5f, 20.2f); lineTo(6.5f, 16f)
            quadTo(3f, 16f, 3f, 12.5f); lineTo(3f, 7f); quadTo(3f, 3.5f, 6.5f, 3.5f); close()
            box(11.2f, 6.8f, 12.8f, 11f, 0.8f)
            circle(12f, 13.2f, 0.95f)
        }
    }
    val topThirdFilled = icon("topThirdFilled") {
        stroke { box(3.5f, 4f, 20.5f, 20f, 3f) }
        fill { moveTo(3.5f, 7f); quadTo(3.5f, 4f, 6.5f, 4f); lineTo(17.5f, 4f); quadTo(20.5f, 4f, 20.5f, 7f); lineTo(20.5f, 9.6f); lineTo(3.5f, 9.6f); close() }
    }
    val insetFilled = icon("insetFilled") {
        stroke { box(3.5f, 4f, 20.5f, 20f, 3f) }
        fill { box(6.5f, 7f, 17.5f, 17f, 1.5f) }
    }
    val squareDashed = icon("squareDashed") {
        stroke {
            seg(4f, 8f, 4f, 5.5f); quadTo(4f, 4f, 5.5f, 4f); lineTo(8f, 4f)
            seg(11f, 4f, 13f, 4f); seg(16f, 4f, 18.5f, 4f); quadTo(20f, 4f, 20f, 5.5f); lineTo(20f, 8f)
            seg(20f, 11f, 20f, 13f); seg(20f, 16f, 20f, 18.5f); quadTo(20f, 20f, 18.5f, 20f); lineTo(16f, 20f)
            seg(13f, 20f, 11f, 20f); seg(8f, 20f, 5.5f, 20f); quadTo(4f, 20f, 4f, 18.5f); lineTo(4f, 16f)
            seg(4f, 13f, 4f, 11f)
        }
    }
    val appSquare = icon("appSquare") { stroke { box(4f, 4f, 20f, 20f, 4.5f) } }
    val shift = icon("shift") { stroke { moveTo(12f, 3.8f); lineTo(20.2f, 12.6f); lineTo(15.6f, 12.6f); lineTo(15.6f, 19.5f); lineTo(8.4f, 19.5f); lineTo(8.4f, 12.6f); lineTo(3.8f, 12.6f); close() } }
    val shiftFilled = icon("shiftFilled") { fill { moveTo(12f, 3.8f); lineTo(20.2f, 12.6f); lineTo(15.6f, 12.6f); lineTo(15.6f, 19.5f); lineTo(8.4f, 19.5f); lineTo(8.4f, 12.6f); lineTo(3.8f, 12.6f); close() } }
    val menubarDock = icon("menubarDock") {
        stroke { box(3.5f, 4f, 20.5f, 20f, 3f); seg(3.5f, 8f, 20.5f, 8f); box(7.5f, 16f, 16.5f, 18f, 1f) }
    }
}
