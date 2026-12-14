package cc.ninevibe.android.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Failure
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.term.TerminalController
import cc.ninevibe.transport.RejectReason
import org.connectbot.terminal.VTermKey

@Composable
fun displayName(c: Computer): String = c.name.ifEmpty { stringResource(R.string.default_computer_name) }

/** What a phone keyboard lacks. Ctrl applies to the next key, from this row or the keyboard. */
@Composable
fun ExtraKeys(t: TerminalController, onCopied: (String) -> Unit = {}) {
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
        KeyButton(stringResource(R.string.cv_copy)) {
            val text = t.selection?.copySelection()?.takeIf { it.isNotEmpty() } ?: return@KeyButton
            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(android.content.ClipData.newPlainText(null, text))
            onCopied(text)
        }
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
