package cc.ninevibe.android.conversation

import androidx.compose.foundation.BorderStroke
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.ui.draw.drawBehind
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.FormatQuote
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.hubCard
import cc.ninevibe.conversation.TimelineEntry
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.delay

/** What the person cited: the entry, which text block of it, and the exact words. */
class CitePick(val entryId: String, val blockIndex: Int, val selection: Selection)

internal const val GuiFontSize = 15f

/**
 * The yellow flash of a cited entry after its chip was tapped (the iPhone's `triggerHighlightPulse`): up to three peaks, then
 * it fades. [nonce] 0 means no highlight; a new value plays it again.
 */
@Composable
internal fun rememberPulse(nonce: Int, peaks: FloatArray, holdMs: Long): androidx.compose.runtime.State<Float> {
    val alpha = remember { Animatable(0f) }
    LaunchedEffect(nonce) {
        if (nonce == 0) return@LaunchedEffect
        alpha.animateTo(peaks[0], tween(320))
        if (peaks.size == 3) {
            delay(340); alpha.animateTo(peaks[1], tween(280))
            delay(300); alpha.animateTo(peaks[2], tween(320))
        }
        delay(holdMs)
        alpha.animateTo(0f, tween(450, easing = LinearOutSlowInEasing))
    }
    return alpha.asState()
}

private val BubblePulse = floatArrayOf(0.40f, 0.12f, 0.38f)
private val MessagePulse = floatArrayOf(0.32f, 0.08f, 0.30f)
private val BlockPulse = floatArrayOf(0.35f)

private fun Modifier.pulse(state: androidx.compose.runtime.State<Float>): Modifier =
    drawBehind { val a = state.value; if (a > 0f) drawRect(Color.Yellow.copy(alpha = a)) }

/** One row of the conversation (the iPhone's `IOSTimelineEntryView`). [highlight] is the nonce of a cited-chip tap on this entry. */
@Composable
fun TimelineEntryView(entry: TimelineEntry, onCite: (CitePick) -> Unit, onOpenImage: (String) -> Unit = {}, highlight: Int = 0) {
    when (entry) {
        is TimelineEntry.Message -> {
            val item = entry.item
            when (item.role) {
                TranscriptItem.Role.User -> UserBubble(item.text, pending = false, highlight = highlight, onCite = { onCite(CitePick(entry.id, 0, Selection(it.text, it.start, it.length, it.prefix, it.suffix))) })
                TranscriptItem.Role.Assistant -> AssistantMessage(item.text, highlight) { block, sel -> onCite(CitePick(entry.id, block, sel)) }
                TranscriptItem.Role.Thinking -> ThinkingBlock(item.text) { onCite(CitePick(entry.id, 0, it)) }
                TranscriptItem.Role.Terminal -> TerminalBlock(item.title, item.text, highlight) { onCite(CitePick(entry.id, 0, it)) }
                TranscriptItem.Role.Tool -> ToolGroup(listOf(item))
            }
        }
        is TimelineEntry.Tools -> ToolGroup(entry.items)
        // Only the desktop's activity feed makes these (ConversationStyle); the phone shows nothing for them, like the iPhone.
        is TimelineEntry.WorkLog, is TimelineEntry.Plan -> {}
    }
}

@Composable
fun UserBubble(text: String, pending: Boolean, onCite: ((Selection) -> Unit)?, highlight: Int = 0) {
    val c = Hub.colors
    val pulse = rememberPulse(highlight, BubblePulse, 1500)
    var copied by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(copied) { if (copied) { delay(1200); copied = false } }
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End) {
        Box(
            Modifier.padding(start = 28.dp).clip(RoundedCornerShape(16.dp)).background(c.elevated.copy(alpha = if (pending) 0.55f else 1f)).pulse(pulse)
                .border(0.7.dp, c.border.copy(alpha = 0.65f), RoundedCornerShape(16.dp)).padding(horizontal = 13.dp, vertical = 9.dp),
        ) {
            SelectableText(text, if (pending) c.muted else c.foreground, GuiFontSize, citeLabel = if (pending) null else stringResource(R.string.cv_cite), onCite = onCite)
        }
        Spacer(Modifier.height(4.dp))
        if (pending) {
            Text(stringResource(R.string.cv_sent_waiting), fontSize = 11.sp, color = c.muted)
        } else {
            Row(Modifier.padding(end = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SmallAction(if (copied) Icons.Default.Check else Icons.Default.ContentCopy, stringResource(if (copied) R.string.cv_copied else R.string.cv_copy), if (copied) Color(0xFF34C759) else c.muted) {
                    clipboard.setText(AnnotatedString(text)); copied = true
                }
                if (onCite != null) SmallAction(Icons.Default.FormatQuote, stringResource(R.string.cv_cite), c.muted) { onCite(Selection(text, 0, text.length, "", "")) }
            }
        }
    }
}

@Composable
internal fun SmallAction(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, tint: Color, onClick: () -> Unit) {
    Row(Modifier.clip(RoundedCornerShape(6.dp)).clickable(onClick = onClick).padding(horizontal = 3.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(11.dp))
        Spacer(Modifier.width(3.dp))
        Text(label, fontSize = 11.sp, color = tint)
    }
}

@Composable
fun AssistantMessage(text: String, highlight: Int = 0, onCite: (Int, Selection) -> Unit) {
    val c = Hub.colors
    val pulse = rememberPulse(highlight, MessagePulse, 1500)
    val blocks = remember(text) { Markdown.blocks(text) }
    val codeBg = c.foreground.copy(alpha = 0.1f).let { android.graphics.Color.argb((it.alpha * 255).toInt(), (it.red * 255).toInt(), (it.green * 255).toInt(), (it.blue * 255).toInt()) }
    val link = c.accent.toArgb()
    val muted = c.muted.toArgb()
    val cite = stringResource(R.string.cv_cite)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).pulse(pulse).padding(horizontal = 4.dp, vertical = 3.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        blocks.forEachIndexed { index, block ->
            when (block) {
                is MdBlock.Text -> {
                    val spans = remember(block.source, c.isLight) { Markdown.spannable(block.source, codeBg, link, muted) }
                    SelectableText(spans, c.foreground, GuiFontSize, Modifier.fillMaxWidth(), citeLabel = cite, onCite = { onCite(index, it) })
                }
                is MdBlock.Code -> CodeCard(block.language, block.code) { onCite(index, it) }
            }
        }
    }
}

@Composable
fun CodeCard(language: String, code: String, onCite: (Selection) -> Unit) {
    val c = Hub.colors
    var copied by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(copied) { if (copied) { delay(1200); copied = false } }
    cc.ninevibe.android.look.KeepsLeftToRight { Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(9.dp)).background(c.surface).border(0.7.dp, c.border, RoundedCornerShape(9.dp))) {
        Row(Modifier.fillMaxWidth().background(c.elevated.copy(alpha = 0.6f)).padding(horizontal = 10.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(language.ifEmpty { "code" }, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.weight(1f))
            SmallAction(Icons.Default.FormatQuote, stringResource(R.string.cv_cite), c.muted) { onCite(Selection(code, 0, code.length, "", "")) }
            Spacer(Modifier.width(6.dp))
            SmallAction(if (copied) Icons.Default.Check else Icons.Default.ContentCopy, stringResource(if (copied) R.string.cv_copied else R.string.cv_copy), if (copied) Color(0xFF34C759) else c.muted) {
                clipboard.setText(AnnotatedString(code)); copied = true
            }
        }
        Box(Modifier.horizontalScroll(rememberScrollState()).padding(10.dp)) {
            Text(code, fontFamily = FontFamily.Monospace, fontSize = (GuiFontSize - 2.5f).sp, color = c.foreground, softWrap = false)
        }
    } }
}

@Composable
fun ThinkingBlock(text: String, onCite: (Selection) -> Unit) {
    val c = Hub.colors
    var expanded by remember { mutableStateOf(false) }
    val size = maxOf(10.5f, GuiFontSize - 1.5f)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.clickable { expanded = !expanded }, verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.AutoAwesome, null, tint = c.muted, modifier = Modifier.size(11.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.cv_thought), fontSize = size.sp, fontWeight = FontWeight.Medium, color = c.muted)
            Spacer(Modifier.width(6.dp))
            Icon(if (expanded) Icons.Default.KeyboardArrowDown else Icons.Default.KeyboardArrowRight, null, tint = c.muted.copy(alpha = 0.75f), modifier = Modifier.size(12.dp))
        }
        if (expanded) {
            Row(Modifier.padding(start = 4.dp)) {
                Box(Modifier.width(1.5.dp).height(20.dp).background(c.border))
                Spacer(Modifier.width(10.dp))
                SelectableText(text, c.muted, size, Modifier.fillMaxWidth(), citeLabel = stringResource(R.string.cv_cite), onCite = onCite)
            }
        }
    }
}

private fun toolSymbol(first: String?) = (first ?: "").lowercase().let {
    when {
        it.contains("read") || it.contains("view") -> Icons.Default.Description
        it.contains("edit") || it.contains("write") -> Icons.Default.Edit
        it.contains("bash") || it.contains("run") || it.contains("shell") -> Icons.Default.Terminal
        it.contains("search") || it.contains("grep") || it.contains("glob") -> Icons.Default.Search
        else -> Icons.Default.Build
    }
}

@Composable
fun ToolGroup(items: List<TranscriptItem>) {
    val c = Hub.colors
    var expanded by remember { mutableStateOf(false) }
    val labelSize = maxOf(10.5f, GuiFontSize - 1.5f)
    val names = items.mapNotNull { it.title }.distinct().take(4).joinToString(", ")
    val summary = if (items.size == 1) "${names.ifEmpty { stringResource(R.string.cv_tool) }}: ${items[0].text.take(70)}" else stringResource(R.string.cv_steps_summary, items.size, names)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.clickable { expanded = !expanded }.padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(toolSymbol(items.firstOrNull()?.title), null, tint = c.muted, modifier = Modifier.size(12.dp))
            Spacer(Modifier.width(6.dp))
            Text(summary, fontSize = labelSize.sp, fontWeight = FontWeight.Medium, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            Spacer(Modifier.width(6.dp))
            Icon(if (expanded) Icons.Default.KeyboardArrowDown else Icons.Default.KeyboardArrowRight, null, tint = c.muted.copy(alpha = 0.75f), modifier = Modifier.size(12.dp))
        }
        if (expanded) Row(Modifier.padding(start = 6.dp)) {
            Box(Modifier.width(1.5.dp).height(1.dp).background(c.border))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) { items.forEach { ToolStep(it) } }
        }
    }
}

@Composable
private fun ToolStep(item: TranscriptItem) {
    val c = Hub.colors
    var detail by remember { mutableStateOf(false) }
    val size = maxOf(10f, GuiFontSize - 2.5f)
    val statusTint = when (item.status) { "error" -> Color(0xFFFF3B30); "running" -> c.accent; else -> c.foreground.copy(alpha = 0.88f) }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(item.title ?: "tool", fontFamily = FontFamily.Monospace, fontSize = size.sp, fontWeight = FontWeight.SemiBold, color = statusTint)
            Text(item.text, fontFamily = FontFamily.Monospace, fontSize = size.sp, color = c.muted, maxLines = if (detail) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        }
        if (!item.detail.isNullOrEmpty()) {
            Text(stringResource(if (detail) R.string.cv_hide_output else R.string.cv_show_output), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = c.accent, modifier = Modifier.clickable { detail = !detail })
            if (detail) Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(c.surface).padding(8.dp)) {
                SelectableText(item.detail!!, c.muted, maxOf(9.5f, GuiFontSize - 3f), monospace = true, lineSpacingExtra = 1.5f)
            }
        }
    }
}

@Composable
fun TerminalBlock(title: String?, text: String, highlight: Int = 0, onCite: (Selection) -> Unit) {
    val c = Hub.colors
    val pulse = rememberPulse(highlight, BlockPulse, 1600)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(9.dp)).background(c.surface).pulse(pulse).border(BorderStroke(0.7.dp, c.border), RoundedCornerShape(9.dp)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (title != null) Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.weight(1f))
            Icon(Icons.Default.FormatQuote, stringResource(R.string.cv_cite), tint = c.muted, modifier = Modifier.size(14.dp).clickable { onCite(Selection(text, 0, text.length, "", "")) })
        }
        SelectableText(text, c.foreground, maxOf(10f, GuiFontSize - 2f), monospace = true, lineSpacingExtra = 2f, citeLabel = stringResource(R.string.cv_cite), onCite = onCite)
    }
}

/** "Working…" with the agent's own message and how long it has been at it. */
@Composable
fun WorkingRow(message: String?, since: Double?) {
    val c = Hub.colors
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(since) { while (true) { now = System.currentTimeMillis(); delay(1000) } }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        cc.ninevibe.android.ui.GeometricLoader(16.dp, c.accent)
        Text(message ?: stringResource(R.string.cv_working), fontSize = 14.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        if (since != null && since > 0) {
            val startMs = if (since > 1e11) since else since * 1000
            val secs = ((now - startMs) / 1000).toLong().coerceAtLeast(0)
            Text("%d:%02d".format(secs / 60, secs % 60), fontSize = 12.sp, fontFamily = FontFamily.Monospace, color = c.muted.copy(alpha = 0.8f))
        }
    }
}
