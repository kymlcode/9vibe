package cc.ninevibe.android.ui

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawOutline
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.TaoMark
import cc.ninevibe.android.design.VibeBrand

/** The small coloured dot that says how a link is. */
@Composable
fun StatusDot(tone: Tone, size: Dp = 7.dp) {
    Box(Modifier.size(size).clip(CircleShape).background(CalmStatus.color(tone, Hub.colors)))
}

/**
 * A small rounded capsule button (Close all, History, the computer picker): `HStack(spacing: 3)` of a symbol and a 10.5 semibold label,
 * padding 7 by 3.5, an elevated fill and a 0.7 border; the active look is the accent at 14 percent with a 45 percent border.
 */
@Composable
fun Pill(
    text: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    active: Boolean = false,
    fontSize: Float = 10.5f,
    dot: Tone? = null,
    padH: Float = 7f,
    padV: Float = 3.5f,
    activeBorderAlpha: Float = 0.45f,
    onClick: () -> Unit,
) {
    val c = Hub.colors
    val fg = if (active) c.accent else c.muted
    Row(
        modifier.clip(CircleShape)
            .background(if (active) c.accent.copy(alpha = 0.14f) else c.elevated)
            .border(BorderStroke(0.7.dp, if (active) c.accent.copy(alpha = activeBorderAlpha) else c.border), CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = padH.dp, vertical = padV.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        dot?.let { StatusDot(it, 7.dp); Spacer(Modifier.width(6.dp)) }
        icon?.let { Icon(it, null, tint = fg, modifier = Modifier.size((fontSize * 1.15f).dp)); Spacer(Modifier.width(3.dp)) }
        Text(text, style = ts(fontSize, fg, FontWeight.SemiBold), maxLines = 1)
    }
}

/** A rounded elevated card with the thin border the iPhone uses for its status cards (`RoundedRectangle(cornerRadius: 11, .continuous)`, 0.9). */
fun Modifier.hubCard(c: HubColors, radius: Dp = 11.dp): Modifier =
    this.clip(ContinuousShape(radius)).background(c.elevated).border(BorderStroke(0.9.dp, c.border), ContinuousShape(radius))

val Color.dim: Color get() = copy(alpha = 0.5f)

// The 2-step onboarding strip and the connect-computer illustration (HomeHubView.swift: `onboardingProgressStrip`,
// `PixelOnboardingStepGlyph`, `HostLinkIllustrationView`).

/** The 7 by 7 pixel tile of an onboarding step: a check when done, the stepped TAO glyph when active, the numeral otherwise. */
@Composable
fun PixelOnboardingStepGlyph(step: Int, completed: Boolean, active: Boolean, modifier: Modifier = Modifier.size(18.dp)) {
    val c = Hub.colors
    val isLight = c.isLight
    val accent = if (isLight) VibeBrand.purpleOnLight else VibeBrand.purpleOnDark
    val tileFill = when {
        active -> if (isLight) Color(20 / 255f, 21 / 255f, 27 / 255f) else Color.White.copy(alpha = 0.10f)
        completed -> c.foreground.copy(alpha = if (isLight) 0.06f else 0.08f)
        else -> Color.Transparent
    }
    val tileBorder = if (active) accent.copy(alpha = if (isLight) 0.45f else 0.55f) else c.border.copy(alpha = if (isLight) 0.7f else 0.75f)
    val shape = ContinuousShape(5.dp)
    Box(modifier.clip(shape).background(tileFill).border(BorderStroke(0.75.dp, tileBorder), shape)) {
        Canvas(Modifier.matchParentSize()) {
            val px = 1.65.dp.toPx()
            val ox = (size.width - 7 * px) / 2
            val oy = (size.height - 7 * px) / 2
            fun dot(col: Int, row: Int, color: Color) = drawRect(color, Offset(ox + col * px, oy + row * px), Size(px, px))
            when {
                completed -> {
                    val check = c.foreground.copy(alpha = if (isLight) 0.72f else 0.78f)
                    listOf(1 to 3, 2 to 4, 3 to 5, 4 to 4, 5 to 3, 6 to 2).forEach { (x, y) -> dot(x, y, check) }
                }
                active -> {
                    val ink = if (isLight) Color.White else c.foreground
                    listOf(1 to 5, 2 to 4, 3 to 3, 4 to 3, 4 to 4, 4 to 5).forEach { (x, y) -> dot(x, y, ink) }
                    listOf(5 to 1, 6 to 1, 5 to 2, 6 to 2).forEach { (x, y) -> dot(x, y, accent) }
                }
                else -> {
                    val ink = c.muted.copy(alpha = 0.65f)
                    val pts = if (step == 1) listOf(3 to 1, 2 to 2, 3 to 2, 3 to 3, 3 to 4, 2 to 5, 3 to 5, 4 to 5)
                    else listOf(2 to 1, 3 to 1, 4 to 1, 4 to 2, 3 to 3, 2 to 4, 2 to 5, 3 to 5, 4 to 5)
                    pts.forEach { (x, y) -> dot(x, y, ink) }
                }
            }
        }
    }
}

/** The capsule above the install card: "Sign in", a three-pixel dotted connector, "Connect computer". */
@Composable
fun OnboardingProgressStrip(signedIn: Boolean, hasComputers: Boolean, signInLabel: String, connectLabel: String, modifier: Modifier = Modifier) {
    val c = Hub.colors
    val dotColor = if (signedIn) c.foreground.copy(alpha = 0.28f) else c.border
    Row(
        modifier.clip(CircleShape).background(c.elevated.copy(alpha = if (c.isLight) 0.90f else 0.78f))
            .border(BorderStroke(0.6.dp, c.border.copy(alpha = if (c.isLight) 0.55f else 0.68f)), CircleShape)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        StepBadge(1, signInLabel, completed = signedIn, active = !signedIn)
        Spacer(Modifier.width(10.dp))
        repeat(3) { i -> if (i > 0) Spacer(Modifier.width(3.dp)); Box(Modifier.size(2.dp).background(dotColor)) }
        Spacer(Modifier.width(10.dp))
        StepBadge(2, connectLabel, completed = hasComputers, active = signedIn)
    }
}

@Composable
private fun StepBadge(step: Int, title: String, completed: Boolean, active: Boolean) {
    val c = Hub.colors
    Row(verticalAlignment = Alignment.CenterVertically) {
        PixelOnboardingStepGlyph(step, completed, active)
        Spacer(Modifier.width(7.dp))
        Text(title, style = cc.ninevibe.android.design.VibeType.caption.with(if (active) c.foreground else c.muted, if (active) FontWeight.SemiBold else FontWeight.Medium), maxLines = 1)
    }
}

/**
 * The Mac, the encrypted dashed link with its travelling pulse, and the phone, with the TAO mark badge in the middle (112 dp high on
 * the iPhone). The silhouettes are drawn from the same coordinates as the iPhone's `Canvas`.
 */
@Composable
fun HostLinkIllustration(modifier: Modifier = Modifier) {
    val c = Hub.colors
    val isLight = c.isLight
    val accent = c.accent
    val pulse by rememberInfiniteTransition(label = "hostlink").animateFloat(0f, 1f, infiniteRepeatable(tween(2400, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "pulse")
    Box(modifier.fillMaxWidth().height(112.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.matchParentSize()) {
            val cx = size.width / 2
            val cy = size.height / 2
            val spacing = 14.dp.toPx()
            val cols = 15
            val rows = 6
            val startX = cx - (cols - 1) * spacing / 2
            val startY = cy - (rows - 1) * spacing / 2
            for (r in 0 until rows) for (col in 0 until cols) {
                val px = startX + col * spacing
                val py = startY + r * spacing
                val dx = (px - cx) / (size.width * 0.44f)
                val dy = (py - cy) / (size.height * 0.52f)
                val falloff = maxOf(0f, 1f - (dx * dx + dy * dy))
                if (falloff <= 0.08f) continue
                drawCircle(c.foreground.copy(alpha = (if (isLight) 0.10f else 0.14f) * falloff), 0.9.dp.toPx(), Offset(px, py))
            }
            val macCx = cx - 78.dp.toPx()
            val phoneCx = cx + 78.dp.toPx()
            val linkStart = macCx + 36.dp.toPx()
            val linkEnd = phoneCx - 20.dp.toPx()
            drawLine(c.border.copy(alpha = if (isLight) 0.9f else 0.85f), Offset(linkStart, cy), Offset(linkEnd, cy), 1.2.dp.toPx(), StrokeCap.Round,
                PathEffect.dashPathEffect(floatArrayOf(3.5.dp.toPx(), 4.5.dp.toPx())))
            val fill = if (isLight) Color.White else c.foreground.copy(alpha = 0.05f)
            val line = c.foreground.copy(alpha = 0.84f)
            // The Mac: screen, slim base, prompt.
            val sw = 54.dp.toPx(); val sh = 36.dp.toPx()
            val sx = macCx - sw / 2; val sy = cy - sh / 2 - 2.dp.toPx()
            continuousBox(sx, sy, sw, sh, 6.dp, fill, line, 1.6.dp.toPx())
            val baseY = sy + sh + 4.dp.toPx()
            drawLine(c.foreground.copy(alpha = 0.65f), Offset(macCx - sw / 2 - 6.dp.toPx(), baseY), Offset(macCx + sw / 2 + 6.dp.toPx(), baseY), 2.dp.toPx(), StrokeCap.Round)
            val px0 = sx + 11.dp.toPx(); val py0 = sy + 13.dp.toPx()
            val chevron = androidx.compose.ui.graphics.Path().apply {
                moveTo(px0, py0); lineTo(px0 + 4.5.dp.toPx(), py0 + 3.8.dp.toPx()); lineTo(px0, py0 + 7.6.dp.toPx())
            }
            drawPath(chevron, accent, style = Stroke(1.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
            drawLine(c.foreground.copy(alpha = 0.5f), Offset(px0 + 8.dp.toPx(), py0 + 7.6.dp.toPx()), Offset(px0 + 14.dp.toPx(), py0 + 7.6.dp.toPx()), 1.5.dp.toPx(), StrokeCap.Round)
            drawLine(c.muted.copy(alpha = 0.45f), Offset(px0, py0 + 13.5.dp.toPx()), Offset(px0 + 22.dp.toPx(), py0 + 13.5.dp.toPx()), 1.4.dp.toPx(), StrokeCap.Round)
            // The phone: body, island, three lines.
            val pw = 28.dp.toPx(); val ph = 46.dp.toPx()
            val pLeft = phoneCx - pw / 2; val pTop = cy - ph / 2
            continuousBox(pLeft, pTop, pw, ph, 7.dp, fill, line, 1.6.dp.toPx())
            drawRoundRect(c.foreground.copy(alpha = 0.45f), Offset(phoneCx - 4.5.dp.toPx(), pTop + 4.5.dp.toPx()), Size(9.dp.toPx(), 2.4.dp.toPx()), CornerRadius(1.2.dp.toPx()))
            for (row in 0 until 3) {
                val y = pTop + 15.dp.toPx() + row * 7.dp.toPx()
                val w = (if (row == 0) 11 else if (row == 1) 15 else 9).dp.toPx()
                drawLine(if (row == 0) accent.copy(alpha = 0.9f) else c.muted.copy(alpha = 0.45f), Offset(pLeft + 6.dp.toPx(), y), Offset(pLeft + 6.dp.toPx() + w, y), 1.4.dp.toPx(), StrokeCap.Round)
            }
        }
        // The travelling pulse: x runs -38 to 54 and the opacity 0.35 to 0.92, as on the iPhone.
        Box(Modifier.offset(x = (-38 + 92 * pulse).dp).alpha(0.35f + 0.57f * pulse).size(14.dp), contentAlignment = Alignment.Center) {
            Box(Modifier.size(14.dp).clip(CircleShape).background(accent.copy(alpha = 0.20f)))
            Box(Modifier.size(5.2.dp).clip(CircleShape).background(accent))
        }
        // The hub badge: the TAO mark in a 32 dp disc.
        Box(
            Modifier.size(32.dp).clip(CircleShape).background(if (isLight) Color.White else Color(22 / 255f, 22 / 255f, 26 / 255f))
                .border(BorderStroke(1.dp, c.border.copy(alpha = if (isLight) 0.85f else 0.9f)), CircleShape),
            contentAlignment = Alignment.Center,
        ) { TaoMark(isLight, 17.dp) }
    }
}

private fun DrawScope.continuousBox(x: Float, y: Float, w: Float, h: Float, radius: Dp, fill: Color, line: Color, strokeWidth: Float) {
    val outline = ContinuousShape(radius).createOutline(Size(w, h), LayoutDirection.Ltr, this)
    translate(x, y) {
        drawOutline(outline, fill)
        drawOutline(outline, line, style = Stroke(strokeWidth, cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}
