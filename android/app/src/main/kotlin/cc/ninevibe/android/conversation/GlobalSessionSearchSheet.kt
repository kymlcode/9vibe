package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.ImeAction
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeType
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.transport.TerminalSession
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private class LiveHit(val computer: Computer, val session: ComputerSession, val terminal: TerminalSession.Summary) { val id get() = "${computer.id}:${terminal.id}" }
private class RemoteHit(val computer: Computer, val session: ComputerSession, val item: TerminalSession.AgentHistoryItem) { val id get() = "${computer.id}:${item.id}" }

/** Finds live terminals by title, folder or agent, and past conversations of every project by what was said (the iPhone's `GlobalSessionSearchSheet`). */
@Composable
fun GlobalSessionSearchSheet(model: AppModel, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    var query by remember { mutableStateOf("") }
    var remote by remember { mutableStateOf<List<RemoteHit>>(emptyList()) }
    var truncated by remember { mutableStateOf(false) }
    var searching by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var resuming by remember { mutableStateOf<String?>(null) }
    val connected = model.computers.mapNotNull { comp -> model.session(comp.id)?.takeIf { it.phase == Phase.Connected }?.let { comp to it } }
    val q = query.trim()
    val untitled = stringResource(R.string.tab_terminal)
    val live = if (q.isEmpty()) emptyList() else connected.flatMap { (comp, session) ->
        session.hostTerminals.filter { t ->
            val title = t.name.ifBlank { untitled }
            title.contains(q, true) || t.cwd?.contains(q, true) == true || t.workspacePath?.contains(q, true) == true || t.agent?.contains(q, true) == true
        }.map { LiveHit(comp, session, it) }
    }
    LaunchedEffect(q, connected.size) {
        if (q.length < 2) { remote = emptyList(); truncated = false; searching = false; error = null; return@LaunchedEffect }
        delay(260)
        searching = true; error = null
        val all = ArrayList<RemoteHit>()
        var trunc = false
        var firstError: String? = null
        for ((comp, session) in connected) {
            try {
                val r = session.searchAgentSessions(q)
                trunc = trunc || r.truncated
                all += r.sessions.filter { !session.isHistoryItemClaimed(it) }.map { RemoteHit(comp, session, it) }
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { if (firstError == null) firstError = e.message }
        }
        remote = all.sortedByDescending { it.item.updatedAt ?: 0.0 }; truncated = trunc; searching = false
        if (all.isEmpty() && firstError != null) error = firstError
    }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { delay(120); runCatching { focus.requestFocus() } }
    val placeholderHint = if (c.isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5)
    NavSheet(
        stringResource(R.string.cv_search_sessions), onDismiss, skipPartial = true,
        trailing = { ToolbarTextButton(stringResource(R.string.cvp_done), onClick = onDismiss) },
    ) {
        Column(Modifier.fillMaxHeight(0.9f).fillMaxWidth()) {
            // search bar: surface background, 40 pt field
            Box(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 16.dp, vertical = 10.dp)) {
                val field = ContinuousShape(11.dp)
                Row(Modifier.fillMaxWidth().height(40.dp).clip(field).background(c.elevated).border(0.8.dp, c.border, field).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SfIcon("magnifyingglass", 14f, c.muted)
                    Box(Modifier.weight(1f)) {
                        if (query.isEmpty()) Text(stringResource(R.string.cv_search_hint), style = VibeType.system(15f), color = placeholderHint, maxLines = 1)
                        BasicTextField(
                            query, { query = it }, singleLine = true, textStyle = VibeType.system(15f).copy(color = c.foreground), cursorBrush = SolidColor(c.accent),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search), modifier = Modifier.fillMaxWidth().focusRequester(focus),
                        )
                    }
                    if (query.isNotEmpty()) SfIcon("xmark.circle.fill", 15f, c.muted, Modifier.clickable { query = ""; remote = emptyList(); truncated = false; error = null })
                    if (searching) GeometricLoader(13.dp, c.foreground)
                }
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
            val message: Triple<String, Int, Int>? = when {
                connected.isEmpty() -> Triple("desktopcomputer", R.string.cv_search_no_computer, R.string.cv_search_no_computer_hint)
                q.isEmpty() -> Triple("text.magnifyingglass", R.string.cv_search_all, R.string.cv_search_all_hint)
                q.length < 2 && live.isEmpty() -> Triple("character.cursor.ibeam", R.string.cv_search_two, R.string.cv_search_two_hint)
                !searching && live.isEmpty() && remote.isEmpty() -> Triple("magnifyingglass", R.string.cv_search_none, R.string.cv_search_none_hint)
                else -> null
            }
            if (message != null) Column(Modifier.weight(1f).fillMaxWidth().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically)) {
                SfIcon(message.first, 30f, c.muted)
                Text(stringResource(message.second), style = VibeType.headline, color = c.foreground)
                Text(
                    if (message.first == "magnifyingglass") (error ?: stringResource(message.third)) else stringResource(message.third),
                    style = VibeType.caption, color = c.muted, textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 300.dp),
                )
            } else LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp)) {
                if (live.isNotEmpty()) {
                    item(key = "live-h") { SectionHeader(stringResource(R.string.cv_live_terminals), null) }
                    item(key = "live") {
                        GroupedCard {
                            live.forEachIndexed { index, hit ->
                                if (index > 0) RowSeparator()
                                val status = hit.session.agentStatus(hit.terminal.id)
                                val brand = AgentBrand.from(hit.terminal.agent ?: status?.tool, hit.terminal.name)
                                Row(
                                    Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable { onDismiss(); model.openTerminal(hit.computer, hit.terminal.id) }.padding(horizontal = 16.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    AgentStatusDot(status?.state, 7.dp)
                                    AgentIcon(brand, 17.dp)
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(hit.terminal.name.ifBlank { untitled }, style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                            if (connected.size > 1) Text(hit.computer.name, style = VibeType.caption2.copy(fontWeight = FontWeight.SemiBold), color = c.accent)
                                            shortPath(hit.terminal.cwd ?: hit.terminal.workspacePath)?.let {
                                                Text(it, style = VibeType.system(11f, FontWeight.Normal, true), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                            }
                                        }
                                    }
                                    AgentStatusBadge(status?.state)
                                }
                            }
                        }
                    }
                }
                if (remote.isNotEmpty()) {
                    item(key = "remote-h") { SectionHeader(stringResource(R.string.cv_all_conversations), if (truncated) stringResource(R.string.cv_top_matches) else null) }
                    item(key = "remote") {
                        GroupedCard {
                            remote.forEachIndexed { index, hit ->
                                if (index > 0) RowSeparator()
                                val item = hit.item
                                val busy = resuming == hit.id
                                val tmux = item.agent == "tmux"
                                val time = relativeTime(item.updatedAt)
                                Row(
                                    Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable(enabled = !busy && (item.resume != null || item.openSessionId != null)) {
                                        resuming = hit.id
                                        scope.launch {
                                            val ws = hit.session.folders.firstOrNull { f -> f.path != null && item.cwd != null && (item.cwd == f.path || item.cwd!!.startsWith(f.path + "/")) }
                                            val opened = hit.session.resumeHistoryItem(item, ws?.id, item.cwd ?: ws?.path)
                                            resuming = null
                                            if (opened != null) { onDismiss(); model.openTerminal(hit.computer, opened) }
                                        }
                                    }.padding(horizontal = 16.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    AgentIcon(AgentBrand.from(item.agent, item.title), 17.dp)
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(item.title, style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                        Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                            if (connected.size > 1) Text(hit.computer.name, style = VibeType.caption2.copy(fontWeight = FontWeight.SemiBold), color = c.accent)
                                            Text(if (tmux) "tmux" else item.agent, style = VibeType.system(10f, FontWeight.SemiBold, true), color = if (item.isLive) ConvColors.cyan else c.accent)
                                            shortPath(item.cwd)?.let { Text("· $it", style = VibeType.system(10f, FontWeight.Normal, true), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false)) }
                                            time?.let { Text("· $it", style = VibeType.system(10f), color = c.muted, maxLines = 1) }
                                        }
                                    }
                                    if (busy) GeometricLoader(10.dp, c.foreground)
                                    else Text(
                                        stringResource(if (item.openSessionId != null) R.string.cv_open else if (tmux) R.string.cv_attach_tmux else R.string.cv_resume),
                                        style = VibeType.caption2.copy(fontWeight = FontWeight.SemiBold), color = c.accent,
                                        modifier = Modifier.clip(CircleShape).background(c.accent.copy(alpha = 0.12f)).padding(horizontal = 8.dp, vertical = 3.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/** An inset-grouped list section: the elevated rows in one rounded card (`.listRowBackground(surfaceElevated)`). */
@Composable
private fun GroupedCard(content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.group)).background(Hub.colors.elevated), content = content)
}

@Composable
private fun RowSeparator() {
    Box(Modifier.fillMaxWidth().padding(start = 16.dp).height(0.5.dp).background(Hub.colors.border.copy(alpha = 0.6f)))
}

/** A list section header: footnote, upper case, the secondary colour, 20 pt inside the card margin. */
@Composable
private fun SectionHeader(title: String, trailing: String?) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 12.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title.uppercase(), style = VibeType.footnote, color = c.muted, modifier = Modifier.weight(1f))
        trailing?.let { Text(it, style = VibeType.caption2, color = c.muted) }
    }
}

/** `relativeTime`: Just now under a minute, then Nm, Nh, and MM/dd past a day. */
@Composable
private fun relativeTime(epoch: Double?): String? {
    if (epoch == null || epoch <= 0) return null
    val ms = if (epoch > 1e12) epoch.toLong() else (epoch * 1000).toLong()
    val seconds = maxOf(0L, (System.currentTimeMillis() - ms) / 1000)
    return when {
        seconds < 60 -> stringResource(R.string.hub_just_now)
        seconds < 3600 -> "${seconds / 60}m"
        seconds < 86400 -> "${seconds / 3600}h"
        else -> java.text.SimpleDateFormat("MM/dd", java.util.Locale.US).format(java.util.Date(ms))
    }
}

private fun shortPath(path: String?): String? {
    val p = path?.trimEnd('/')?.takeIf { it.isNotEmpty() } ?: return null
    val parts = p.split('/').filter { it.isNotEmpty() }
    return if (parts.size <= 2) p else "…/" + parts.takeLast(2).joinToString("/")
}
