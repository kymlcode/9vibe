package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.LinkOff
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.ViewQuilt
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
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.AgentStatusBadge
import cc.ninevibe.android.conversation.AgentStatusDot
import cc.ninevibe.android.conversation.StackedAgentIcons
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.TaoHorizontal
import cc.ninevibe.android.design.VibeMaterial
import cc.ninevibe.android.design.VibeBrand
import cc.ninevibe.android.design.VibeMotion
import cc.ninevibe.android.design.VibeShadows
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.files.DirectoryPickerSheet
import cc.ninevibe.android.git.BranchLabel
import cc.ninevibe.android.git.WorkingFoldersSheet
import cc.ninevibe.android.look.FoldLayoutPolicy
import cc.ninevibe.android.look.LocalFoldState
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.HubGrouping
import cc.ninevibe.android.model.HubTab
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.settings.SETTINGS_TWO_PANE_WIDTH
import cc.ninevibe.android.settings.SettingsTab
import cc.ninevibe.android.store.Computer
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.GitWorktree
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.TerminalSession.AgentStatus
import cc.ninevibe.transport.WorktreeLosses
import cc.ninevibe.transport.losses
import kotlinx.coroutines.launch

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

    BackHandler(enabled = model.tab != HubTab.Sessions) { model.tab = HubTab.Sessions }
    BoxWithConstraints(Modifier.fillMaxSize().background(c.background)) {
        val fold = LocalFoldState.current
        val layout = FoldLayoutPolicy.resolve(fold.isFoldHardware, fold.status, maxWidth.value, maxHeight.value, model.tab == HubTab.Desktop)
        // A settings page opened on a narrow window is a screen of its own, as on the iPhone: the dock steps aside.
        val dockHidden = model.tab == HubTab.Settings && model.settingsPane != null && maxWidth < SETTINGS_TWO_PANE_WIDTH
        Row(Modifier.fillMaxSize()) {
            if (layout.isNavLeading && !dockHidden) HubDock(model, vertical = true, onAdd, Modifier.align(Alignment.CenterVertically))
            Box(Modifier.weight(1f).fillMaxHeight()) {
                Column(Modifier.fillMaxSize()) {
                    when (model.tab) {
                        // The top bar paints its surface under the status bar (`ignoresSafeAreaEdges: .top`); the other tabs start below it.
                        HubTab.Sessions -> {
                            HubTopBar(model, onAdd, showSessionActions = true)
                            SessionsTab(model, onAdd, onPairAgain, { menu = it }, { dialog = it })
                        }
                        HubTab.Desktop -> DesktopTab(model, onAdd, onPairAgain)
                        HubTab.Settings -> Column(Modifier.fillMaxSize().statusBarsPadding()) {
                            SettingsTab(model, onAdd, { dialog = HubDialog.RenameComputer(it) }, { dialog = HubDialog.DeleteComputer(it) })
                        }
                    }
                }
                if (layout.isNavBottom && !dockHidden) HubDock(model, vertical = false, onAdd, Modifier.align(Alignment.BottomCenter))
                SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter).padding(bottom = 80.dp))
            }
            if (layout.isNavTrailing && !dockHidden) HubDock(model, vertical = true, onAdd, Modifier.align(Alignment.CenterVertically))
        }
    }
    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    if (model.showGlobalSearch) cc.ninevibe.android.conversation.GlobalSessionSearchSheet(model) { model.showGlobalSearch = false }
    HubDialogs(model, dialog, hubScope, ask = { dialog = it }) { dialog = null }
}

/** The tone of the dot beside the logo: the best state any computer is in (connected, then connecting, offline, attention, idle). */
@Composable
private fun overallTone(model: AppModel): Tone {
    val tones = model.computers.mapNotNull { model.session(it.id) }.map { CalmStatus.tone(it) }
    return listOf(Tone.Connected, Tone.Connecting, Tone.Offline, Tone.Attention).firstOrNull { it in tones } ?: Tone.Idle
}

/**
 * The iPhone's `topBar(showSessionActions:)`: the logo (22 high) and a 7 dot, then 34 by 34 buttons (usage, search, grid or list, the key
 * that adds a computer, the account), padding 16 / 6 / 10, the surface colour under the status bar and a hairline below.
 */
@Composable
internal fun HubTopBar(model: AppModel, onAdd: () -> Unit, showSessionActions: Boolean) {
    val c = Hub.colors
    val ink = c.foreground.copy(alpha = 0.85f)
    val firstConnected = model.computers.firstOrNull { model.session(it.id)?.phase == Phase.Connected }
    Column(Modifier.fillMaxWidth().background(c.surface)) {
        Row(
            Modifier.statusBarsPadding().fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                TaoHorizontal(c.isLight, 22.dp)
                StatusDot(overallTone(model), 7.dp)
            }
            Spacer(Modifier.weight(1f))
            if (showSessionActions && firstConnected != null) {
                SfButton("gauge.with.dots.needle.67percent", 16f, ink, 34f, 34f, stringResource(R.string.cv_usage_host)) { model.usageComputerId = firstConnected.id }
                SfButton("magnifyingglass", 16f, ink, 34f, 34f, stringResource(R.string.cv_search_sessions)) { model.showGlobalSearch = true }
            }
            if (showSessionActions && model.computers.isNotEmpty()) {
                SfButton(if (model.gridMode) "list.bullet" else "square.grid.2x2", 16f, ink, 34f, 34f,
                    stringResource(if (model.gridMode) R.string.hub_list_view else R.string.hub_grid_view)) { model.chooseGridMode(!model.gridMode) }
            }
            SfButton("key", 16f, ink, 34f, 34f, stringResource(R.string.add_computer), onClick = onAdd)
            val user = model.authState.user
            if (model.isSignedIn && user != null) {
                Box(Modifier.size(34.dp).clip(CircleShape).clickable { model.openSettings(AppModel.SettingsPane.Account) }, contentAlignment = Alignment.Center) {
                    cc.ninevibe.android.account.UserAvatar(user, model.avatars, 28.dp)
                }
            } else SfButton("person.crop.circle", 17f, ink, 34f, 34f, stringResource(R.string.ac_sign_in_up)) { model.requireSignIn(null) }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
    }
}

/** A round button in a 34 dp frame; the other screens' bars use it too. */
@Composable
internal fun BarButton(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.size(34.dp).clip(CircleShape).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = Hub.colors.foreground.copy(alpha = 0.85f), modifier = Modifier.size(21.dp))
    }
}

// The floating dock (`floatingTabBar`, `tabPill`, `canvasPill`, `T3FloatingTabButtonStyle`).

private class DockTab(val id: String, val sf: String, val sfSelected: String, val label: String, val selected: Boolean, val dim: Boolean, val onClick: () -> Unit)

/** The floating capsule: Sessions, Canvas, Desktop, Settings. On a rail (a folded phone, a wide desktop page) it stands on its side. */
@Composable
private fun HubDock(model: AppModel, vertical: Boolean, onAdd: () -> Unit, modifier: Modifier) {
    val c = Hub.colors
    val light = c.isLight
    val shape = CircleShape
    val ready = model.canUseConnectedFeatures && model.computers.isNotEmpty()
    val gateCanvas = stringResource(R.string.ac_gate_canvas_dock)
    val tabs = listOf(
        DockTab("tab-sessions", "checklist", "checklist", stringResource(R.string.hub_tab_sessions), model.tab == HubTab.Sessions, false) { model.tab = HubTab.Sessions },
        DockTab("tab-canvas", "rectangle.split.2x2", "rectangle.split.2x2", stringResource(R.string.hub_tab_canvas), false, !ready) {
            val target = model.active ?: model.computers.firstOrNull()
            // `canvasPill`: signed out, the gate says what the canvas needs; with no computer, pairing opens.
            if (!model.canUseConnectedFeatures) model.requireSignIn(gateCanvas) { if (target != null) model.openCanvas(target) else model.showPairing = true }
            else if (target != null) model.openCanvas(target) else onAdd()
        },
        DockTab("tab-desktop", "display", "display", stringResource(R.string.hub_tab_desktop), model.tab == HubTab.Desktop, false) {
            val target = model.active ?: model.computers.firstOrNull()
            if (target == null) onAdd() else {
                if (model.activeSession == null) model.activate(target)
                model.tab = HubTab.Desktop
            }
        },
        DockTab("tab-settings", "gearshape", "gearshape.fill", stringResource(R.string.hub_tab_settings), model.tab == HubTab.Settings, false) { model.tab = HubTab.Settings },
    )
    val tint = if (light) Color(0.955f, 0.955f, 0.955f).copy(alpha = 0.76f) else Color(0.075f, 0.075f, 0.075f).copy(alpha = 0.66f)
    val sheen = Brush.verticalGradient(listOf(Color.White.copy(alpha = if (light) 0.56f else 0.09f), Color.White.copy(alpha = if (light) 0.14f else 0.015f), Color.Transparent))
    val edge = Brush.linearGradient(
        if (light) listOf(Color.White.copy(alpha = 0.96f), Color.Black.copy(alpha = 0.06f), Color.Black.copy(alpha = 0.09f), Color.White.copy(alpha = 0.72f))
        else listOf(Color.White.copy(alpha = 0.22f), Color.White.copy(alpha = 0.07f), Color.White.copy(alpha = 0.04f), Color.White.copy(alpha = 0.12f)),
    )
    val decorate = Modifier
        .vibeShadow(VibeShadows.overlay, light, shape).vibeShadow(DockContactShadow, light, shape)
        .clip(shape).background(VibeMaterial.color(VibeMaterial.Thickness.UltraThin, light)).background(tint).background(sheen)
        .border(0.8.dp, edge, shape)
    if (vertical) Column(
        modifier.statusBarsPadding().navigationBarsPadding().padding(horizontal = 6.dp).then(decorate).padding(5.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.CenterHorizontally,
    ) { tabs.forEach { DockButton(it, compact = true, side = 40.dp, modifier = Modifier) } } else Row(
        modifier.navigationBarsPadding().padding(start = 16.dp, end = 16.dp, bottom = 12.dp).widthIn(max = 374.dp).fillMaxWidth().then(decorate).padding(5.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) { tabs.forEach { DockButton(it, compact = false, side = 40.dp, modifier = Modifier.weight(1f)) } }
}

@Composable
private fun DockButton(tab: DockTab, compact: Boolean, side: Dp, modifier: Modifier) {
    val c = Hub.colors
    val light = c.isLight
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val press by animateFloatAsState(if (pressed) 0.88f else 1f, VibeMotion.tabPressSpring(), label = "dockpress")
    val sel by animateFloatAsState(if (tab.selected) 1f else 0f, VibeMotion.spring(0.34f, 0.68f), label = "docksel")
    val inkSelected = c.foreground
    val inkIdle = c.foreground.copy(alpha = if (tab.dim) 0.30f else if (light) 0.46f else 0.48f)
    val ink = if (tab.selected) inkSelected else inkIdle
    val shape = CircleShape
    val pillFill = Brush.verticalGradient(if (light) listOf(Color.White, Color(0.985f, 0.985f, 0.985f)) else listOf(Color.White.copy(alpha = 0.155f), Color.White.copy(alpha = 0.075f)))
    val pillEdge = Brush.verticalGradient(if (light) listOf(Color.White, Color.Black.copy(alpha = 0.065f)) else listOf(Color.White.copy(alpha = 0.28f), Color.White.copy(alpha = 0.06f)))
    Box(
        modifier.offset(y = if (pressed) 0.8.dp else 0.dp).scale(press).clip(shape)
            .background(if (pressed && !tab.selected) (if (light) Color.Black.copy(alpha = 0.05f) else Color.White.copy(alpha = 0.08f)) else Color.Transparent)
            .clickable(interactionSource = source, indication = null, onClickLabel = tab.label, onClick = tab.onClick),
        contentAlignment = Alignment.Center,
    ) {
        if (sel > 0.01f) Box(
            Modifier.matchParentSize().alpha(sel).vibeShadow(VibeShadows.small, light, shape)
                .clip(shape).background(pillFill).border(0.75.dp, pillEdge, shape),
        )
        val symbol = if (tab.selected) tab.sfSelected else tab.sf
        if (compact) {
            Box(Modifier.size(side), contentAlignment = Alignment.Center) {
                SfIcon(symbol, if (side >= 44.dp) 17.5f else 16.5f, ink, Modifier.scale(1f + 0.05f * sel))
            }
        } else {
            Column(Modifier.padding(horizontal = 6.dp, vertical = 6.5.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Box(Modifier.height(19.dp).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    SfIcon(symbol, 16.5f, ink, Modifier.requiredSize(21.dp).scale(1f + 0.04f * sel).offset(y = (-0.5f * sel).dp))
                }
                Text(tab.label, style = ts(10.5f, ink, if (tab.selected) FontWeight.SemiBold else FontWeight.Medium).copy(letterSpacing = (-0.1).sp), maxLines = 1, overflow = TextOverflow.Clip)
            }
        }
    }
}

// sessions tab (`sessionsListBody`, `computerSection`, `computerBody`)

/** A list row of the iPhone's plain `List`: the default inset is 16 on both sides unless the row sets its own. */
private val ListInset = 16.dp

@Composable
private fun SessionsTab(model: AppModel, onAdd: () -> Unit, onPairAgain: (Computer) -> Unit, showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit) {
    var collapsedComputers by remember { mutableStateOf(setOf<String>()) }
    var collapsedGroups by remember { mutableStateOf(setOf<String>()) }
    if (model.computers.isEmpty()) {
        cc.ninevibe.android.account.EmptyComputersView(model)
        return
    }
    // The 84 high clear row at the end keeps the last row above the dock.
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 84.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding())) {
        if (!model.canUseConnectedFeatures) item(key = "sign-in-required") {
            cc.ninevibe.android.account.SignInRequiredBanner(model, Modifier.padding(start = 16.dp, end = 16.dp, top = 10.dp, bottom = 6.dp))
        }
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
            // `Label("Connect", systemImage: "bolt.fill")`, footnote medium, accent, 32 in.
            val c = Hub.colors
            Row(
                Modifier.fillMaxWidth().padding(start = ListInset + 32.dp, end = ListInset, top = 6.dp, bottom = 6.dp).clickable { model.connect(computer) },
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                SfIcon("bolt.fill", 13f, c.accent)
                Text(stringResource(R.string.hub_connect), style = VibeType.footnote.with(c.accent, FontWeight.Medium))
            }
        }
        Phase.Connecting -> {
            item(key = "connecting-${computer.id}") {
                PatientLoading(LoadingKind.Computer(displayName(computer)), Modifier.padding(start = ListInset + 24.dp, end = ListInset + 8.dp, top = 4.dp, bottom = 4.dp), compact = true)
            }
            if (session?.hasLoadedTerminals == true) groupItems(model, computer, session, collapsedGroups, toggleGroup, showMenu, ask, dimmed = true)
        }
        Phase.AwaitingApproval -> item(key = "approval-${computer.id}") {
            val c = Hub.colors
            // 12 padding, elevated fill, a plain (not continuous) 10 corner and a 1 border, 28 in and 8 out on top of the row's 16.
            Column(
                Modifier.fillMaxWidth().padding(start = ListInset + 28.dp, end = ListInset + 8.dp, top = 4.dp, bottom = 4.dp)
                    .clip(androidx.compose.foundation.shape.RoundedCornerShape(10.dp)).background(c.elevated)
                    .border(1.dp, c.border, androidx.compose.foundation.shape.RoundedCornerShape(10.dp)).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    SfIcon("lock.shield", 13f, c.accent)
                    Text(stringResource(R.string.hub_awaiting_title), style = VibeType.footnote.with(c.accent, FontWeight.SemiBold))
                }
                Text(stringResource(R.string.hub_awaiting_body), style = VibeType.caption.with(c.muted))
                session?.let {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(stringResource(R.string.hub_device_code_label), style = VibeType.caption2.with(c.muted))
                        Text(CalmStatus.deviceCode(it.deviceId), style = VibeType.caption.with(c.foreground, FontWeight.SemiBold, mono = true))
                    }
                }
            }
        }
        is Phase.Failed -> {
            item(key = "failed-${computer.id}") {
                val c = Hub.colors
                if (session?.reconnecting == true) {
                    // The waiting look: the small loader and "Reconnect now" in mono.
                    Row(
                        Modifier.fillMaxWidth().padding(start = ListInset + 24.dp, end = ListInset + 12.dp, top = 4.dp, bottom = 4.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        PatientLoading(LoadingKind.Reconnecting, compact = true)
                        Text(stringResource(R.string.hub_reconnect_now), style = ts(10.5f, c.accent, FontWeight.SemiBold, mono = true), modifier = Modifier.clickable { session.connect() })
                    }
                } else {
                    val offline = phase.failure == cc.ninevibe.android.model.Failure.HostOffline || phase.failure == cc.ninevibe.android.model.Failure.Unreachable || phase.failure == cc.ninevibe.android.model.Failure.Lost
                    Column(
                        Modifier.fillMaxWidth().padding(start = ListInset + 28.dp, end = ListInset + 8.dp, top = 4.dp, bottom = 4.dp).hubCard(c, 11.dp).padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.padding(top = 1.dp)) { SfIcon(if (offline) "desktopcomputer" else "exclamationmark.circle", 15f, CalmStatus.color(CalmStatus.tone(session), c)) }
                            Text(failureText(phase.failure), style = VibeType.caption.with(c.foreground.copy(alpha = 0.85f)))
                        }
                        if (phase.failure.needsPairing) Pill(stringResource(R.string.pair_again), icon = sfv("plus"), active = true, fontSize = 12f, padH = 12f, padV = 6f, activeBorderAlpha = 0.32f) { onPairAgain(computer) }
                        else Pill(stringResource(R.string.hub_reconnect), icon = sfv("arrow.clockwise"), active = true, fontSize = 12f, padH = 12f, padV = 6f, activeBorderAlpha = 0.32f) { model.connect(computer) }
                    }
                }
            }
            if (session?.hasLoadedTerminals == true) groupItems(model, computer, session, collapsedGroups, toggleGroup, showMenu, ask, dimmed = true)
        }
        Phase.Connected -> groupItems(model, computer, session!!, collapsedGroups, toggleGroup, showMenu, ask, dimmed = false)
    }
}

@Composable
private fun ComputerHeader(model: AppModel, computer: Computer, session: ComputerSession?, expanded: Boolean, toggle: () -> Unit, showMenu: (MenuSpec) -> Unit, ask: (HubDialog) -> Unit) {
    val c = Hub.colors
    val sec = secondaryLabel(c.isLight)
    val phase = session?.phase ?: Phase.Idle
    val connected = phase == Phase.Connected
    val title = displayName(computer)
    val spec = computerMenu(model, computer, session, ask)
    // The row: inset 12 / 4 / 10 / 4 plus 4 of its own padding above and below.
    Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 10.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.weight(1f).clickable(onClick = toggle), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.width(14.dp), contentAlignment = Alignment.Center) { SfIcon(if (expanded) "chevron.down" else "chevron.right", 11f, sec) }
            Box {
                SfIcon("desktopcomputer", 16f, c.foreground.copy(alpha = 0.9f))
                if (session != null) Box(Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp)) { StatusDot(CalmStatus.tone(session), 7.dp) }
            }
            Column(Modifier.weight(1f, fill = false), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(title, style = VibeType.subheadline.with(c.foreground, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (connected && session != null) {
                        val (working, blocked, done) = session.agentActivityCounts
                        if (blocked > 0) ActivityChip(blocked, "exclamationmark.bubble.fill", VibeSystemColors.orange.of(c.isLight))
                        if (working > 0) ActivityChip(working, "sparkles", c.accent)
                        if (done > 0) ActivityChip(done, "checkmark.circle.fill", VibeSystemColors.green.of(c.isLight))
                    }
                }
                if (!connected && computer.serverUrl.isNotEmpty()) Text(computer.serverUrl, style = VibeType.caption2.with(c.muted), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.width(4.dp))
        }
        if (connected) {
            SfButton("folder.badge.plus", 15f, sec, 30f, 30f, stringResource(R.string.hub_new_folder)) { ask(HubDialog.NewFolder(computer)) }
            SfButton("folder", 15f, sec, 28f, 30f, stringResource(R.string.hub_files)) { model.openFiles(computer) }
        }
        SfButton("ellipsis", 14f, sec, 30f, 30f, stringResource(R.string.more)) { showMenu(spec) }
    }
}

/** `computerActivityChip`: a symbol and a count in the state's colour on a 14 percent capsule. */
@Composable
private fun ActivityChip(count: Int, sf: String, tint: Color) {
    Row(Modifier.clip(CircleShape).background(tint.copy(alpha = 0.14f)).padding(horizontal = 5.5.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.5.dp)) {
        SfIcon(sf, 8.5f, tint)
        Text("$count", style = ts(9.5f, tint, FontWeight.SemiBold, mono = true))
    }
}

// terminals of one computer (`workspaceGroupRows`)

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
        if (model.gridMode) {
            // Two columns, 10 apart, inside 12 of padding (6 above and below, plus the row's 2 and 6).
            group.sessions.chunked(2).forEachIndexed { i, pair ->
                item(key = "grid-$key-$i") {
                    Row(
                        Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = if (i == 0) 8.dp else 5.dp, bottom = if (i == (group.sessions.size - 1) / 2) 12.dp else 5.dp).alphaIf(dimmed),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        pair.forEach { t -> Box(Modifier.weight(1f)) { SessionCard(model, computer, session, group, t, showMenu, ask, dimmed) } }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
            }
            if (model.historyShown.contains(key) && session.phase == Phase.Connected) item(key = "history-$key") { GroupHistory(model, computer, session, group, key) }
        } else {
            group.sessions.forEach { t ->
                item(key = "row-$key-${t.id}") { SessionRow(model, computer, session, group, t, showMenu, ask, dimmed) }
            }
            if (model.historyShown.contains(key) && session.phase == Phase.Connected) item(key = "history-$key") { GroupHistory(model, computer, session, group, key) }
            // The quiet "New terminal" row at the end of a folder (list view only).
            item(key = "newterm-$key") {
                val c = Hub.colors
                Row(
                    Modifier.fillMaxWidth().alphaIf(dimmed).padding(start = 12.dp, end = 12.dp, top = 2.dp, bottom = 4.dp)
                        .clickable(enabled = !dimmed) { model.newTerminal(computer, group) }.padding(start = 46.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    SfIcon("plus", 13f, secondaryLabel(c.isLight))
                    Text(stringResource(R.string.new_terminal), style = VibeType.subheadline.with(secondaryLabel(c.isLight)))
                }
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
    val sec = secondaryLabel(c.isLight)
    val title = groupTitle(group)
    val connected = session.phase == Phase.Connected
    val isOtherWithSessions = connected && group.workspaceId == null && group.sessions.isNotEmpty()
    val groupSpec: MenuSpec? = if (connected) {
        val main = buildList {
            add(MenuItem("new", stringResource(R.string.new_terminal), icon = sfv("plus")) { model.newTerminal(computer, group) })
            if (isOtherWithSessions) add(MenuItem("closeall", stringResource(R.string.hub_close_all_other), icon = sfv("xmark.circle"), destructive = true) { ask(HubDialog.CloseOthers(computer, group.sessions.map { it.id })) })
            group.path?.let { path ->
                add(MenuItem("folder", stringResource(R.string.hub_open_folder), icon = sfv("folder")) { model.openFiles(computer, path) })
                add(MenuItem("workingfolders", stringResource(R.string.gt_working_folders), icon = sfv("arrow.triangle.branch")) { ask(HubDialog.WorkingFolders(computer, path, group.title, group.workspaceId)) })
            }
        }
        val manage = if (group.workspaceId != null) listOf(
            MenuItem("rename", stringResource(R.string.hub_rename_folder), icon = sfv("pencil")) { ask(HubDialog.RenameFolder(computer, group.workspaceId, group.title)) },
            MenuItem("delete", stringResource(R.string.hub_delete_folder), icon = sfv("trash"), destructive = true) { ask(HubDialog.DeleteFolder(computer, group.workspaceId, group.title)) },
        ) else emptyList()
        MenuSpec(title, listOf(MenuSection("main", main), MenuSection("manage", manage)), group.path ?: computer.name.ifEmpty { null }, sfv("folder"))
    } else null
    val discovered = if (connected) session.visibleHistory(group.id) else emptyList()
    val historyKey = "${computer.id}:${group.id}"
    // Inset 12 / 6 / 10 / 2, then 22 more on the left in the list and 8 in the grid.
    Row(
        Modifier.fillMaxWidth().alphaIf(dimmed).padding(start = 12.dp + (if (model.gridMode) 8.dp else 22.dp), end = 10.dp, top = 6.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(Modifier.weight(1f).clickable(onClick = toggle), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.width(12.dp), contentAlignment = Alignment.Center) { SfIcon(if (expanded) "chevron.down" else "chevron.right", 10f, sec) }
            SfIcon(if (group.workspaceId == null) "terminal" else "folder", 13.5f, sec)
            Text(title.uppercase(), style = VibeType.caption.with(c.foreground.copy(alpha = 0.9f), FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            Text("${group.sessions.size}", style = VibeType.caption2.with(sec).tabularDigits())
            Spacer(Modifier.width(4.dp))
        }
        if (isOtherWithSessions) Pill(stringResource(R.string.hub_close_all), icon = sfv("xmark.circle")) { ask(HubDialog.CloseOthers(computer, group.sessions.map { it.id })) }
        if (connected && (group.workspaceId != null || discovered.isNotEmpty())) {
            val shown = historyKey in model.historyShown
            Pill(stringResource(R.string.cv_history) + if (discovered.isNotEmpty()) " ${discovered.size}" else "", icon = sfv("clock.arrow.circlepath"), active = shown) {
                if (shown) { model.historyShown = model.historyShown - historyKey; model.historyExpanded = model.historyExpanded - historyKey }
                else { model.historyShown = model.historyShown + historyKey; session.refreshHistoryAsync(group.id, group.path) }
            }
        }
        if (connected) {
            SfButton("plus", 15f, sec, 26f, 28f, stringResource(R.string.new_terminal)) { model.newTerminal(computer, group) }
            SfButton("ellipsis", 13f, sec, 26f, 28f, stringResource(R.string.more)) { showMenu(groupSpec!!) }
        }
    }
}

private fun androidx.compose.ui.text.TextStyle.tabularDigits() = copy(fontFeatureSettings = "tnum")

@Composable
private fun computerMenu(model: AppModel, computer: Computer, session: ComputerSession?, ask: (HubDialog) -> Unit): MenuSpec {
    val phase = session?.phase ?: Phase.Idle
    val connected = phase == Phase.Connected
    val ungrouped = if (session != null) HubGrouping.ungroupedIds(session.hostTerminals, session.folders) else emptyList()
    val first = buildList {
        add(MenuItem("canvas", stringResource(R.string.hub_open_canvas), icon = sfv("rectangle.split.2x2")) { model.openCanvas(computer) })
        add(MenuItem("desktop", stringResource(R.string.hub_remote_desktop), icon = sfv("display")) { model.activate(computer); model.tab = HubTab.Desktop })
        if (connected) {
            add(MenuItem("folder", stringResource(R.string.hub_new_folder), icon = sfv("folder.badge.plus")) { ask(HubDialog.NewFolder(computer)) })
            add(MenuItem("terminal", stringResource(R.string.new_terminal), icon = sfv("plus")) { model.newTerminal(computer, null) })
            add(MenuItem("usage", stringResource(R.string.cv_usage_host), icon = sfv("chart.xyaxis.line")) { model.usageComputerId = computer.id })
            if (ungrouped.isNotEmpty()) add(MenuItem("closeothers", stringResource(R.string.hub_close_all_other), icon = sfv("xmark.circle"), destructive = true) { ask(HubDialog.CloseOthers(computer, ungrouped)) })
        }
    }
    val second = buildList {
        add(MenuItem("rename", stringResource(R.string.hub_rename_computer), icon = sfv("pencil")) { ask(HubDialog.RenameComputer(computer)) })
        when {
            connected -> {
                add(MenuItem("refresh", stringResource(R.string.hub_refresh), icon = sfv("arrow.clockwise")) { session?.refresh() })
                add(MenuItem("disconnect", stringResource(R.string.hub_disconnect), icon = sfv("bolt.slash")) { model.disconnect(computer) })
            }
            phase is Phase.Failed -> add(MenuItem("reconnect", stringResource(R.string.hub_reconnect), icon = sfv("arrow.clockwise")) { model.connect(computer) })
            phase == Phase.Idle -> add(MenuItem("connect", stringResource(R.string.hub_connect), icon = sfv("bolt.fill")) { model.connect(computer) })
            else -> {}
        }
    }
    return MenuSpec(
        title = displayName(computer),
        icon = sfv("desktopcomputer"),
        sections = listOf(
            MenuSection("main", first), MenuSection("manage", second),
            MenuSection("delete", listOf(MenuItem("delete", stringResource(R.string.hub_delete), icon = sfv("trash"), destructive = true) { ask(HubDialog.DeleteComputer(computer)) })),
        ),
    )
}

@Composable
private fun sessionMenu(model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, t: TerminalSession.Summary, inCanvas: Boolean, ask: (HubDialog) -> Unit): MenuSpec {
    val title = HubGrouping.displayTitle(t.name, stringResource(R.string.tab_terminal))
    val main = listOf(
        MenuItem("open", stringResource(R.string.hub_open_in_canvas), icon = sfv("terminal")) { model.openTerminal(computer, t.id) },
        MenuItem("add", stringResource(R.string.hub_add_to_canvas), icon = sfv("plus.rectangle.on.rectangle"), disabled = inCanvas) { model.addTerminalToCanvas(computer, t.id) },
        MenuItem("rename", stringResource(R.string.hub_rename_session), icon = sfv("pencil")) { ask(HubDialog.RenameSession(computer, t.id, title)) },
    )
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val close = buildList {
        add(MenuItem("close", stringResource(R.string.hub_close_terminal), icon = sfv("xmark"), destructive = true) { session.closeTerminal(t.id) })
        // Only a session that has a folder of its own, made for it: the person's own folders are never offered.
        t.taskFolder?.let { folder ->
            add(MenuItem("closefolder", stringResource(R.string.hub_close_and_delete_folder), icon = sfv("trash"), destructive = true) {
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
    return MenuSpec(title, listOf(MenuSection("main", main), MenuSection("close", close)), t.git?.branch ?: shortPath(t.cwd) ?: computer.name.ifEmpty { null }, sfv("terminal"))
}

/** `shortPath`: the last two folders of a path, with an ellipsis in front when there are more. */
private fun shortPath(path: String?): String? {
    if (path.isNullOrEmpty()) return null
    val parts = path.split("/").filter { it.isNotEmpty() }
    return if (parts.size <= 2) path else "…/" + parts.takeLast(2).joinToString("/")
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
    val status = session.agentStatus(t.id)
    // Inset 12 / 1 / 10 / 1, 40 of its own on the left; a dimmed (cached) row is 65 percent opaque and cannot be tapped.
    Row(
        Modifier.fillMaxWidth().alphaIf(dimmed).padding(start = 52.dp, end = 10.dp, top = 1.dp, bottom = 1.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            Modifier.weight(1f).clickable(enabled = !dimmed) { model.openTerminal(computer, t.id) }.padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            AgentStatusDot(status?.state ?: AgentStatus.State.Idle, 7.dp)
            StackedAgentIcons(AgentBrand.resolveAll(t.agentsUsed, t.agent ?: status?.tool, t.name).ifEmpty { listOf(AgentBrand.from(t.agent ?: status?.tool, t.name)) }, 17.dp)
            Text(title, style = VibeType.body.with(c.foreground), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            if (inCanvas) SfIcon("rectangle.inset.filled", 10f, c.accent)
            t.ownBranch?.let { BranchLabel(it, modifier = Modifier.weight(1f, fill = false)) }
            Spacer(Modifier.weight(1f))
            AgentStatusBadge(status?.state)
        }
        SfButton("ellipsis", 13f, secondaryLabel(c.isLight), 28f, 28f, stringResource(R.string.more)) { showMenu(spec) }
    }
}

/** The past and external agent conversations of a folder: the first five, resumed with a tap (`workspaceHistoryRows`). */
@Composable
private fun GroupHistory(model: AppModel, computer: Computer, session: ComputerSession, group: HubGrouping.Group, key: String) {
    val c = Hub.colors
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val items = session.visibleHistory(group.id)
    val showAll = key in model.historyExpanded
    val visible = if (showAll) items else items.take(5)
    var resuming by remember { mutableStateOf<String?>(null) }
    val lead = 12.dp + if (model.gridMode) 14.dp else 44.dp
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().padding(start = lead, end = 24.dp, top = 8.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                SfIcon("clock.arrow.circlepath", 10.5f, c.muted)
                Text(stringResource(R.string.cv_past_sessions), style = ts(11f, c.muted, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                Text("(${items.size})", style = ts(10.5f, c.muted.copy(alpha = 0.8f), mono = true))
            }
            if (items.size > 5) Text(stringResource(if (showAll) R.string.cv_less else R.string.cv_show_all), style = VibeType.caption2.with(c.accent, FontWeight.SemiBold),
                modifier = Modifier.clickable { model.historyExpanded = if (showAll) model.historyExpanded - key else model.historyExpanded + key })
            Text(stringResource(R.string.cv_hide), style = VibeType.caption2.with(c.muted, FontWeight.SemiBold),
                modifier = Modifier.clip(CircleShape).background(c.elevated).border(0.6.dp, c.border, CircleShape)
                    .clickable { model.historyShown = model.historyShown - key; model.historyExpanded = model.historyExpanded - key }.padding(horizontal = 7.dp, vertical = 2.5.dp))
        }
        if (items.isEmpty()) Text(stringResource(R.string.cv_no_recent), style = VibeType.caption2.with(c.muted), modifier = Modifier.padding(start = lead, top = 5.dp, bottom = 8.dp))
        visible.forEach { item ->
            Box(Modifier.padding(start = 12.dp + if (model.gridMode) 12.dp else 40.dp, end = 20.dp, top = 2.dp, bottom = 2.dp)) {
                HubHistoryRow(item, busy = resuming == item.id, enabled = resuming == null && (item.resume != null || item.openSessionId != null)) {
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
}

/** `workspaceHistoryRow`: a past or live agent conversation of a folder as a small card with its mark, its title, its tool, its age and Resume (or Attach for tmux). */
@Composable
private fun HubHistoryRow(item: TerminalSession.AgentHistoryItem, busy: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    val cyan = VibeSystemColors.cyan.of(c.isLight)
    val isTmux = item.agent == "tmux"
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val justNow = stringResource(R.string.hub_just_now)
    // `relativeTime(from:)`: the time is in seconds or in milliseconds.
    val age = item.updatedAt?.takeIf { it > 0 }?.let { e ->
        HubGrouping.relativeTime(if (e > 1e12) e else e * 1000, System.currentTimeMillis(), justNow, { n -> ctx.getString(R.string.hub_minutes_short, n) }, { n -> ctx.getString(R.string.hub_hours_short, n) })
    }
    val shape = ContinuousShape(8.dp)
    Row(
        Modifier.fillMaxWidth().alpha(if (enabled || busy) 1f else 0.5f).clip(shape).background(c.elevated.copy(alpha = 0.65f)).border(0.7.dp, c.border.copy(alpha = 0.75f), shape)
            .clickable(enabled = enabled, onClick = onClick).padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        if (item.isLive) Box(Modifier.size(7.dp).clip(CircleShape).background(cyan))
        else Box(Modifier.width(7.dp), contentAlignment = Alignment.Center) { SfIcon("clock", 10f, c.muted, Modifier.requiredSize(13.dp)) }
        cc.ninevibe.android.conversation.AgentIcon(AgentBrand.from(item.agent, item.title), 15.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(item.title, style = VibeType.subheadline.with(c.foreground.copy(alpha = 0.92f)), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(if (isTmux) "tmux" else item.agent, style = ts(10f, if (item.isLive) cyan else c.accent, FontWeight.SemiBold, mono = true), maxLines = 1)
                if (item.isLive) Text(stringResource(R.string.hub_live), style = ts(9.5f, cyan, FontWeight.SemiBold), maxLines = 1,
                    modifier = Modifier.clip(CircleShape).background(cyan.copy(alpha = 0.14f)).padding(horizontal = 5.dp, vertical = 1.dp))
                if (age != null) Text("· $age", style = ts(10f, c.muted), maxLines = 1)
            }
        }
        Spacer(Modifier.width(4.dp))
        if (busy) GeometricLoader(10.dp, c.foreground)
        else Text(stringResource(if (isTmux) R.string.cv_attach_tmux else R.string.cv_resume), style = VibeType.caption2.with(c.accent, FontWeight.SemiBold), maxLines = 1,
            modifier = Modifier.clip(CircleShape).background(c.accent.copy(alpha = 0.12f)).padding(horizontal = 8.dp, vertical = 3.dp))
    }
}

private fun Modifier.alphaIf(dimmed: Boolean): Modifier = if (dimmed) this.alpha(0.65f) else this

@Composable
private fun gridStatusLabel(state: AgentStatus.State?): String = when (state) {
    AgentStatus.State.Working -> stringResource(R.string.cv_agent_working)
    AgentStatus.State.Blocked -> stringResource(R.string.cv_agent_needs_input)
    AgentStatus.State.Done -> stringResource(R.string.cv_agent_done)
    AgentStatus.State.Sleep -> stringResource(R.string.hubp_agent_asleep)
    else -> stringResource(R.string.hubp_agent_active)
}

/** The terminal card of the grid (`sessionGridCard`): a 28 dp title strip with traffic lights, and a 116 dp body of the last lines. */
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
    val status = session.agentStatus(t.id)
    val state = status?.state
    val justNow = stringResource(R.string.hub_just_now)
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val age = HubGrouping.relativeTime(t.createdAt, System.currentTimeMillis(), justNow, { n -> ctx.getString(R.string.hub_minutes_short, n) }, { n -> ctx.getString(R.string.hub_hours_short, n) })
    val kinds = AgentBrand.resolveAll(t.agentsUsed, t.agent ?: status?.tool, t.name).ifEmpty { listOf(AgentBrand.from(t.agent ?: status?.tool, t.name)) }
    val isClaude = (t.agent ?: status?.tool)?.contains("claude", ignoreCase = true) == true
    val shape = ContinuousShape(10.dp)
    Column(Modifier.fillMaxWidth().clip(shape).border(1.dp, c.border, shape)) {
        Row(
            Modifier.fillMaxWidth().height(28.dp).background(c.elevated).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(3.5.dp)) {
                listOf(Color(0xFFFF5F56), Color(0xFFFFBD2E), Color(0xFF27C93F)).forEach { Box(Modifier.size(6.5.dp).clip(CircleShape).background(it)) }
            }
            StackedAgentIcons(kinds, 12.dp)
            Text(title, style = ts(11f, c.foreground, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            SfButton("ellipsis", 11f, c.muted, 22f, 22f, stringResource(R.string.more)) { showMenu(spec) }
        }
        Column(
            Modifier.fillMaxWidth().height(116.dp).background(c.background).clickable(enabled = !dimmed) { model.openTerminal(computer, t.id) }.padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            // The last lines the terminal printed, for a terminal opened on this phone; the folder and the command otherwise.
            val preview = session.openedController(t.id)?.previewLines.orEmpty()
            if (preview.isNotEmpty()) preview.forEach { Text(it, style = ts(11.5f, c.foreground.copy(alpha = 0.82f), mono = true), maxLines = 1, overflow = TextOverflow.Ellipsis) }
            else {
                Text(shortPath(t.cwd) ?: "~", style = ts(11.5f, c.muted, mono = true), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("$ " + (t.agent ?: stringResource(R.string.hub_shell)), style = ts(12f, if (isClaude) VibeBrand.spark else c.accent, FontWeight.Medium, mono = true), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.weight(1f))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                AgentStatusDot(state ?: AgentStatus.State.Idle, 6.dp)
                Text(
                    gridStatusLabel(state), style = ts(10f, when (state) { AgentStatus.State.Blocked -> VibeSystemColors.orange.of(c.isLight); AgentStatus.State.Working -> c.accent; else -> c.muted }, FontWeight.Medium),
                    maxLines = 1,
                )
                t.ownBranch?.let { BranchLabel(it, modifier = Modifier.weight(1f, fill = false)) }
                Spacer(Modifier.weight(1f))
                age?.let { Text(it, style = ts(10f, c.muted, mono = true), maxLines = 1) }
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
