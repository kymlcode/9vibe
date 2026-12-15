package cc.ninevibe.android.account

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * `OnboardingDotMatrixBackdrop` of the iPhone: a static halftone dot wave along the lower part of the onboarding canvas, in the mark's
 * violet (`#8B46F6` day, `#A15FFC` night), a 7.5 pt grid, starting at 56 percent of the height. Same arithmetic as the Swift `Canvas`.
 */
@Composable
fun OnboardingDotMatrixBackdrop(isLight: Boolean, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val spacing = 7.5.dp.toPx()
        val startY = size.height * 0.56f
        val spanY = max(1f, size.height - startY)
        val cols = ceil(size.width / spacing).toInt()
        val rows = ceil(spanY / spacing).toInt()
        val base = if (isLight) Color(139, 70, 246) else Color(161, 95, 252)
        for (r in 0..rows) {
            val y = startY + r * spacing
            val v = (y - startY) / spanY // 0 at the horizon, 1 at the bottom edge
            for (c in 0..cols) {
                val x = c * spacing
                val u = x / max(1f, size.width)
                // A gentle ridge peaking around the lower left and lower right.
                val wave = 0.52f + 0.24f * sin(u * PI.toFloat() * 2.15f + 0.55f) + 0.16f * cos(u * PI.toFloat() * 4.2f - 0.8f)
                val dist = v - (1f - wave) * 0.72f
                if (dist <= 0f) continue
                val fadeTop = min(1f, dist * 2.4f)
                val fadeBottom = max(0f, 1f - max(0f, (v - 0.82f) / 0.22f))
                val intensity = fadeTop * (0.35f + 0.65f * fadeBottom)
                val alpha = intensity * (if (isLight) 0.15f else 0.24f)
                if (alpha <= 0.012f) continue
                val radius = (0.85f + intensity * 1.15f).dp.toPx()
                drawCircle(base.copy(alpha = alpha), radius, Offset(x, y))
            }
        }
    }
}
