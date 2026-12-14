package cc.ninevibe.android.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.PrimaryScrollableTabRow
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.desktop.DesktopScreen
import androidx.compose.runtime.saveable.rememberSaveable
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Failure
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.term.TerminalController
import cc.ninevibe.transport.RejectReason
import org.connectbot.terminal.Terminal
import org.connectbot.terminal.VTermKey

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ComputerScreen(model: AppModel, session: ComputerSession, onBack: () -> Unit, onPairAgain: () -> Unit) {
    val stored = model.computers.firstOrNull { it.id == session.computer.id } ?: session.computer
    var menu by remember { mutableStateOf(false) }
    var desktop by rememberSaveable { mutableStateOf(false) }
    var confirmClose by remember { mutableStateOf<TerminalController?>(null) }
    val snackbar = remember { SnackbarHostState() }
    val noticeText = session.notice?.let { noticeString(it) }
    LaunchedEffect(session.notice) {
        if (noticeText != null) { snackbar.showSnackbar(noticeText); session.notice = null }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(displayName(stored), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) } },
                actions = {
                    if (session.phase == Phase.Connected) {
                        IconButton(onClick = { session.newTerminal() }, enabled = !session.busy) { Icon(Icons.Default.Add, stringResource(R.string.new_terminal)) }
                        Box {
                            IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert, stringResource(R.string.more)) }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.close_terminal)) },
                                    enabled = session.selected != null && !session.busy,
                                    onClick = { menu = false; confirmClose = session.selected },
                                )
                            }
                        }
                    }
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { inner ->
        // The bar's insets are already in `inner`: consumed, so the keyboard's padding does not add them twice.
        Column(Modifier.fillMaxSize().padding(inner).consumeWindowInsets(inner).imePadding()) {
            val phase = session.phase
            // The desktop stays up while the relay comes back if a direct connection carries it or a picture is on the screen (as on iOS).
            val keepDesktop = desktop && phase != Phase.Connected &&
                (session.directLive || session.desktop.hasCachedFrame) &&
                (phase == Phase.Connecting || (phase is Phase.Failed && session.reconnecting))
            when {
                phase == Phase.Connected || keepDesktop -> {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(selected = !desktop, onClick = { desktop = false }, label = { Text(stringResource(R.string.tab_terminal)) })
                        FilterChip(selected = desktop, onClick = { desktop = true }, label = { Text(stringResource(R.string.tab_desktop)) })
                    }
                    if (desktop) DesktopScreen(session.desktop, connected = session.hasDesktopConnection, computerKey = session.computer.id) else Terminals(session)
                }
                phase == Phase.Idle || phase == Phase.Connecting -> Status(progress = true, title = stringResource(R.string.phase_connecting))
                phase == Phase.AwaitingApproval -> Status(progress = true, title = stringResource(R.string.phase_awaiting), body = stringResource(R.string.phase_awaiting_body))
                phase is Phase.Failed -> Status(
                    progress = session.reconnecting,
                    title = failureText(phase.failure),
                    body = if (session.reconnecting) stringResource(R.string.reconnecting) else null,
                    action = if (session.reconnecting) null else ({ session.connect() }),
                    pairAgain = if (phase.failure.needsPairing) onPairAgain else null,
                )
            }
        }
    }

    confirmClose?.let { t ->
        AlertDialog(
            onDismissRequest = { confirmClose = null },
            text = { Text(stringResource(R.string.close_terminal_confirm, t.name)) },
            confirmButton = { TextButton(onClick = { session.closeTerminal(t.terminalId); confirmClose = null }) { Text(stringResource(R.string.close)) } },
            dismissButton = { TextButton(onClick = { confirmClose = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

@Composable
private fun Status(progress: Boolean, title: String, body: String? = null, action: (() -> Unit)? = null, pairAgain: (() -> Unit)? = null) {
    Column(
        Modifier.fillMaxSize().padding(32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (progress) { CircularProgressIndicator(); Spacer(Modifier.height(20.dp)) }
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        body?.let { Spacer(Modifier.height(8.dp)); Text(it, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Spacer(Modifier.height(20.dp))
        if (pairAgain != null) {
            Button(onClick = pairAgain) { Text(stringResource(R.string.pair_again)) }
            action?.let { TextButton(onClick = it) { Text(stringResource(R.string.retry)) } }
        } else {
            action?.let { Button(onClick = it) { Text(stringResource(R.string.retry)) } }
        }
    }
}

@Composable
private fun Terminals(session: ComputerSession) {
    val list = session.terminals
    val selected = session.selected
    if (list.size > 1) {
        val index = list.indexOfFirst { it.terminalId == session.selectedId }.coerceAtLeast(0)
        PrimaryScrollableTabRow(selectedTabIndex = index, edgePadding = 8.dp) {
            list.forEach { t ->
                Tab(
                    selected = t.terminalId == session.selectedId,
                    onClick = { session.select(t.terminalId) },
                    text = { Text(t.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                )
            }
        }
    }
    if (selected == null) {
        Status(progress = false, title = stringResource(R.string.no_terminals))
        return
    }
    Column(Modifier.fillMaxSize()) {
        key(selected.terminalId) {
            Terminal(
                terminalEmulator = selected.emulator,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                backgroundColor = TerminalController.BACKGROUND,
                foregroundColor = TerminalController.FOREGROUND,
                keyboardEnabled = true,
                modifierManager = selected.modifiers,
            )
        }
        ExtraKeys(selected)
    }
}

/** What a phone keyboard lacks. Ctrl applies to the next key, from this row or the keyboard. */
@Composable
private fun ExtraKeys(t: TerminalController) {
    val context = LocalContext.current
    Row(
        Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer)
            .horizontalScroll(rememberScrollState()).padding(horizontal = 6.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        KeyButton("Esc") { t.key(VTermKey.ESCAPE) }
        FilterChip(selected = t.ctrlArmed, onClick = { t.ctrlArmed = !t.ctrlArmed }, label = { Text("Ctrl", fontFamily = FontFamily.Monospace) })
        KeyButton("Tab") { t.key(VTermKey.TAB) }
        KeyButton("←") { t.key(VTermKey.LEFT) }
        KeyButton("↑") { t.key(VTermKey.UP) }
        KeyButton("↓") { t.key(VTermKey.DOWN) }
        KeyButton("→") { t.key(VTermKey.RIGHT) }
        KeyButton(stringResource(R.string.paste)) {
            val clip = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clip.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.takeIf { it.isNotEmpty() }?.let(t::paste)
        }
    }
}

@Composable
private fun KeyButton(label: String, onClick: () -> Unit) {
    TextButton(onClick = onClick, modifier = Modifier.height(40.dp)) { Text(label, fontFamily = FontFamily.Monospace, fontSize = 15.sp) }
}

@Composable
private fun noticeString(code: String): String = when (code) {
    ComputerSession.JOIN_FAILED -> stringResource(R.string.notice_join)
    ComputerSession.CREATE_FAILED -> stringResource(R.string.notice_create)
    else -> stringResource(R.string.notice_close)
}

@Composable
fun failureText(f: Failure): String = when (f) {
    Failure.Unreachable -> stringResource(R.string.fail_unreachable)
    Failure.HostOffline -> stringResource(R.string.err_offline)
    Failure.ComputerGone -> stringResource(R.string.fail_gone)
    Failure.HostKeyChanged -> stringResource(R.string.fail_key_changed)
    Failure.CodeRefused -> stringResource(R.string.fail_code_refused)
    Failure.TimedOut -> stringResource(R.string.fail_timed_out)
    Failure.Lost -> stringResource(R.string.fail_lost)
    Failure.NoKey -> stringResource(R.string.fail_no_key)
    is Failure.Other -> stringResource(R.string.fail_other, f.text)
    is Failure.Rejected -> when (f.reason) {
        RejectReason.Mismatch -> stringResource(R.string.fail_key_refused)
        RejectReason.DeviceRejected -> stringResource(R.string.fail_device_rejected)
        else -> stringResource(R.string.fail_rejected_other, f.reason.toString())
    }
}
