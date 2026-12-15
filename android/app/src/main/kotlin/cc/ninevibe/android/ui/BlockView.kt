package cc.ninevibe.android.ui

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.filled.*
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.layout.onSizeChanged
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.conversation.StackedAgentIcons
import cc.ninevibe.android.conversation.AgentStatusDot
import cc.ninevibe.conversation.AgentBrand
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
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

/** The SF Symbol the iPhone shows for a block that is not a terminal (`BlockView.symbol(for:)`). */
internal fun blockSf(kind: BlockKind): String = when (kind) {
    is BlockKind.Terminal -> "terminal"
    is BlockKind.Files -> "folder"
    is BlockKind.Desktop -> "display"
    is BlockKind.Port -> "network"
    is BlockKind.Note -> "note.text"
}

/** The block's mark in a tab or a title bar: the agents of a terminal (14 dp), the symbol of the other kinds. */
@Composable
internal fun BlockMark(model: AppModel, ws: WorkspaceModel, block: Block, tint: Color, symbolPt: Float) {
    val k = block.kind
    if (k is BlockKind.Terminal) {
        val session = model.session(ws.effectiveComputerId(block))
        val summary = session?.summary(k.sessionId)
        val status = k.sessionId?.let { session?.agentStatus(it) }
        val kinds = AgentBrand.resolveAll(summary?.agentsUsed ?: emptyList(), summary?.agent ?: status?.tool, summary?.name).ifEmpty { listOf(AgentBrand.from(summary?.agent ?: status?.tool, summary?.name)) }
        Box {
            StackedAgentIcons(kinds, 14.dp)
            Box(Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp)) { AgentStatusDot(status?.state, 5.5.dp, hideWhenIdle = true) }
        }
    } else SfIcon(blockSf(k), symbolPt, tint)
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
    val shape = ContinuousShape(if (edgeToEdge) 0.dp else 10.dp)
    val isCli = block.kind is BlockKind.Terminal && ws.displayMode(block.id) == TerminalDisplayMode.Cli
    // The card: continuous 10 corner, a 1 border (the foreground at 38 percent when focused), a soft shadow; tabs fill the screen with none of it.
    Column(
        modifier.then(if (edgeToEdge) Modifier else Modifier.vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.08f), Color.Black.copy(alpha = 0.28f), 4.dp, y = 2.dp), c.isLight, shape)).clip(shape)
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
                        // While the link comes back the content stays and a 2.5 high accent track runs along its top edge.
                        if (session.phase != Phase.Connected) CalmProgressTrack(Modifier.align(Alignment.TopCenter), height = 2.5.dp, ink = c.accent)
                    }
                else -> BlockStateView(computer, session, if (block.kind.isDesktop) LoadingKind.Screen else LoadingKind.Computer(displayName(computer)))
            }
            if (mode == Workspace.Mode.Windows && !maximised && chrome != null) {
                // The corner handle: 28 square, a plain 6 corner, elevated at 92 percent, a 0.8 border, 3 from the edge.
                val handle = androidx.compose.foundation.shape.RoundedCornerShape(6.dp)
                Box(Modifier.align(Alignment.BottomEnd).padding(3.dp).size(28.dp).clip(handle).background(c.elevated.copy(alpha = 0.92f))
                    .border(0.8.dp, c.border, handle).then(chrome.resizeModifier), contentAlignment = Alignment.Center) {
                    SfIcon("arrow.down.right", 11f, c.foreground.copy(alpha = 0.78f), description = stringResource(R.string.cv_resize))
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
    val red = VibeSystemColors.red.of(c.isLight)
    Column(Modifier.fillMaxSize().background(c.background).padding(24.dp), verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
        SfIcon("desktopcomputer.trianglebadge.exclamationmark", 30f, secondaryLabel(c.isLight))
        Text(stringResource(R.string.cv_computer_removed), style = VibeType.subheadline.with(c.foreground, FontWeight.SemiBold))
        // `.buttonStyle(.bordered)`, small, destructive: the tint at 15 percent behind a tinted label.
        Text(stringResource(R.string.cv_remove_block), style = VibeType.footnote.with(red), maxLines = 1,
            modifier = Modifier.clip(CircleShape).background(red.copy(alpha = 0.15f)).clickable(onClick = remove).padding(horizontal = 12.dp, vertical = 5.dp))
    }
}

/**
 * What a block shows while its computer is not usable (the iPhone's `blockBody`): the loader, the approval notice, the failure with a
 * Retry, each 24 padded on the background.
 */
@Composable
private fun BlockStateView(computer: Computer, session: ComputerSession?, loading: LoadingKind) {
    val c = Hub.colors
    val sec = secondaryLabel(c.isLight)
    val phase = session?.phase ?: Phase.Idle
    when {
        phase == Phase.Idle || phase == Phase.Connecting -> Box(Modifier.fillMaxSize().background(c.background).padding(horizontal = 20.dp), contentAlignment = Alignment.Center) { PatientLoading(loading) }
        phase == Phase.AwaitingApproval -> Column(Modifier.fillMaxSize().background(c.background).padding(24.dp), verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
            SfIcon("lock.shield", 32f, c.accent)
            Text(stringResource(R.string.hub_awaiting_title), style = VibeType.subheadline.with(c.foreground, FontWeight.SemiBold))
            Text(stringResource(R.string.hub_awaiting_body), style = VibeType.caption.with(sec), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            session?.let { Text(CalmStatus.deviceCode(it.deviceId), style = VibeType.callout.with(c.foreground, FontWeight.SemiBold, mono = true)) }
        }
        phase is Phase.Failed -> {
            val waiting = session?.reconnecting == true
            Column(Modifier.fillMaxSize().background(c.background).padding(24.dp), verticalArrangement = Arrangement.spacedBy(11.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
                SfIcon(if (waiting) "wave.3.right" else "desktopcomputer", 28f, if (waiting) c.accent else c.muted)
                Text(displayName(computer), style = VibeType.subheadline.with(c.foreground, FontWeight.SemiBold))
                if (waiting) {
                    CalmProgressTrack(Modifier.widthIn(max = 196.dp), height = 3.dp, ink = c.accent)
                    Text(stringResource(R.string.reconnecting_smoothly), style = VibeType.caption.with(c.muted))
                } else Text(failureText(phase.failure), style = VibeType.caption.with(c.muted), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                // `.borderedProminent`, small, tinted with the accent.
                Text(stringResource(if (waiting) R.string.reconnecting else R.string.retry), style = VibeType.footnote.with(Color.White, FontWeight.Medium), maxLines = 1,
                    modifier = Modifier.clip(CircleShape).background(c.accent.copy(alpha = if (waiting) 0.4f else 1f)).clickable(enabled = !waiting) { session?.connect() }.padding(horizontal = 14.dp, vertical = 5.dp))
            }
        }
        else -> {}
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
    // 32 high, 6 in and 2 out, the surface colour (the accent at 24 percent when focused), 4 between the parts.
    Row(
        Modifier.fillMaxWidth().height(BlockHeaderHeight).background(if (focused) c.accent.copy(alpha = 0.24f) else c.surface)
            .then(chrome?.headerModifier ?: Modifier).padding(start = 6.dp, end = 2.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(Modifier.weight(1f, fill = false), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            BlockMark(model, ws, block, secondaryLabel(c.isLight), 12f)
            Text(title, style = VibeType.footnote.with(c.foreground, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.weight(1f, fill = false))
        }
        if (model.computers.size > 1 && !block.kind.isNote) {
            Row(
                Modifier.clip(CircleShape).background(c.elevated).clickable { showMenu(computerSpec) }.padding(horizontal = 6.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                StatusDot(CalmStatus.tone(session), 6.dp)
                Text(session?.computer?.let { it.name.ifEmpty { stringResource(R.string.default_computer_name) } } ?: "", style = ts(10f, c.muted, FontWeight.Medium), maxLines = 1)
            }
        }
        Spacer(Modifier.weight(1f))
        if (block.kind is BlockKind.Terminal) ModeToggle(ws, block, inHeader = true)
        if (block.kind is BlockKind.Terminal && session != null) HeaderButton("ellipsis.circle", 13f, stringResource(R.string.cv_terminals), width = 26f) { showMenu(terminalSpec!!) }
        if (mode == Workspace.Mode.Windows && !maximised && chrome != null) HeaderButton("minus", 12f, stringResource(R.string.cv_minimise), onClick = chrome.onMinimise)
        HeaderButton(if (maximised) "arrow.down.right.and.arrow.up.left" else "arrow.up.left.and.arrow.down.right", 12f, stringResource(if (maximised) R.string.dk_restore else R.string.dk_maximise)) { ws.update { it.toggleMaximised(block.id) } }
        HeaderButton("xmark", 12f, stringResource(R.string.close)) { ws.remove(block.id) }
    }
}

@Composable
private fun HeaderButton(sf: String, pt: Float, label: String, width: Float = 26f, onClick: () -> Unit) {
    Box(Modifier.size(width = width.dp, height = BlockHeaderHeight).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(sf, pt, Hub.colors.foreground, description = label)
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
    cc.ninevibe.android.look.KeepsLeftToRight { Box(modifier.background(argb(theme.background))) {
        // A new size starts the view again (its emulator and scrollback are the controller's, so nothing is lost).
        androidx.compose.runtime.key(look.fontSize) { Terminal(
            terminalEmulator = ctrl.emulator,
            // The terminal keeps 12 from the sides, 6 from the top and 4 from the bottom, its background filling edge to edge (`TerminalContainerView`).
            modifier = Modifier.fillMaxSize().padding(start = 12.dp, end = 12.dp, top = 6.dp, bottom = 4.dp),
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
            if (ctrl.loadingEarlier) GeometricLoader(14.dp, c.accent) else SfIcon("clock.arrow.circlepath", 11.5f, c.accent)
            Text(stringResource(if (ctrl.loadingEarlier) R.string.cv_loading_earlier else R.string.cv_load_earlier), style = ts(12f, c.accent, FontWeight.SemiBold))
        }
    } }
}

/**
 * The Chat | Terminal switch of a terminal block. In a block's title bar the pill is tighter (padding 1.5, segments 5.5 by 2, 8.5 and
 * 9.5 text) than in the canvas status bar (2, 7.5 by 3, 9.5 and 10.5 text).
 */
@Composable
internal fun ModeToggle(ws: WorkspaceModel, block: Block, inHeader: Boolean = false) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") ws.version
    val mode = ws.displayMode(block.id)
    Row(
        Modifier.clip(CircleShape).background(c.elevated).border(if (inHeader) 0.7.dp else 0.75.dp, c.border, CircleShape).padding(if (inHeader) 1.5.dp else 2.dp),
        horizontalArrangement = Arrangement.spacedBy(if (inHeader) 1.dp else 1.5.dp),
    ) {
        listOf(Triple(TerminalDisplayMode.Gui, R.string.cv_mode_chat, "bubble.left.and.bubble.right"), Triple(TerminalDisplayMode.Cli, R.string.cv_mode_terminal, "terminal")).forEach { (m, label, sf) ->
            val active = mode == m
            val ink = if (active) c.foreground else c.muted
            Row(
                Modifier.clip(CircleShape).background(if (active) c.foreground.copy(alpha = 0.14f) else Color.Transparent)
                    .clickable { ws.setDisplayMode(m, block.id) }.padding(horizontal = if (inHeader) 5.5.dp else 7.5.dp, vertical = if (inHeader) 2.dp else 3.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (inHeader) 2.5.dp else 3.5.dp),
            ) {
                SfIcon(sf, if (inHeader) 8.5f else 9.5f, ink)
                Text(stringResource(label), style = ts(if (inHeader) 9.5f else 10.5f, ink, if (active) FontWeight.SemiBold else FontWeight.Medium), maxLines = 1)
            }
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
                else key(sid) { ConversationScreen(session, sid, onSwitchToCli = { ws.setDisplayMode(TerminalDisplayMode.Cli, block.id) }, compact = mode != Workspace.Mode.Tabs) }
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
        is BlockKind.Note -> NoteBlock(model, ws, block, k, session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) }, compact = mode != Workspace.Mode.Tabs)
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
private fun NoteBlock(model: AppModel, ws: WorkspaceModel, block: Block, note: BlockKind.Note, computerName: String, compact: Boolean) {
    val c = Hub.colors
    var title by remember(block.id) { mutableStateOf(note.title) }
    var body by remember(block.id) { mutableStateOf(note.text) }
    var copied by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    val focus = androidx.compose.ui.platform.LocalFocusManager.current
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
    // `isTight`: a compact mode, or a pane under 220 high or 240 wide.
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val tight = compact || maxHeight < 220.dp || maxWidth < 240.dp
        val showFooter = maxHeight >= 112.dp
        val titleStyle = (if (tight) VibeType.subheadline.with(c.foreground, FontWeight.SemiBold) else VibeType.headline.with(c.foreground))
        val bodyStyle = (if (tight) VibeType.callout else VibeType.body).with(c.foreground)
        Column(Modifier.fillMaxSize()) {
            Row(
                Modifier.fillMaxWidth().background(c.surface).drawBehind { drawRect(c.border, Offset(0f, size.height - 0.5.dp.toPx()), Size(size.width, 0.5.dp.toPx())) }
                    .padding(horizontal = if (tight) 10.dp else 14.dp, vertical = if (tight) 6.dp else 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (tight) 6.dp else 8.dp),
            ) {
                Box(Modifier.weight(1f)) {
                    if (title.isEmpty()) Text(stringResource(R.string.cv_note_title), style = titleStyle.copy(color = c.foreground.copy(alpha = 0.3f)), maxLines = 1)
                    BasicTextField(title, { edited(it, body) }, singleLine = true, textStyle = titleStyle, cursorBrush = SolidColor(c.accent),
                        modifier = Modifier.fillMaxWidth().onFocusChanged { if (it.isFocused) editing = true })
                }
                if (body.isNotEmpty()) {
                    val size = if (tight) 24.dp else 28.dp
                    Box(Modifier.size(size).clickable { clipboard.setText(AnnotatedString(body)); copied = true }, contentAlignment = Alignment.Center) {
                        SfIcon(if (copied) "checkmark" else "doc.on.doc", if (tight) 12f else 13f, if (copied) Color(0xFF34C759) else c.muted, description = stringResource(R.string.cv_copy_note))
                    }
                }
                if (editing) Text(stringResource(R.string.ac_done), style = (if (tight) VibeType.caption else VibeType.subheadline).with(c.accent, FontWeight.SemiBold),
                    modifier = Modifier.clickable { editing = false; focus.clearFocus() })
            }
            // The placeholder sits over the editor, so long copy never changes the editor's height.
            Box(Modifier.weight(1f).fillMaxWidth().background(c.background).clipToBounds()
                .padding(horizontal = if (tight) 8.dp else 14.dp, vertical = if (tight) 4.dp else 10.dp)) {
                BasicTextField(body, { edited(title, it) }, textStyle = bodyStyle, cursorBrush = SolidColor(c.accent),
                    modifier = Modifier.fillMaxSize().onFocusChanged { if (it.isFocused) editing = true })
                if (body.isEmpty()) Text(stringResource(R.string.cv_note_placeholder), style = bodyStyle.copy(color = c.muted.copy(alpha = 0.7f)), maxLines = if (tight) 2 else 4,
                    modifier = Modifier.padding(horizontal = 5.dp, vertical = 8.dp))
            }
            if (showFooter) Row(
                Modifier.fillMaxWidth().background(c.surface).drawBehind { drawRect(c.border, Offset.Zero, Size(size.width, 0.5.dp.toPx())) }
                    .padding(horizontal = if (tight) 10.dp else 14.dp, vertical = if (tight) 4.dp else 6.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(footer, Modifier.weight(1f), style = VibeType.caption2.with(c.muted), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${body.length}", style = VibeType.caption2.with(c.muted).copy(fontFeatureSettings = "tnum"))
            }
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
        MenuItem(comp.id, displayName(comp), icon = sfv("desktopcomputer"), selected = comp.id == current, disabled = blocked) { ws.switchComputer(block.id, comp.id) }
    }
    return MenuSpec(stringResource(R.string.dk_switch_computer), listOf(MenuSection("computers", items)), model.computers.firstOrNull { it.id == current }?.name, sfv("desktopcomputer"))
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
            icon = sfv(if (elsewhere) "rectangle.split.2x1" else "terminal"), selected = t.id == sid) {
            if (elsewhere) ws.openTerminal(t.id, session.computer.id) else ws.update { it.setTerminal(block.id, t.id) }
        }
    }
    val clip = androidx.compose.ui.platform.LocalClipboardManager.current
    val tools = buildList {
        if (sid != null) {
            add(MenuItem("transcript", stringResource(R.string.cv_full_transcript), icon = sfv("doc.text.magnifyingglass")) {
                model.transcriptRequest = AppModel.TranscriptRequest(session.computer.id, sid, HubGrouping.displayTitle(session.summary(sid)?.name, tab))
            })
            add(MenuItem("refit", stringResource(R.string.cv_refit_tui), icon = sfv("arrow.up.left.and.down.right.magnifyingglass")) { session.resumeTUI(sid) })
        }
        add(MenuItem("usage", stringResource(R.string.cv_usage_host), icon = sfv("chart.xyaxis.line")) { model.usageComputerId = session.computer.id })
    }
    val clipboard = buildList {
        add(MenuItem("push-clip", stringResource(R.string.cv_push_clipboard), icon = sfv("arrow.up.doc.on.clipboard")) {
            clip.getText()?.text?.takeIf { it.isNotEmpty() }?.let { runCatching { session.pushClipboardToHost(it) } }
        })
        session.lastRemoteClipboardText?.takeIf { it.isNotEmpty() }?.let { remote ->
            add(MenuItem("pull-clip", stringResource(R.string.cv_copy_remote_clipboard), icon = sfv("doc.on.clipboard")) { clip.setText(AnnotatedString(remote)) })
        }
    }
    val manage = buildList {
        add(MenuItem("new", stringResource(R.string.new_terminal), icon = sfv("plus")) {
            val wsId = if (isPrimary) ws.activeFolderWorkspaceId else null
            model.newTerminalRequest = AppModel.NewTerminalRequest(session.computer, wsId, if (isPrimary) ws.activeFolderName(otherTitle) else null, if (isPrimary) ws.activeFolderPath else null) { id ->
                ws.update { it.setTerminal(block.id, id) }
            }
        })
        if (sid != null) add(MenuItem("close", stringResource(R.string.hub_close_terminal), icon = sfv("xmark"), destructive = true) { session.closeTerminal(sid) })
    }
    return MenuSpec(stringResource(R.string.cv_terminals), listOf(MenuSection("terminals", list, title = stringResource(R.string.cv_terminals)), MenuSection("tools", tools, title = stringResource(R.string.cv_session_tools)), MenuSection("clipboard", clipboard, title = stringResource(R.string.cv_clipboard_sync)), MenuSection("manage", manage)),
        session.computer.name.ifEmpty { null }, sfv("terminal"))
}
