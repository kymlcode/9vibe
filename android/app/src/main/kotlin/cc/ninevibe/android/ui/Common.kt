package cc.ninevibe.android.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.R
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Failure
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.term.TerminalController
import cc.ninevibe.transport.RejectReason
import org.connectbot.terminal.VTermKey

@Composable
fun displayName(c: Computer): String = c.name.ifEmpty { stringResource(R.string.default_computer_name) }

/**
 * What a phone keyboard lacks: the key strip of the iPhone's command bar. A surface bar with a hairline on top, 4 between the keys,
 * each key a 12 medium label on an elevated, 7 rounded tile at least 28 by 30. Ctrl applies to the next key, from this row or the keyboard.
 * The iPhone's text composer, attachments and history above the strip are not here (the terminal takes the keyboard's own input).
 */
@Composable
fun ExtraKeys(t: TerminalController, onCopied: (String) -> Unit = {}) {
    val context = LocalContext.current
    val c = Hub.colors
    Row(
        Modifier.fillMaxWidth().background(c.surface).drawBehind { drawRect(c.border, Offset.Zero, Size(size.width, 0.5.dp.toPx())) }
            .horizontalScroll(rememberScrollState()).padding(start = 8.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        KeyButton("Esc") { t.key(VTermKey.ESCAPE) }
        SymbolKey("arrow.up", "Up") { t.key(VTermKey.UP) }
        SymbolKey("arrow.down", "Down") { t.key(VTermKey.DOWN) }
        SymbolKey("arrow.left", "Left") { t.key(VTermKey.LEFT) }
        SymbolKey("arrow.right", "Right") { t.key(VTermKey.RIGHT) }
        KeyButton(stringResource(R.string.cv_copy), minWidth = 34.dp, padH = 8.dp) {
            val text = t.selection?.copySelection()?.takeIf { it.isNotEmpty() } ?: return@KeyButton
            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(android.content.ClipData.newPlainText(null, text))
            onCopied(text)
        }
        KeyButton(stringResource(R.string.paste), minWidth = 34.dp, padH = 8.dp) {
            val clip = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clip.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.takeIf { it.isNotEmpty() }?.let(t::paste)
        }
        KeyButton("Ctrl", active = t.ctrlArmed, minWidth = 30.dp) { t.ctrlArmed = !t.ctrlArmed }
        KeyButton("Tab") { t.key(VTermKey.TAB) }
    }
}

@Composable
private fun KeyButton(label: String, active: Boolean = false, minWidth: Dp = 28.dp, padH: Dp = 7.dp, onClick: () -> Unit) {
    val c = Hub.colors
    Box(
        Modifier.defaultMinSize(minWidth = minWidth, minHeight = 30.dp).clip(ContinuousShape(7.dp)).background(if (active) c.accent else c.elevated).clickable(onClick = onClick).padding(horizontal = padH),
        contentAlignment = Alignment.Center,
    ) { Text(label, style = ts(12f, if (active) Color.White else c.foreground, FontWeight.Medium), maxLines = 1) }
}

@Composable
private fun SymbolKey(symbol: String, label: String, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.defaultMinSize(minWidth = 28.dp, minHeight = 30.dp).clip(ContinuousShape(7.dp)).background(c.elevated).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(symbol, 12f, c.foreground, description = label)
    }
}

@Composable
fun noticeString(code: String): String = when (code) {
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
