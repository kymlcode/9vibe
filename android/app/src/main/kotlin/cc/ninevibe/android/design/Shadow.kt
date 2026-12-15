package cc.ninevibe.android.design

import android.os.Build
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.unit.dp

/**
 * SwiftUI's `.shadow(color:radius:x:y:)`: a blurred copy of the shape, offset, under the content. The iPhone's radius is the blur
 * radius (a Gaussian of sigma radius / 2); Android's shadow layer takes the radius of its own blur, converted below. Android 8.0 and 8.1
 * cannot draw a shadow layer under non-text content in hardware, so there the system's elevation shadow stands in.
 */
fun Modifier.vibeShadow(spec: VibeShadowSpec, isLight: Boolean, shape: Shape): Modifier {
    val color = if (isLight) spec.light else spec.dark
    if (color.alpha == 0f) return this
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return shadow((spec.radius / 3).coerceAtLeast(1.dp), shape, clip = false)
    return drawBehind {
        val blur = (spec.radius.toPx() * 0.866f - 0.866f).coerceAtLeast(0.5f)
        val paint = android.graphics.Paint().apply {
            isAntiAlias = true
            this.color = android.graphics.Color.TRANSPARENT
            setShadowLayer(blur, spec.x.toPx(), spec.y.toPx(), color.toArgb())
        }
        // The shape is drawn once with the shadow layer under the content; its own (transparent) fill does not show.
        val path = Path().apply {
            when (val outline = shape.createOutline(size, layoutDirection, this@drawBehind)) {
                is Outline.Generic -> addPath(outline.path)
                is Outline.Rounded -> addRoundRect(outline.roundRect)
                is Outline.Rectangle -> addRect(outline.rect)
            }
        }
        drawIntoCanvas { it.nativeCanvas.drawPath(path.asAndroidPath(), paint) }
    }
}
