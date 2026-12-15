package cc.ninevibe.android.settings

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import cc.ninevibe.android.design.VibeMotion

/**
 * `T3PressableScaleStyle` of the iPhone's theme gallery: the pressed control shrinks to [scale] with `.spring(response: 0.2, dampingFraction: 0.78)`.
 * Returns the source to give the clickable and the modifier to draw the scale with.
 */
@Composable
internal fun rememberPressScale(scale: Float): Pair<MutableInteractionSource, Modifier> {
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val value by animateFloatAsState(if (pressed) scale else 1f, VibeMotion.pressSpring(), label = "pressScale")
    return source to Modifier.graphicsLayer { scaleX = value; scaleY = value }
}
