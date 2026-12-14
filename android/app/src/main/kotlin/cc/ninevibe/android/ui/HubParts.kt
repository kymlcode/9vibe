package cc.ninevibe.android.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** The small coloured dot that says how a link is. */
@Composable
fun StatusDot(tone: Tone, size: Dp = 7.dp) {
    Box(Modifier.size(size).clip(CircleShape).background(CalmStatus.color(tone, Hub.colors)))
}

/** A small rounded capsule button (Close all, History, the computer picker). */
@Composable
fun Pill(
    text: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    active: Boolean = false,
    fontSize: Float = 10.5f,
    dot: Tone? = null,
    onClick: () -> Unit,
) {
    val c = Hub.colors
    val fg = if (active) c.accent else c.muted
    Row(
        modifier.clip(CircleShape)
            .background(if (active) c.accent.copy(alpha = 0.14f) else c.elevated)
            .border(BorderStroke(0.7.dp, if (active) c.accent.copy(alpha = 0.45f) else c.border), CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        dot?.let { StatusDot(it, 6.dp); Spacer(Modifier.width(4.dp)) }
        icon?.let { Icon(it, null, tint = fg, modifier = Modifier.size(12.dp)); Spacer(Modifier.width(3.dp)) }
        Text(text, fontSize = fontSize.sp, fontWeight = FontWeight.SemiBold, color = fg, maxLines = 1)
    }
}

/** A rounded elevated card with the thin border the iPhone uses for its status cards. */
fun Modifier.hubCard(c: HubColors, radius: Dp = 11.dp): Modifier =
    this.clip(RoundedCornerShape(radius)).background(c.elevated).border(BorderStroke(0.9.dp, c.border), RoundedCornerShape(radius))

val Color.dim: Color get() = copy(alpha = 0.5f)
