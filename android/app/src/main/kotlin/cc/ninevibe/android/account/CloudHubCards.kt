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
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.OnboardingProgressStrip
import cc.ninevibe.android.ui.SfIcon
import cc.ninevibe.android.ui.with
import cc.ninevibe.android.design.VibeShadowSpec
import androidx.compose.foundation.layout.offset
import androidx.compose.ui.unit.Dp
import android.content.Intent
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeShadows
import cc.ninevibe.android.design.VibeStroke
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.transport.auth.AuthLinkedHost
import kotlinx.coroutines.delay

private const val DOWNLOAD_URL = "https://9vibe.cc/download"

// The cards of the empty hub, from `HomeHubView.swift` (`signInRequiredListBanner`, `emptyComputersView`, `cloudAutoConnectingCard`,
// `cloudPreviouslyPairedWaitingCard`, `cloudConnectableHostsCard`, `onboardingProgressStrip`): a 22 radius elevated card with the
// 0.6 border at 0.55 / 0.72 and the day-only shadow (12, y 3).

/** The card fill, border and shadow of the hub's status cards (`cardFill`, `borderColor`, `.shadow(radius: 12, y: 3)`). */
@Composable
private fun Modifier.hubStatusCard(radius: Dp = 22.dp, shadow: VibeShadowSpec = VibeShadows.cardSoft): Modifier {
    val c = Hub.colors
    val shape = ContinuousShape(radius)
    return this.vibeShadow(shadow, c.isLight, shape).clip(shape).background(c.elevated).border(0.6.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), shape)
}

/** The black (day) or white (night) button of the cards, and the text on it (`primaryBg`, `primaryFg`). */
private val primaryBg: Color @Composable get() = if (Hub.colors.isLight) Color(0.08f, 0.08f, 0.09f) else Color.White
private val primaryFg: Color @Composable get() = if (Hub.colors.isLight) Color.White else Color(0.07f, 0.07f, 0.08f)

/** "Sign in required": what a person who skipped the welcome page sees above computers that cannot be used yet. */
@Composable
fun SignInRequiredBanner(model: AppModel, modifier: Modifier = Modifier) {
    val c = Hub.colors
    Column(modifier.fillMaxWidth().hubStatusCard().padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            SfIcon("lock.shield", 16f, c.accent)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(R.string.ac_required_title), style = VibeType.subheadline.with(c.foreground, FontWeight.SemiBold))
                Text(stringResource(R.string.ac_required_body), style = VibeType.caption.with(c.muted))
            }
        }
        Box(Modifier.fillMaxWidth().height(44.dp).clip(CircleShape).background(c.foreground).clickable { model.requireSignIn(null) }, contentAlignment = Alignment.Center) {
            Text(stringResource(R.string.ac_sign_in_up), style = VibeType.subheadline.with(c.background, FontWeight.SemiBold), maxLines = 1)
        }
    }
}

/** The hub with no computer: the install guide, or (signed in) the computers the account has linked, and the way into Cloud Sync. */
@Composable
fun EmptyComputersView(model: AppModel) {
    val c = Hub.colors
    val signedIn = model.canUseConnectedFeatures
    val hosts = if (model.isSignedIn) model.cloudConnectableHosts else emptyList()
    Box(Modifier.fillMaxSize()) {
        OnboardingDotMatrixBackdrop(c.isLight, Modifier.fillMaxSize())
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 108.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            when {
                model.isAutoConnectingCloudHosts -> Box(Modifier.padding(top = 12.dp)) { AutoConnectingCard() }
                hosts.isNotEmpty() -> Box(Modifier.padding(top = 8.dp)) { ConnectableHostsCard(model, hosts) }
                model.isAccountPreviouslyPaired -> Box(Modifier.padding(top = 12.dp)) { PreviouslyPairedCard(model) }
                else -> {
                    // The two-step strip floats above the install card.
                    Box(Modifier.fillMaxWidth().padding(top = 4.dp), contentAlignment = Alignment.Center) {
                        OnboardingProgressStrip(signedIn, model.computers.isNotEmpty(), stringResource(R.string.hubp_step_signin), stringResource(R.string.hubp_step_connect))
                    }
                    InstallGuideCard { model.requestAddComputer() }
                }
            }
            // The quiet single row for importing from another device with Cloud Sync.
            Row(
                Modifier.fillMaxWidth().hubStatusCard(20.dp, VibeShadowSpec(Color.Black.copy(alpha = 0.03f), Color.Transparent, 10.dp, y = 3.dp)).clickable { model.openCloudSyncSettings() }.padding(horizontal = 16.dp, vertical = 13.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) { SfIcon("icloud.and.arrow.down", 16.5f, c.foreground.copy(alpha = 0.76f)) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(if (model.cloud.isEnabled) stringResource(R.string.ac_sync_row_title) else stringResource(R.string.ac_join_row_title), style = VibeType.subheadline.with(c.foreground, FontWeight.Medium))
                    Text(stringResource(R.string.ac_join_row_sub), style = VibeType.caption.with(c.muted), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                SfIcon("chevron.right", 12f, c.muted.copy(alpha = 0.5f))
            }
        }
    }
}

@Composable
private fun AutoConnectingCard() {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().hubStatusCard().padding(horizontal = 22.dp, vertical = 28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
        GeometricLoader(17.dp, c.foreground)
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(stringResource(R.string.ac_connecting_title), style = VibeType.headline.with(c.foreground, FontWeight.SemiBold), textAlign = TextAlign.Center)
            Text(stringResource(R.string.ac_connecting_body), style = VibeType.footnote.with(c.muted), textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun PreviouslyPairedCard(model: AppModel) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().hubStatusCard().padding(horizontal = 22.dp, vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(stringResource(R.string.ac_waiting_title), style = VibeType.headline.with(c.foreground, FontWeight.SemiBold), textAlign = TextAlign.Center)
            Text(stringResource(R.string.ac_waiting_body), style = VibeType.footnote.with(c.muted), textAlign = TextAlign.Center)
        }
        Row(
            Modifier.fillMaxWidth().height(44.dp).clip(CircleShape).background(primaryBg).clickable { model.discoverAndAutoConnectCloudHosts() },
            horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
        ) {
            SfIcon("arrow.clockwise", 13f, primaryFg)
            Text(stringResource(R.string.ac_check_autoconnect), style = VibeType.subheadline.with(primaryFg, FontWeight.SemiBold), maxLines = 1)
        }
        Text(stringResource(R.string.ac_pair_new_qr), style = VibeType.footnote.with(c.muted, FontWeight.Medium), modifier = Modifier.clickable { model.requestAddComputer() })
    }
}

@Composable
private fun ConnectableHostsCard(model: AppModel, hosts: List<AuthLinkedHost>) {
    val c = Hub.colors
    val border = c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight))
    val green = VibeSystemColors.green.of(c.isLight)
    Column(Modifier.fillMaxWidth().hubStatusCard().padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(stringResource(R.string.ac_linked_computers), style = VibeType.headline.with(c.foreground, FontWeight.SemiBold))
                Text(stringResource(R.string.ac_linked_computers_body), style = VibeType.caption.with(c.muted))
            }
            Box(Modifier.size(32.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.06f)).clickable { model.discoverAndAutoConnectCloudHosts() }, contentAlignment = Alignment.Center) {
                SfIcon("arrow.clockwise", 13.5f, c.foreground.copy(alpha = 0.75f), description = stringResource(R.string.ac_refresh_computers))
            }
        }
        Column {
            hosts.forEachIndexed { i, host ->
                if (i > 0) Box(Modifier.padding(start = 42.dp).fillMaxWidth().height(0.5.dp).background(border.copy(alpha = border.alpha * 0.65f)))
                val busy = model.connectingCloudHostHead == host.apiKeyHead
                Row(Modifier.fillMaxWidth().padding(vertical = 11.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(30.dp)) {
                        Box(Modifier.size(30.dp).clip(ContinuousShape(8.dp)).background(c.foreground.copy(alpha = 0.06f)), contentAlignment = Alignment.Center) { SfIcon("desktopcomputer", 16f, c.foreground.copy(alpha = 0.86f)) }
                        Box(Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp).size(7.dp).clip(CircleShape).background(if (host.isOnline) green else c.muted.copy(alpha = 0.5f)))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(host.label ?: host.apiKeyHead, style = VibeType.subheadline.with(c.foreground, FontWeight.SemiBold), maxLines = 1)
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(stringResource(if (host.isOnline) R.string.ac_online else R.string.ac_offline), style = VibeType.caption2.with(if (host.isOnline) green else c.muted, FontWeight.Medium))
                            Text("·", style = VibeType.caption2.with(c.muted.copy(alpha = 0.5f)))
                            Text(host.apiKeyHead, style = VibeType.caption2.with(c.muted, mono = true), maxLines = 1)
                        }
                    }
                    Box(Modifier.height(30.dp).clip(CircleShape).background(primaryBg).clickable(enabled = !busy) { model.connectCloudHost(host) }.padding(horizontal = 14.dp), contentAlignment = Alignment.Center) {
                        if (busy) GeometricLoader(13.dp, primaryFg)
                        else Text(stringResource(R.string.ac_connect), style = VibeType.caption.with(primaryFg, FontWeight.SemiBold))
                    }
                }
            }
        }
        model.cloudConnectError?.takeIf { it.isNotEmpty() }?.let { Text(it, style = VibeType.caption.with(c.muted)) }
        val qrShape = ContinuousShape(12.dp)
        Row(
            Modifier.fillMaxWidth().height(38.dp).clip(qrShape).background(c.foreground.copy(alpha = 0.05f)).border(0.6.dp, border.copy(alpha = border.alpha * 0.7f), qrShape).clickable { model.requestAddComputer() },
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
        ) {
            SfIcon("qrcode.viewfinder", 13f, c.foreground.copy(alpha = 0.75f))
            Text(stringResource(R.string.ac_pair_another_qr), style = VibeType.footnote.with(c.foreground.copy(alpha = 0.75f), FontWeight.Medium))
        }
    }
}

/**
 * Install the app on the computer first (a copyable link and three steps), then pair: the iPhone's `InstallTAOGuideCard`
 * (`AddHostView.swift`). The share button opens the system's share sheet, as `ShareLink` does there.
 */
@Composable
fun InstallGuideCard(onReadyToPair: () -> Unit) {
    val c = Hub.colors
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(2000); copied = false } }
    val border = c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight))
    val card = ContinuousShape(VibeRadius.group)
    val green = VibeSystemColors.green.of(c.isLight)
    val shareSubject = stringResource(R.string.pg_share_subject)
    val shareMessage = stringResource(R.string.pg_share_message, DOWNLOAD_URL)
    val shareTitle = stringResource(R.string.pg_share_install)
    Column(Modifier.fillMaxWidth().vibeShadow(VibeShadows.floating, c.isLight, card).clip(card).background(c.elevated).border(0.7.dp, border, card)) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(15.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(11.dp)) {
                TaoMark(c.isLight, 28.dp)
                Text(stringResource(R.string.ac_install_title), style = VibeType.system(19f, FontWeight.SemiBold).copy(letterSpacing = (-0.3).sp), color = c.foreground)
            }
            Text(stringResource(R.string.ac_install_body), style = VibeType.footnote.copy(lineHeight = 20.sp), color = c.muted)
            // The copyable link capsule.
            Row(
                Modifier.fillMaxWidth().height(46.dp).clip(ContinuousShape(VibeRadius.tile)).background(c.background).border(VibeStroke.thin, border, ContinuousShape(VibeRadius.tile)).padding(start = 14.dp, end = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(DOWNLOAD_URL, Modifier.weight(1f), style = VibeType.system(14f, FontWeight.Medium, mono = true), color = c.foreground, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                Row(
                    Modifier.height(30.dp).clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null) {
                        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, DOWNLOAD_URL)); copied = true
                    }.padding(horizontal = 6.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Icon(requireNotNull(VibeIcons.sf(if (copied) "checkmark" else "doc.on.doc")), stringResource(R.string.ac_copy_link), tint = if (copied) green else c.muted, modifier = Modifier.size(16.dp))
                    if (copied) Text(stringResource(R.string.ac_copied), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = green)
                }
            }
            // The numbered steps.
            Column(Modifier.padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                listOf(R.string.ac_install_step1, R.string.ac_install_step2, R.string.ac_install_step3).forEachIndexed { i, step ->
                    Row(horizontalArrangement = Arrangement.spacedBy(11.dp), verticalAlignment = Alignment.Top) {
                        Text("${i + 1}", Modifier.width(14.dp).padding(top = 1.dp), style = VibeType.system(13f, FontWeight.SemiBold, mono = true), color = c.foreground.copy(alpha = 0.72f))
                        Text(stringResource(step), style = VibeType.footnote.copy(lineHeight = 20.sp), color = c.foreground.copy(alpha = 0.86f))
                    }
                }
            }
            // The remote desktop permission note.
            Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.Top) {
                Icon(requireNotNull(VibeIcons.sf("checkmark.shield")), null, tint = c.muted, modifier = Modifier.padding(top = 1.5.dp).size(14.dp))
                Text(stringResource(R.string.ac_install_perm), style = VibeType.caption, color = c.muted)
            }
        }
        Box(Modifier.fillMaxWidth().height(0.6.dp).background(c.border.copy(alpha = VibeAlpha.separator(c.isLight))))
        // The bottom well: share the link, or go and pair.
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                Modifier.fillMaxWidth().height(50.dp).vibeShadow(VibeShadows.raised, c.isLight, CircleShape).clip(CircleShape).background(c.foreground).clickable {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, shareSubject).putExtra(Intent.EXTRA_TEXT, shareMessage)
                    context.startActivity(Intent.createChooser(send, shareTitle).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                },
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(requireNotNull(VibeIcons.sf("square.and.arrow.up")), null, tint = c.background, modifier = Modifier.size(17.dp))
                Text(shareTitle, style = VibeType.system(15.5f, FontWeight.SemiBold), color = c.background, maxLines = 1)
            }
            Row(
                Modifier.fillMaxWidth().height(48.dp).clip(CircleShape).background(c.surface).border(VibeStroke.thin, border, CircleShape).clickable(onClick = onReadyToPair),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(requireNotNull(VibeIcons.sf("qrcode.viewfinder")), null, tint = c.foreground, modifier = Modifier.size(17.dp))
                Text(stringResource(R.string.ac_install_ready), style = VibeType.system(15f, FontWeight.Medium), color = c.foreground, maxLines = 1)
            }
        }
    }
}
