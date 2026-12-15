package cc.ninevibe.android.ui

import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Switch
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.R
import cc.ninevibe.android.desktop.DesktopScreen
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.CanvasRules
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.store.Computer

/** Why a computer is not usable yet, in the place its content would be: the loader, the approval card, the failure with its way out. */
@Composable
internal fun ComputerStateView(model: AppModel, computer: Computer, session: ComputerSession?, onPairAgain: (Computer) -> Unit, loading: LoadingKind = LoadingKind.Computer(displayName(computer))) {
    val c = Hub.colors
    val phase = session?.phase ?: Phase.Idle
    Column(Modifier.fillMaxSize().padding(28.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        when (phase) {
            Phase.Idle -> Pill(stringResource(R.string.hub_connect), active = true, fontSize = 14f) { model.connect(computer) }
            Phase.Connecting -> PatientLoading(loading)
            Phase.AwaitingApproval -> {
                Text(stringResource(R.string.hub_awaiting_title), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
                Spacer(Modifier.height(6.dp))
                Text(stringResource(R.string.hub_awaiting_body), fontSize = 13.sp, color = c.muted, textAlign = TextAlign.Center)
                session?.let {
                    Spacer(Modifier.height(10.dp))
                    Text(stringResource(R.string.hub_device_code_label), fontSize = 11.sp, color = c.muted)
                    Text(CalmStatus.deviceCode(it.deviceId), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace, color = c.foreground)
                }
            }
            is Phase.Failed -> {
                Text(failureText(phase.failure), fontSize = 14.sp, color = c.foreground, textAlign = TextAlign.Center)
                Spacer(Modifier.height(14.dp))
                if (session?.reconnecting == true) {
                    PatientLoading(LoadingKind.Reconnecting)
                    Spacer(Modifier.height(10.dp))
                    Pill(stringResource(R.string.hub_reconnect_now), icon = Icons.Default.Refresh) { session.connect() }
                } else if (phase.failure.needsPairing) {
                    Pill(stringResource(R.string.pair_again), icon = Icons.Default.Add, active = true, fontSize = 14f) { onPairAgain(computer) }
                } else {
                    Pill(stringResource(R.string.hub_reconnect), icon = Icons.Default.Refresh, active = true, fontSize = 14f) { model.connect(computer) }
                }
            }
            Phase.Connected -> {}
        }
    }
}

/** The remote desktop of the primary computer, with the strip that switches computers (the iPhone's `desktopTab`). */
@Composable
internal fun DesktopTab(model: AppModel, onAdd: () -> Unit, onPairAgain: (Computer) -> Unit) {
    val c = Hub.colors
    val computer = model.active ?: model.computers.firstOrNull()
    if (computer == null) {
        Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Text(stringResource(R.string.hub_remote_desktop), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
            Spacer(Modifier.height(10.dp))
            Text(stringResource(R.string.hub_desktop_empty), textAlign = TextAlign.Center, color = c.muted)
            Spacer(Modifier.height(18.dp))
            Pill(stringResource(R.string.add_computer), icon = Icons.Default.Add, active = true, fontSize = 14f, onClick = onAdd)
        }
        return
    }
    val session = model.session(computer.id)
    LaunchedEffect(computer.id, session == null) { if (session == null) model.activate(computer) }
    Column(Modifier.fillMaxSize()) {
        if (model.computers.size > 1) ComputerSwitchStrip(model)
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (session != null) {
                val phase = session.phase
                // The desktop stays up while the relay comes back if a direct connection carries it or a picture is on the screen (as on iOS).
                val keep = CanvasRules.desktopStaysUp(phase, session.reconnecting, session.directLive, session.desktop.hasCachedFrame)
                if (phase == Phase.Connected || keep) {
                    DesktopScreen(session.desktop, connected = session.hasDesktopConnection, computerKey = computer.id)
                } else {
                    ComputerStateView(model, computer, session, onPairAgain)
                }
            } else {
                ComputerStateView(model, computer, null, onPairAgain)
            }
        }
        Spacer(Modifier.height(64.dp))
    }
}

/** One capsule per computer, the active one in the accent colour. */
@Composable
private fun ComputerSwitchStrip(model: AppModel) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        model.computers.forEach { comp ->
            val active = comp.id == (model.active ?: model.computers.first()).id
            Pill(displayName(comp), active = active, fontSize = 12f, dot = CalmStatus.tone(model.session(comp.id))) { model.activate(comp) }
        }
    }
}

/** The settings that exist so far: the computers, and what this app is. */
@Composable
internal fun SettingsTab(model: AppModel, onAdd: () -> Unit, rename: (Computer) -> Unit, delete: (Computer) -> Unit) {
    val c = Hub.colors
    val pane = model.settingsPane
    if (pane != null) {
        androidx.activity.compose.BackHandler { model.settingsPane = null }
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                BarButton(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.ac_back)) { model.settingsPane = null }
                Text(stringResource(if (pane == AppModel.SettingsPane.Account) R.string.ac_account else R.string.ac_sync_title), fontSize = 20.sp, fontWeight = FontWeight.Bold, color = c.foreground)
            }
            Box(Modifier.weight(1f)) {
                if (pane == AppModel.SettingsPane.Account) cc.ninevibe.android.account.AccountSettingsPane(model) else cc.ninevibe.android.account.CloudSyncSettingsPane(model)
            }
        }
        return
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 96.dp)) {
        Text(stringResource(R.string.hub_tab_settings), fontSize = 28.sp, fontWeight = FontWeight.Bold, color = c.foreground)
        Spacer(Modifier.height(16.dp))
        Column(Modifier.fillMaxWidth().hubCard(c, 12.dp)) {
            SettingsRow(Icons.Default.AccountCircle, stringResource(R.string.ac_account), model.authState.user?.let { it.email ?: it.primaryLabel } ?: stringResource(R.string.ac_step_sign_in)) { model.settingsPane = AppModel.SettingsPane.Account }
            HorizontalDivider(color = c.border, thickness = 0.5.dp)
            SettingsRow(Icons.Default.Cloud, stringResource(R.string.ac_sync_title), stringResource(if (model.cloud.isEnabled) R.string.ac_sync_on else R.string.ac_sync_off)) { model.settingsPane = AppModel.SettingsPane.CloudSync }
        }
        Spacer(Modifier.height(20.dp))
        Text(stringResource(R.string.computers_title).uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.padding(start = 4.dp, bottom = 6.dp))
        Column(Modifier.fillMaxWidth().hubCard(c, 12.dp)) {
            model.computers.forEach { comp ->
                Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    StatusDot(CalmStatus.tone(model.session(comp.id)))
                    Spacer(Modifier.width(10.dp))
                    Text(displayName(comp), Modifier.weight(1f), fontSize = 15.sp, color = c.foreground, maxLines = 1)
                    BarButton(Icons.Default.Edit, stringResource(R.string.hub_rename_computer)) { rename(comp) }
                    BarButton(Icons.Default.Delete, stringResource(R.string.hub_delete)) { delete(comp) }
                }
                HorizontalDivider(color = c.border, thickness = 0.5.dp)
            }
            Row(Modifier.fillMaxWidth().clickable(onClick = onAdd).padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Add, null, tint = c.accent, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(10.dp))
                Text(stringResource(R.string.add_computer), fontSize = 15.sp, color = c.accent)
            }
        }
        Spacer(Modifier.height(20.dp))
        Text(stringResource(R.string.cv_clipboard_section).uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.padding(start = 4.dp, bottom = 6.dp))
        Column(Modifier.fillMaxWidth().hubCard(c, 12.dp)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.ContentPaste, null, tint = c.accent, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(10.dp))
                Text(stringResource(R.string.cv_clipboard_sync), Modifier.weight(1f), fontSize = 15.sp, color = c.foreground)
                Switch(model.clipboardSyncEnabled, model::chooseClipboardSync, colors = SwitchDefaults.colors(checkedTrackColor = c.accent, checkedThumbColor = Color.White))
            }
        }
        Text(stringResource(R.string.cv_clipboard_footer), fontSize = 12.sp, color = c.muted, modifier = Modifier.padding(start = 4.dp, top = 6.dp, end = 4.dp))
        Spacer(Modifier.height(20.dp))
        Text(stringResource(R.string.hub_about).uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.padding(start = 4.dp, bottom = 6.dp))
        Column(Modifier.fillMaxWidth().hubCard(c, 12.dp).padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("${stringResource(R.string.app_name)} ${BuildConfig.VERSION_NAME}", fontSize = 15.sp, color = c.foreground)
            Text(stringResource(R.string.hub_settings_more), fontSize = 12.sp, color = c.muted)
        }
    }
}

@Composable
private fun SettingsRow(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, detail: String, onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = c.accent, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(10.dp))
        Text(title, Modifier.weight(1f), fontSize = 15.sp, color = c.foreground)
        Text(detail, fontSize = 13.sp, color = c.muted, maxLines = 1, modifier = Modifier.padding(start = 8.dp))
        Icon(Icons.Default.ChevronRight, null, tint = c.muted.copy(alpha = 0.5f), modifier = Modifier.size(18.dp))
    }
}
