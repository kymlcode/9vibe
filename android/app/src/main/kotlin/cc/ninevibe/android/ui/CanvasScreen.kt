package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.CloudSync
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.ViewQuilt
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size as GSize
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.foundation.Canvas
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.HubGrouping
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.store.Computer
import cc.ninevibe.workspace.Block
import cc.ninevibe.workspace.BlockKind
import cc.ninevibe.workspace.Workspace
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.WorkspaceModel.FolderScope
import cc.ninevibe.workspace.WorkspaceModel.SyncStatus
import cc.ninevibe.workspace.activeTiledArrangement
import cc.ninevibe.workspace.resetTiledSizing
import cc.ninevibe.workspace.structuredTiledLayout
import kotlinx.coroutines.launch

private enum class CanvasSheet { Layout }

/** The canvas of the primary computer: its blocks, the tab strip that picks between them, and the bars that change the layout (the iPhone's `WorkspaceView`). */
@Composable
fun CanvasScreen(model: AppModel, onPairAgain: (Computer) -> Unit) {
    val ws = model.workspace
    if (ws == null) { LaunchedEffect(Unit) { model.showCanvas = false }; return }
    @Suppress("UNUSED_EXPRESSION") model.workspaceTick
    val c = Hub.colors
    BackHandler { model.showCanvas = false }
    LaunchedEffect(model.workspaceTick, model.computers.size, model.activeId) { model.refreshWanted() }
    DisposableEffect(Unit) { onDispose { model.clearWanted() } }
    val primaryPhase = model.session(ws.computer)?.phase
    LaunchedEffect(ws, primaryPhase) { if (primaryPhase == Phase.Connected) ws.fillPlaceholders(null) }
    var sheet by remember { mutableStateOf<CanvasSheet?>(null) }
    var menu by remember { mutableStateOf<MenuSpec?>(null) }
    var hud by remember { mutableStateOf<String?>(null) }
    var gitTarget by remember { mutableStateOf<Pair<ComputerSession, String?>?>(null) }
    val scope = rememberCoroutineScope()
    val addMenu = addBlockMenu(model, ws) { scope.launch { it() } }

    Column(Modifier.fillMaxSize().background(c.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        CanvasTopBar(model, ws, onBack = { model.showCanvas = false }, onAdd = { menu = addMenu })
        CanvasStatusBar(model, ws, showMenu = { menu = it }, showLayout = { sheet = CanvasSheet.Layout }, showGit = { gitTarget = it })
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (ws.workspace.blocks.isEmpty()) EmptyCanvas { menu = addMenu }
            else CanvasBody(model, ws, onPairAgain, showMenu = { menu = it }, onHud = { hud = it })
            hud?.let { text ->
                Text(text, Modifier.align(Alignment.TopCenter).padding(top = 10.dp).clip(CircleShape).background(c.elevated.copy(alpha = 0.95f)).padding(horizontal = 12.dp, vertical = 6.dp),
                    fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
            }
        }
    }
    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    gitTarget?.let { (s, path) -> cc.ninevibe.android.git.GitSheet(s, path) { gitTarget = null } }
    if (sheet == CanvasSheet.Layout) LayoutPickerSheet(model, ws) { sheet = null }
}

@Composable
private fun EmptyCanvas(onAdd: () -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Icons.Default.ViewQuilt, null, tint = c.muted, modifier = Modifier.size(32.dp))
        Spacer(Modifier.height(12.dp))
        Text(stringResource(R.string.cv_nothing_open), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
        Spacer(Modifier.height(6.dp))
        Text(stringResource(R.string.cv_nothing_open_body), fontSize = 13.sp, color = c.muted, textAlign = TextAlign.Center)
        Spacer(Modifier.height(16.dp))
        Pill(stringResource(R.string.cv_add_block), icon = Icons.Default.Add, active = true, fontSize = 14f, onClick = onAdd)
    }
}

// top bar: back, the tabs, add

@Composable
private fun CanvasTopBar(model: AppModel, ws: WorkspaceModel, onBack: () -> Unit, onAdd: () -> Unit) {
    val c = Hub.colors
    val w = ws.workspace
    val selected = w.activeTabId ?: w.focused
    Row(Modifier.fillMaxWidth().height(44.dp).background(c.background), verticalAlignment = Alignment.CenterVertically) {
        BarButton(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back), onBack)
        // A tab held and dragged moves along the strip and takes its place among the others (the new order goes to the computer too).
        var dragging by remember { mutableStateOf<java.util.UUID?>(null) }
        var dragDx by remember { mutableFloatStateOf(0f) }
        val tabPx = with(LocalDensity.current) { 112.dp.toPx() }
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState())) {
            w.blocks.forEach { b ->
              key(b.id) {
                val active = b.id == selected
                Box(Modifier.width(112.dp).height(40.dp)
                    .graphicsLayer { if (dragging == b.id) { translationX = dragDx; alpha = 0.45f } }
                    .pointerInput(b.id) {
                        detectDragGesturesAfterLongPress(
                            onDragStart = { dragging = b.id; dragDx = 0f },
                            onDragEnd = { dragging = null; dragDx = 0f },
                            onDragCancel = { dragging = null; dragDx = 0f },
                        ) { change, amount ->
                            change.consume()
                            dragDx += amount.x
                            val blocks = ws.workspace.blocks
                            val at = blocks.indexOfFirst { it.id == b.id }
                            if (at < 0) return@detectDragGesturesAfterLongPress
                            val over = Math.floor(((at * tabPx + tabPx / 2 + dragDx) / tabPx).toDouble()).toInt().coerceIn(0, blocks.size - 1)
                            if (over != at) {
                                ws.reorderBlock(b.id, blocks[over].id)
                                dragDx -= (over - at) * tabPx
                            }
                        }
                    }) {
                    Row(
                        Modifier.fillMaxSize().clickable {
                            ws.update { if (it.window(b.id)?.minimised == true) it.restore(b.id) else it.focus(b.id); it.maximised?.let { m -> if (m != b.id) it.toggleMaximised(b.id) } }
                        }.padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(blockIcon(b.kind), null, tint = if (active) c.accent else c.muted, modifier = Modifier.size(14.dp))
                        Spacer(Modifier.width(5.dp))
                        Text(blockTitle(model, ws, b), Modifier.weight(1f), fontSize = 12.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                            color = if (active) c.foreground else c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (active) Icon(Icons.Default.Close, stringResource(R.string.close), tint = c.muted, modifier = Modifier.size(16.dp).clickable { ws.remove(b.id) })
                    }
                    if (active) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(2.dp).background(c.accent))
                }
              }
            }
        }
        BarButton(Icons.Default.Add, stringResource(R.string.cv_add_block), onAdd)
    }
}

// status bar

@Composable
private fun CanvasStatusBar(model: AppModel, ws: WorkspaceModel, showMenu: (MenuSpec) -> Unit, showLayout: () -> Unit, showGit: (Pair<ComputerSession, String?>) -> Unit) {
    val c = Hub.colors
    val w = ws.workspace
    val primary = model.computers.firstOrNull { it.id == ws.computer }
    val session = model.session(ws.computer)
    val focusedBlock: Block? = w.focused?.let { w.block(it) } ?: w.activeTabId?.let { w.block(it) }
    val folders = session?.folders ?: emptyList()
    val allFolders = stringResource(R.string.cv_all_folders)
    val other = stringResource(R.string.hub_other_terminals)
    val scopeName = if (ws.folderScope is FolderScope.Folder) ws.activeFolderName(other) ?: allFolders else allFolders
    val switchSpec = switchComputerMenu(model, ws, focusedBlock)
    val folderSpec = folderScopeMenu(ws, folders.map { it.id to it.name }, allFolders, other)
    val syncSpec = syncMenu(model, ws, primary)
    val blockSession = focusedBlock?.let { model.session(ws.effectiveComputerId(it)) }
    val blockSpec = when {
        focusedBlock == null -> null
        focusedBlock.kind is BlockKind.Terminal && blockSession != null -> terminalMenu(model, ws, focusedBlock, blockSession)
        else -> MenuSpec(blockTitle(model, ws, focusedBlock), listOf(MenuSection("manage", listOf(
            MenuItem("close", stringResource(R.string.close), icon = Icons.Default.Close, destructive = true) { ws.remove(focusedBlock.id) }))))
    }
    val structured = w.structuredTiledLayout(cc.ninevibe.workspace.Rect(0.0, 0.0, 400.0, 800.0)) != null
    Row(
        Modifier.fillMaxWidth().height(32.dp).background(c.surface).horizontalScroll(rememberScrollState()).padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        StatusDot(CalmStatus.tone(session))
        if (primary != null) Pill(displayName(primary), fontSize = 11f) { showMenu(switchSpec) }
        if (folders.isNotEmpty()) Pill(scopeName, icon = Icons.Default.Folder, active = ws.folderScope != FolderScope.All, fontSize = 11f) { showMenu(folderSpec) }
        if (session?.reconnecting == true) Text(stringResource(R.string.cv_reconnecting), fontSize = 11.sp, color = Color(0xFFFF9500))
        if (w.mode == Workspace.Mode.Tabs && focusedBlock?.kind is BlockKind.Terminal) ModeToggle(ws, focusedBlock)
        when {
            w.mode == Workspace.Mode.Windows -> Pill(stringResource(R.string.cv_spread), fontSize = 11f) { ws.update { it.spreadWindows() } }
            structured -> Pill(stringResource(if (model.syncAllBorders) R.string.cv_borders_sync else R.string.cv_borders_single), active = model.syncAllBorders, fontSize = 11f) { model.chooseSyncAllBorders(!model.syncAllBorders) }
        }
        val syncIcon = when (ws.syncStatus) {
            is SyncStatus.Synced -> Icons.Default.CloudDone
            SyncStatus.Syncing -> Icons.Default.CloudSync
            else -> Icons.Default.CloudOff
        }
        StatusIcon(syncIcon, stringResource(R.string.cv_sync_title)) { showMenu(syncSpec) }
        StatusIcon(Icons.Default.ViewQuilt, stringResource(R.string.cv_layout_title), showLayout)
        // The computer of the focused block (or the primary one) is the one that source control and files act on.
        val targetId = focusedBlock?.let { ws.effectiveComputerId(it) } ?: ws.computer
        val targetSession = blockSession ?: session
        if (targetSession != null) {
            StatusIcon(Icons.Default.AccountTree, stringResource(R.string.fl_source_control)) {
                val path: String? = when (val k = focusedBlock?.kind) {
                    is BlockKind.Terminal -> k.sessionId?.let { targetSession.summary(it) }?.let { it.cwd ?: it.workspacePath }
                    is BlockKind.Files -> k.path
                    else -> null
                } ?: if (targetSession === session) ws.activeFolderPath else null
                showGit(targetSession to path)
            }
            StatusIcon(Icons.Default.Folder, stringResource(R.string.hub_files)) { ws.openFiles(null, targetId) }
        }
        StatusIcon(Icons.Default.DesktopWindows, stringResource(R.string.hub_remote_desktop)) {
            val existing = ws.workspace.blocks.firstOrNull { it.kind.isDesktop && it.computerId == null }
            if (existing != null) ws.update { it.focus(existing.id) } else ws.add(BlockKind.Desktop)
        }
        if (w.mode == Workspace.Mode.Tabs && blockSpec != null) StatusIcon(Icons.Default.MoreHoriz, stringResource(R.string.more)) { showMenu(blockSpec) }
    }
}

@Composable
private fun StatusIcon(icon: ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.size(28.dp).clip(CircleShape).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = Hub.colors.foreground.copy(alpha = 0.85f), modifier = Modifier.size(17.dp))
    }
}

// menus

@Composable
private fun addBlockMenu(model: AppModel, ws: WorkspaceModel, launch: (suspend () -> Unit) -> Unit): MenuSpec {
    val sections = model.computers.map { comp ->
        val stored = ws.storedComputerId(comp.id)
        val w = ws.workspace
        val items = buildList {
            add(MenuItem("terminal-${comp.id}", stringResource(R.string.tab_terminal), icon = Icons.Default.Terminal, disabled = !w.canAdd(BlockKind.Terminal(null), stored)) {
                launch { ws.createTerminalInActiveScope(comp.id) }
            })
            add(MenuItem("files-${comp.id}", stringResource(R.string.hub_files), icon = Icons.Default.Folder, disabled = !w.canAdd(BlockKind.Files(null), stored)) { ws.openFiles(null, comp.id) })
            add(MenuItem("desktop-${comp.id}", stringResource(R.string.hub_remote_desktop), icon = Icons.Default.DesktopWindows, disabled = !w.canAdd(BlockKind.Desktop, stored)) { ws.add(BlockKind.Desktop, comp.id) })
            add(MenuItem("port-${comp.id}", stringResource(R.string.cv_port_page), icon = Icons.Default.Language, disabled = !w.canAdd(BlockKind.Port(null, null), stored)) { ws.openPort(computerId = comp.id) })
            if (comp.id == ws.computer) add(MenuItem("note", stringResource(R.string.cv_note), icon = Icons.Default.Description, disabled = !w.canAdd(BlockKind.Note("", ""), null)) { ws.addNote() })
        }
        MenuSection(comp.id, items, title = if (model.computers.size > 1) displayName(comp) else null)
    }
    return MenuSpec(stringResource(R.string.cv_add_block), sections, icon = Icons.Default.Add)
}

@Composable
private fun switchComputerMenu(model: AppModel, ws: WorkspaceModel, block: Block?): MenuSpec {
    val switch = MenuSection("switch", model.computers.map { comp ->
        MenuItem("switch-${comp.id}", displayName(comp), icon = Icons.Default.DesktopWindows, selected = comp.id == ws.computer) { if (comp.id != ws.computer) model.activate(comp) }
    })
    val move = if (block != null && model.computers.size > 1) listOf(MenuSection("move", model.computers.map { comp ->
        val blocked = block.kind.isDesktop && comp.id != ws.effectiveComputerId(block) && ws.workspace.hasDesktop(ws.storedComputerId(comp.id))
        MenuItem("move-${comp.id}", displayName(comp), icon = Icons.Default.DesktopWindows, selected = comp.id == ws.effectiveComputerId(block), disabled = blocked) { ws.switchComputer(block.id, comp.id) }
    }, title = stringResource(R.string.cv_move_block_to))) else emptyList()
    return MenuSpec(stringResource(R.string.dk_switch_computer), listOf(switch) + move, icon = Icons.Default.DesktopWindows)
}

@Composable
private fun folderScopeMenu(ws: WorkspaceModel, folders: List<Pair<String, String>>, allLabel: String, otherLabel: String): MenuSpec {
    val s = ws.folderScope
    val items = buildList {
        add(MenuItem("all", allLabel, icon = Icons.Default.ViewQuilt, selected = s == FolderScope.All) { ws.setFolderScope(FolderScope.All) })
        folders.forEach { (id, name) -> add(MenuItem("f-$id", name, icon = Icons.Default.Folder, selected = s == FolderScope.Folder(id)) { ws.setFolderScope(FolderScope.Folder(id)) }) }
        add(MenuItem("other", otherLabel, icon = Icons.Default.Terminal, selected = s == FolderScope.Folder(null)) { ws.setFolderScope(FolderScope.Folder(null)) })
    }
    return MenuSpec(stringResource(R.string.cv_workspace_folder), listOf(MenuSection("folders", items)), icon = Icons.Default.Folder)
}

@Composable
private fun syncMenu(model: AppModel, ws: WorkspaceModel, primary: Computer?): MenuSpec {
    val name = primary?.let { displayName(it) } ?: ""
    val line = when (val st = ws.syncStatus) {
        is SyncStatus.Synced -> stringResource(R.string.cv_sync_synced, name, st.revision)
        SyncStatus.Syncing -> stringResource(R.string.cv_sync_syncing)
        SyncStatus.LocalOnly -> stringResource(R.string.cv_sync_local)
        is SyncStatus.Error -> stringResource(R.string.cv_sync_error, st.message)
    }
    return MenuSpec(stringResource(R.string.cv_sync_title), listOf(
        MenuSection("status", emptyList(), info = listOf(line)),
        MenuSection("actions", listOf(MenuItem("now", stringResource(R.string.cv_sync_now), icon = Icons.Default.CloudSync) { model.syncWorkspaceNow() })),
    ), icon = Icons.Default.CloudDone)
}

// the layout picker

private enum class LayoutChoice { Tabs, Stacked, MainAndStack, Grid, Windows }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LayoutPickerSheet(model: AppModel, ws: WorkspaceModel, onDismiss: () -> Unit) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") model.workspaceTick
    val w = ws.workspace
    val current = when (w.mode) {
        Workspace.Mode.Tabs -> LayoutChoice.Tabs
        Workspace.Mode.Windows -> LayoutChoice.Windows
        Workspace.Mode.Tiled -> when (w.activeTiledArrangement) {
            Workspace.Arrangement.Rows -> LayoutChoice.Stacked
            Workspace.Arrangement.MainAndStack -> LayoutChoice.MainAndStack
            Workspace.Arrangement.Grid -> LayoutChoice.Grid
            else -> null
        }
    }
    val canSplit = w.blocks.size >= 2
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = c.background, contentColor = c.foreground) {
        Column(Modifier.navigationBarsPadding().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.cv_layout_title), Modifier.weight(1f), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
                Text("${w.blocks.size}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.clip(CircleShape).background(c.elevated).padding(horizontal = 9.dp, vertical = 3.dp))
            }
            LayoutChoice.entries.forEach { choice ->
                val (title, subtitle) = when (choice) {
                    LayoutChoice.Tabs -> R.string.cv_layout_tabs to R.string.cv_layout_tabs_sub
                    LayoutChoice.Stacked -> R.string.cv_layout_stacked to R.string.cv_layout_stacked_sub
                    LayoutChoice.MainAndStack -> R.string.cv_layout_main to R.string.cv_layout_main_sub
                    LayoutChoice.Grid -> R.string.cv_layout_grid to R.string.cv_layout_grid_sub
                    LayoutChoice.Windows -> R.string.cv_layout_windows to R.string.cv_layout_windows_sub
                }
                val enabled = canSplit || choice == LayoutChoice.Tabs || choice == LayoutChoice.Windows
                val selected = choice == current
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(if (selected) c.accent.copy(alpha = 0.10f) else c.elevated)
                        .border(1.dp, if (selected) c.accent else c.border, RoundedCornerShape(12.dp))
                        .clickable(enabled = enabled) {
                            ws.update {
                                when (choice) {
                                    LayoutChoice.Tabs -> it.mode = Workspace.Mode.Tabs
                                    LayoutChoice.Stacked -> it.arrange(Workspace.Arrangement.Rows)
                                    LayoutChoice.MainAndStack -> it.arrange(Workspace.Arrangement.MainAndStack)
                                    LayoutChoice.Grid -> it.arrange(Workspace.Arrangement.Grid)
                                    LayoutChoice.Windows -> it.enterWindowsMode()
                                }
                            }
                            onDismiss()
                        }.padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    LayoutWireframe(choice, selected)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(stringResource(title), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = if (enabled) c.foreground else c.muted)
                        Text(stringResource(subtitle), fontSize = 12.sp, color = c.muted)
                    }
                    if (selected) Icon(Icons.Default.Check, null, tint = c.accent, modifier = Modifier.size(18.dp))
                }
            }
            if (!canSplit) Text(stringResource(R.string.cv_layout_need_two), fontSize = 12.sp, color = c.muted, modifier = Modifier.padding(horizontal = 4.dp))
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(c.elevated).padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(stringResource(R.string.cv_sync_all), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground)
                    Text(stringResource(if (model.syncAllBorders) R.string.cv_sync_all_on else R.string.cv_sync_all_off), fontSize = 11.sp, color = c.muted)
                }
                Switch(checked = model.syncAllBorders, onCheckedChange = { model.chooseSyncAllBorders(it) })
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Pill(stringResource(R.string.cv_reset_proportions), fontSize = 12f) { ws.update { it.resetTiledSizing() }; onDismiss() }
                Pill(stringResource(R.string.cv_spread_windows), fontSize = 12f) { ws.update { it.spreadWindows() }; onDismiss() }
            }
            Spacer(Modifier.height(12.dp))
        }
    }
}

/** A small drawing of how a layout places its blocks. */
@Composable
private fun LayoutWireframe(choice: LayoutChoice, selected: Boolean) {
    val c = Hub.colors
    val ink = if (selected) c.accent else c.muted
    Canvas(Modifier.size(width = 56.dp, height = 42.dp)) {
        val w = size.width; val h = size.height
        val stroke = Stroke(1.5.dp.toPx())
        val r = CornerRadius(3.dp.toPx())
        fun box(x: Float, y: Float, bw: Float, bh: Float, filled: Boolean = false) {
            drawRoundRect(ink.copy(alpha = if (filled) 0.35f else 1f), Offset(x, y), GSize(bw, bh), r, style = if (filled) androidx.compose.ui.graphics.drawscope.Fill else stroke)
        }
        val g = 3.dp.toPx()
        when (choice) {
            LayoutChoice.Tabs -> { box(0f, 0f, w, h); box(g, g, w * 0.3f, 5.dp.toPx(), true) }
            LayoutChoice.Stacked -> { val bh = (h - 2 * g) / 3; repeat(3) { box(0f, it * (bh + g), w, bh) } }
            LayoutChoice.MainAndStack -> { val lw = (w - g) / 2; box(0f, 0f, lw, h); box(lw + g, 0f, lw, (h - g) / 2); box(lw + g, (h - g) / 2 + g, lw, (h - g) / 2) }
            LayoutChoice.Grid -> { val bw = (w - g) / 2; val bh = (h - g) / 2; repeat(2) { x -> repeat(2) { y -> box(x * (bw + g), y * (bh + g), bw, bh) } } }
            LayoutChoice.Windows -> { box(0f, 0f, w * 0.62f, h * 0.6f); box(w * 0.36f, h * 0.38f, w * 0.62f, h * 0.6f) }
        }
    }
}
