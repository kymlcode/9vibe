package cc.ninevibe.android.conversation

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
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
        for ((comp, session) in connected) {
            try {
                val r = session.searchAgentSessions(q)
                trunc = trunc || r.truncated
                all += r.sessions.map { RemoteHit(comp, session, it) }
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { error = e.message }
        }
        remote = all; truncated = trunc; searching = false
    }
    ConvSheet(stringResource(R.string.cv_search_sessions), onDismiss) {
        Row(Modifier.fillMaxWidth().padding(14.dp).clip(RoundedCornerShape(10.dp)).background(c.elevated).padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.Search, null, tint = c.muted, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
            Box(Modifier.weight(1f)) {
                if (query.isEmpty()) Text(stringResource(R.string.cv_search_hint), fontSize = 14.sp, color = c.muted.copy(alpha = 0.7f))
                BasicTextField(query, { query = it }, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 14.sp), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
            }
            if (searching) GeometricLoader(14.dp, c.muted)
            else if (query.isNotEmpty()) Icon(Icons.Default.Close, null, tint = c.muted, modifier = Modifier.size(16.dp).clickable { query = "" })
        }
        val message: Pair<Int, Int>? = when {
            connected.isEmpty() -> R.string.cv_search_no_computer to R.string.cv_search_no_computer_hint
            q.isEmpty() -> R.string.cv_search_all to R.string.cv_search_all_hint
            q.length < 2 && live.isEmpty() -> R.string.cv_search_two to R.string.cv_search_two_hint
            !searching && live.isEmpty() && remote.isEmpty() -> R.string.cv_search_none to R.string.cv_search_none_hint
            else -> null
        }
        if (message != null) Column(Modifier.weight(1f).fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
            Text(stringResource(message.first), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
            Text(error ?: stringResource(message.second), fontSize = 12.sp, color = c.muted, textAlign = TextAlign.Center)
        } else LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
            if (live.isNotEmpty()) {
                item(key = "live-h") { SectionHeader(stringResource(R.string.cv_live_terminals), null) }
                items(live, key = { it.id }) { hit ->
                    val status = hit.session.agentStatus(hit.terminal.id)
                    val brand = AgentBrand.from(hit.terminal.agent ?: status?.tool, hit.terminal.name)
                    Row(Modifier.fillMaxWidth().clickable { onDismiss(); model.openTerminal(hit.computer, hit.terminal.id) }.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        AgentStatusDot(status?.state, 7.dp)
                        Spacer(Modifier.width(10.dp))
                        AgentIcon(brand, 17.dp)
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text(hit.terminal.name.ifBlank { untitled }, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(listOfNotNull(if (connected.size > 1) hit.computer.name else null, shortPath(hit.terminal.cwd ?: hit.terminal.workspacePath)).joinToString("  ·  "), fontSize = 11.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
                        }
                        AgentStatusBadge(status?.state)
                    }
                }
            }
            if (remote.isNotEmpty()) {
                item(key = "remote-h") { SectionHeader(stringResource(R.string.cv_all_conversations), if (truncated) stringResource(R.string.cv_top_matches) else null) }
                items(remote, key = { it.id }) { hit ->
                    val item = hit.item
                    val busy = resuming == hit.id
                    val tmux = item.agent == "tmux"
                    Row(
                        Modifier.fillMaxWidth().clickable(enabled = !busy && (item.resume != null || item.openSessionId != null)) {
                            resuming = hit.id
                            scope.launch {
                                val ws = hit.session.folders.firstOrNull { f -> f.path != null && item.cwd != null && (item.cwd == f.path || item.cwd!!.startsWith(f.path + "/")) }
                                val opened = hit.session.resumeHistoryItem(item, ws?.id, item.cwd ?: ws?.path)
                                resuming = null
                                if (opened != null) { onDismiss(); model.openTerminal(hit.computer, opened) }
                            }
                        }.padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        AgentIcon(AgentBrand.from(item.agent, item.title), 17.dp)
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text(item.title, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(listOfNotNull(if (connected.size > 1) hit.computer.name else null, if (tmux) "tmux" else item.agent, shortPath(item.cwd)).joinToString("  ·  "), fontSize = 11.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        if (busy) GeometricLoader(14.dp, c.muted)
                        else Text(stringResource(if (item.openSessionId != null) R.string.cv_open else if (tmux) R.string.cv_attach_tmux else R.string.cv_resume), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.accent)
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionHeader(title: String, trailing: String?) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Text(title.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.weight(1f))
        trailing?.let { Text(it, fontSize = 11.sp, color = c.muted) }
    }
}

private fun shortPath(path: String?): String? {
    val p = path?.trimEnd('/')?.takeIf { it.isNotEmpty() } ?: return null
    val parts = p.split('/').filter { it.isNotEmpty() }
    return if (parts.size <= 2) p else "…/" + parts.takeLast(2).joinToString("/")
}
