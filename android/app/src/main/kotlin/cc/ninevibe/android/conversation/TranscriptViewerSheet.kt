package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Psychology
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.TerminalSession.TranscriptItem
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private enum class RoleFilter(val label: Int, val role: TranscriptItem.Role?) {
    All(R.string.cv_filter_all, null), User(R.string.cv_role_user, TranscriptItem.Role.User), Assistant(R.string.cv_role_assistant, TranscriptItem.Role.Assistant),
    Tool(R.string.cv_filter_tools, TranscriptItem.Role.Tool), Thinking(R.string.cv_role_thinking, TranscriptItem.Role.Thinking),
}

/** The full transcript of a terminal: searchable, filterable by role, each entry copyable, the whole thing shareable as text. */
@Composable
fun TranscriptViewerSheet(session: ComputerSession, terminalId: String, title: String, onDismiss: () -> Unit) {
    val c = Hub.colors
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current
    var transcript by remember { mutableStateOf<TerminalSession.SessionTranscript?>(null) }
    var loading by remember { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var filter by remember { mutableStateOf(RoleFilter.All) }
    var expanded by remember { mutableStateOf(setOf<Int>()) }
    var copied by remember { mutableStateOf<Int?>(null) }
    suspend fun load() {
        loading = true; failed = false
        try { transcript = session.transcript(terminalId, 500, null) }
        catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { failed = true }
        loading = false
    }
    LaunchedEffect(terminalId) { load() }
    LaunchedEffect(copied) { if (copied != null) { delay(1000); copied = null } }

    val t = transcript
    val structured = t?.items?.any { it.role != TranscriptItem.Role.Terminal } == true
    val q = query.trim()
    val shown = t?.items.orEmpty().filter { item ->
        (filter.role == null || item.role == filter.role) &&
            (q.isEmpty() || item.text.contains(q, true) || item.title?.contains(q, true) == true || item.detail?.contains(q, true) == true)
    }
    val exportText = t?.items?.joinToString("\n\n") { item ->
        val header = when (item.role) {
            TranscriptItem.Role.User -> "[User]"; TranscriptItem.Role.Assistant -> "[Assistant]"; TranscriptItem.Role.Thinking -> "[Thinking]"
            TranscriptItem.Role.Tool -> "[Tool" + (item.title?.let { ": $it" } ?: "") + "]"; TranscriptItem.Role.Terminal -> "[Terminal]"
        }
        listOfNotNull(header, item.text.takeIf { it.isNotEmpty() }, item.detail?.takeIf { it.isNotEmpty() }).joinToString("\n")
    }.orEmpty()

    LargeSheet(onDismiss) {
        // header bar: surface, 0.5 rule below
        Row(
            Modifier.fillMaxWidth().background(c.surface).drawBehind { drawRect(c.border, topLeft = Offset(0f, size.height - 0.5.dp.toPx()), size = Size(size.width, 0.5.dp.toPx())) }
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(t?.title?.takeIf { it.isNotEmpty() } ?: title, style = VibeType.headline.copy(fontWeight = FontWeight.SemiBold), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    t?.agent?.takeIf { it.isNotEmpty() }?.let {
                        Text(it.replaceFirstChar { ch -> ch.uppercase() }, style = VibeType.caption2.copy(fontWeight = FontWeight.SemiBold), color = c.accent,
                            modifier = Modifier.clip(CircleShape).background(c.accent.copy(alpha = 0.14f)).padding(horizontal = 6.dp, vertical = 1.5.dp))
                    }
                    if (t != null) {
                        Text(stringResource(if (t.source == TerminalSession.SessionTranscript.Source.Transcript) R.string.cv_source_transcript else R.string.cv_source_scrollback), style = VibeType.caption2, color = c.muted)
                        Text("· ${t.items.size}", style = VibeType.caption2.copy(fontFeatureSettings = "tnum"), color = c.muted)
                    }
                }
            }
            if (exportText.isNotEmpty()) HeaderCircle("square.and.arrow.up", 14f, c.foreground, stringResource(R.string.cv_share), true) {
                ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, exportText).putExtra(Intent.EXTRA_SUBJECT, title), null))
            }
            HeaderCircle("arrow.clockwise", 13.5f, c.foreground, stringResource(R.string.cv_refresh), !loading) { scope.launch { load() } }
            HeaderCircle("xmark", 13.5f, c.muted, stringResource(R.string.close), true, onDismiss)
        }
        when {
            loading -> Column(Modifier.weight(1f).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                GeometricLoader(24.dp, c.foreground)
                Text(stringResource(R.string.cv_loading_transcript), style = VibeType.subheadline, color = c.muted)
            }
            failed -> Column(Modifier.weight(1f).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                SfIcon("exclamationmark.triangle", 30f, c.muted)
                Text(stringResource(R.string.cv_transcript_failed), style = VibeType.subheadline, color = c.muted, textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 24.dp))
                Text(stringResource(R.string.cv_retry), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Color.White,
                    modifier = Modifier.clip(CircleShape).background(c.accent).clickable { scope.launch { load() } }.padding(horizontal = 16.dp, vertical = 7.dp))
            }
            else -> {
                // search and filter bar: background, 0.5 rule below
                Column(
                    Modifier.fillMaxWidth().background(c.background).drawBehind { drawRect(c.border, topLeft = Offset(0f, size.height - 0.5.dp.toPx()), size = Size(size.width, 0.5.dp.toPx())) }
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val field = ContinuousShape(9.dp)
                    Row(Modifier.fillMaxWidth().height(36.dp).clip(field).background(c.elevated).border(0.9.dp, c.border, field).padding(horizontal = 11.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SfIcon("magnifyingglass", 15f, c.muted)
                        Box(Modifier.weight(1f)) {
                            if (query.isEmpty()) Text(stringResource(R.string.cv_search_transcript), style = VibeType.subheadline, color = if (c.isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5))
                            BasicTextField(query, { query = it }, singleLine = true, textStyle = VibeType.subheadline.copy(color = c.foreground), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
                        }
                        if (query.isNotEmpty()) SfIcon("xmark.circle.fill", 17f, c.muted, Modifier.clickable { query = "" })
                    }
                    if (structured) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        RoleFilter.values().forEach { f ->
                            val on = filter == f
                            Text(stringResource(f.label), style = VibeType.caption.copy(fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium), color = if (on) Color.White else c.foreground,
                                modifier = Modifier.clip(CircleShape).background(if (on) c.accent else c.elevated).then(if (on) Modifier else Modifier.border(0.8.dp, c.border, CircleShape))
                                    .clickable { filter = f }.padding(horizontal = 10.dp, vertical = 5.dp))
                        }
                    }
                }
                if (shown.isEmpty()) Column(Modifier.weight(1f).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically)) {
                    SfIcon("doc.text.magnifyingglass", 22f, c.muted)
                    Text(stringResource(if (q.isEmpty()) R.string.cv_no_entries else R.string.cv_no_matching), style = VibeType.subheadline, color = c.muted)
                } else LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (t?.truncated == true) item(key = "truncated") {
                        Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            SfIcon("info.circle", 12f, c.muted)
                            Text(stringResource(R.string.cv_showing_latest, t.items.size, t.totalCount), style = VibeType.caption, color = c.muted)
                        }
                    }
                    items(shown, key = { it.id }) { item ->
                        ItemCard(item, item.id in expanded, copied == item.id,
                            onToggle = { expanded = if (item.id in expanded) expanded - item.id else expanded + item.id },
                            onCopy = {
                                val payload = listOfNotNull(item.text.takeIf { it.isNotEmpty() }, item.detail?.takeIf { it.isNotEmpty() }).joinToString("\n")
                                if (payload.isNotEmpty()) { clipboard.setText(AnnotatedString(payload)); copied = item.id }
                            })
                    }
                }
            }
        }
    }
}

/** A 30 pt circle on the elevated surface with one symbol: the header's share, refresh and close buttons. */
@Composable
private fun HeaderCircle(sf: String, size: Float, tint: Color, description: String, enabled: Boolean, onClick: () -> Unit) {
    Box(Modifier.size(30.dp).clip(CircleShape).background(Hub.colors.elevated).clickable(enabled = enabled, onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(sf, size, tint, description = description)
    }
}

@Composable
private fun ItemCard(item: TranscriptItem, expandedFlag: Boolean, isCopied: Boolean, onToggle: () -> Unit, onCopy: () -> Unit) {
    val c = Hub.colors
    val collapsible = item.role == TranscriptItem.Role.Thinking || (item.role == TranscriptItem.Role.Tool && (!item.detail.isNullOrEmpty() || item.text.length > 220))
    val open = !collapsible || expandedFlag
    val tint = when (item.role) {
        TranscriptItem.Role.User -> c.accent; TranscriptItem.Role.Assistant -> ConvColors.green; TranscriptItem.Role.Thinking -> ConvColors.purple
        TranscriptItem.Role.Tool -> ConvColors.orange; TranscriptItem.Role.Terminal -> c.muted
    }
    val icon = when (item.role) {
        TranscriptItem.Role.User -> "person.fill"; TranscriptItem.Role.Assistant -> "sparkles"; TranscriptItem.Role.Thinking -> "brain"
        TranscriptItem.Role.Tool -> "wrench.and.screwdriver"; TranscriptItem.Role.Terminal -> "terminal"
    }
    val label = when (item.role) {
        TranscriptItem.Role.User -> R.string.cv_role_user; TranscriptItem.Role.Assistant -> R.string.cv_role_assistant; TranscriptItem.Role.Thinking -> R.string.cv_role_thinking
        TranscriptItem.Role.Tool -> R.string.cv_tool; TranscriptItem.Role.Terminal -> R.string.cv_role_terminal
    }
    val bg = when (item.role) { TranscriptItem.Role.User -> c.accent.copy(alpha = if (c.isLight) 0.08f else 0.14f); TranscriptItem.Role.Assistant, TranscriptItem.Role.Terminal -> c.elevated; else -> c.surface }
    val shape = ContinuousShape(11.dp)
    Column(Modifier.fillMaxWidth().clip(shape).background(bg).border(0.9.dp, if (item.role == TranscriptItem.Role.User) c.accent.copy(alpha = 0.35f) else c.border, shape).padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon(icon, 11.5f, tint)
            Text(stringResource(label), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = tint)
            item.title?.takeIf { it.isNotEmpty() }?.let { Text(it, style = VibeType.system(12f, FontWeight.Normal, true), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false)) }
            Spacer(Modifier.weight(1f))
            if (collapsible) Box(Modifier.size(24.dp).clickable(onClick = onToggle), contentAlignment = Alignment.Center) { SfIcon(if (open) "chevron.up" else "chevron.down", 11f, c.muted) }
            Box(Modifier.size(24.dp).clickable(onClick = onCopy), contentAlignment = Alignment.Center) {
                SfIcon(if (isCopied) "checkmark" else "doc.on.doc", 11.5f, if (isCopied) c.accent else c.muted, description = stringResource(R.string.cv_copy))
            }
        }
        if (open) {
            val mono = item.role == TranscriptItem.Role.Terminal || item.role == TranscriptItem.Role.Tool
            if (item.text.isNotEmpty()) SelectableText(item.text, if (item.role == TranscriptItem.Role.Thinking) c.muted else c.foreground, if (mono) 13f else 15f, Modifier.fillMaxWidth(), monospace = mono, lineSpacingExtra = 0f)
            item.detail?.takeIf { it.isNotEmpty() }?.let {
                Box(Modifier.fillMaxWidth().clip(ContinuousShape(7.dp)).background(c.background).padding(8.dp)) { SelectableText(it, c.muted, 12f, Modifier.fillMaxWidth(), monospace = true, lineSpacingExtra = 0f) }
            }
        } else Text(item.text.ifEmpty { item.detail ?: "" }, style = VibeType.caption, color = c.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}
