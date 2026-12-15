package cc.ninevibe.android.settings

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChatBubbleOutline
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.NotificationsOff
import androidx.compose.material.icons.filled.Send
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.AgentIcon
import cc.ninevibe.android.conversation.AgentStatusBadge
import cc.ninevibe.android.look.AgentAlertFeed
import cc.ninevibe.android.look.AgentNotifier
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.conversation.AgentBrand
import kotlinx.coroutines.delay

/** Settings, Notifications (the iPhone's `AlertsSettingsPane`): the permission, the switches, and the recent alerts. */
@Composable
internal fun AlertsPane(model: AppModel) {
    val c = Hub.colors
    val alerts = model.alerts
    val look = model.look
    var feedback by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { alerts.refreshAuthorization() }
    LaunchedEffect(feedback) { if (feedback != null) { delay(2600); feedback = null } }
    val toastEnabled = stringResource(R.string.al_enabled_toast)
    val toastNot = stringResource(R.string.al_not_granted)
    val toastSent = stringResource(R.string.al_test_sent)
    val toastFirst = stringResource(R.string.al_enable_first)

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 56.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        val status = alerts.authorization
        val authorized = alerts.isAuthorized
        val denied = status == AgentNotifier.Authorization.Denied
        val tint = if (authorized) VibeSystemColors.green.of(c.isLight) else if (denied) VibeSystemColors.orange.of(c.isLight) else c.accent
        Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.group)).background(groupedCardColor()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Box(Modifier.size(44.dp).clip(ContinuousShape(VibeRadius.row)).background(tint.copy(alpha = 0.15f)), contentAlignment = Alignment.Center) {
                    Icon(sfIcon(if (authorized) "bell.badge.fill" else if (denied) "bell.slash.fill" else "bell.badge"), null, tint = tint, modifier = Modifier.size(22.dp))
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(stringResource(R.string.al_local_alerts), style = VibeType.headline, color = c.foreground)
                    Text(stringResource(when (status) {
                        AgentNotifier.Authorization.Authorized -> R.string.al_status_active
                        AgentNotifier.Authorization.Denied -> R.string.al_status_denied
                        AgentNotifier.Authorization.NotDetermined -> R.string.al_status_undetermined
                    }), style = VibeType.caption, color = c.muted)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (!authorized) ActionButton(
                    sfIcon(if (denied) "gearshape" else "bell.badge"), stringResource(if (denied) R.string.al_open_settings else R.string.al_enable),
                    Modifier.weight(1f), fill = tint, foreground = Color.White, semibold = true,
                ) {
                    if (denied) alerts.openSystemSettings() else alerts.requestAuthorization { feedback = if (it) toastEnabled else toastNot }
                }
                ActionButton(
                    sfIcon("paperplane"), stringResource(R.string.al_send_test), Modifier.weight(1f),
                    fill = if (authorized) c.accent.copy(alpha = 0.14f) else c.background, foreground = if (authorized) c.accent else c.foreground,
                ) { alerts.sendTest { sent -> feedback = if (sent) toastSent else toastFirst } }
            }
            feedback?.let { Text(it, style = VibeType.caption, color = c.accent) }
        }

        SettingsSection(title = stringResource(R.string.al_agent_activity), footer = stringResource(R.string.al_pause_footer)) {
            SettingsSwitchRow(sfIcon("checkmark.circle"), stringResource(R.string.al_done_title), stringResource(R.string.al_done_sub), look.notifyOnAgentDone, look::chooseNotifyOnAgentDone)
            SettingsDivider()
            SettingsSwitchRow(sfIcon("exclamationmark.bubble"), stringResource(R.string.al_blocked_title), stringResource(R.string.al_blocked_sub), look.notifyOnAgentBlocked, look::chooseNotifyOnAgentBlocked)
            SettingsDivider()
            SettingsSwitchRow(sfIcon("speaker.wave.2"), stringResource(R.string.al_sound_title), stringResource(R.string.al_sound_sub), look.notifySoundEnabled, look::chooseNotifySoundEnabled)
        }
        RecentAlerts(model)
    }
}

@Composable
private fun ActionButton(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String, modifier: Modifier, fill: Color, foreground: Color, semibold: Boolean = false, onClick: () -> Unit) {
    Row(
        modifier.height(40.dp).clip(ContinuousShape(VibeRadius.row)).background(fill).clickable(onClick = onClick).padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
    ) {
        Icon(icon, null, tint = foreground, modifier = Modifier.size(14.dp))
        Text(text, style = VibeType.footnote.copy(fontWeight = if (semibold) FontWeight.SemiBold else FontWeight.Medium), color = foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun RecentAlerts(model: AppModel) {
    val c = Hub.colors
    val feed = model.alerts.feed
    val justNow = stringResource(R.string.al_just_now)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.al_recent), Modifier.weight(1f), style = FootnoteMedium, color = c.muted)
            if (feed.recent.isNotEmpty()) Text(stringResource(R.string.al_clear), Modifier.clickable { feed.clear() }, style = VibeType.footnote.copy(fontWeight = FontWeight.SemiBold), color = c.accent)
        }
        if (feed.recent.isEmpty()) {
            Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.group)).background(groupedCardColor()).padding(vertical = 20.dp, horizontal = 14.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(sfIcon("bell"), null, tint = c.muted.copy(alpha = 0.7f), modifier = Modifier.size(21.dp))
                Text(stringResource(R.string.al_none), style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.muted)
                Text(stringResource(R.string.al_none_sub), style = VibeType.caption, color = c.muted.copy(alpha = 0.8f), textAlign = TextAlign.Center)
            }
        } else {
            val now = System.currentTimeMillis()
            Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.group)).background(groupedCardColor())) {
                feed.recent.forEachIndexed { i, item ->
                    if (i > 0) SettingsDivider(44.dp)
                    Row(
                        Modifier.fillMaxWidth().clickable { model.openFromAlert(item.computerId, item.terminalId) }.padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        AgentIcon(AgentBrand.from(item.agent, item.terminalTitle), 18.dp)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(item.terminalTitle, style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                AgentStatusBadge(item.state, compact = true)
                            }
                            Text("${item.computerName} · ${AgentAlertFeed.relativeTime(item.timestampMs, now, justNow)}", style = VibeType.caption2, color = c.muted)
                        }
                        Icon(sfIcon("chevron.right"), null, tint = c.muted.copy(alpha = 0.45f), modifier = Modifier.size(12.dp))
                    }
                }
            }
        }
        Spacer(Modifier.height(0.dp))
    }
}
