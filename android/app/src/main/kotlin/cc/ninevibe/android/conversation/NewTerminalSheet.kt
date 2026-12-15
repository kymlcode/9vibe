package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.VibeType
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.navigationBarsPadding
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
    NewTerminalDarkSheet(onDismiss) {
        // Top modal tab header: HStack(spacing: 18) { tabs, Spacer, close 32x32 }.padding(.horizontal, 18).padding(.top, 14), a white 0.08 rule under it
        Box(Modifier.fillMaxWidth()) {
            Row(Modifier.fillMaxWidth().padding(start = 18.dp, end = 18.dp, top = 14.dp), horizontalArrangement = Arrangement.spacedBy(18.dp), verticalAlignment = Alignment.Top) {
                listOf("apple.terminal" to R.string.new_terminal, "clock.arrow.circlepath" to R.string.cv_history).forEachIndexed { i, (icon, label) ->
                    val on = tab == i
                    Column(Modifier.clickable { tab = i }, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            SfIcon(icon, 13f, if (on) Color.White else DarkSecondary)
                            Text(stringResource(label), style = VibeType.subheadline.copy(fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium), color = if (on) Color.White else DarkSecondary)
                        }
                        Box(Modifier.width(IntrinsicSize.Max).fillMaxWidth().height(2.dp).background(if (on) Terracotta else Color.Transparent))
                    }
                }
                Spacer(Modifier.weight(1f))
                Box(Modifier.size(32.dp).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) { SfIcon("xmark", 15f, DarkSecondary, description = stringResource(R.string.close)) }
            }
            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(0.5.dp).background(Color.White.copy(alpha = 0.08f)))
        }
        if (tab == 0) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(18.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                val field = ContinuousShape(10.dp)
                if (workspaceName != null) Row(
                    Modifier.fillMaxWidth().clip(field).background(Color.White.copy(alpha = 0.05f)).border(1.dp, Color.White.copy(alpha = 0.1f), field).padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    SfIcon("folder", 17f, DarkSecondary)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(workspaceName, style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = Color.White)
                        if (!cwd.isNullOrEmpty()) Text(cwd, style = VibeType.caption2.copy(fontFamily = FontFamily.Monospace), color = DarkSecondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                    }
                }
                // 2-column engine grid, 10 pt apart
                Engine.values().toList().chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        pair.forEach { item ->
                            val on = engine == item
                            Row(
                                Modifier.weight(1f).height(44.dp).clip(field).background(if (on) Terracotta.copy(alpha = 0.14f) else Color.White.copy(alpha = 0.04f))
                                    .border(1.dp, if (on) Terracotta.copy(alpha = 0.8f) else Color.White.copy(alpha = 0.08f), field).clickable { engine = item }.padding(horizontal = 12.dp),
                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp),
                            ) {
                                AgentIcon(item.brand, 18.dp)
                                Text(item.title, style = VibeType.subheadline.copy(fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium), color = if (on) Color.White else Color.White.copy(alpha = 0.75f), maxLines = 1, modifier = Modifier.weight(1f))
                                if (on) SfIcon("checkmark", 12f, Terracotta)
                            }
                        }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
                engine.skipFlag?.let { flag ->
                    Row(Modifier.fillMaxWidth().clickable { skip = !skip }.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        SfIcon(if (skip) "checkmark.square.fill" else "square", 18f, if (skip) Terracotta else DarkSecondary)
                        Text(flag, style = sysFont(13f, mono = true), color = Color.White.copy(alpha = 0.85f))
                    }
                }
                offer?.let { o ->
                    val on = isSeparate(o)
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(Modifier.fillMaxWidth().clickable { separate = !on; prefs.edit().putBoolean("newTerminalSeparateFolder", !on).apply() }, verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            SfIcon(if (on) "checkmark.square.fill" else "square", 18f, if (on) Terracotta else DarkSecondary)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text(stringResource(R.string.gt_separate_folder), style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = Color.White.copy(alpha = 0.9f))
                                Text(stringResource(R.string.gt_separate_folder_hint), style = VibeType.caption, color = DarkSecondary)
                            }
                        }
                        if (on) {
                            var picking by remember { mutableStateOf(false) }
                            val currentState = stringResource(R.string.gt_current_state)
                            Row(
                                Modifier.fillMaxWidth().height(42.dp).clip(field).background(Color.White.copy(alpha = 0.06f)).clickable { picking = true }.padding(horizontal = 12.dp),
                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(stringResource(R.string.gt_start_from), style = VibeType.subheadline, color = DarkSecondary)
                                Spacer(Modifier.weight(1f))
                                SfIcon("arrow.triangle.branch", 12f, DarkSecondary)
                                Text(base ?: o.current ?: currentState, style = VibeType.subheadline, color = Color.White, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.weight(1f, fill = false))
                                SfIcon("chevron.up.chevron.down", 11f, DarkSecondary)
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
                    Text(stringResource(R.string.cv_name_optional), style = VibeType.caption, color = DarkSecondary)
                    Box(Modifier.fillMaxWidth().height(42.dp).clip(field).background(Color.White.copy(alpha = 0.06f)).border(1.dp, Color.White.copy(alpha = 0.12f), field).padding(horizontal = 12.dp), contentAlignment = Alignment.CenterStart) {
                        if (name.isEmpty()) Text(engine.placeholder(nextNumber), style = VibeType.body, color = Color(0x4DEBEBF5))
                        BasicTextField(name, { name = it }, singleLine = true, textStyle = VibeType.body.copy(color = Color.White), cursorBrush = SolidColor(Terracotta), modifier = Modifier.fillMaxWidth())
                    }
                }
            }
            error?.let { Text(it, style = VibeType.footnote, color = ConvColors.red, modifier = Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp)) }
            // Full-width Cancel / Create footer on a black 0.2 band
            Row(Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.2f)).padding(horizontal = 18.dp, vertical = 14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val button = ContinuousShape(10.dp)
                Box(Modifier.weight(1f).height(44.dp).clip(button).background(Color.White.copy(alpha = 0.08f)).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    Text(stringResource(R.string.cancel), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Color.White.copy(alpha = 0.85f))
                }
                Box(
                    Modifier.weight(1f).height(44.dp).clip(button).background(Terracotta).clickable(enabled = !creating) {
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
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    if (creating) GeometricLoader(13.dp, Color.White)
                    else Text(stringResource(if (engine == Engine.Terminal) R.string.cv_create else R.string.cv_lets_tao), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
                }
            }
        } else {
            val visible = history.filter { !session.isHistoryItemClaimed(it) }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when {
                    loadingHistory -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GeometricLoader(17.dp, Color.White) }
                    visible.isEmpty() -> Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically)) {
                        // ContentUnavailableView: a large symbol, a bold title, a secondary description
                        SfIcon("clock", 44f, DarkSecondary)
                        Text(stringResource(R.string.cv_no_recent), style = VibeType.title2.copy(fontWeight = FontWeight.Bold), color = Color.White, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        Text(stringResource(R.string.cv_no_recent_hint), style = VibeType.subheadline, color = DarkSecondary, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                    else -> LazyColumn(Modifier.fillMaxSize()) {
                        items(visible, key = { it.id }) { item ->
                            HistoryRow(item, enabled = !creating && (item.resume != null || item.openSessionId != null)) {
                                creating = true
                                scope.launch { onResumeHistory(item); onDismiss() }
                            }
                            Box(Modifier.padding(start = 16.dp).fillMaxWidth().height(0.5.dp).background(Color.White.copy(alpha = 0.12f)))
                        }
                    }
                }
            }
        }
    }
}

private val DarkSecondary = Color(0x99EBEBF5)
private val NewTerminalSheetBg = Color(22, 22, 26)

/** `.presentationDetents([.large])` with the drag indicator, forced dark (`.preferredColorScheme(.dark)`), on `Color(22, 22, 26)`. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun NewTerminalDarkSheet(onDismiss: () -> Unit, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    androidx.compose.material3.ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = androidx.compose.material3.rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = NewTerminalSheetBg, contentColor = Color.White,
    ) {
        Column(Modifier.androidx_navPadding().fillMaxHeight(0.94f), content = content)
    }
}

private fun Modifier.androidx_navPadding(): Modifier = this.then(Modifier.navigationBarsPadding())

/** One past conversation: its agent's mark, its title and folder, and a resume arrow (the dark sheet's list row). */
@Composable
internal fun HistoryRow(item: TerminalSession.AgentHistoryItem, enabled: Boolean = true, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        AgentIcon(AgentBrand.from(item.agent, item.title), 18.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(item.title, style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = Color.White.copy(alpha = if (enabled) 1f else 0.5f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            item.cwd?.let { Text(it, style = VibeType.caption2.copy(fontFamily = FontFamily.Monospace), color = DarkSecondary, maxLines = 1, overflow = TextOverflow.StartEllipsis) }
        }
        SfIcon("arrow.uturn.forward", 12f, DarkSecondary)
    }
}
