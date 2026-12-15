package cc.ninevibe.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.FullscreenExit
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.SouthEast
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.ViewQuilt
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.browser.PortPage
import cc.ninevibe.android.files.FilesBrowser
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.ConversationScreen
import cc.ninevibe.android.desktop.DesktopScreen
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.CanvasRules
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.HubGrouping
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.term.TerminalController
import cc.ninevibe.android.look.LocalLook
import cc.ninevibe.android.look.LookSettings
import cc.ninevibe.android.settings.argb
import cc.ninevibe.workspace.Block
import cc.ninevibe.workspace.BlockKind
import cc.ninevibe.workspace.Workspace
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.WorkspaceModel.TerminalDisplayMode
import kotlinx.coroutines.launch
import org.connectbot.terminal.Terminal

internal val BlockHeaderHeight = 32.dp

internal fun blockIcon(kind: BlockKind): ImageVector = when (kind) {
    is BlockKind.Terminal -> Icons.Default.Terminal
    is BlockKind.Files -> Icons.Default.Folder
    is BlockKind.Desktop -> Icons.Default.DesktopWindows
    is BlockKind.Port -> Icons.Default.Language
    is BlockKind.Note -> Icons.Default.Description
}

/** The title of a block: a terminal's name, "Files", ":3000", the note's own title. */
@Composable
internal fun blockTitle(model: AppModel, ws: WorkspaceModel, block: Block): String = when (val k = block.kind) {
    is BlockKind.Terminal -> HubGrouping.displayTitle(model.session(ws.effectiveComputerId(block))?.summary(k.sessionId)?.name, stringResource(R.string.tab_terminal))
    is BlockKind.Files -> stringResource(R.string.hub_files)
    is BlockKind.Desktop -> stringResource(R.string.hub_remote_desktop)
    is BlockKind.Port -> k.number?.let { ":$it" } ?: stringResource(R.string.cv_port_page)
    is BlockKind.Note -> k.title.trim().ifEmpty { stringResource(R.string.cv_note) }
}

/** What a window's title bar and corner handle do with a finger, given by the canvas (windows mode only). */
class WindowChrome(val headerModifier: Modifier, val resizeModifier: Modifier, val onMinimise: () -> Unit)

/**
 * One block: a title bar (computer switcher with several computers, maximise, minimise, close) over its terminal, remote
 * desktop, note, or a placeholder for what a later stage brings. Each block resolves its own computer, so one computer
 * reconnecting never blocks the rest of the canvas.
 */
@Composable
fun BlockView(
    model: AppModel,
    ws: WorkspaceModel,
    block: Block,
    focused: Boolean,
    mode: Workspace.Mode,
    maximised: Boolean,
    onPairAgain: (Computer) -> Unit,
    modifier: Modifier = Modifier,
    chrome: WindowChrome? = null,
    showMenu: (MenuSpec) -> Unit,
) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") model.workspaceTick
    val edgeToEdge = mode == Workspace.Mode.Tabs
    val computerId = ws.effectiveComputerId(block)
    val computer = model.computers.firstOrNull { it.id == computerId }
    val session = if (computer != null) model.session(computerId) else null
    LaunchedEffect(computerId, session == null) { if (computer != null && session == null) model.connect(computer) }
    var hadConnected by remember(block.id, computerId) { mutableStateOf(false) }
    if (session?.phase == Phase.Connected) hadConnected = true
    val shape = RoundedCornerShape(if (edgeToEdge) 0.dp else 10.dp)
    val isCli = block.kind is BlockKind.Terminal && ws.displayMode(block.id) == TerminalDisplayMode.Cli
    Column(
        modifier.then(if (edgeToEdge) Modifier else Modifier.shadow(3.dp, shape)).clip(shape)
            .background(if (isCli) argb(LocalLook.current.activeTheme.background) else c.background)
            .then(if (edgeToEdge) Modifier else Modifier.border(1.dp, if (focused) c.foreground.copy(alpha = 0.38f) else c.border, shape))
            .pointerInput(block.id) {
                // A touch anywhere in the block focuses it, without taking the touch from what is inside.
                awaitEachGesture { awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial); if (!focused) ws.update { it.focus(block.id) } }
            },
    ) {
        if (!edgeToEdge) BlockHeader(model, ws, block, session, focused, maximised, mode, chrome, showMenu)
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when {
                computer == null -> RemovedComputer { ws.remove(block.id) }
                session?.phase == Phase.Connected || (block.kind.isDesktop && session != null && desktopKeep(session)) ||
                    (!block.kind.isDesktop && hadConnected && session != null && keepsContent(session)) ->
                    Box(Modifier.fillMaxSize()) {
                        BlockContent(model, ws, block, session!!, focused, mode)
                        if (session.phase != Phase.Connected) Box(Modifier.fillMaxSize().background(c.background.copy(alpha = 0.55f)), contentAlignment = Alignment.Center) {
                            PatientLoading(LoadingKind.Reconnecting, compact = true, modifier = Modifier.padding(16.dp))
                        }
                    }
                else -> ComputerStateView(model, computer, session, onPairAgain, if (block.kind.isDesktop) LoadingKind.Screen else LoadingKind.Computer(displayName(computer)))
            }
            if (mode == Workspace.Mode.Windows && !maximised && chrome != null) {
                Box(Modifier.align(Alignment.BottomEnd).padding(3.dp).size(28.dp).clip(RoundedCornerShape(6.dp)).background(c.elevated.copy(alpha = 0.92f))
                    .border(0.8.dp, c.border, RoundedCornerShape(6.dp)).then(chrome.resizeModifier), contentAlignment = Alignment.Center) {
                    Icon(Icons.Default.SouthEast, stringResource(R.string.cv_resize), tint = c.foreground.copy(alpha = 0.78f), modifier = Modifier.size(14.dp))
                }
            }
        }
    }
}

/** The desktop block stays up under the same rule as the desktop tab (a direct link, or a picture on the screen, while the link comes back). */
private fun desktopKeep(session: ComputerSession): Boolean =
    CanvasRules.desktopStaysUp(session.phase, session.reconnecting, session.directLive, session.desktop.hasCachedFrame)

/** The block keeps showing what it had while the link is coming back by itself. */
private fun keepsContent(session: ComputerSession): Boolean =
    session.phase == Phase.Connecting || (session.phase is Phase.Failed && session.reconnecting)

@Composable
private fun RemovedComputer(remove: () -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(stringResource(R.string.cv_computer_removed), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
        Spacer(Modifier.height(12.dp))
        Pill(stringResource(R.string.cv_remove_block), icon = Icons.Default.Close, active = true, fontSize = 13f, onClick = remove)
    }
}

@Composable
private fun BlockHeader(
    model: AppModel, ws: WorkspaceModel, block: Block, session: ComputerSession?, focused: Boolean, maximised: Boolean, mode: Workspace.Mode,
    chrome: WindowChrome?, showMenu: (MenuSpec) -> Unit,
) {
    val c = Hub.colors
    val title = blockTitle(model, ws, block)
    val computerSpec = blockComputerMenu(model, ws, block)
    val terminalSpec = if (block.kind is BlockKind.Terminal && session != null) terminalMenu(model, ws, block, session) else null
    Row(
        Modifier.fillMaxWidth().height(BlockHeaderHeight).background(if (focused) c.accent.copy(alpha = 0.24f) else c.surface)
            .then(chrome?.headerModifier ?: Modifier).padding(start = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(blockIcon(block.kind), null, tint = if (focused) c.accent else c.muted, modifier = Modifier.size(14.dp))
        Spacer(Modifier.width(6.dp))
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        if (model.computers.size > 1) {
            Spacer(Modifier.width(6.dp))
            Pill(session?.computer?.let { it.name.ifEmpty { stringResource(R.string.default_computer_name) } } ?: "", dot = CalmStatus.tone(session), fontSize = 10f) { showMenu(computerSpec) }
        }
        if (block.kind is BlockKind.Terminal) {
            Spacer(Modifier.width(6.dp))
            ModeToggle(ws, block)
        }
        Spacer(Modifier.weight(1f))
        if (block.kind is BlockKind.Terminal && session != null) HeaderButton(Icons.Default.MoreHoriz, stringResource(R.string.cv_terminals)) { showMenu(terminalSpec!!) }
        if (mode == Workspace.Mode.Windows && chrome != null) HeaderButton(Icons.Default.Remove, stringResource(R.string.cv_minimise), chrome.onMinimise)
        HeaderButton(if (maximised) Icons.Default.FullscreenExit else Icons.Default.Fullscreen, stringResource(if (maximised) R.string.dk_restore else R.string.dk_maximise)) { ws.update { it.toggleMaximised(block.id) } }
        HeaderButton(Icons.Default.Close, stringResource(R.string.close)) { ws.remove(block.id) }
    }
}

@Composable
private fun HeaderButton(icon: ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.size(width = 28.dp, height = BlockHeaderHeight).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = Hub.colors.foreground.copy(alpha = 0.85f), modifier = Modifier.size(15.dp))
    }
}

/**
 * The terminal with the "Load earlier output" button of the iPhone, shown at the top while the computer holds scrollback
 * older than the screen. (The iPhone shows it only near the top and also offers a pull-down; the terminal library keeps its
 * scroll position internal, so here it is shown for as long as there is more.)
 */
@Composable
private fun TerminalWithEarlier(ctrl: TerminalController, focused: Boolean, modifier: Modifier) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val look = LocalLook.current
    val theme = look.activeTheme
    val keep = look.preserveNativeCliColors
    val foreground = theme.effectiveForeground(keep)
    LaunchedEffect(ctrl, theme.id, keep) { ctrl.applyColors(theme.effectiveAnsi(keep), foreground, theme.background) }
    cc.ninevibe.android.look.KeepsLeftToRight { Box(modifier) {
        // A new size starts the view again (its emulator and scrollback are the controller's, so nothing is lost).
        androidx.compose.runtime.key(look.fontSize) { Terminal(
            terminalEmulator = ctrl.emulator,
            modifier = Modifier.fillMaxSize(),
            initialFontSize = look.fontSize.sp,
            minFontSize = LookSettings.MIN_FONT_SIZE.sp,
            maxFontSize = LookSettings.MAX_FONT_SIZE.sp,
            backgroundColor = argb(theme.background),
            foregroundColor = argb(foreground),
            keyboardEnabled = focused,
            modifierManager = ctrl.modifiers,
            onSelectionControllerAvailable = { ctrl.selection = it },
        ) }
        if (ctrl.hasMoreHistory || ctrl.loadingEarlier) Row(
            Modifier.align(Alignment.TopCenter).padding(top = 8.dp).clip(CircleShape).background(c.elevated.copy(alpha = 0.92f))
                .border(0.8.dp, c.border.copy(alpha = 0.75f), CircleShape)
                .clickable(enabled = !ctrl.loadingEarlier) { ctrl.loadEarlier(scope) }
                .padding(horizontal = 11.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            if (ctrl.loadingEarlier) androidx.compose.material3.CircularProgressIndicator(Modifier.size(12.dp), color = c.accent, strokeWidth = 1.6.dp)
            else Icon(Icons.Default.History, null, tint = c.accent, modifier = Modifier.size(12.dp))
            Text(stringResource(if (ctrl.loadingEarlier) R.string.cv_loading_earlier else R.string.cv_load_earlier), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.accent)
        }
    } }
}

/** The Chat | Terminal switch of a terminal block. */
@Composable
internal fun ModeToggle(ws: WorkspaceModel, block: Block) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") ws.version
    val mode = ws.displayMode(block.id)
    Row(Modifier.clip(CircleShape).background(c.elevated).padding(1.5.dp)) {
        listOf(TerminalDisplayMode.Gui to R.string.cv_mode_chat, TerminalDisplayMode.Cli to R.string.cv_mode_terminal).forEach { (m, label) ->
            val active = mode == m
            Text(
                stringResource(label), fontSize = 9.5.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                color = if (active) c.foreground else c.muted,
                modifier = Modifier.clip(CircleShape).background(if (active) c.foreground.copy(alpha = 0.14f) else Color.Transparent)
                    .clickable { ws.setDisplayMode(m, block.id) }.padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
    }
}

@Composable
private fun BlockContent(model: AppModel, ws: WorkspaceModel, block: Block, session: ComputerSession, focused: Boolean, mode: Workspace.Mode) {
    val c = Hub.colors
    when (val k = block.kind) {
        is BlockKind.Terminal -> {
            val shown = ws.displayMode(block.id)
            ModeSwitchEffect(session, k.sessionId, shown)
            if (shown == TerminalDisplayMode.Gui) {
                val sid = k.sessionId
                if (sid == null) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { PatientLoading(LoadingKind.Computer(session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) }), compact = true, modifier = Modifier.padding(16.dp)) }
                else key(sid) { ConversationScreen(session, sid, onSwitchToCli = { ws.setDisplayMode(TerminalDisplayMode.Cli, block.id) }) }
            } else {
                val ctrl = k.sessionId?.let { session.controller(it) }
                if (ctrl == null) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { PatientLoading(LoadingKind.Computer(session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) }), compact = true, modifier = Modifier.padding(16.dp)) }
                } else {
                    Column(Modifier.fillMaxSize()) {
                        key(ctrl.terminalId) { TerminalWithEarlier(ctrl, focused, Modifier.weight(1f).fillMaxWidth()) }
                        if (focused) ExtraKeys(ctrl, onCopied = { text ->
                            // The iPhone's Copy key: with the sync on, what was copied goes to the computer of this terminal.
                            if (model.clipboardSyncEnabled) try { session.pushClipboardToHost(text, respectGate = true) } catch (_: Exception) {}
                        })
                    }
                }
            }
        }
        is BlockKind.Desktop -> Box(Modifier.fillMaxSize()) {
            cc.ninevibe.android.look.KeepsLeftToRight { DesktopScreen(session.desktop, connected = session.hasDesktopConnection, computerKey = session.computer.id, flexAllowed = mode == Workspace.Mode.Tabs) }
            if (!focused) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.28f)).clickable { ws.update { it.focus(block.id) } }, contentAlignment = Alignment.Center) {
                Text(stringResource(R.string.dk_tap_to_control), color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clip(CircleShape).background(Color.Black.copy(alpha = 0.55f)).padding(horizontal = 14.dp, vertical = 8.dp))
            }
        }
        is BlockKind.Files -> key(block.id, session) { FilesBrowser(session, k.path) { path -> ws.update { it.setFilesPath(block.id, path) } } }
        is BlockKind.Port -> key(block.id, session) { PortPage(session, k.number, k.path) { number, path -> ws.update { it.setPort(block.id, number, path) } } }
        is BlockKind.Note -> NoteBlock(model, ws, block, k, session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) })
    }
}

/**
 * Going to the terminal lets the agent run in its own screen (the conversation lets go of the structured session); coming back
 * reads the conversation again. The first composition changes nothing.
 */
@Composable
private fun ModeSwitchEffect(session: ComputerSession, sessionId: String?, mode: TerminalDisplayMode) {
    var previous by remember(sessionId) { mutableStateOf<TerminalDisplayMode?>(null) }
    LaunchedEffect(sessionId, mode) {
        val sid = sessionId ?: return@LaunchedEffect
        val before = previous
        previous = mode
        val conv = session.conversationIfOpen(sid)?.model
        if (mode == TerminalDisplayMode.Cli) {
            // A block that starts in the terminal has no conversation yet: only a switch from the conversation changes anything.
            if (before == TerminalDisplayMode.Gui || conv != null) {
                conv?.detachStructuredAIForTerminalMode()
                runCatching { session.setSessionMode(sid, "terminal") }
            }
        } else if (before == TerminalDisplayMode.Cli) {
            session.conversation(sid).model.syncOnReturnFromTerminal()
        }
    }
}

/** An editable title and scratchpad stored with the layout and synced to the other devices of this computer. */
@Composable
private fun NoteBlock(model: AppModel, ws: WorkspaceModel, block: Block, note: BlockKind.Note, computerName: String) {
    val c = Hub.colors
    var title by remember(block.id) { mutableStateOf(note.title) }
    var body by remember(block.id) { mutableStateOf(note.text) }
    var copied by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    // Edits that arrive from another device replace what is shown (without sending them back).
    LaunchedEffect(note.title) { if (title != note.title) title = note.title }
    LaunchedEffect(note.text) { if (body != note.text) body = note.text }
    LaunchedEffect(copied) { if (copied) { kotlinx.coroutines.delay(1400); copied = false } }
    val footer = when (val s = ws.syncStatus) {
        is WorkspaceModel.SyncStatus.Synced -> stringResource(R.string.cv_note_synced, computerName, s.revision)
        WorkspaceModel.SyncStatus.Syncing -> stringResource(R.string.cv_note_syncing, computerName)
        else -> stringResource(R.string.cv_note_local)
    }
    fun edited(t: String, b: String) { title = t; body = b; if (t != note.title || b != note.text) ws.update { it.setNote(block.id, t, b) } }
    val textStyle = TextStyle(color = c.foreground, fontSize = 15.sp)
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                if (title.isEmpty()) Text(stringResource(R.string.cv_note_title), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = c.muted.copy(alpha = 0.7f))
                BasicTextField(title, { edited(it, body) }, singleLine = true, textStyle = textStyle.copy(fontSize = 16.sp, fontWeight = FontWeight.SemiBold), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
            }
            if (body.isNotEmpty()) Box(Modifier.size(28.dp).clickable { clipboard.setText(AnnotatedString(body)); copied = true }, contentAlignment = Alignment.Center) {
                Icon(if (copied) Icons.Default.Check else Icons.Default.ContentCopy, stringResource(R.string.cv_copy_note), tint = if (copied) Color(0xFF34C759) else c.muted, modifier = Modifier.size(15.dp))
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth().background(c.background).padding(horizontal = 12.dp, vertical = 8.dp)) {
            if (body.isEmpty()) Text(stringResource(R.string.cv_note_placeholder), fontSize = 15.sp, color = c.muted.copy(alpha = 0.7f), maxLines = 3)
            BasicTextField(body, { edited(title, it) }, textStyle = textStyle, cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxSize())
        }
        Row(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 12.dp, vertical = 4.dp)) {
            Text(footer, Modifier.weight(1f), fontSize = 11.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text("${body.length}", fontSize = 11.sp, color = c.muted)
        }
    }
}

// menus of a block

@Composable
internal fun blockComputerMenu(model: AppModel, ws: WorkspaceModel, block: Block): MenuSpec {
    val current = ws.effectiveComputerId(block)
    val items = model.computers.map { comp ->
        val stored = ws.storedComputerId(comp.id)
        val blocked = block.kind.isDesktop && comp.id != current && ws.workspace.hasDesktop(stored)
        MenuItem(comp.id, displayName(comp), icon = Icons.Default.DesktopWindows, selected = comp.id == current, disabled = blocked) { ws.switchComputer(block.id, comp.id) }
    }
    return MenuSpec(stringResource(R.string.dk_switch_computer), listOf(MenuSection("computers", items)), model.computers.firstOrNull { it.id == current }?.name, Icons.Default.DesktopWindows)
}

/** Which of that computer's terminals a block shows; start a new one, or end this one. A terminal open in another block takes focus there. */
@Composable
internal fun terminalMenu(model: AppModel, ws: WorkspaceModel, block: Block, session: ComputerSession): MenuSpec {
    val scope = rememberCoroutineScope()
    val sid = (block.kind as? BlockKind.Terminal)?.sessionId
    val isPrimary = session.computer.id == ws.computer
    val visible = session.hostTerminals.filter { !isPrimary || ws.matchesScope(cc.ninevibe.workspace.HostTerminal(it.id, it.workspaceId, it.workspacePath, it.cwd)) }
    val tab = stringResource(R.string.tab_terminal)
    val otherTitle = stringResource(R.string.hub_other_terminals)
    val computerKey = ws.storedComputerId(session.computer.id)
    val list = visible.map { t ->
        val elsewhere = ws.workspace.holder(t.id, computerKey).let { it != null && it != block.id }
        MenuItem("term-${t.id}", HubGrouping.displayTitle(t.name, tab), subtitle = if (elsewhere) stringResource(R.string.cv_open_in_another) else null,
            icon = if (elsewhere) Icons.Default.ViewQuilt else Icons.Default.Terminal, selected = t.id == sid) {
            if (elsewhere) ws.openTerminal(t.id, session.computer.id) else ws.update { it.setTerminal(block.id, t.id) }
        }
    }
    val clip = androidx.compose.ui.platform.LocalClipboardManager.current
    val tools = buildList {
        if (sid != null) {
            add(MenuItem("transcript", stringResource(R.string.cv_full_transcript), icon = Icons.Default.Description) {
                model.transcriptRequest = AppModel.TranscriptRequest(session.computer.id, sid, HubGrouping.displayTitle(session.summary(sid)?.name, tab))
            })
            add(MenuItem("refit", stringResource(R.string.cv_refit_tui), icon = Icons.Default.Fullscreen) { session.resumeTUI(sid) })
        }
        add(MenuItem("usage", stringResource(R.string.cv_usage_host), icon = Icons.Default.Description) { model.usageComputerId = session.computer.id })
    }
    val clipboard = buildList {
        add(MenuItem("push-clip", stringResource(R.string.cv_push_clipboard), icon = Icons.Default.ContentCopy) {
            clip.getText()?.text?.takeIf { it.isNotEmpty() }?.let { runCatching { session.pushClipboardToHost(it) } }
        })
        session.lastRemoteClipboardText?.takeIf { it.isNotEmpty() }?.let { remote ->
            add(MenuItem("pull-clip", stringResource(R.string.cv_copy_remote_clipboard), icon = Icons.Default.ContentCopy) { clip.setText(AnnotatedString(remote)) })
        }
    }
    val manage = buildList {
        add(MenuItem("new", stringResource(R.string.new_terminal), icon = Icons.Default.Add) {
            val wsId = if (isPrimary) ws.activeFolderWorkspaceId else null
            model.newTerminalRequest = AppModel.NewTerminalRequest(session.computer, wsId, if (isPrimary) ws.activeFolderName(otherTitle) else null, if (isPrimary) ws.activeFolderPath else null) { id ->
                ws.update { it.setTerminal(block.id, id) }
            }
        })
        if (sid != null) add(MenuItem("close", stringResource(R.string.hub_close_terminal), icon = Icons.Default.Close, destructive = true) { session.closeTerminal(sid) })
    }
    return MenuSpec(stringResource(R.string.cv_terminals), listOf(MenuSection("terminals", list, title = stringResource(R.string.cv_terminals)), MenuSection("tools", tools, title = stringResource(R.string.cv_session_tools)), MenuSection("clipboard", clipboard, title = stringResource(R.string.cv_clipboard_sync)), MenuSection("manage", manage)),
        session.computer.name.ifEmpty { null }, Icons.Default.Terminal)
}
