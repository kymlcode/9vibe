package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.animation.core.EaseInOut
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.zIndex
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChatBubble
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.transport.TerminalSession.AgentStatus

private val Terracotta = Color(217, 119, 87)
private val ClaudeRects = listOf(
    floatArrayOf(2f, 0f, 12f, 2f), floatArrayOf(2f, 2f, 2f, 2f), floatArrayOf(5f, 2f, 6f, 2f), floatArrayOf(12f, 2f, 2f, 2f),
    floatArrayOf(0f, 4f, 16f, 2f), floatArrayOf(2f, 6f, 12f, 2f),
    floatArrayOf(3f, 8f, 1f, 2f), floatArrayOf(5f, 8f, 1f, 2f), floatArrayOf(10f, 8f, 1f, 2f), floatArrayOf(12f, 8f, 1f, 2f),
)

private fun svgPath(d: String, evenOdd: Boolean = false): Path = PathParser().parsePathString(d).toPath().also { if (evenOdd) it.fillType = PathFillType.EvenOdd }

private val OpenAiPath by lazy { svgPath(AgentIconPaths.openAI, true) }
private val CursorPath by lazy { svgPath(AgentIconPaths.cursor) }
private val OpenCodeInnerPath by lazy { svgPath(AgentIconPaths.openCodeInner) }
private val OpenCodeOuterPath by lazy { svgPath(AgentIconPaths.openCodeOuter, true) }
private val GrokPrimaryPath by lazy { svgPath(AgentIconPaths.grokPrimary) }
private val GrokSecondaryPath by lazy { svgPath(AgentIconPaths.grokSecondary) }
private val GeminiPath by lazy { svgPath("M12 1C12 7.2 16.8 12 23 12C16.8 12 12 16.8 12 23C12 16.8 7.2 12 1 12C7.2 12 12 7.2 12 1Z") }

/** Draws [path], given in the box (x, y, w, h), scaled to fit this scope's square centred. */
private fun DrawScope.fitPath(path: Path, x: Float, y: Float, w: Float, h: Float, brush: Brush? = null, color: Color = Color.Black) {
    val s = minOf(size.width / w, size.height / h)
    withTransform({
        translate((size.width - w * s) / 2f - x * s, (size.height - h * s) / 2f - y * s)
        scale(s, s, Offset.Zero)
    }) { if (brush != null) drawPath(path, brush, style = Fill) else drawPath(path, color, style = Fill) }
}

/** The brand mark of an agent: the same marks and fallbacks as the iPhone's `AgentIconView`. */
@Composable
fun AgentIcon(brand: AgentBrand, size: Dp = 16.dp, modifier: Modifier = Modifier) {
    val dark = !Hub.colors.isLight
    // A logo is never mirrored in a right-to-left language.
    cc.ninevibe.android.look.KeepsLeftToRight { Box(modifier.size(size), contentAlignment = Alignment.Center) {
        when (brand) {
            AgentBrand.Claude -> Canvas(Modifier.size(size)) {
                val cell = minOf(this.size.width / 16f, this.size.height / 10f)
                val dx = (this.size.width - cell * 16) / 2f
                val dy = (this.size.height - cell * 10) / 2f
                for (r in ClaudeRects) drawRect(Terracotta, Offset(dx + r[0] * cell, dy + r[1] * cell), Size(r[2] * cell, r[3] * cell))
            }
            AgentBrand.Codex -> Canvas(Modifier.size(size)) { fitPath(OpenAiPath, 100f, 100f, 411f, 411f, color = if (dark) Color.White else Color.Black) }
            AgentBrand.Antigravity -> Image(painterResource(R.drawable.agent_antigravity), null, Modifier.size(size))
            AgentBrand.Cursor -> Canvas(Modifier.size(size)) { fitPath(CursorPath, 0f, 0f, 466.73f, 532.09f, color = if (dark) Color(0xFFEDECEC) else Color(0xFF26251E)) }
            AgentBrand.OpenCode -> Canvas(Modifier.size(size)) {
                fitPath(OpenCodeInnerPath, 0f, 0f, 32f, 40f, color = if (dark) Color(0xFF4B4646) else Color(0xFFCFCECD))
                fitPath(OpenCodeOuterPath, 0f, 0f, 32f, 40f, color = if (dark) Color(0xFFF1ECEC) else Color(0xFF211E1E))
            }
            AgentBrand.Grok -> Canvas(Modifier.size(size)) {
                val c = if (dark) Color(0xFFF5F5F5) else Color(0xFF0F0F0F)
                fitPath(GrokPrimaryPath, 0f, 0f, 24f, 24f, color = c)
                fitPath(GrokSecondaryPath, 0f, 0f, 24f, 24f, color = c)
            }
            AgentBrand.Gemini -> Canvas(Modifier.size(size)) {
                fitPath(GeminiPath, 0f, 0f, 24f, 24f, brush = Brush.linearGradient(listOf(Color(0xFF4285F4), Color(0xFF9B72CB), Color(0xFFD96570)), Offset.Zero, Offset(this.size.width, this.size.height)))
            }
            // KimiLogoView: a 4 pt rounded square, a "K" at a fixed 11 pt, black weight, rounded design
            AgentBrand.Kimi -> Box(Modifier.size(size).clip(ContinuousShape(4.dp)).background((if (dark) Color.White else Color.Black).copy(alpha = if (dark) 0.14f else 0.08f)), contentAlignment = Alignment.Center) {
                Text("K", style = sysFont(11f, FontWeight.Black), color = if (dark) Color.White else Color.Black, maxLines = 1, softWrap = false)
            }
            AgentBrand.Omp, AgentBrand.Pi, AgentBrand.Devin, AgentBrand.Hermes ->
                Icon(Icons.Default.AutoAwesome, null, tint = if (dark) Color.White.copy(alpha = 0.88f) else Color.Black.copy(alpha = 0.82f), modifier = Modifier.size(size * 0.76f))
            // TerminalBadge: a 4 pt rounded square at 0.14 with the terminal symbol at 9 pt bold
            AgentBrand.Terminal -> Box(Modifier.size(size).clip(ContinuousShape(4.dp)).background((if (dark) Color.White else Color.Black).copy(alpha = 0.14f)), contentAlignment = Alignment.Center) {
                SfIcon("apple.terminal", 9f, (if (dark) Color.White else Color.Black).copy(alpha = 0.9f))
            }
        }
    } }
}

/** Overlapping marks of the agents a terminal used (the first three that are not a shell): the first one is on top. */
@Composable
fun StackedAgentIcons(brands: List<AgentBrand>, size: Dp = 16.dp, maxVisible: Int = 3) {
    val agents = brands.filter { it != AgentBrand.Terminal }
    if (agents.size <= 1) { AgentIcon(agents.firstOrNull() ?: AgentBrand.Terminal, size); return }
    val visible = agents.take(maxVisible)
    val badge = maxOf(14f, size.value + 3f).dp
    val icon = maxOf(9f, size.value * 0.76f).dp
    val dark = !Hub.colors.isLight
    // HStack(spacing: -badge * 0.34); the circle, the mark, then the ring over them
    Row(horizontalArrangement = Arrangement.spacedBy(-(badge * 0.34f))) {
        visible.forEachIndexed { i, b ->
            Box(
                Modifier.zIndex((visible.size - i).toFloat()).size(badge).clip(CircleShape).background(if (dark) Color(0xFF1C1C1E) else Color.White)
                    .drawWithContent { drawContent(); drawCircle(if (dark) Color.White.copy(alpha = 0.2f) else Color.Black.copy(alpha = 0.12f), radius = this.size.minDimension / 2f - 0.55.dp.toPx(), style = androidx.compose.ui.graphics.drawscope.Stroke(1.1.dp.toPx())) },
                contentAlignment = Alignment.Center,
            ) { AgentIcon(b, icon) }
        }
    }
}

/** The live dot of a terminal; working pulses (the ring goes from 0.45 to 0.15 and from 0.85 to 1.2 times its size, 0.9 s, back and forth). */
@Composable
fun AgentStatusDot(state: AgentStatus.State?, size: Dp = 7.dp, hideWhenIdle: Boolean = false) {
    val s = state ?: AgentStatus.State.Idle
    if (hideWhenIdle && (s == AgentStatus.State.Idle || s == AgentStatus.State.Sleep)) return
    val c = Hub.colors
    val color = when (s) {
        AgentStatus.State.Working -> c.accent; AgentStatus.State.Blocked -> ConvColors.orange; AgentStatus.State.Done -> ConvColors.green
        AgentStatus.State.Sleep -> c.muted.copy(alpha = 0.6f); AgentStatus.State.Idle -> ConvColors.green
    }
    Box(Modifier.size(size), contentAlignment = Alignment.Center) {
        if (s == AgentStatus.State.Working) {
            val t = rememberInfiniteTransition(label = "pulse")
            val pulse by t.animateFloat(0f, 1f, infiniteRepeatable(tween(900, easing = EaseInOut), RepeatMode.Reverse), label = "p")
            Box(Modifier.requiredSize(size * 1.9f).scale(0.85f + 0.35f * pulse).clip(CircleShape).background(c.accent.copy(alpha = 0.45f - 0.30f * pulse)))
        }
        Box(Modifier.size(size).clip(CircleShape).background(color))
    }
}

/** The state of an agent in words: shown for working, needs input and done. */
@Composable
fun AgentStatusBadge(state: AgentStatus.State?, compact: Boolean = true) {
    val st = state ?: return
    if (st != AgentStatus.State.Working && st != AgentStatus.State.Blocked && st != AgentStatus.State.Done) return
    val c = Hub.colors
    val tint = when (st) { AgentStatus.State.Working -> c.accent; AgentStatus.State.Blocked -> ConvColors.orange; else -> ConvColors.green }
    val label = when (st) {
        AgentStatus.State.Working -> androidx.compose.ui.res.stringResource(R.string.cv_agent_working)
        AgentStatus.State.Blocked -> androidx.compose.ui.res.stringResource(R.string.cv_agent_needs_input)
        else -> androidx.compose.ui.res.stringResource(R.string.cv_agent_done)
    }
    val icon = when (st) { AgentStatus.State.Working -> "sparkles"; AgentStatus.State.Blocked -> "exclamationmark.bubble.fill"; else -> "checkmark.circle.fill" }
    Row(
        Modifier.clip(CircleShape).background(tint.copy(alpha = 0.14f)).border(0.6.dp, tint.copy(alpha = 0.35f), CircleShape)
            .padding(horizontal = if (compact) 6.dp else 7.5.dp, vertical = if (compact) 2.dp else 3.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.5.dp),
    ) {
        SfIcon(icon, if (compact) 8.5f else 9.5f, tint)
        Text(label, style = sysFont(if (compact) 9.5f else 10.5f, FontWeight.SemiBold), color = tint, maxLines = 1, softWrap = false)
    }
}
