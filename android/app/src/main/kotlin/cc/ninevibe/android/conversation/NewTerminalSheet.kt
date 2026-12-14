package cc.ninevibe.android.conversation

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.UnfoldMore
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.CheckBoxOutlineBlank
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Redo
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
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
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.RemoteGit
import cc.ninevibe.transport.TaskFolderOffer
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.taskFolderOffer
import cc.ninevibe.transport.withTaskFolder
import kotlinx.coroutines.launch

/** What a new terminal can start with. The agents are typed into a fresh shell, and the host tags the terminal with them. */
private enum class Engine(val title: String, val brand: AgentBrand, val skipFlag: String?) {
    Terminal("Terminal", AgentBrand.Terminal, null), Claude("Claude Code", AgentBrand.Claude, "--dangerously-skip-permissions"),
    Codex("Codex", AgentBrand.Codex, "--full-auto"), OpenCode("OpenCode", AgentBrand.OpenCode, null),
    Antigravity("Antigravity", AgentBrand.Antigravity, "--dangerously-skip-permissions"), Gemini("Gemini CLI", AgentBrand.Gemini, null);

    val agentTag: String? get() = if (this == Terminal) null else name.lowercase()

    fun launchCommand(skip: Boolean): String? = when (this) {
        Terminal -> null
        Claude -> if (skip) "claude --dangerously-skip-permissions" else "claude"
        Codex -> if (skip) "codex --full-auto" else "codex"
        OpenCode -> "opencode"
        Antigravity -> if (skip) "agy --dangerously-skip-permissions" else "agy"
        Gemini -> "gemini"
    }

    fun placeholder(n: Int) = "${if (this == Terminal) "Term" else title.substringBefore(' ').let { if (this == Claude) "Claude" else it }} $n"
}

private val Terracotta = Color(217, 119, 87)

/**
 * The new-terminal sheet (the iPhone's `NewTerminalSheet`): pick a plain shell or an agent, name it, or resume a past conversation
 * of the folder. When the folder is in a git repository the computer offers "work in a separate folder": a copy of the project on
 * its own branch, made before the agent starts (and taken away again when the start fails or the sheet is closed first).
 */
@Composable
fun NewTerminalSheet(
    session: ComputerSession, workspaceName: String?, cwd: String?, nextNumber: Int,
    onCreate: suspend (name: String, agent: String?, command: String?, cwd: String?) -> Unit,
    onResumeHistory: suspend (TerminalSession.AgentHistoryItem) -> Unit,
    onDismiss: () -> Unit,
) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    var tab by remember { mutableStateOf(0) }
    var engine by rememberSaveable { mutableStateOf(Engine.Claude) }
    var skip by rememberSaveable { mutableStateOf(false) }
    var name by remember { mutableStateOf("") }
    var creating by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var history by remember { mutableStateOf<List<TerminalSession.AgentHistoryItem>>(emptyList()) }
    var loadingHistory by remember { mutableStateOf(false) }
    val context = androidx.compose.ui.platform.LocalContext.current
    val prefs = remember { context.getSharedPreferences("new_terminal", android.content.Context.MODE_PRIVATE) }
    val separateLastTime = remember { prefs.getBoolean("newTerminalSeparateFolder", false) }
    // Null while the computer has not answered, when the folder is in no repository, and from an older host.
    var offer by remember { mutableStateOf<TaskFolderOffer?>(null) }
    var offerLoaded by remember { mutableStateOf(false) }
    var separate by remember { mutableStateOf<Boolean?>(null) }
    var base by remember { mutableStateOf<String?>(null) }
    var creation by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    // Closed while a folder is being made: it goes away again instead of starting an agent nobody waits for.
    androidx.compose.runtime.DisposableEffect(Unit) { onDispose { creation?.cancel() } }
    suspend fun loadOffer(): TaskFolderOffer? {
        if (!offerLoaded && !cwd.isNullOrEmpty()) offer = session.git.taskFolderOffer(cwd)
        offerLoaded = true
        return offer
    }
    fun isSeparate(o: TaskFolderOffer) = separate ?: (separateLastTime && !o.isInTaskFolder)
    LaunchedEffect(Unit) {
        // Until the computer answers: the phone may still be connecting.
        while (!offerLoaded) {
            try { loadOffer() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) {}
            if (!offerLoaded) kotlinx.coroutines.delay(1000)
        }
    }
    LaunchedEffect(tab) {
        if (tab == 1 && history.isEmpty()) { loadingHistory = true; history = session.listAgentSessions(cwd); loadingHistory = false }
    }
    ConvSheet(stringResource(R.string.new_terminal), onDismiss) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            listOf(Icons.Default.Terminal to R.string.new_terminal, Icons.Default.History to R.string.cv_history).forEachIndexed { i, (icon, label) ->
                val on = tab == i
                Column(Modifier.clickable { tab = i }) {
                    Row(Modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(icon, null, tint = if (on) c.foreground else c.muted, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(label), fontSize = 14.sp, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium, color = if (on) c.foreground else c.muted)
                    }
                    Box(Modifier.fillMaxWidth().height(2.dp).background(if (on) Terracotta else Color.Transparent))
                }
            }
        }
        if (tab == 0) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                if (workspaceName != null) Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Folder, null, tint = c.muted, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Column {
                        Text(workspaceName, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground)
                        if (!cwd.isNullOrEmpty()) Text(cwd, fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                    }
                }
                Engine.values().toList().chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        pair.forEach { item ->
                            val on = engine == item
                            Row(
                                Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).background(c.elevated).border(1.dp, if (on) Terracotta.copy(alpha = 0.8f) else c.border, RoundedCornerShape(10.dp))
                                    .clickable { engine = item }.padding(horizontal = 12.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                AgentIcon(item.brand, 18.dp)
                                Spacer(Modifier.width(9.dp))
                                Text(item.title, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, modifier = Modifier.weight(1f))
                                if (on) Icon(Icons.Default.Check, null, tint = Terracotta, modifier = Modifier.size(14.dp))
                            }
                        }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
                engine.skipFlag?.let { flag ->
                    Row(Modifier.clickable { skip = !skip }, verticalAlignment = Alignment.CenterVertically) {
                        Icon(if (skip) Icons.Default.CheckBox else Icons.Default.CheckBoxOutlineBlank, null, tint = if (skip) Terracotta else c.muted, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(10.dp))
                        Text(flag, fontSize = 13.sp, fontFamily = FontFamily.Monospace, color = c.foreground)
                    }
                }
                offer?.let { o ->
                    val on = isSeparate(o)
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(Modifier.clickable { separate = !on; prefs.edit().putBoolean("newTerminalSeparateFolder", !on).apply() }, verticalAlignment = Alignment.Top) {
                            Icon(if (on) Icons.Default.CheckBox else Icons.Default.CheckBoxOutlineBlank, null, tint = if (on) Terracotta else c.muted, modifier = Modifier.size(20.dp))
                            Spacer(Modifier.width(10.dp))
                            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text(stringResource(R.string.gt_separate_folder), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground)
                                Text(stringResource(R.string.gt_separate_folder_hint), fontSize = 12.sp, color = c.muted)
                            }
                        }
                        if (on) {
                            var picking by remember { mutableStateOf(false) }
                            val currentState = stringResource(R.string.gt_current_state)
                            Row(
                                Modifier.fillMaxWidth().height(42.dp).clip(RoundedCornerShape(10.dp)).background(c.elevated).clickable { picking = true }.padding(horizontal = 12.dp),
                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(stringResource(R.string.gt_start_from), fontSize = 14.sp, color = c.muted)
                                Spacer(Modifier.weight(1f))
                                Icon(Icons.Default.AccountTree, null, tint = c.muted, modifier = Modifier.size(13.dp))
                                Text(base ?: o.current ?: currentState, fontSize = 14.sp, color = c.foreground, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.weight(1f, fill = false))
                                Icon(Icons.Default.UnfoldMore, null, tint = c.muted, modifier = Modifier.size(15.dp))
                            }
                            if (picking) cc.ninevibe.android.ui.VibeMenuSheet(
                                cc.ninevibe.android.ui.MenuSpec(
                                    stringResource(R.string.gt_start_from),
                                    listOf(cc.ninevibe.android.ui.MenuSection("base", buildList {
                                        add(cc.ninevibe.android.ui.MenuItem("current", o.current ?: currentState, icon = Icons.Default.AccountTree, selected = base == null) { base = null })
                                        o.others.forEach { b -> add(cc.ninevibe.android.ui.MenuItem("b-$b", b, icon = Icons.Default.AccountTree, selected = base == b) { base = b }) }
                                    })),
                                    icon = Icons.Default.AccountTree,
                                ),
                                onDismiss = { picking = false },
                            )
                        }
                    }
                }
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.cv_name_optional), fontSize = 12.sp, color = c.muted)
                    Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.elevated).padding(horizontal = 12.dp, vertical = 11.dp)) {
                        if (name.isEmpty()) Text(engine.placeholder(nextNumber), fontSize = 15.sp, color = c.muted.copy(alpha = 0.7f))
                        BasicTextField(name, { name = it }, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 15.sp), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
                    }
                }
            }
            error?.let { Text(it, fontSize = 12.sp, color = Color(0xFFFF3B30), modifier = Modifier.padding(horizontal = 16.dp)) }
            Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.cancel), fontSize = 15.sp, fontWeight = FontWeight.Medium, color = c.foreground, textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    modifier = Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).background(c.elevated).clickable(onClick = onDismiss).padding(vertical = 12.dp))
                Box(
                    Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).background(Terracotta).clickable(enabled = !creating) {
                        creating = true; error = null
                        val finalName = name.trim().ifEmpty { engine.placeholder(nextNumber) }
                        creation = scope.launch {
                            try {
                                // Asked again when the answer is not there yet: an agent must not land in the project because the button was quick.
                                val o = if (separate ?: separateLastTime) loadOffer() else null
                                if (cwd != null && o != null && isSeparate(o)) {
                                    session.git.withTaskFolder(cwd, finalName, base) { folder -> onCreate(finalName, engine.agentTag, engine.launchCommand(skip), folder.cwd) }
                                } else {
                                    onCreate(finalName, engine.agentTag, engine.launchCommand(skip), cwd)
                                }
                                onDismiss()
                            }
                            catch (e: kotlinx.coroutines.CancellationException) { throw e }
                            catch (e: Exception) { error = if (e is RemoteGit.GitError) GitModel.describe(e) else e.message ?: ""; creating = false }
                        }
                    }.padding(vertical = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    if (creating) GeometricLoader(18.dp, Color.White)
                    else Text(stringResource(if (engine == Engine.Terminal) R.string.cv_create else R.string.cv_lets_go), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
                }
            }
        } else {
            val visible = history.filter { !session.isHistoryItemClaimed(it) }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when {
                    loadingHistory -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GeometricLoader(28.dp, c.accent) }
                    visible.isEmpty() -> Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                        Icon(Icons.Default.History, null, tint = c.muted, modifier = Modifier.size(28.dp))
                        Spacer(Modifier.height(8.dp))
                        Text(stringResource(R.string.cv_no_recent), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
                        Text(stringResource(R.string.cv_no_recent_hint), fontSize = 12.sp, color = c.muted, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                    else -> LazyColumn(Modifier.fillMaxSize()) {
                        items(visible, key = { it.id }) { item ->
                            HistoryRow(item, enabled = !creating && (item.resume != null || item.openSessionId != null)) {
                                creating = true
                                scope.launch { onResumeHistory(item); onDismiss() }
                            }
                        }
                    }
                }
            }
        }
    }
}

/** One past conversation: its agent's mark, its title and folder, and a resume arrow. */
@Composable
internal fun HistoryRow(item: TerminalSession.AgentHistoryItem, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        AgentIcon(AgentBrand.from(item.agent, item.title), 18.dp)
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(item.title, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = if (enabled) c.foreground else c.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
            item.cwd?.let { Text(it, fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis) }
        }
        Icon(Icons.Default.Redo, null, tint = c.muted, modifier = Modifier.size(16.dp))
    }
}
