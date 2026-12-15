package cc.ninevibe.android.account

import cc.ninevibe.android.design.TaoMark
import cc.ninevibe.android.design.ContinuousShape
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CloudDownload
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.DesktopMac
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.CircularProgressIndicator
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.auth.AuthLinkedHost
import kotlinx.coroutines.delay

private const val DOWNLOAD_URL = "https://9vibe.cc/download"

/** "Sign in required": what a person who skipped the welcome page sees above computers that cannot be used yet. */
@Composable
fun SignInRequiredBanner(model: AppModel, modifier: Modifier = Modifier) {
    val c = Hub.colors
    Column(modifier.fillMaxWidth().clip(ContinuousShape(22.dp)).background(c.elevated).border(0.6.dp, c.border, ContinuousShape(22.dp)).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.Lock, null, tint = c.accent, modifier = Modifier.size(18.dp))
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(R.string.ac_required_title), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
                Text(stringResource(R.string.ac_required_body), fontSize = 12.sp, color = c.muted)
            }
        }
        CapsuleButton(stringResource(R.string.ac_sign_in_up), Modifier.fillMaxWidth(), height = 44.dp) { model.requireSignIn(null) }
    }
}

/** The hub with no computer: the install guide, or (signed in) the computers the account has linked, and the way into Cloud Sync. */
@Composable
fun EmptyComputersView(model: AppModel) {
    val c = Hub.colors
    val signedIn = model.canUseConnectedFeatures
    val hosts = if (model.isSignedIn) model.cloudConnectableHosts else emptyList()
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 108.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        when {
            model.isAutoConnectingCloudHosts -> AutoConnectingCard()
            hosts.isNotEmpty() -> ConnectableHostsCard(model, hosts)
            model.isAccountPreviouslyPaired -> PreviouslyPairedCard(model)
            else -> {
                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { OnboardingSteps(signedIn, model.computers.isNotEmpty()) }
                InstallGuideCard { model.requestAddComputer() }
            }
        }
        Row(
            Modifier.fillMaxWidth().clip(ContinuousShape(20.dp)).background(c.elevated).border(0.6.dp, c.border, ContinuousShape(20.dp)).clickable { model.openCloudSyncSettings() }.padding(horizontal = 16.dp, vertical = 13.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Default.CloudDownload, null, tint = c.foreground.copy(alpha = 0.76f), modifier = Modifier.size(24.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(if (model.cloud.isEnabled) stringResource(R.string.ac_sync_row_title) else stringResource(R.string.ac_join_row_title), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground)
                Text(stringResource(R.string.ac_join_row_sub), fontSize = 12.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.muted.copy(alpha = 0.5f), modifier = Modifier.size(16.dp))
        }
    }
}

@Composable
private fun CardBox(content: @Composable () -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().clip(ContinuousShape(22.dp)).background(c.elevated).border(0.6.dp, c.border, ContinuousShape(22.dp)).padding(horizontal = 22.dp, vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) { content() }
}

@Composable
private fun AutoConnectingCard() {
    val c = Hub.colors
    CardBox {
        CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.5.dp, color = c.foreground)
        Text(stringResource(R.string.ac_connecting_title), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
        Text(stringResource(R.string.ac_connecting_body), fontSize = 13.sp, color = c.muted, textAlign = TextAlign.Center)
    }
}

@Composable
private fun PreviouslyPairedCard(model: AppModel) {
    val c = Hub.colors
    CardBox {
        Text(stringResource(R.string.ac_waiting_title), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
        Text(stringResource(R.string.ac_waiting_body), fontSize = 13.sp, color = c.muted, textAlign = TextAlign.Center)
        CapsuleButton(stringResource(R.string.ac_check_autoconnect), Modifier.fillMaxWidth(), height = 44.dp, icon = Icons.Default.Refresh) { model.discoverAndAutoConnectCloudHosts() }
        Text(stringResource(R.string.ac_pair_new_qr), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = c.muted, modifier = Modifier.clickable { model.requestAddComputer() }.padding(4.dp))
    }
}

@Composable
private fun ConnectableHostsCard(model: AppModel, hosts: List<AuthLinkedHost>) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().clip(ContinuousShape(22.dp)).background(c.elevated).border(0.6.dp, c.border, ContinuousShape(22.dp)).padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(stringResource(R.string.ac_linked_computers), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
                Text(stringResource(R.string.ac_linked_computers_body), fontSize = 12.sp, color = c.muted)
            }
            Icon(Icons.Default.Refresh, stringResource(R.string.ac_refresh_computers), tint = c.foreground.copy(alpha = 0.75f), modifier = Modifier.size(32.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.06f)).clickable { model.discoverAndAutoConnectCloudHosts() }.padding(8.dp))
        }
        Column {
            hosts.forEachIndexed { i, host ->
                if (i > 0) Box(Modifier.padding(start = 42.dp).fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.65f)))
                val busy = model.connectingCloudHostHead == host.apiKeyHead
                Row(Modifier.fillMaxWidth().padding(vertical = 11.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box {
                        Icon(Icons.Default.DesktopMac, null, tint = c.foreground.copy(alpha = 0.86f), modifier = Modifier.size(30.dp).clip(ContinuousShape(8.dp)).background(c.foreground.copy(alpha = 0.06f)).padding(5.dp))
                        Box(Modifier.align(Alignment.BottomEnd).size(7.dp).clip(CircleShape).background(if (host.isOnline) Color(0xFF34C759) else c.muted.copy(alpha = 0.5f)))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(host.label ?: host.apiKeyHead, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1)
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(stringResource(if (host.isOnline) R.string.ac_online else R.string.ac_offline), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = if (host.isOnline) Color(0xFF34C759) else c.muted)
                            Text("·", fontSize = 11.sp, color = c.muted.copy(alpha = 0.5f))
                            Text(host.apiKeyHead, fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1)
                        }
                    }
                    Box(Modifier.height(30.dp).clip(CircleShape).background(c.foreground).clickable(enabled = !busy) { model.connectCloudHost(host) }.padding(horizontal = 14.dp), contentAlignment = Alignment.Center) {
                        if (busy) CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = c.background)
                        else Text(stringResource(R.string.ac_connect), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.background)
                    }
                }
            }
        }
        model.cloudConnectError?.takeIf { it.isNotEmpty() }?.let { Text(it, fontSize = 12.sp, color = c.muted) }
        Row(
            Modifier.fillMaxWidth().height(38.dp).clip(ContinuousShape(12.dp)).background(c.foreground.copy(alpha = 0.05f)).border(0.6.dp, c.border.copy(alpha = 0.7f), ContinuousShape(12.dp)).clickable { model.requestAddComputer() },
            horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Default.QrCodeScanner, null, tint = c.foreground.copy(alpha = 0.75f), modifier = Modifier.size(15.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.ac_pair_another_qr), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = c.foreground.copy(alpha = 0.75f))
        }
    }
}

/** The two steps of the first run: sign in, then connect a computer. */
@Composable
private fun OnboardingSteps(signedIn: Boolean, hasComputers: Boolean) {
    val c = Hub.colors
    Row(
        Modifier.clip(CircleShape).background(c.elevated.copy(alpha = if (c.isLight) 0.9f else 0.78f)).border(0.6.dp, c.border, CircleShape).padding(horizontal = 14.dp, vertical = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        StepBadge(1, stringResource(R.string.ac_step_sign_in), completed = signedIn, active = !signedIn)
        Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) { repeat(3) { Box(Modifier.size(2.dp).background(if (signedIn) c.foreground.copy(alpha = 0.28f) else c.border)) } }
        StepBadge(2, stringResource(R.string.ac_step_connect), completed = hasComputers, active = signedIn)
    }
}

@Composable
private fun StepBadge(step: Int, title: String, completed: Boolean, active: Boolean) {
    val c = Hub.colors
    val violet = if (c.isLight) Color(139, 70, 246) else Color(161, 95, 252)
    Row(horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(18.dp).clip(ContinuousShape(3.dp)).background(if (completed) violet else Color.Transparent).border(1.dp, if (active || completed) violet else c.border, ContinuousShape(3.dp)), contentAlignment = Alignment.Center) {
            if (completed) Icon(Icons.Default.Check, null, tint = Color.White, modifier = Modifier.size(12.dp)) else Text("$step", fontSize = 10.sp, fontWeight = FontWeight.Bold, color = if (active) c.foreground else c.muted)
        }
        Text(title, fontSize = 12.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium, color = if (active) c.foreground else c.muted, maxLines = 1)
    }
}

/** Install the app on the computer first (a copyable link and three steps), then pair. */
@Composable
fun InstallGuideCard(onReadyToPair: () -> Unit) {
    val c = Hub.colors
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(2000); copied = false } }
    Column(Modifier.fillMaxWidth().clip(ContinuousShape(24.dp)).background(c.elevated).border(0.6.dp, c.border, ContinuousShape(24.dp))) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(15.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(11.dp)) {
                TaoMark(c.isLight, 28.dp)
                Text(stringResource(R.string.ac_install_title), fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
            }
            Text(stringResource(R.string.ac_install_body), fontSize = 13.sp, color = c.muted)
            Row(
                Modifier.fillMaxWidth().height(46.dp).clip(ContinuousShape(14.dp)).background(c.background).border(0.8.dp, c.border, ContinuousShape(14.dp)).padding(start = 14.dp, end = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(DOWNLOAD_URL, Modifier.weight(1f), fontSize = 14.sp, fontWeight = FontWeight.Medium, fontFamily = FontFamily.Monospace, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(Modifier.clickable { (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, DOWNLOAD_URL)); copied = true }.padding(horizontal = 6.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Icon(if (copied) Icons.Default.Check else Icons.Default.ContentCopy, stringResource(R.string.ac_copy_link), tint = if (copied) Color(0xFF34C759) else c.muted, modifier = Modifier.size(16.dp))
                    if (copied) Text(stringResource(R.string.ac_copied), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFF34C759))
                }
            }
            Column(Modifier.padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                listOf(R.string.ac_install_step1, R.string.ac_install_step2, R.string.ac_install_step3).forEachIndexed { i, s ->
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                        Text("${i + 1}", Modifier.size(20.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).padding(top = 2.dp), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = c.foreground, textAlign = TextAlign.Center)
                        Text(stringResource(s), fontSize = 13.sp, color = c.foreground.copy(alpha = 0.88f))
                    }
                }
            }
            Text(stringResource(R.string.ac_install_perm), fontSize = 12.sp, color = c.muted)
        }
        Box(Modifier.fillMaxWidth().height(0.6.dp).background(c.border.copy(alpha = 0.5f)))
        Box(Modifier.padding(16.dp)) {
            CapsuleButton(stringResource(R.string.ac_install_ready), Modifier.fillMaxWidth(), height = 48.dp, icon = Icons.Default.QrCodeScanner, onClick = onReadyToPair)
        }
    }
}
