package cc.ninevibe.android.account

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.graphicsLayer
import cc.ninevibe.android.design.VibeMotion

/**
 * `WelcomePillButtonStyle` of the iPhone: a pressed pill scales to 0.98 and fades to 0.90 with `.spring(response: 0.2, dampingFraction: 0.78)`,
 * and has no ripple. A drop-in for `clickable`.
 */
fun Modifier.pillClickable(enabled: Boolean = true, onClick: () -> Unit): Modifier = composed {
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) VibeMotion.PILL_PRESSED_SCALE else 1f, VibeMotion.pressSpring(), label = "pillScale")
    val alpha by animateFloatAsState(if (pressed) VibeMotion.PILL_PRESSED_ALPHA else 1f, VibeMotion.pressSpring(), label = "pillAlpha")
    this.graphicsLayer { scaleX = scale; scaleY = scale; this.alpha = alpha }.clickable(source, null, enabled = enabled, onClick = onClick)
}
