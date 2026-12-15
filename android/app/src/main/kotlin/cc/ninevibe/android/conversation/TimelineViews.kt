package cc.ninevibe.android.conversation

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.tabular
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.conversation.TimelineEntry
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.delay

/** What the person cited: the entry, which text block of it, and the exact words. */
class CitePick(val entryId: String, val blockIndex: Int, val selection: Selection)

/**
 * The yellow flash of a cited entry after its chip was tapped (the iPhone's `triggerHighlightPulse`): up to three peaks, then
 * it fades. [nonce] 0 means no highlight; a new value plays it again.
 */
@Composable
internal fun rememberPulse(nonce: Int, peaks: FloatArray, holdMs: Long): State<Float> {
    val alpha = remember { Animatable(0f) }
    LaunchedEffect(nonce) {
        if (nonce == 0) return@LaunchedEffect
        alpha.animateTo(peaks[0], tween(320, easing = EaseInOut))
        if (peaks.size == 3) {
            delay(340); alpha.animateTo(peaks[1], tween(280, easing = EaseInOut))
            delay(300); alpha.animateTo(peaks[2], tween(320, easing = EaseInOut))
        }
        delay(holdMs)
        alpha.animateTo(0f, tween(450, easing = LinearOutSlowInEasing))
    }
    return alpha.asState()
}

private val BubblePulse = floatArrayOf(0.40f, 0.12f, 0.38f)
private val MessagePulse = floatArrayOf(0.32f, 0.08f, 0.30f)
private val BlockPulse = floatArrayOf(0.35f)

@Composable
private fun Modifier.pulse(state: State<Float>): Modifier {
    val yellow = ConvColors.yellow
    return drawBehind { val a = state.value; if (a > 0f) drawRect(yellow.copy(alpha = a)) }
}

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

/** The Copy and Cite buttons under a message: an icon of the given point size and `.caption2` text, 3 pt apart, no padding of their own. */
@Composable
internal fun SmallAction(sf: String, iconSize: Float, label: String, tint: Color, onClick: () -> Unit) {
    Row(Modifier.clickable(onClick = onClick), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        SfIcon(sf, iconSize, tint)
        Text(label, style = VibeType.caption2, color = tint)
    }
}

@Composable
fun UserBubble(text: String, pending: Boolean, onCite: ((Selection) -> Unit)?, highlight: Int = 0) {
    val c = Hub.colors
    val compact = LocalConversationCompact.current
    val pulse = rememberPulse(highlight, BubblePulse, 1500)
    var copied by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(copied) { if (copied) { delay(1200); copied = false } }
    val shape = ContinuousShape(16.dp)
    // HStack { Spacer(minLength: compact ? 20 : 44); VStack(alignment: .trailing, spacing: 4) { ... } }
    Column(Modifier.fillMaxWidth().padding(start = if (compact) 20.dp else 44.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Box(
            Modifier.clip(shape).background(c.elevated.copy(alpha = if (pending) 0.55f else 1f)).pulse(pulse)
                .border(0.7.dp, c.border.copy(alpha = 0.65f), shape).padding(horizontal = 13.dp, vertical = 9.dp),
        ) {
            SelectableText(text, if (pending) c.muted else c.foreground, conversationFontSize, lineSpacingExtra = 2.5f, citeLabel = if (pending) null else stringResource(R.string.cv_cite), onCite = onCite)
        }
        if (pending) {
            Text(stringResource(R.string.cv_sent_waiting), style = VibeType.caption2, color = c.muted)
        } else {
            Row(Modifier.padding(end = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SmallAction(if (copied) "checkmark" else "doc.on.doc", 10.5f, stringResource(if (copied) R.string.cv_copied else R.string.cv_copy), if (copied) ConvColors.green else c.muted) {
                    clipboard.setText(AnnotatedString(text)); copied = true
                }
                if (onCite != null) SmallAction("quote.opening", 10f, stringResource(R.string.cv_cite), c.muted) { onCite(Selection(text, 0, text.length, "", "")) }
            }
        }
    }
}

@Composable
fun AssistantMessage(text: String, highlight: Int = 0, onCite: (Int, Selection) -> Unit) {
    val c = Hub.colors
    val ctx = LocalContext.current
    val fontSize = conversationFontSize
    val pulse = rememberPulse(highlight, MessagePulse, 1500)
    val blocks = remember(text) { Markdown.blocks(text) }
    // codeBg: foreground at 0.08 (day) or 0.13 (night)
    val codeBg = c.foreground.copy(alpha = if (c.isLight) 0.08f else 0.13f).toArgb()
    val link = c.accent.toArgb()
    val cite = stringResource(R.string.cv_cite)
    var copied by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(copied) { if (copied) { delay(1200); copied = false } }
    val shape = ContinuousShape(8.dp)
    val yellow = ConvColors.yellow
    Column(Modifier.fillMaxWidth().clip(shape).drawBehind { val a = pulse.value; if (a > 0f) drawRect(yellow.copy(alpha = a)) }.padding(horizontal = 4.dp, vertical = 3.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        blocks.forEachIndexed { index, block ->
            when (block) {
                is MdBlock.Text -> {
                    val spans = remember(block.source, c.isLight, fontSize) { Markdown.spannable(ctx, block.source, fontSize, codeBg, link) }
                    SelectableText(spans, c.foreground, fontSize, Modifier.fillMaxWidth(), lineSpacingExtra = 3f, citeLabel = cite, onCite = { onCite(index, it) }, linkColor = c.accent)
                }
                is MdBlock.Code -> CodeCard(block.language, block.code, fontSize) { onCite(index, it) }
            }
        }
        // HStack(spacing: 12) { Copy, Cite }.padding(.top, 2)
        Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            SmallAction(if (copied) "checkmark" else "doc.on.doc", 11f, stringResource(if (copied) R.string.cv_copied else R.string.cv_copy), if (copied) ConvColors.green else c.muted) {
                clipboard.setText(AnnotatedString(text)); copied = true
            }
            SmallAction("quote.opening", 10.5f, cite, c.muted) { onCite(0, Selection(text, 0, text.length, "", "")) }
        }
    }
}

@Composable
fun CodeCard(language: String, code: String, fontSize: Float = conversationFontSize, onCite: (Selection) -> Unit) {
    val c = Hub.colors
    var copied by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(copied) { if (copied) { delay(1200); copied = false } }
    val shape = ContinuousShape(10.dp)
    cc.ninevibe.android.look.KeepsLeftToRight {
        Column(Modifier.fillMaxWidth().clip(shape).background(c.surface).border(0.8.dp, c.border, shape)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(language.ifEmpty { "code" }, style = sysFont(maxOf(10f, fontSize - 3f), FontWeight.Medium, mono = true), color = c.muted, modifier = Modifier.weight(1f))
                Box(Modifier.padding(end = 8.dp).clickable { onCite(Selection(code, 0, code.length, "", "")) }) { SfIcon("quote.opening", 10.5f, c.muted) }
                Row(Modifier.clickable { clipboard.setText(AnnotatedString(code)); copied = true }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    SfIcon(if (copied) "checkmark" else "doc.on.doc", 10.5f, if (copied) ConvColors.green else c.muted)
                    Text(stringResource(if (copied) R.string.cv_copied else R.string.cv_copy), style = VibeType.caption2, color = if (copied) ConvColors.green else c.muted)
                }
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.6f)))
            Box(Modifier.horizontalScroll(rememberScrollState()).padding(10.dp)) {
                SelectableText(code, c.foreground, maxOf(10f, fontSize - 2f), monospace = true, lineSpacingExtra = 2f, wrap = false, citeLabel = stringResource(R.string.cv_cite), onCite = onCite)
            }
        }
    }
}

@Composable
fun ThinkingBlock(text: String, onCite: (Selection) -> Unit) {
    val c = Hub.colors
    var expanded by remember { mutableStateOf(false) }
    val size = maxOf(10.5f, conversationFontSize - 1.5f)
    Column(Modifier.animateContentSize(tween(140, easing = EaseInOut)), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.clickable { expanded = !expanded }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon("sparkles", 11f, c.muted)
            Text(stringResource(R.string.cv_thought), style = sysFont(size, FontWeight.Medium), color = c.muted)
            SfIcon(if (expanded) "chevron.down" else "chevron.right", 9.5f, c.muted.copy(alpha = 0.75f))
        }
        if (expanded) {
            // .padding(.leading, 12) with a 1.5 bar over its leading edge, then .padding(.leading, 4)
            Box(Modifier.padding(start = 4.dp).leadingBar(c.border).padding(start = 12.dp)) {
                SelectableText(text, c.muted, size, Modifier.fillMaxWidth(), lineSpacingExtra = 2f, citeLabel = stringResource(R.string.cv_cite), onCite = onCite)
            }
        }
    }
}

private fun toolSymbol(first: String?) = (first ?: "").lowercase().let {
    when {
        it.contains("read") || it.contains("view") -> "doc.text"
        it.contains("edit") || it.contains("write") -> "pencil"
        it.contains("bash") || it.contains("run") || it.contains("shell") -> "terminal"
        it.contains("search") || it.contains("grep") || it.contains("glob") -> "magnifyingglass"
        else -> "wrench.and.screwdriver"
    }
}

@Composable
fun ToolGroup(items: List<TranscriptItem>) {
    val c = Hub.colors
    var expanded by remember { mutableStateOf(false) }
    val fontSize = conversationFontSize
    val labelSize = maxOf(10.5f, fontSize - 1.5f)
    val names = items.mapNotNull { it.title }.distinct().take(4).joinToString(", ")
    val summary = if (items.size == 1) "${names.ifEmpty { stringResource(R.string.cv_tool) }}: ${items[0].text.take(70)}" else stringResource(R.string.cv_steps_summary, items.size, names)
    Column(Modifier.animateContentSize(tween(140, easing = EaseInOut)), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.clickable { expanded = !expanded }.padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.width(14.dp), contentAlignment = Alignment.Center) { SfIcon(toolSymbol(items.firstOrNull()?.title), 11f, c.muted) }
            Text(summary, style = sysFont(labelSize, FontWeight.Medium), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            SfIcon(if (expanded) "chevron.down" else "chevron.right", 9.5f, c.muted.copy(alpha = 0.75f))
        }
        if (expanded) Box(Modifier.padding(start = 6.dp).leadingBar(c.border).padding(start = 12.dp)) {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) { items.forEach { ToolStep(it, fontSize) } }
        }
    }
}

@Composable
private fun ToolStep(item: TranscriptItem, fontSize: Float) {
    val c = Hub.colors
    var detail by remember { mutableStateOf(false) }
    val size = maxOf(10f, fontSize - 2.5f)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(item.title ?: "tool", style = sysFont(size, FontWeight.SemiBold, mono = true), color = c.foreground.copy(alpha = 0.88f), modifier = Modifier.alignByBaseline())
            Text(item.text, style = sysFont(size, mono = true), color = c.muted, maxLines = if (detail) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).alignByBaseline())
        }
        if (!item.detail.isNullOrEmpty()) {
            Text(stringResource(if (detail) R.string.cv_hide_output else R.string.cv_show_output), style = VibeType.caption2.copy(fontWeight = FontWeight.Medium), color = c.accent, modifier = Modifier.clickable { detail = !detail })
            if (detail) Box(Modifier.fillMaxWidth().clip(ContinuousShape(6.dp)).background(c.surface).padding(8.dp)) {
                SelectableText(item.detail!!, c.muted, maxOf(9.5f, fontSize - 3f), Modifier.fillMaxWidth(), monospace = true, lineSpacingExtra = 1.5f)
            }
        }
    }
}

@Composable
fun TerminalBlock(title: String?, text: String, highlight: Int = 0, onCite: (Selection) -> Unit) {
    val c = Hub.colors
    val pulse = rememberPulse(highlight, BlockPulse, 1600)
    val shape = ContinuousShape(9.dp)
    Column(Modifier.fillMaxWidth().clip(shape).background(c.surface).pulse(pulse).border(0.7.dp, c.border, shape).padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (title != null) Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = VibeType.caption2.copy(fontWeight = FontWeight.SemiBold), color = c.muted, modifier = Modifier.weight(1f))
            Box(Modifier.clickable { onCite(Selection(text, 0, text.length, "", "")) }) { SfIcon("quote.opening", 10f, c.muted, description = stringResource(R.string.cv_cite)) }
        }
        SelectableText(text, c.foreground, maxOf(10f, conversationFontSize - 2f), Modifier.fillMaxWidth(), monospace = true, lineSpacingExtra = 2f, citeLabel = stringResource(R.string.cv_cite), onCite = onCite)
    }
}

/** "Working…" with the agent's own message and how long it has been at it (the iPhone's `IOSWorkingRow`). */
@Composable
fun WorkingRow(message: String?, since: Double?) {
    val c = Hub.colors
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(since) { while (true) { now = System.currentTimeMillis(); delay(1000) } }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        // TaoGeometricLoader(size: .small) is 13 pt, filled with the foreground
        cc.ninevibe.android.ui.GeometricLoader(13.dp, c.foreground)
        Text(message ?: stringResource(R.string.cv_working), style = VibeType.subheadline, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        if (since != null && since > 0) {
            val startMs = if (since > 1e11) since else since * 1000
            val secs = ((now - startMs) / 1000).toLong().coerceAtLeast(0)
            // Text(date, style: .timer) counts up as h:mm:ss after an hour, m:ss before
            val label = if (secs >= 3600) "%d:%02d:%02d".format(secs / 3600, secs % 3600 / 60, secs % 60) else "%d:%02d".format(secs / 60, secs % 60)
            Text(label, style = VibeType.caption.tabular(), color = c.muted.copy(alpha = 0.8f), maxLines = 1)
        }
    }
}
