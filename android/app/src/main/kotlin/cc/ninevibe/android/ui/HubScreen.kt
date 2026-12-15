package cc.ninevibe.android.ui

import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.ChatBubble
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Speed
import cc.ninevibe.android.conversation.AgentStatusBadge
import cc.ninevibe.android.conversation.AgentStatusDot
import cc.ninevibe.android.conversation.StackedAgentIcons
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.transport.TerminalSession.AgentStatus
import kotlinx.coroutines.launch
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.ViewAgenda
import androidx.compose.material.icons.filled.ViewList
import androidx.compose.material.icons.filled.ViewQuilt
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.LinkOff
import androidx.compose.material.icons.filled.Link
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.HubGrouping
import cc.ninevibe.android.model.HubTab
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.look.FoldLayoutPolicy
import cc.ninevibe.android.look.LocalFoldState
import cc.ninevibe.android.settings.SettingsTab
import cc.ninevibe.android.settings.SETTINGS_TWO_PANE_WIDTH
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.files.DirectoryPickerSheet
import cc.ninevibe.android.git.BranchLabel
import cc.ninevibe.android.git.WorkingFoldersSheet
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.GitWorktree
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.WorktreeLosses
import cc.ninevibe.transport.losses
import java.net.URI

/** What the hub asks about before it acts. */
private sealed class HubDialog {
    data class RenameComputer(val c: Computer) : HubDialog()
    data class DeleteComputer(val c: Computer) : HubDialog()
    data class NewFolder(val c: Computer) : HubDialog()
    data class RenameFolder(val c: Computer, val id: String, val name: String) : HubDialog()
    data class DeleteFolder(val c: Computer, val id: String, val name: String) : HubDialog()
    data class RenameSession(val c: Computer, val id: String, val name: String) : HubDialog()
    data class CloseOthers(val c: Computer, val ids: List<String>) : HubDialog()
    data class WorkingFolders(val c: Computer, val project: String, val title: String, val workspaceId: String?) : HubDialog()
    /** A session about to be closed together with its own folder, and what that folder holds. */
    data class ClosingWithFolder(val c: Computer, val item: TerminalSession.Summary, val folder: GitWorktree, val losses: WorktreeLosses) : HubDialog()
    data class FolderError(val text: String) : HubDialog()
}

/** The home screen: the sessions of every computer, the remote desktop, the settings, and the dock between them (the iPhone's `HomeHubView`). */
@Composable
fun HubScreen(model: AppModel, onAdd: () -> Unit, onPairAgain: (Computer) -> Unit) {
    val c = Hub.colors
    var menu by remember { mutableStateOf<MenuSpec?>(null) }
    var dialog by remember { mutableStateOf<HubDialog?>(null) }
    val hubScope = androidx.compose.runtime.rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val noticeSession = model.computers.firstNotNullOfOrNull { comp -> model.session(comp.id)?.takeIf { it.notice != null } }
    val noticeText = noticeSession?.notice?.let { noticeString(it) }
    LaunchedEffect(noticeSession?.notice) {
        if (noticeText != null) { snackbar.showSnackbar(noticeText); noticeSession?.notice = null }
    }

    androidx.activity.compose.BackHandler(enabled = model.tab != HubTab.Sessions) { model.tab = HubTab.Sessions }
    BoxWithConstraints(Modifier.fillMaxSize().background(c.background)) {
        val fold = LocalFoldState.current
        val layout = FoldLayoutPolicy.resolve(fold.isFoldHardware, fold.status, maxWidth.value, maxHeight.value, model.tab == HubTab.Desktop)
        // A settings page opened on a narrow window is a screen of its own, as on the iPhone: the dock steps aside.
        val dockHidden = model.tab == HubTab.Settings && model.settingsPane != null && maxWidth < SETTINGS_TWO_PANE_WIDTH
        Row(Modifier.fillMaxSize()) {
            if (layout.isNavLeading && !dockHidden) HubDock(model, vertical = true, Modifier.align(Alignment.CenterVertically))
            Box(Modifier.weight(1f).fillMaxHeight()) {
                Column(Modifier.fillMaxSize().statusBarsPadding()) {
                    when (model.tab) {
                        HubTab.Sessions -> {
                            HubTopBar(model, onAdd)
                            SessionsTab(model, onAdd, onPairAgain, { menu = it }, { dialog = it })
                        }
                        HubTab.Desktop -> DesktopTab(model, onAdd, onPairAgain)
                        HubTab.Settings -> SettingsTab(model, onAdd, { dialog = HubDialog.RenameComputer(it) }, { dialog = HubDialog.DeleteComputer(it) })
                    }
                }
                if (layout.isNavBottom && !dockHidden) HubDock(model, vertical = false, Modifier.align(Alignment.BottomCenter))
                SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter).padding(bottom = 80.dp))
            }
            if (layout.isNavTrailing && !dockHidden) HubDock(model, vertical = true, Modifier.align(Alignment.CenterVertically))
        }
    }
    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    if (model.showGlobalSearch) cc.ninevibe.android.conversation.GlobalSessionSearchSheet(model) { model.showGlobalSearch = false }
    HubDialogs(model, dialog, hubScope, ask = { dialog = it }) { dialog = null }
}

@Composable
private fun HubTopBar(model: AppModel, onAdd: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(stringResource(R.string.app_name), fontSize = 20.sp, fontWeight = FontWeight.Bold, color = c.foreground)
        Spacer(Modifier.width(8.dp))
        StatusDot(CalmStatus.tone(model.activeSession))
        Spacer(Modifier.weight(1f))
        model.computers.firstOrNull { model.session(it.id)?.phase == Phase.Connected }?.let { first ->
            BarButton(Icons.Default.Speed, stringResource(R.string.cv_usage_host)) { model.usageComputerId = first.id }
        }
        BarButton(Icons.Default.Search, stringResource(R.string.cv_search_sessions)) { model.showGlobalSearch = true }
        BarButton(if (model.gridMode) Icons.Default.ViewList else Icons.Default.GridView, stringResource(if (model.gridMode) R.string.hub_list_view else R.string.hub_grid_view)) { model.chooseGridMode(!model.gridMode) }
        BarButton(Icons.Default.Add, stringResource(R.string.add_computer), onAdd)
        val user = model.authState.user
        if (model.isSignedIn && user != null) {
            Box(Modifier.size(40.dp).clip(CircleShape).clickable { model.openSettings(AppModel.SettingsPane.Account) }, contentAlignment = Alignment.Center) {
                cc.ninevibe.android.account.UserAvatar(user, model.avatars, 28.dp)
            }
        } else BarButton(Icons.Default.AccountCircle, stringResource(R.string.ac_sign_in_up)) { model.requireSignIn(null) }
    }
}

@Composable
internal fun BarButton(icon: ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.size(40.dp).clip(CircleShape).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = Hub.colors.foreground.copy(alpha = 0.85f), modifier = Modifier.size(22.dp))
    }
}

/** The floating capsule: Sessions, Canvas, Desktop, Settings. On a rail (a folded phone, a wide desktop page) it stands on its side. */
@Composable
private fun HubDock(model: AppModel, vertical: Boolean, modifier: Modifier) {
    val c = Hub.colors
    val shape = if (vertical) RoundedCornerShape(28.dp) else CircleShape
    val items: @Composable () -> Unit = {
        DockItem(Icons.Default.Terminal, stringResource(R.string.hub_tab_sessions), model.tab == HubTab.Sessions) { model.tab = HubTab.Sessions }
        DockItem(Icons.Default.ViewQuilt, stringResource(R.string.hub_tab_canvas), false) {
            (model.active ?: model.computers.firstOrNull())?.let { model.openCanvas(it) }
        }
        DockItem(Icons.Default.DesktopWindows, stringResource(R.string.hub_tab_desktop), model.tab == HubTab.Desktop) {
            if (model.activeSession == null) (model.active ?: model.computers.firstOrNull())?.let { model.activate(it) }
            model.tab = HubTab.Desktop
        }
        DockItem(Icons.Default.Settings, stringResource(R.string.hub_tab_settings), model.tab == HubTab.Settings) { model.tab = HubTab.Settings }
    }
    if (vertical) Column(
        modifier.statusBarsPadding().navigationBarsPadding().padding(horizontal = 8.dp).clip(shape).background(c.elevated)
            .border(0.7.dp, c.border, shape).padding(horizontal = 5.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp), horizontalAlignment = Alignment.CenterHorizontally,
    ) { items() } else Row(
        modifier.navigationBarsPadding().padding(bottom = 10.dp).clip(shape).background(c.elevated)
            .border(0.7.dp, c.border, shape).padding(horizontal = 6.dp, vertical = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) { items() }
}

@Composable
private fun DockItem(icon: ImageVector, label: String, selected: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    Column(
        Modifier.clip(CircleShape).background(if (selected) c.accent.copy(alpha = 0.16f) else Color.Transparent)
            .clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(icon, null, tint = if (selected) c.accent else c.muted, modifier = Modifier.size(20.dp))
        Text(label, fontSize = 10.sp, fontWeight = FontWeight.Medium, color = if (selected) c.accent else c.muted, maxLines = 1)
    }
}

// sessions tab

@Composable
private fun SessionsTab(model: AppModel, onAdd: () -> Unit, onPairAgain: (Computer) -> Unit, showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit) {
    val c = Hub.colors
    var collapsedComputers by remember { mutableStateOf(setOf<String>()) }
    var collapsedGroups by remember { mutableStateOf(setOf<String>()) }
    if (model.computers.isEmpty()) {
        cc.ninevibe.android.account.EmptyComputersView(model)
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 96.dp)) {
        if (!model.canUseConnectedFeatures) item(key = "sign-in-required") { cc.ninevibe.android.account.SignInRequiredBanner(model, Modifier.padding(vertical = 6.dp)) }
        model.computers.forEach { computer ->
            computerSection(model, computer, collapsedComputers, { id -> collapsedComputers = collapsedComputers.toggle(id) }, collapsedGroups,
                { key -> collapsedGroups = collapsedGroups.toggle(key) }, onPairAgain, showMenu, ask)
        }
    }
}

private fun Set<String>.toggle(x: String) = if (x in this) this - x else this + x

private fun LazyListScope.computerSection(
    model: AppModel,
    computer: Computer,
    collapsed: Set<String>,
    toggleComputer: (String) -> Unit,
    collapsedGroups: Set<String>,
    toggleGroup: (String) -> Unit,
    onPairAgain: (Computer) -> Unit,
    showMenu: (MenuSpec) -> Unit,
    ask: (HubDialog) -> Unit,
) {
    val session = model.session(computer.id)
    val expanded = computer.id !in collapsed
    item(key = "computer-${computer.id}") { ComputerHeader(model, computer, session, expanded, { toggleComputer(computer.id) }, showMenu, ask) }
    if (!expanded) return
    val phase = session?.phase ?: Phase.Idle
    when (phase) {
        Phase.Idle -> item(key = "idle-${computer.id}") {
            StatusCard {
                Pill(stringResource(R.string.hub_connect), icon = Icons.Default.Link, active = true, fontSize = 13f) { model.connect(computer) }
            }
        }
        Phase.Connecting -> {
            item(key = "connecting-${computer.id}") { StatusCard { PatientLoading(LoadingKind.Computer(displayName(computer)), compact = true) } }
            if (session?.hasLoadedTerminals == true) groupItems(model, computer, session, collapsedGroups, toggleGroup, showMenu, ask, dimmed = true)
        }
        Phase.AwaitingApproval -> item(key = "approval-${computer.id}") {
            val c = Hub.colors
            StatusCard {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.hub_awaiting_title), fontWeight = FontWeight.SemiBold, fontSize = 14.sp, color = c.foreground)
                    Text(stringResource(R.string.hub_awaiting_body), fontSize = 12.sp, color = c.muted)
                    session?.let {
                        Text(stringResource(R.string.hub_device_code_label), fontSize = 11.sp, color = c.muted)
                        Text(CalmStatus.deviceCode(it.deviceId), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace, color = c.foreground)
                    }
                }
            }
        }
        is Phase.Failed -> {
            item(key = "failed-${computer.id}") {
                val c = Hub.colors
                StatusCard {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(failureText(phase.failure), fontSize = 13.sp, color = c.foreground)
                        if (session?.reconnecting == true) {
                            PatientLoading(LoadingKind.Reconnecting, compact = true)
                            Pill(stringResource(R.string.hub_reconnect_now), icon = Icons.Default.Refresh) { session.connect() }
                        } else {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                if (phase.failure.needsPairing) Pill(stringResource(R.string.pair_again), icon = Icons.Default.Add, active = true, fontSize = 13f) { onPairAgain(computer) }
                                else Pill(stringResource(R.string.hub_reconnect), icon = Icons.Default.Refresh, active = true, fontSize = 13f) { model.connect(computer) }
                            }
                        }
                    }
                }
            }
            if (session?.hasLoadedTerminals == true) groupItems(model, computer, session, collapsedGroups, toggleGroup, showMenu, ask, dimmed = true)
        }
        Phase.Connected -> groupItems(model, computer, session!!, collapsedGroups, toggleGroup, showMenu, ask, dimmed = false)
    }
}

@Composable
private fun StatusCard(content: @Composable () -> Unit) {
    val c = Hub.colors
    Box(Modifier.fillMaxWidth().padding(start = 28.dp, end = 8.dp, top = 4.dp, bottom = 6.dp).hubCard(c).padding(12.dp)) { content() }
}

@Composable
private fun ComputerHeader(model: AppModel, computer: Computer, session: ComputerSession?, expanded: Boolean, toggle: () -> Unit, showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit) {
    val c = Hub.colors
    val phase = session?.phase ?: Phase.Idle
    val connected = phase == Phase.Connected
    val title = displayName(computer)
    val spec = computerMenu(model, computer, session, ask)
    Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).clickable(onClick = toggle).padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(if (expanded) Icons.Default.ExpandMore else Icons.Default.ChevronRight, null, tint = c.muted, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(4.dp))
            Icon(Icons.Default.Computer, null, tint = c.foreground.copy(alpha = 0.85f), modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(7.dp))
            StatusDot(CalmStatus.tone(session))
            Spacer(Modifier.width(7.dp))
            Column(Modifier.weight(1f, fill = false)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (connected && session != null) {
                        val (working, blocked, done) = session.agentActivityCounts
                        if (blocked > 0) ActivityChip(blocked, Icons.Default.ChatBubble, Color(0xFFFF9500))
                        if (working > 0) ActivityChip(working, Icons.Default.AutoAwesome, c.accent)
                        if (done > 0) ActivityChip(done, Icons.Default.CheckCircle, Color(0xFF34C759))
                    }
                }
                if (!connected) {
                    val host = try { URI(computer.serverUrl).host } catch (_: Exception) { null }
                    host?.let { Text(it, fontSize = 11.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                }
            }
        }
        if (connected) {
            BarButton(Icons.Default.CreateNewFolder, stringResource(R.string.hub_new_folder)) { ask(HubDialog.NewFolder(computer)) }
            BarButton(Icons.Default.Folder, stringResource(R.string.hub_files)) { model.openFiles(computer) }
        }
        BarButton(Icons.Default.MoreHoriz, stringResource(R.string.more)) { showMenu(spec) }
    }
}

@Composable
private fun computerMenu(model: AppModel, computer: Computer, session: ComputerSession?, ask: (HubDialog) -> Unit): MenuSpec {
    val phase = session?.phase ?: Phase.Idle
    val connected = phase == Phase.Connected
    val ungrouped = if (session != null) HubGrouping.ungroupedIds(session.hostTerminals, session.folders) else emptyList()
    val first = buildList {
        add(MenuItem("canvas", stringResource(R.string.hub_open_canvas), icon = Icons.Default.ViewQuilt) { model.openCanvas(computer) })
        add(MenuItem("desktop", stringResource(R.string.hub_remote_desktop), icon = Icons.Default.DesktopWindows) { model.activate(computer); model.tab = HubTab.Desktop })
        if (connected) {
            add(MenuItem("folder", stringResource(R.string.hub_new_folder), icon = Icons.Default.CreateNewFolder) { ask(HubDialog.NewFolder(computer)) })
            add(MenuItem("terminal", stringResource(R.string.new_terminal), icon = Icons.Default.Add) { model.newTerminal(computer, null) })
            add(MenuItem("usage", stringResource(R.string.cv_usage_host), icon = Icons.Default.AutoAwesome) { model.usageComputerId = computer.id })
            if (ungrouped.isNotEmpty()) add(MenuItem("closeothers", stringResource(R.string.hub_close_all_other), icon = Icons.Default.Close, destructive = true) { ask(HubDialog.CloseOthers(computer, ungrouped)) })
        }
    }
    val second = buildList {
        add(MenuItem("rename", stringResource(R.string.hub_rename_computer), icon = Icons.Default.Edit) { ask(HubDialog.RenameComputer(computer)) })
        when {
            connected -> {
                add(MenuItem("refresh", stringResource(R.string.hub_refresh), icon = Icons.Default.Refresh) { session?.refresh() })
                add(MenuItem("disconnect", stringResource(R.string.hub_disconnect), icon = Icons.Default.LinkOff) { model.disconnect(computer) })
            }
            phase is Phase.Failed -> add(MenuItem("reconnect", stringResource(R.string.hub_reconnect), icon = Icons.Default.Refresh) { model.connect(computer) })
            phase == Phase.Idle -> add(MenuItem("connect", stringResource(R.string.hub_connect), icon = Icons.Default.Link) { model.connect(computer) })
            else -> {}
        }
    }
    return MenuSpec(
        title = displayName(computer),
        icon = Icons.Default.Computer,
        sections = listOf(
            MenuSection("main", first), MenuSection("manage", second),
            MenuSection("delete", listOf(MenuItem("delete", stringResource(R.string.hub_delete), icon = Icons.Default.Delete, destructive = true) { ask(HubDialog.DeleteComputer(computer)) })),
        ),
    )
}

// terminals of one computer

private fun LazyListScope.groupItems(
    model: AppModel,
    computer: Computer,
    session: ComputerSession,
    collapsedGroups: Set<String>,
    toggleGroup: (String) -> Unit,
    showMenu: (MenuSpec) -> Unit,
    ask: (HubDialog) -> Unit,
    dimmed: Boolean,
) {
    val groups = HubGrouping.groups(session.hostTerminals, session.folders, WORKSPACE_TITLE, OTHER_TITLE)
    groups.forEach { group ->
        val key = "${computer.id}:${group.id}"
        val expanded = key !in collapsedGroups
        item(key = "group-$key") { GroupHeader(model, computer, session, group, expanded, { toggleGroup(key) }, showMenu, ask, dimmed) }
        if (!expanded) return@forEach
        if (model.historyShown.contains(key) && session.phase == Phase.Connected) item(key = "history-$key") { GroupHistory(model, computer, session, group, key) }
        if (model.gridMode) {
            group.sessions.chunked(2).forEachIndexed { i, pair ->
                item(key = "grid-$key-$i") {
                    Row(Modifier.fillMaxWidth().padding(start = 18.dp, top = 4.dp, bottom = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        pair.forEach { t -> Box(Modifier.weight(1f)) { SessionCard(model, computer, session, group, t, showMenu, ask, dimmed) } }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
            }
        } else {
            group.sessions.forEach { t ->
                item(key = "row-$key-${t.id}") { SessionRow(model, computer, session, group, t, showMenu, ask, dimmed) }
            }
        }
    }
}

// The folder titles for the two fallback groups (read once per recomposition of the list).
private const val WORKSPACE_TITLE = "\u0000workspace"
private const val OTHER_TITLE = "\u0000other"

@Composable
private fun groupTitle(group: HubGrouping.Group): String = when (group.title) {
    WORKSPACE_TITLE -> stringResource(R.string.hub_workspace)
    OTHER_TITLE -> stringResource(R.string.hub_other_terminals)
    else -> group.title
}

@Composable
private fun GroupHeader(
    model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, expanded: Boolean,
    toggle: () -> Unit, showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit, dimmed: Boolean,
) {
    val c = Hub.colors
    val title = groupTitle(group)
    val connected = session.phase == Phase.Connected
    val isOtherWithSessions = connected && group.workspaceId == null && group.sessions.isNotEmpty()
    val groupSpec: MenuSpec? = if (connected) {
        val main = buildList {
            add(MenuItem("new", stringResource(R.string.new_terminal), icon = Icons.Default.Add) { model.newTerminal(computer, group) })
            if (isOtherWithSessions) add(MenuItem("closeall", stringResource(R.string.hub_close_all_other), icon = Icons.Default.Close, destructive = true) { ask(HubDialog.CloseOthers(computer, group.sessions.map { it.id })) })
            group.path?.let { path ->
                add(MenuItem("folder", stringResource(R.string.hub_open_folder), icon = Icons.Default.Folder) { model.openFiles(computer, path) })
                add(MenuItem("workingfolders", stringResource(R.string.gt_working_folders), icon = Icons.Default.AccountTree) { ask(HubDialog.WorkingFolders(computer, path, group.title, group.workspaceId)) })
            }
        }
        val manage = if (group.workspaceId != null) listOf(
            MenuItem("rename", stringResource(R.string.hub_rename_folder), icon = Icons.Default.Edit) { ask(HubDialog.RenameFolder(computer, group.workspaceId, group.title)) },
            MenuItem("delete", stringResource(R.string.hub_delete_folder), icon = Icons.Default.Delete, destructive = true) { ask(HubDialog.DeleteFolder(computer, group.workspaceId, group.title)) },
        ) else emptyList()
        MenuSpec(title, listOf(MenuSection("main", main), MenuSection("manage", manage)), computer.name.ifEmpty { null }, Icons.Default.Folder)
    } else null
    Row(Modifier.fillMaxWidth().padding(start = 18.dp, top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).clickable(onClick = toggle).padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(if (expanded) Icons.Default.ExpandMore else Icons.Default.ChevronRight, null, tint = c.muted, modifier = Modifier.size(14.dp))
            Spacer(Modifier.width(4.dp))
            Icon(if (group.workspaceId == null) Icons.Default.Terminal else Icons.Default.Folder, null, tint = c.muted, modifier = Modifier.size(15.dp))
            Spacer(Modifier.width(6.dp))
            Text(title.uppercase(), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.foreground.copy(alpha = 0.9f), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            Spacer(Modifier.width(6.dp))
            Text("${group.sessions.size}", fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.muted)
        }
        if (isOtherWithSessions) {
            Pill(stringResource(R.string.hub_close_all), icon = Icons.Default.Close) { ask(HubDialog.CloseOthers(computer, group.sessions.map { it.id })) }
            Spacer(Modifier.width(6.dp))
        }
        val discovered = if (connected) session.visibleHistory(group.id) else emptyList()
        val historyKey = "${computer.id}:${group.id}"
        if (connected && (group.workspaceId != null || discovered.isNotEmpty())) {
            val shown = historyKey in model.historyShown
            Pill(stringResource(R.string.cv_history) + if (discovered.isNotEmpty()) " ${discovered.size}" else "", icon = Icons.Default.History, active = shown) {
                if (shown) { model.historyShown = model.historyShown - historyKey; model.historyExpanded = model.historyExpanded - historyKey }
                else { model.historyShown = model.historyShown + historyKey; session.refreshHistoryAsync(group.id, group.path) }
            }
            Spacer(Modifier.width(6.dp))
        }
        if (connected) {
            BarButton(Icons.Default.Add, stringResource(R.string.new_terminal)) { model.newTerminal(computer, group) }
            BarButton(Icons.Default.MoreHoriz, stringResource(R.string.more)) { showMenu(groupSpec!!) }
        }
    }
}

@Composable
private fun sessionMenu(model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, t: TerminalSession.Summary, inCanvas: Boolean, ask: (HubDialog) -> Unit): MenuSpec {
    val title = HubGrouping.displayTitle(t.name, stringResource(R.string.tab_terminal))
    val main = listOf(
        MenuItem("open", stringResource(R.string.hub_open_in_canvas), icon = Icons.Default.ViewQuilt) { model.openTerminal(computer, t.id) },
        MenuItem("add", stringResource(R.string.hub_add_to_canvas), icon = Icons.Default.Add, disabled = inCanvas) { model.addTerminalToCanvas(computer, t.id) },
        MenuItem("rename", stringResource(R.string.hub_rename_session), icon = Icons.Default.Edit) { ask(HubDialog.RenameSession(computer, t.id, title)) },
    )
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val close = buildList {
        add(MenuItem("close", stringResource(R.string.hub_close_terminal), icon = Icons.Default.Close, destructive = true) { session.closeTerminal(t.id) })
        // Only a session that has a folder of its own, made for it: the person's own folders are never offered.
        t.taskFolder?.let { folder ->
            add(MenuItem("closefolder", stringResource(R.string.hub_close_and_delete_folder), icon = Icons.Default.Delete, destructive = true) {
                scope.launch {
                    try {
                        ask(HubDialog.ClosingWithFolder(computer, t, folder, session.git.losses(folder.path, folder.main)))
                    } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                        ask(HubDialog.FolderError(GitModel.describe(e)))
                    }
                }
            })
        }
    }
    return MenuSpec(title, listOf(MenuSection("main", main), MenuSection("close", close)), t.git?.branch ?: computer.name.ifEmpty { null }, Icons.Default.Terminal)
}

@Composable
private fun SessionRow(
    model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, t: TerminalSession.Summary,
    showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit, dimmed: Boolean,
) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") model.workspaceTick
    val inCanvas = model.workspaceIn(computer.id)?.let { ws -> ws.workspace.holder(t.id, null) != null } == true
    val title = HubGrouping.displayTitle(t.name, stringResource(R.string.tab_terminal))
    val spec = sessionMenu(model, computer, session, group, t, inCanvas, ask)
    Row(
        Modifier.fillMaxWidth().padding(start = 18.dp, top = 2.dp, bottom = 2.dp).alphaIf(dimmed).clip(RoundedCornerShape(10.dp))
            .clickable(enabled = !dimmed) { model.openTerminal(computer, t.id) }.padding(start = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val status = session.agentStatus(t.id)
        if (dimmed) StatusDot(Tone.Idle, 6.dp) else AgentStatusDot(status?.state ?: AgentStatus.State.Idle, 7.dp)
        Spacer(Modifier.width(8.dp))
        StackedAgentIcons(AgentBrand.resolveAll(t.agentsUsed, t.agent ?: status?.tool, t.name).ifEmpty { listOf(AgentBrand.from(t.agent ?: status?.tool, t.name)) }, 17.dp)
        Spacer(Modifier.width(7.dp))
        Text(title, fontSize = 15.sp, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        t.ownBranch?.let { Spacer(Modifier.width(6.dp)); BranchLabel(it, modifier = Modifier.weight(1f, fill = false)) }
        Spacer(Modifier.weight(1f))
        if (!dimmed) AgentStatusBadge(status?.state)
        if (inCanvas) Icon(Icons.Default.ViewQuilt, stringResource(R.string.hub_in_canvas), tint = c.accent, modifier = Modifier.size(14.dp))
        BarButton(Icons.Default.MoreHoriz, stringResource(R.string.more)) { showMenu(spec) }
    }
}

@Composable
private fun ActivityChip(count: Int, icon: androidx.compose.ui.graphics.vector.ImageVector, tint: Color) {
    Row(Modifier.padding(start = 6.dp).clip(CircleShape).background(tint.copy(alpha = 0.14f)).padding(horizontal = 6.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(10.dp))
        Spacer(Modifier.width(3.dp))
        Text("$count", fontSize = 10.sp, fontWeight = FontWeight.SemiBold, color = tint)
    }
}

/** The past and external agent conversations of a folder: the first five, resumed with a tap. */
@Composable
private fun GroupHistory(model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, key: String) {
    val c = Hub.colors
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val items = session.visibleHistory(group.id)
    val showAll = key in model.historyExpanded
    val visible = if (showAll) items else items.take(5)
    var resuming by remember { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxWidth().padding(start = 18.dp, bottom = 4.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.History, null, tint = c.muted, modifier = Modifier.size(12.dp))
            Spacer(Modifier.width(5.dp))
            Text(stringResource(R.string.cv_past_sessions) + " (${items.size})", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.weight(1f))
            if (items.size > 5) Text(stringResource(if (showAll) R.string.cv_less else R.string.cv_show_all), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.accent,
                modifier = Modifier.clickable { model.historyExpanded = if (showAll) model.historyExpanded - key else model.historyExpanded + key }.padding(horizontal = 6.dp))
            Pill(stringResource(R.string.cv_hide), fontSize = 10f) { model.historyShown = model.historyShown - key; model.historyExpanded = model.historyExpanded - key }
        }
        if (items.isEmpty()) Text(stringResource(R.string.cv_no_recent), fontSize = 12.sp, color = c.muted, modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp))
        visible.forEach { item ->
            cc.ninevibe.android.conversation.HistoryRow(item, enabled = resuming == null && (item.resume != null || item.openSessionId != null)) {
                resuming = item.id
                scope.launch {
                    val id = session.resumeHistoryItem(item, group.workspaceId, group.path)
                    resuming = null
                    if (id != null) model.openTerminal(computer, id)
                }
            }
        }
    }
}

private fun Modifier.alphaIf(dimmed: Boolean): Modifier = if (dimmed) this.alpha(0.5f) else this

@Composable
private fun SessionCard(
    model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, t: TerminalSession.Summary,
    showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit, dimmed: Boolean,
) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") model.workspaceTick
    val inCanvas = model.workspaceIn(computer.id)?.let { ws -> ws.workspace.holder(t.id, null) != null } == true
    val title = HubGrouping.displayTitle(t.name, stringResource(R.string.tab_terminal))
    val spec = sessionMenu(model, computer, session, group, t, inCanvas, ask)
    val cardStatus = session.agentStatus(t.id)
    val justNow = stringResource(R.string.hub_just_now)
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val age = HubGrouping.relativeTime(t.createdAt, System.currentTimeMillis(), justNow, { n -> ctx.getString(R.string.hub_minutes_short, n) }, { n -> ctx.getString(R.string.hub_hours_short, n) })
    Column(
        Modifier.fillMaxWidth().alphaIf(dimmed).clip(RoundedCornerShape(10.dp)).background(c.elevated)
            .border(if (inCanvas) 1.dp else 0.7.dp, if (inCanvas) c.accent.copy(alpha = 0.6f) else c.border, RoundedCornerShape(10.dp))
            .clickable(enabled = !dimmed) { model.openTerminal(computer, t.id) },
    ) {
        Row(Modifier.fillMaxWidth().height(28.dp).background(c.surface).padding(start = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            listOf(Color(0xFFFF5F57), Color(0xFFFEBC2E), Color(0xFF28C840)).forEach { Box(Modifier.size(6.dp).clip(CircleShape).background(it)); Spacer(Modifier.width(4.dp)) }
            Text(title, Modifier.weight(1f).padding(start = 4.dp), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Box(Modifier.size(28.dp).clickable { showMenu(spec) }, contentAlignment = Alignment.Center) { Icon(Icons.Default.MoreHoriz, stringResource(R.string.more), tint = c.muted, modifier = Modifier.size(16.dp)) }
        }
        Column(Modifier.fillMaxWidth().height(116.dp).padding(10.dp), verticalArrangement = Arrangement.SpaceBetween) {
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                // The last lines the terminal printed, for a terminal opened on this phone; the folder otherwise (the iPhone's card).
                val preview = session.openedController(t.id)?.previewLines.orEmpty()
                if (preview.isNotEmpty()) preview.forEach { Text(it, fontSize = 10.5.sp, fontFamily = FontFamily.Monospace, color = c.foreground.copy(alpha = 0.82f), maxLines = 1, overflow = TextOverflow.Ellipsis) }
                else Text(t.cwd ?: "~", fontSize = 10.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val kinds = AgentBrand.resolveAll(t.agentsUsed, t.agent ?: cardStatus?.tool, t.name).ifEmpty { listOf(AgentBrand.from(t.agent ?: cardStatus?.tool, t.name)) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    StackedAgentIcons(kinds, 12.dp)
                    Spacer(Modifier.width(6.dp))
                    Text("$ " + (t.agent ?: stringResource(R.string.hub_shell)), fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.foreground.copy(alpha = 0.85f), maxLines = 1)
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (dimmed) StatusDot(Tone.Idle, 6.dp) else AgentStatusDot(cardStatus?.state ?: AgentStatus.State.Idle, 6.dp)
                age?.let { Text(it, Modifier.padding(start = 6.dp), fontSize = 10.sp, color = c.muted) }
                if (!dimmed) { Spacer(Modifier.width(6.dp)); AgentStatusBadge(cardStatus?.state) }
                t.ownBranch?.let { Spacer(Modifier.width(6.dp)); BranchLabel(it, modifier = Modifier.weight(1f, fill = false)) }
                Spacer(Modifier.weight(1f))
                if (inCanvas) Icon(Icons.Default.ViewQuilt, stringResource(R.string.hub_in_canvas), tint = c.accent, modifier = Modifier.size(13.dp))
            }
        }
    }
}

// dialogs

@Composable
private fun HubDialogs(model: AppModel, dialog: HubDialog?, scope: kotlinx.coroutines.CoroutineScope, ask: (HubDialog) -> Unit, dismiss: () -> Unit) {
    when (dialog) {
        null -> {}
        is HubDialog.RenameComputer -> NameDialog(stringResource(R.string.hub_rename_computer), stringResource(R.string.hub_computer_name), dialog.c.name, dismiss) { model.rename(dialog.c, it) }
        is HubDialog.DeleteComputer -> if (model.cloud.isEnabled) androidx.compose.material3.AlertDialog(
            onDismissRequest = dismiss,
            title = { Text(stringResource(R.string.ac_remove_q)) }, text = { Text(stringResource(R.string.ac_remove_msg)) },
            confirmButton = {
                Column(horizontalAlignment = Alignment.End) {
                    androidx.compose.material3.TextButton(onClick = { dismiss(); model.delete(dialog.c) }) { Text(stringResource(R.string.ac_remove_all), color = cc.ninevibe.android.account.dangerColor(Hub.colors.isLight)) }
                    androidx.compose.material3.TextButton(onClick = { dismiss(); scope.launch { model.deleteLocallyAndDisconnectCloudSync(dialog.c) } }) { Text(stringResource(R.string.ac_remove_here)) }
                    androidx.compose.material3.TextButton(onClick = dismiss) { Text(stringResource(R.string.ac_cancel)) }
                }
            },
        ) else ConfirmDialog(stringResource(R.string.delete_confirm, displayName(dialog.c)), stringResource(R.string.hub_delete), dismiss) { model.delete(dialog.c) }
        is HubDialog.NewFolder -> model.session(dialog.c.id)?.let { s -> DirectoryPickerSheet(s, dismiss) { name, path -> s.createFolderChecked(name, path) } }
        is HubDialog.WorkingFolders -> model.session(dialog.c.id)?.let { s ->
            WorkingFoldersSheet(s, dialog.project, onNewAgent = { path ->
                model.newTerminalRequest = AppModel.NewTerminalRequest(dialog.c, dialog.workspaceId, dialog.title, path) { id -> model.openTerminal(dialog.c, id) }
            }, onDismiss = dismiss)
        }
        is HubDialog.FolderError -> AlertDialog(
            onDismissRequest = dismiss,
            title = { Text(stringResource(R.string.gt_not_deleted)) },
            text = { Text(dialog.text) },
            confirmButton = { TextButton(onClick = dismiss) { Text(stringResource(R.string.ok)) } },
        )
        is HubDialog.RenameFolder -> NameDialog(stringResource(R.string.hub_rename_folder), stringResource(R.string.hub_folder_name), dialog.name, dismiss) { model.session(dialog.c.id)?.renameFolder(dialog.id, it) }
        is HubDialog.DeleteFolder -> ConfirmDialog(stringResource(R.string.hub_delete_folder_confirm, dialog.name), stringResource(R.string.hub_delete_folder), dismiss) { model.session(dialog.c.id)?.deleteFolder(dialog.id) }
        is HubDialog.RenameSession -> NameDialog(stringResource(R.string.hub_rename_session), stringResource(R.string.hub_session_name), dialog.name, dismiss) { model.session(dialog.c.id)?.renameTerminal(dialog.id, it) }
        is HubDialog.CloseOthers -> ConfirmDialog(stringResource(R.string.hub_close_others_info), stringResource(R.string.hub_close_all_other), dismiss) { model.session(dialog.c.id)?.closeOthers(null, dialog.ids) }
        is HubDialog.ClosingWithFolder -> {
            AlertDialog(
                onDismissRequest = dismiss,
                title = { Text(stringResource(R.string.gt_close_delete_q)) },
                text = { Text(dialog.losses.text(dialog.item.git?.branch, besides = dialog.item.id)) },
                confirmButton = {
                    TextButton(onClick = {
                        dismiss()
                        val s = model.session(dialog.c.id) ?: return@TextButton
                        scope.launch {
                            try { s.destroyTerminal(dialog.item, dialog.folder, dialog.losses) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                                // The dialog is gone by now; show the reason in the one that says the folder was not deleted.
                                ask(HubDialog.FolderError(GitModel.describe(e)))
                            }
                        }
                    }) { Text(stringResource(R.string.gt_close_delete), color = Color(0xFFFF3B30)) }
                },
                dismissButton = { TextButton(onClick = dismiss) { Text(stringResource(R.string.cancel)) } },
            )
        }
    }
}

@Composable
internal fun NameDialog(title: String, label: String, initial: String, dismiss: () -> Unit, save: (String) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = { OutlinedTextField(text, { text = it }, label = { Text(label) }, singleLine = true) },
        confirmButton = { TextButton(onClick = { save(text.trim()); dismiss() }, enabled = text.isNotBlank()) { Text(stringResource(R.string.save)) } },
        dismissButton = { TextButton(onClick = dismiss) { Text(stringResource(R.string.cancel)) } },
    )
}

@Composable
internal fun ConfirmDialog(message: String, action: String, dismiss: () -> Unit, confirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = dismiss,
        text = { Text(message) },
        confirmButton = { TextButton(onClick = { confirm(); dismiss() }) { Text(action) } },
        dismissButton = { TextButton(onClick = dismiss) { Text(stringResource(R.string.cancel)) } },
    )
}
