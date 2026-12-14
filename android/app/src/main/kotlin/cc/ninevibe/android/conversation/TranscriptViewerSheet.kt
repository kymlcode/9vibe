package cc.ninevibe.android.conversation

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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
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

    ConvSheet(
        t?.title?.takeIf { it.isNotEmpty() } ?: title, onDismiss,
        trailing = {
            if (exportText.isNotEmpty()) Icon(Icons.Default.Share, stringResource(R.string.cv_share), tint = c.muted, modifier = Modifier.size(32.dp).clip(CircleShape).clickable {
                ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, exportText).putExtra(Intent.EXTRA_SUBJECT, title), null))
            }.padding(6.dp))
            Icon(Icons.Default.Refresh, stringResource(R.string.cv_refresh), tint = c.muted, modifier = Modifier.size(32.dp).clip(CircleShape).clickable(enabled = !loading) { scope.launch { load() } }.padding(6.dp))
        },
    ) {
        if (t != null) Row(Modifier.padding(horizontal = 18.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            t.agent?.takeIf { it.isNotEmpty() }?.let { Text(it.replaceFirstChar { ch -> ch.uppercase() }, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.accent) }
            Text(stringResource(if (t.source == TerminalSession.SessionTranscript.Source.Transcript) R.string.cv_source_transcript else R.string.cv_source_scrollback) + " · ${t.items.size}", fontSize = 11.sp, color = c.muted)
        }
        when {
            loading -> Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) { GeometricLoader(32.dp, c.accent); Text(stringResource(R.string.cv_loading_transcript), fontSize = 13.sp, color = c.muted) }
            }
            failed -> Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(stringResource(R.string.cv_transcript_failed), fontSize = 13.sp, color = c.muted)
                    cc.ninevibe.android.ui.Pill(stringResource(R.string.cv_retry), active = true, fontSize = 12f) { scope.launch { load() } }
                }
            }
            else -> {
                Column(Modifier.padding(horizontal = 14.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.elevated).padding(horizontal = 12.dp, vertical = 9.dp)) {
                        if (query.isEmpty()) Text(stringResource(R.string.cv_search_transcript), fontSize = 14.sp, color = c.muted.copy(alpha = 0.7f))
                        BasicTextField(query, { query = it }, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 14.sp), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
                    }
                    if (structured) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        RoleFilter.values().forEach { f ->
                            val on = filter == f
                            Text(stringResource(f.label), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = if (on) Color.White else c.foreground,
                                modifier = Modifier.clip(CircleShape).background(if (on) c.accent else c.elevated).clickable { filter = f }.padding(horizontal = 12.dp, vertical = 6.dp))
                        }
                    }
                }
                if (shown.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    Text(stringResource(if (q.isEmpty()) R.string.cv_no_entries else R.string.cv_no_matching), fontSize = 14.sp, color = c.muted)
                } else LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (t?.truncated == true) item(key = "truncated") { Text(stringResource(R.string.cv_showing_latest, t.items.size, t.totalCount), fontSize = 11.sp, color = c.muted) }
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

@Composable
private fun ItemCard(item: TranscriptItem, expandedFlag: Boolean, isCopied: Boolean, onToggle: () -> Unit, onCopy: () -> Unit) {
    val c = Hub.colors
    val collapsible = item.role == TranscriptItem.Role.Thinking || (item.role == TranscriptItem.Role.Tool && (!item.detail.isNullOrEmpty() || item.text.length > 220))
    val open = !collapsible || expandedFlag
    val tint = when (item.role) {
        TranscriptItem.Role.User -> c.accent; TranscriptItem.Role.Assistant -> Color(0xFF34C759); TranscriptItem.Role.Thinking -> Color(0xFFAF52DE)
        TranscriptItem.Role.Tool -> Color(0xFFFF9500); TranscriptItem.Role.Terminal -> c.muted
    }
    val icon = when (item.role) {
        TranscriptItem.Role.User -> Icons.Default.Person; TranscriptItem.Role.Assistant -> Icons.Default.AutoAwesome; TranscriptItem.Role.Thinking -> Icons.Default.Psychology
        TranscriptItem.Role.Tool -> Icons.Default.Build; TranscriptItem.Role.Terminal -> Icons.Default.Terminal
    }
    val label = when (item.role) {
        TranscriptItem.Role.User -> R.string.cv_role_user; TranscriptItem.Role.Assistant -> R.string.cv_role_assistant; TranscriptItem.Role.Thinking -> R.string.cv_role_thinking
        TranscriptItem.Role.Tool -> R.string.cv_tool; TranscriptItem.Role.Terminal -> R.string.cv_role_terminal
    }
    val bg = when (item.role) { TranscriptItem.Role.User -> c.accent.copy(alpha = if (c.isLight) 0.08f else 0.14f); TranscriptItem.Role.Assistant, TranscriptItem.Role.Terminal -> c.elevated; else -> c.surface }
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(11.dp)).background(bg).border(0.9.dp, if (item.role == TranscriptItem.Role.User) c.accent.copy(alpha = 0.35f) else c.border, RoundedCornerShape(11.dp)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = tint, modifier = Modifier.size(13.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(label), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = tint)
            item.title?.takeIf { it.isNotEmpty() }?.let { Text(it, Modifier.padding(start = 6.dp), fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            Spacer(Modifier.weight(1f))
            if (collapsible) Icon(if (open) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null, tint = c.muted, modifier = Modifier.size(28.dp).clickable(onClick = onToggle).padding(5.dp))
            Icon(if (isCopied) Icons.Default.Check else Icons.Default.ContentCopy, stringResource(R.string.cv_copy), tint = if (isCopied) Color(0xFF34C759) else c.muted, modifier = Modifier.size(28.dp).clickable(onClick = onCopy).padding(6.dp))
        }
        if (open) {
            if (item.text.isNotEmpty()) SelectableText(item.text, c.foreground, 14f, Modifier.fillMaxWidth(), monospace = item.role == TranscriptItem.Role.Terminal || item.role == TranscriptItem.Role.Tool)
            item.detail?.takeIf { it.isNotEmpty() }?.let { SelectableText(it, c.muted, 12f, Modifier.fillMaxWidth(), monospace = true) }
        } else Text(item.text.ifEmpty { item.detail ?: "" }, fontSize = 13.sp, color = c.muted, maxLines = 3, overflow = TextOverflow.Ellipsis)
    }
}
