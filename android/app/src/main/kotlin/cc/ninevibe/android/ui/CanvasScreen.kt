package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size as GSize
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.AgentStatusBadge
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.ComputerSession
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
    var hud by remember { mutableStateOf<ResizeHud?>(null) }
    var gitTarget by remember { mutableStateOf<Pair<ComputerSession, String?>?>(null) }
    val addMenu = addBlockMenu(model, ws)

    Column(Modifier.fillMaxSize().background(c.background).navigationBarsPadding().imePadding()) {
        CanvasTopBar(model, ws, onBack = { model.showCanvas = false }, onAdd = { menu = addMenu })
        CanvasStatusBar(model, ws, showMenu = { menu = it }, showLayout = { sheet = CanvasSheet.Layout }, showGit = { gitTarget = it }, layoutShowing = sheet == CanvasSheet.Layout)
        Box(Modifier.weight(1f).fillMaxWidth()) {
            CanvasBody(model, ws, onPairAgain, showMenu = { menu = it }, onHud = { hud = it })
            if (ws.workspace.blocks.isEmpty()) EmptyCanvas(model, ws)
            hud?.let { ResizeHudView(it, Modifier.align(Alignment.TopCenter)) }
        }
    }
    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    gitTarget?.let { (s, path) -> cc.ninevibe.android.git.GitSheet(s, path) { gitTarget = null } }
    if (sheet == CanvasSheet.Layout) LayoutPickerSheet(model, ws) { sheet = null }
}

/** The live label while a border is dragged: an accent capsule with the mode and the new share (the iPhone's `dividerResizeHUD`). */
@Composable
private fun ResizeHudView(hud: ResizeHud, modifier: Modifier) {
    val c = Hub.colors
    val shape = CircleShape
    Row(
        modifier.padding(top = 8.dp)
            .vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.28f), Color.Black.copy(alpha = 0.28f), 8.dp, y = 2.dp), c.isLight, shape)
            .clip(shape).background(c.accent.copy(alpha = 0.94f)).padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        SfIcon(if (hud.synced) "link" else "arrow.up.and.down", 11f, Color.White)
        Text(stringResource(if (hud.synced) R.string.cv_sync_all else R.string.cv_resize_single), style = ts(11.5f, Color.White, FontWeight.SemiBold))
        hud.metric?.let { Text("· $it", style = ts(11f, Color.White.copy(alpha = 0.85f), FontWeight.Medium, mono = true)) }
    }
}

/**
 * The iPhone's `presentNewTerminalSheet(on:)`: the New terminal sheet for `computerId` (the active folder is the folder of the computer
 * the canvas belongs to), and the terminal it makes opens as a block of this canvas.
 */
private fun requestNewTerminal(model: AppModel, ws: WorkspaceModel, computerId: String, otherTitle: String) {
    val session = model.session(computerId) ?: return
    val primary = computerId == ws.computer
    model.newTerminalRequest = AppModel.NewTerminalRequest(
        session.computer, if (primary) ws.activeFolderWorkspaceId else null,
        if (primary) ws.activeFolderName(otherTitle) else session.computer.name, if (primary) ws.activeFolderPath else null,
    ) { id -> ws.openTerminal(id, computerId) }
}

/** `ContentUnavailableView`: a symbol, the title, the sentence and the three ways to start (a prominent Terminal, then Files and Remote desktop). */
@Composable
private fun EmptyCanvas(model: AppModel, ws: WorkspaceModel) {
    val c = Hub.colors
    val otherTitle = stringResource(R.string.hub_other_terminals)
    Column(
        Modifier.fillMaxSize().background(c.background).padding(32.dp), verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        SfIcon("square.dashed", 40f, tertiaryLabel(c.isLight))
        Text(stringResource(R.string.cv_nothing_open), style = VibeType.title2.with(c.foreground, FontWeight.Bold), textAlign = TextAlign.Center)
        Text(stringResource(R.string.cv_nothing_open_body), style = VibeType.subheadline.with(secondaryLabel(c.isLight)), textAlign = TextAlign.Center)
        Spacer(Modifier.height(8.dp))
        Row(
            Modifier.clip(CircleShape).background(c.accent).clickable { requestNewTerminal(model, ws, ws.computer, otherTitle) }.padding(horizontal = 16.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            SfIcon("terminal", 15f, Color.White)
            Text(stringResource(R.string.tab_terminal), style = VibeType.body.with(Color.White, FontWeight.Medium))
        }
        Row(Modifier.clip(CircleShape).clickable { ws.openFiles(null, ws.computer) }.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon("folder", 15f, c.accent)
            Text(stringResource(R.string.hub_files), style = VibeType.body.with(c.accent))
        }
        Row(Modifier.clip(CircleShape).clickable { ws.add(BlockKind.Desktop) }.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon("display", 15f, c.accent)
            Text(stringResource(R.string.hub_remote_desktop), style = VibeType.body.with(c.accent))
        }
    }
}

// top bar: back, the tabs, add

private val TabWidth = 112.dp
private val TabSpacing = 2.dp

@Composable
private fun CanvasTopBar(model: AppModel, ws: WorkspaceModel, onBack: () -> Unit, onAdd: () -> Unit) {
    val c = Hub.colors
    val w = ws.workspace
    val selected = w.activeTabId ?: w.focused
    val multi = model.computers.size > 1
    // The surface colour runs up under the status bar; a 0.5 hairline closes the bar.
    Box(Modifier.fillMaxWidth().background(c.surface).drawBehind { drawRect(c.border, Offset(0f, size.height - 0.5.dp.toPx()), GSize(size.width, 0.5.dp.toPx())) }.statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().height(40.dp), verticalAlignment = Alignment.CenterVertically) {
            SfButton("chevron.left", 17f, c.foreground, 40f, 40f, stringResource(R.string.back), onClick = onBack)
            // A tab held and dragged moves along the strip and takes its place among the others (the new order goes to the computer too).
            var dragging by remember { mutableStateOf<java.util.UUID?>(null) }
            var dragDx by remember { mutableFloatStateOf(0f) }
            val tabPx = with(LocalDensity.current) { (TabWidth + TabSpacing).toPx() }
            Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(TabSpacing)) {
                w.blocks.forEach { b ->
                  key(b.id) {
                    val active = b.id == selected
                    val blockSession = model.session(ws.effectiveComputerId(b))
                    Box(Modifier.width(TabWidth).height(40.dp).background(if (active) c.elevated else Color.Transparent)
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
                            }.padding(horizontal = 10.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            BlockMark(model, ws, b, c.foreground, 13f)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(blockTitle(model, ws, b), style = ts(if (multi) 12f else 13f, if (active) c.foreground else c.muted, if (active) FontWeight.SemiBold else FontWeight.Normal), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                if (multi && !b.kind.isNote) blockSession?.let { bs ->
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                                        StatusDot(CalmStatus.tone(bs), 5.dp)
                                        Text(bs.computer.name, style = ts(9.5f, c.muted), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                            }
                        }
                        if (active) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(2.dp).background(c.accent))
                    }
                  }
                }
            }
            SfButton("plus", 18f, c.foreground, 42f, 40f, stringResource(R.string.cv_add_block), onClick = onAdd)
        }
    }
}

// status bar

@Composable
private fun StatusPill(onClick: () -> Unit, content: @Composable RowScope.() -> Unit) {
    val c = Hub.colors
    Row(
        Modifier.clip(CircleShape).background(c.elevated).border(0.7.dp, c.border, CircleShape).clickable(onClick = onClick).padding(horizontal = 7.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.5.dp), content = content,
    )
}

@Composable
private fun CanvasStatusBar(
    model: AppModel, ws: WorkspaceModel, showMenu: (MenuSpec) -> Unit, showLayout: () -> Unit, showGit: (Pair<ComputerSession, String?>) -> Unit, layoutShowing: Boolean,
) {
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
    val folderSpec = folderScopeMenu(ws, folders.map { it.id to it.name }, allFolders, other, primary?.let { displayName(it) })
    val syncSpec = syncMenu(model, ws, primary)
    val blockSession = focusedBlock?.let { model.session(ws.effectiveComputerId(it)) }
    // The computer of the focused block (or the primary one) is the one the dot, the badge, source control and the files speak for.
    val targetSession = blockSession ?: session
    val targetId = focusedBlock?.let { ws.effectiveComputerId(it) } ?: ws.computer
    val waiting = targetSession?.phase == Phase.Connecting || targetSession?.reconnecting == true
    val terminalBlock = focusedBlock?.takeIf { it.kind is BlockKind.Terminal }
    val terminalSpec = if (terminalBlock != null && blockSession != null) terminalMenu(model, ws, terminalBlock, blockSession) else null
    val structured = w.structuredTiledLayout(cc.ninevibe.workspace.Rect(0.0, 0.0, 400.0, 800.0)) != null
    val tiled = w.activeTiledArrangement != null
    BoxWithConstraints(Modifier.fillMaxWidth().height(32.dp).background(c.background)) {
        val viewport = maxWidth
        Row(
            Modifier.fillMaxHeight().horizontalScroll(rememberScrollState()).widthIn(min = viewport).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            // leading: the dot, the computer and the folder, the connection note
            Row(Modifier.padding(end = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                StatusDot(CalmStatus.tone(targetSession), 7.dp)
                if (model.computers.size > 1 && primary != null) StatusPill({ showMenu(switchSpec) }) {
                    Text(displayName(primary), style = ts(11.5f, c.foreground, FontWeight.SemiBold), maxLines = 1)
                    SfIcon("chevron.down", 9f, c.foreground)
                }
                if (folders.isNotEmpty()) StatusPill({ showMenu(folderSpec) }) {
                    SfIcon("folder", 10f, c.accent)
                    Text(scopeName, style = ts(11.5f, c.foreground, FontWeight.SemiBold), maxLines = 1)
                    SfIcon("chevron.down", 8.5f, c.muted)
                }
                if (waiting) Text(stringResource(R.string.cv_reconnecting), style = ts(11.5f, c.accent, FontWeight.Medium), maxLines = 1)
                else if (terminalBlock != null && blockSession != null) {
                    val sid = (terminalBlock.kind as BlockKind.Terminal).sessionId
                    AgentStatusBadge(sid?.let { blockSession.agentStatus(it) }?.state, compact = true)
                }
            }
            // trailing: the mode switch, the border mode, the block menu, then the four fixed buttons
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (w.mode == Workspace.Mode.Tabs && terminalBlock != null) ModeToggle(ws, terminalBlock)
                if (tiled) {
                    val sync = model.syncAllBorders
                    val ink = if (sync) c.accent else c.muted
                    Row(
                        Modifier.clip(CircleShape).background(if (sync) c.accent.copy(alpha = 0.14f) else c.elevated).border(0.8.dp, if (sync) c.accent.copy(alpha = 0.45f) else c.border, CircleShape)
                            .clickable { model.chooseSyncAllBorders(!sync) }.padding(horizontal = 7.dp, vertical = 3.5.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        SfIcon(if (sync) "link" else "arrow.up.and.down", 10f, ink)
                        Text(stringResource(if (sync) R.string.cv_borders_sync else R.string.cv_borders_single), style = ts(10.5f, ink, FontWeight.SemiBold), maxLines = 1)
                    }
                } else if (w.mode == Workspace.Mode.Windows && w.maximised == null && w.blocks.size > 1) {
                    Row(
                        Modifier.clip(CircleShape).background(c.accent.copy(alpha = 0.14f)).border(0.8.dp, c.accent.copy(alpha = 0.45f), CircleShape)
                            .clickable { ws.update { it.spreadWindows() } }.padding(horizontal = 7.dp, vertical = 3.5.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        SfIcon("rectangle.3.group", 10f, c.accent)
                        Text(stringResource(R.string.cv_spread), style = ts(10.5f, c.accent, FontWeight.SemiBold), maxLines = 1)
                    }
                }
                if (w.mode == Workspace.Mode.Tabs && terminalSpec != null) SfButton("ellipsis.circle", 13f, c.foreground, 26f, 32f, stringResource(R.string.cv_terminals)) { showMenu(terminalSpec) }
                if (w.mode == Workspace.Mode.Tabs && focusedBlock != null && w.blocks.size > 1) SfButton("xmark", 12f, c.muted, 28f, 28f, stringResource(R.string.hubp_remove_ws)) { ws.remove(focusedBlock.id) }
                val (syncName, syncTint) = when (ws.syncStatus) {
                    SyncStatus.Syncing -> "arrow.triangle.2.circlepath" to c.accent
                    is SyncStatus.Error -> "exclamationmark.icloud" to VibeSystemColors.orange.of(c.isLight)
                    is SyncStatus.Synced -> "checkmark.icloud" to VibeSystemColors.green.of(c.isLight)
                    else -> "icloud.slash" to c.muted
                }
                SfButton(syncName, 13.5f, syncTint, 26f, 28f, stringResource(R.string.cv_sync_title)) { showMenu(syncSpec) }
                val layoutName = when (w.mode) { Workspace.Mode.Tabs -> "rectangle.topthird.inset.filled"; Workspace.Mode.Tiled -> "square.grid.2x2"; Workspace.Mode.Windows -> "macwindow.on.rectangle" }
                SfButton(layoutName, 14f, if (layoutShowing) c.accent else c.foreground.copy(alpha = 0.85f), 28f, 28f, stringResource(R.string.cv_layout_title), onClick = showLayout)
                if (targetSession != null) {
                    SfButton("arrow.triangle.branch", 13.5f, c.foreground.copy(alpha = 0.85f), 26f, 28f, stringResource(R.string.fl_source_control)) {
                        val path: String? = when (val k = focusedBlock?.kind) {
                            is BlockKind.Terminal -> k.sessionId?.let { targetSession.summary(it) }?.let { it.cwd ?: it.workspacePath }
                            is BlockKind.Files -> k.path
                            else -> null
                        } ?: if (targetSession === session) ws.activeFolderPath else null
                        showGit(targetSession to path)
                    }
                    SfButton("folder", 14f, c.foreground.copy(alpha = 0.85f), 28f, 28f, stringResource(R.string.hub_files)) { ws.openFiles(null, targetId) }
                }
                SfButton("display", 14f, c.foreground.copy(alpha = 0.85f), 28f, 28f, stringResource(R.string.hub_remote_desktop)) {
                    val existing = ws.workspace.blocks.firstOrNull { it.kind.isDesktop && it.computerId == null }
                    if (existing != null) ws.update { it.focus(existing.id) } else ws.add(BlockKind.Desktop)
                }
            }
        }
        // The bottom edge: a moving accent track while the link comes back, a hairline otherwise.
        if (waiting) CalmProgressTrack(Modifier.align(Alignment.BottomCenter), height = 2.5.dp, ink = c.accent)
        else Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(0.5.dp).background(c.border))
    }
}

// menus

@Composable
private fun addBlockMenu(model: AppModel, ws: WorkspaceModel): MenuSpec {
    val w = ws.workspace
    val otherTitle = stringResource(R.string.hub_other_terminals)
    val focused = w.focused?.let { w.block(it) } ?: w.activeTabId?.let { w.block(it) }
    val target = focused?.let { ws.effectiveComputerId(it) } ?: ws.computer
    // The computer the focused block belongs to comes first, the others follow with their own names.
    val ordered = model.computers.sortedBy { if (it.id == target) 0 else 1 }
    val sections = ordered.map { comp ->
        val stored = ws.storedComputerId(comp.id)
        val items = buildList {
            add(MenuItem("terminal-${comp.id}", stringResource(R.string.tab_terminal), icon = sfv("terminal"), disabled = !w.canAdd(BlockKind.Terminal(null), stored)) {
                requestNewTerminal(model, ws, comp.id, otherTitle)
            })
            add(MenuItem("files-${comp.id}", stringResource(R.string.hub_files), icon = sfv("folder"), disabled = !w.canAdd(BlockKind.Files(null), stored)) { ws.openFiles(null, comp.id) })
            add(MenuItem("desktop-${comp.id}", stringResource(R.string.hub_remote_desktop), icon = sfv("display"), disabled = !w.canAdd(BlockKind.Desktop, stored)) { ws.add(BlockKind.Desktop, comp.id) })
            add(MenuItem("port-${comp.id}", stringResource(R.string.cv_port_page), icon = sfv("network"), disabled = !w.canAdd(BlockKind.Port(null, null), stored)) { ws.openPort(computerId = comp.id) })
            if (comp.id == ws.computer) add(MenuItem("note", stringResource(R.string.cv_note), icon = sfv("note.text"), disabled = !w.canAdd(BlockKind.Note("", ""), null)) { ws.addNote() })
        }
        MenuSection(comp.id, items, title = if (model.computers.size > 1) displayName(comp) else null)
    }
    return MenuSpec(stringResource(R.string.cv_add_block), sections, model.computers.firstOrNull { it.id == target }?.let { displayName(it) }, sfv("plus.rectangle.on.rectangle"))
}

@Composable
private fun switchComputerMenu(model: AppModel, ws: WorkspaceModel, block: Block?): MenuSpec {
    val switch = MenuSection("switch", model.computers.map { comp ->
        MenuItem("switch-${comp.id}", displayName(comp), icon = sfv("desktopcomputer"), selected = comp.id == ws.computer) { if (comp.id != ws.computer) model.activate(comp) }
    }, title = stringResource(R.string.dk_switch_computer))
    val move = if (block != null && !block.kind.isNote && model.computers.size > 1) listOf(MenuSection("move", model.computers.map { comp ->
        val blocked = block.kind.isDesktop && comp.id != ws.effectiveComputerId(block) && ws.workspace.hasDesktop(ws.storedComputerId(comp.id))
        MenuItem("move-${comp.id}", displayName(comp), icon = sfv("rectangle.portrait.and.arrow.right"), selected = comp.id == ws.effectiveComputerId(block), disabled = blocked) { ws.switchComputer(block.id, comp.id) }
    }, title = stringResource(R.string.cv_move_block_to))) else emptyList()
    return MenuSpec(stringResource(R.string.dk_switch_computer), listOf(switch) + move, model.computers.firstOrNull { it.id == ws.computer }?.let { displayName(it) }, sfv("desktopcomputer"))
}

@Composable
private fun folderScopeMenu(ws: WorkspaceModel, folders: List<Pair<String, String>>, allLabel: String, otherLabel: String, computerName: String?): MenuSpec {
    val s = ws.folderScope
    val items = buildList {
        add(MenuItem("all", allLabel, icon = sfv("square.grid.2x2"), selected = s == FolderScope.All) { ws.setFolderScope(FolderScope.All) })
        folders.forEach { (id, name) -> add(MenuItem("f-$id", name, icon = sfv("folder"), selected = s == FolderScope.Folder(id)) { ws.setFolderScope(FolderScope.Folder(id)) }) }
        add(MenuItem("other", otherLabel, icon = sfv("terminal"), selected = s == FolderScope.Folder(null)) { ws.setFolderScope(FolderScope.Folder(null)) })
    }
    return MenuSpec(stringResource(R.string.cv_workspace_folder), listOf(MenuSection("folders", items)), computerName, sfv("folder"))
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
    val symbol = when (ws.syncStatus) {
        SyncStatus.Syncing -> "arrow.triangle.2.circlepath"
        is SyncStatus.Error -> "exclamationmark.icloud"
        is SyncStatus.Synced -> "checkmark.icloud"
        else -> "icloud.slash"
    }
    return MenuSpec(stringResource(R.string.cv_sync_title), listOf(
        MenuSection("status", emptyList(), title = stringResource(R.string.hubp_host_sync), info = listOf(line)),
        MenuSection("actions", listOf(MenuItem("now", stringResource(R.string.cv_sync_now), icon = sfv("arrow.triangle.2.circlepath")) { model.syncWorkspaceNow() })),
    ), name.ifEmpty { null }, sfv(symbol))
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
            else -> LayoutChoice.Grid
        }
    }
    val canSplit = w.blocks.size > 1
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = c.background, contentColor = c.foreground, dragHandle = null) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
            // The header: symbol, title, the number of blocks, a close button; the surface colour with a hairline under it.
            Row(
                Modifier.fillMaxWidth().background(c.surface).drawBehind { drawRect(c.border, Offset(0f, size.height - 0.5.dp.toPx()), GSize(size.width, 0.5.dp.toPx())) }.padding(horizontal = 18.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                SfIcon("square.grid.2x2", 15f, c.accent)
                Text(stringResource(R.string.cv_layout_title), style = VibeType.headline.with(c.foreground, FontWeight.SemiBold))
                Text("${w.blocks.size}", style = VibeType.caption2.with(c.muted, FontWeight.SemiBold).copy(fontFeatureSettings = "tnum"),
                    modifier = Modifier.clip(CircleShape).background(c.elevated).border(0.8.dp, c.border, CircleShape).padding(horizontal = 7.dp, vertical = 2.dp))
                Spacer(Modifier.weight(1f))
                Box(Modifier.size(30.dp).clip(CircleShape).background(c.elevated).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    SfIcon("xmark", 14f, c.muted, description = stringResource(R.string.close))
                }
            }
            Column(Modifier.fillMaxWidth().heightIn(max = 560.dp).verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                val choose: (LayoutChoice) -> Unit = { choice ->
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
                }
                // Two columns of cards, 10 apart.
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    listOf(listOf(LayoutChoice.Tabs, LayoutChoice.Stacked), listOf(LayoutChoice.MainAndStack, LayoutChoice.Grid), listOf(LayoutChoice.Windows)).forEach { rowChoices ->
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            rowChoices.forEach { choice ->
                                val (title, subtitle) = when (choice) {
                                    LayoutChoice.Tabs -> R.string.cv_layout_tabs to R.string.cv_layout_tabs_sub
                                    LayoutChoice.Stacked -> R.string.cv_layout_stacked to R.string.cv_layout_stacked_sub
                                    LayoutChoice.MainAndStack -> R.string.cv_layout_main to R.string.cv_layout_main_sub
                                    LayoutChoice.Grid -> R.string.cv_layout_grid to R.string.cv_layout_grid_sub
                                    LayoutChoice.Windows -> R.string.cv_layout_windows to R.string.cv_layout_windows_sub
                                }
                                val enabled = canSplit || choice == LayoutChoice.Tabs || choice == LayoutChoice.Windows
                                LayoutCard(choice, stringResource(title), stringResource(subtitle), choice == current, enabled, Modifier.weight(1f)) { choose(choice) }
                            }
                            if (rowChoices.size == 1) Spacer(Modifier.weight(1f))
                        }
                    }
                }
                if (!canSplit) Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    SfIcon("info.circle", 12f, c.muted)
                    Text(stringResource(R.string.cv_layout_need_two), style = VibeType.caption.with(c.muted))
                }
                if (w.activeTiledArrangement != null) {
                    val cardShape = ContinuousShape(12.dp)
                    Column(Modifier.fillMaxWidth().clip(cardShape).background(c.elevated).border(1.dp, c.border, cardShape)) {
                        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            SfIconFrame(if (model.syncAllBorders) "link" else "arrow.up.and.down", 14f, if (model.syncAllBorders) c.accent else c.muted, 24f, 24f)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(stringResource(R.string.cv_sync_all), style = VibeType.subheadline.with(c.foreground, FontWeight.Medium))
                                Text(stringResource(if (model.syncAllBorders) R.string.cv_sync_all_on else R.string.cv_sync_all_off), style = VibeType.caption2.with(c.muted), maxLines = 2)
                            }
                            Switch(checked = model.syncAllBorders, onCheckedChange = { model.chooseSyncAllBorders(it) },
                                colors = SwitchDefaults.colors(checkedTrackColor = c.accent, checkedThumbColor = Color.White, checkedBorderColor = Color.Transparent))
                        }
                        if (!w.tiledSizing.isDefault) {
                            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
                            Row(Modifier.fillMaxWidth().clickable { ws.update { it.resetTiledSizing() }; onDismiss() }.padding(vertical = 11.dp), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
                                SfIcon("arrow.counterclockwise", 13f, c.accent)
                                Text(stringResource(R.string.cv_reset_proportions), style = VibeType.subheadline.with(c.accent, FontWeight.SemiBold))
                            }
                        }
                    }
                }
                if (w.mode == Workspace.Mode.Windows && canSplit) {
                    val shape = ContinuousShape(12.dp)
                    Row(
                        Modifier.fillMaxWidth().clip(shape).background(c.accent.copy(alpha = 0.12f)).border(1.dp, c.accent.copy(alpha = 0.4f), shape)
                            .clickable { ws.update { it.spreadWindows() }; onDismiss() }.padding(vertical = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SfIcon("rectangle.3.group", 13f, c.accent)
                        Text(stringResource(R.string.cv_spread_windows), style = VibeType.subheadline.with(c.accent, FontWeight.SemiBold))
                    }
                }
            }
        }
    }
}

/** One choice of the picker: the drawing of the layout over its name and a line of what it does (the iPhone's `layoutCard`). */
@Composable
private fun LayoutCard(choice: LayoutChoice, title: String, subtitle: String, selected: Boolean, enabled: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Hub.colors
    val shape = ContinuousShape(12.dp)
    val previewShape = ContinuousShape(8.dp)
    Column(
        modifier.alpha(if (enabled) 1f else 0.42f).clip(shape).background(if (selected) c.accent.copy(alpha = 0.12f) else c.elevated)
            .border(if (selected) 1.5.dp else 1.dp, if (selected) c.accent else c.border, shape).clickable(enabled = enabled, onClick = onClick).padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Box(
            Modifier.fillMaxWidth().clip(previewShape).background(c.background).border(0.8.dp, if (selected) c.accent.copy(alpha = 0.45f) else c.border.copy(alpha = 0.75f), previewShape).padding(6.dp).height(46.dp),
        ) { LayoutWireframe(choice, selected) }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                Text(title, style = VibeType.subheadline.with(c.foreground, if (selected) FontWeight.SemiBold else FontWeight.Medium), maxLines = 1)
                Text(subtitle, style = ts(10.5f, c.muted), maxLines = 1)
            }
            if (selected) SfIcon("checkmark.circle.fill", 15f, c.accent)
        }
    }
}

/** A small drawing of how a layout places its blocks, built from the same pieces as the iPhone's `wireframePreview`. */
@Composable
private fun LayoutWireframe(choice: LayoutChoice, selected: Boolean) {
    val c = Hub.colors
    val fill = if (selected) c.accent.copy(alpha = 0.24f) else c.elevated
    val stroke = if (selected) c.accent.copy(alpha = 0.85f) else c.border
    val bar = if (selected) c.accent else c.muted.copy(alpha = 0.55f)
    @Composable
    fun Pane(radius: Int, line: Float, modifier: Modifier) {
        val s = ContinuousShape(radius.dp)
        Box(modifier.clip(s).background(fill).border(line.dp, stroke, s))
    }
    @Composable
    fun Bar(w: Int, h: Int, color: Color, radius: Int = 1) = Box(Modifier.size(w.dp, h.dp).clip(RoundedCornerShape(radius.dp)).background(color))
    when (choice) {
        LayoutChoice.Tabs -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) { Bar(24, 5, bar, 2); Bar(20, 5, stroke.copy(alpha = 0.55f), 2); Bar(20, 5, stroke.copy(alpha = 0.35f), 2) }
            Pane(4, 0.9f, Modifier.weight(1f).fillMaxWidth())
        }
        LayoutChoice.Stacked -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(3.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            repeat(3) { i ->
                Pane(3, 0.85f, Modifier.weight(1f).fillMaxWidth())
                if (i < 2) Bar(18, 2, bar, 1)
            }
        }
        LayoutChoice.MainAndStack -> Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            Pane(4, 0.9f, Modifier.weight(1f).fillMaxHeight())
            Bar(2, 18, bar, 1)
            Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.spacedBy(3.dp)) { repeat(3) { Pane(3, 0.85f, Modifier.weight(1f).fillMaxWidth()) } }
        }
        LayoutChoice.Grid -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            repeat(2) { Row(Modifier.weight(1f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) { Pane(3, 0.85f, Modifier.weight(1f).fillMaxHeight()); Pane(3, 0.85f, Modifier.weight(1f).fillMaxHeight()) } }
        }
        LayoutChoice.Windows -> BoxWithConstraints(Modifier.fillMaxSize()) {
            val ww = maxWidth * 0.44f
            val hh = maxHeight * 0.46f
            @Composable
            fun Mini(x: androidx.compose.ui.unit.Dp, y: androidx.compose.ui.unit.Dp) {
                val s = ContinuousShape(3.dp)
                Column(Modifier.offset(x, y).size(ww, hh).clip(s).border(0.85.dp, stroke, s)) {
                    Row(Modifier.fillMaxWidth().height(6.dp).background(stroke.copy(alpha = 0.35f)).padding(horizontal = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(3.dp).clip(CircleShape).background(bar))
                    }
                    Box(Modifier.fillMaxSize().background(fill))
                }
            }
            Mini(2.dp, 1.dp)
            Mini(maxWidth - ww - 2.dp, 5.dp)
            Mini(maxWidth * 0.27f, maxHeight - hh - 1.dp)
        }
    }
}
