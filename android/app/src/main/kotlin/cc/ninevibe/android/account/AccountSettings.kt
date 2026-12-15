package cc.ninevibe.android.account

import cc.ninevibe.android.design.TaoHorizontal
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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material.icons.filled.PhoneIphone
import androidx.compose.material.icons.filled.Public
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.settings.sfIcon
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.ui.unit.Dp
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.auth.AuthDeviceSession
import cc.ninevibe.transport.auth.AuthError
import cc.ninevibe.transport.auth.AuthProviderKind
import cc.ninevibe.transport.auth.AuthUser
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

private val PROVIDERS = listOf(AuthProviderKind.EmailOtp, AuthProviderKind.Apple, AuthProviderKind.Google, AuthProviderKind.Github)

@Composable
private fun providerName(p: AuthProviderKind): String = when (p) {
    AuthProviderKind.EmailOtp -> stringResource(R.string.ac_email)
    AuthProviderKind.Apple -> "Apple"
    AuthProviderKind.Google -> "Google"
    AuthProviderKind.Github -> "GitHub"
}

private fun formatDate(ms: Long): String = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(ms))

/** Settings, Account: the profile, the sign-in methods, the plan, the signed-in devices, and the ways out. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AccountSettingsPane(model: AppModel) {
    val c = Hub.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var error by remember { mutableStateOf<String?>(null) }
    var success by remember { mutableStateOf<String?>(null) }
    var linkingEmail by remember { mutableStateOf(false) }
    var confirmSignOut by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var deleteInput by remember { mutableStateOf("") }
    var refreshing by remember { mutableStateOf(false) }
    var busyProvider by remember { mutableStateOf<AuthProviderKind?>(null) }
    var linkingProvider by remember { mutableStateOf<AuthProviderKind?>(null) }
    val state = model.authState
    val user = state.user
    val deleteTypeText = stringResource(R.string.ac_delete_type)
    val emailLinked = stringResource(R.string.ac_email_linked)
    val linkedOkText = stringResource(R.string.ac_linked_ok, "%s")
    val unlinkedOkText = stringResource(R.string.ac_unlinked_ok, "%s")
    val signedOutOthers = stringResource(R.string.ac_signed_out_others)
    val googleName = providerName(AuthProviderKind.Google)
    val githubName = providerName(AuthProviderKind.Github)

    suspend fun refresh() {
        model.auth.loadProviders()
        if (model.auth.isSignedIn) { try { model.auth.refreshProfile(); model.auth.refreshSessions() } catch (e: AuthError) { error = e.text } }
    }
    LaunchedEffect(model.isSignedIn) { refresh() }
    // A Google or GitHub identity that appears after "Connect" is the answer of the browser round trip.
    LaunchedEffect(state.identities.size) {
        val p = linkingProvider ?: return@LaunchedEffect
        if (state.identities.any { it.provider == p }) {
            linkingProvider = null
            success = linkedOkText.replace("%s", if (p == AuthProviderKind.Google) googleName else githubName)
        }
    }

    PullToRefreshBox(isRefreshing = refreshing, onRefresh = { scope.launch { refreshing = true; refresh(); refreshing = false } }, modifier = Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 108.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            (error ?: model.oauthMessage)?.let { PaneBanner(it, true) { error = null; model.oauthMessage = null } }
            success?.let { PaneBanner(it, false) { success = null } }
            if (user != null && model.isSignedIn) {
                ProfileCard(model, user, context)
                ConnectedAccounts(model, busyProvider, onLinkEmail = { error = null; success = null; linkingEmail = true },
                    onLink = { p -> error = null; success = null; linkingProvider = p; model.startOAuth(p, link = true) { openInCustomTab(context, it) } },
                    onUnlink = { p ->
                        scope.launch {
                            busyProvider = p; error = null; success = null
                            try { model.auth.unlinkIdentity(p); success = unlinkedOkText.replace("%s", if (p == AuthProviderKind.Google) googleName else if (p == AuthProviderKind.Github) githubName else "Apple") }
                            catch (e: CancellationException) { throw e } catch (e: AuthError) { error = e.text } finally { busyProvider = null }
                        }
                    })
                SubscriptionCard(model)
                DevicesCard(model, onSignOutOthers = {
                    scope.launch {
                        error = null
                        try { model.auth.logoutAll(keepCurrent = true); success = signedOutOthers } catch (e: CancellationException) { throw e } catch (e: AuthError) { error = e.text }
                    }
                }, onRevoke = { s -> scope.launch { error = null; try { model.auth.revokeSession(s.id) } catch (e: CancellationException) { throw e } catch (e: AuthError) { error = e.text } } })
                Column(Modifier.fillMaxWidth().padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    CapsuleButton(stringResource(R.string.ac_sign_out), Modifier.fillMaxWidth(), filled = false, height = 50.dp, fill = c.elevated) { confirmSignOut = true }
                    Text(stringResource(R.string.ac_delete_account), Modifier.fillMaxWidth().height(36.dp).clickable { deleteInput = ""; confirmDelete = true }.wrapContentHeight(Alignment.CenterVertically), style = VibeType.footnote.copy(fontWeight = FontWeight.Medium),
                        color = dangerColor(c.isLight).copy(alpha = 0.86f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                }
            } else SignedOutCard(model)
        }
    }
    if (linkingEmail) LinkEmailDialog(model, onDone = { linkingEmail = false; success = emailLinked; scope.launch { try { model.auth.refreshProfile() } catch (_: AuthError) {} } }, onCancel = { linkingEmail = false })
    if (confirmSignOut) AlertDialog(
        onDismissRequest = { confirmSignOut = false },
        title = { Text(stringResource(R.string.ac_sign_out_q)) }, text = { Text(stringResource(R.string.ac_sign_out_msg)) },
        confirmButton = { TextButton(onClick = { confirmSignOut = false; scope.launch { model.signOutAndResetSession() } }) { Text(stringResource(R.string.ac_sign_out), color = dangerColor(c.isLight)) } },
        dismissButton = { TextButton(onClick = { confirmSignOut = false }) { Text(stringResource(R.string.ac_cancel)) } },
    )
    if (confirmDelete) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text(stringResource(R.string.ac_delete_q)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(stringResource(R.string.ac_delete_msg))
                OutlinedTextField(deleteInput, { deleteInput = it }, singleLine = true, placeholder = { Text(stringResource(R.string.ac_delete_hint)) },
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false))
            }
        },
        confirmButton = {
            TextButton(onClick = {
                confirmDelete = false
                if (deleteInput.trim().uppercase() != "DELETE") { error = deleteTypeText; return@TextButton }
                scope.launch {
                    try { model.deleteAccountAndResetSession(); deleteInput = "" } catch (e: CancellationException) { throw e } catch (e: AuthError) { error = e.text }
                }
            }) { Text(stringResource(R.string.ac_delete_account), color = dangerColor(c.isLight)) }
        },
        dismissButton = { TextButton(onClick = { confirmDelete = false; deleteInput = "" }) { Text(stringResource(R.string.ac_cancel)) } },
    )
}

fun dangerColor(light: Boolean): Color = if (light) Color(0xFFC10007) else Color(0xFFFF6B6B)

@Composable
private fun PaneBanner(text: String, isError: Boolean, onDismiss: () -> Unit) {
    val c = Hub.colors
    val tint = if (isError) dangerColor(c.isLight) else VibeSystemColors.green.of(c.isLight)
    Row(
        Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(tint.copy(alpha = if (c.isLight) 0.08f else 0.14f)).border(0.8.dp, tint.copy(alpha = 0.28f), ContinuousShape(VibeRadius.card)).padding(14.dp),
        horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.Top,
    ) {
        Icon(sfIcon(if (isError) "exclamationmark.circle.fill" else "checkmark.circle.fill"), null, tint = tint, modifier = Modifier.padding(top = 1.dp).size(15.dp))
        Text(text, Modifier.weight(1f), style = VibeType.footnote, color = c.foreground)
        Spacer(Modifier.width(4.dp))
        Icon(sfIcon("xmark"), null, tint = c.muted, modifier = Modifier.size(11.dp).clickable(onClick = onDismiss))
    }
}

@Composable
private fun SignedOutCard(model: AppModel) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().accountCard(c).padding(20.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        TaoHorizontal(c.isLight, 24.dp)
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(stringResource(R.string.ac_account_title), style = VibeType.system(19f, FontWeight.SemiBold).copy(letterSpacing = (-0.3).sp), color = c.foreground)
            Text(stringResource(R.string.ac_signed_out_blurb), style = VibeType.footnote.copy(lineHeight = 20.sp), color = c.muted)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PROVIDERS.forEach { p ->
                Box(Modifier.size(36.dp).clip(ContinuousShape(VibeRadius.field)).background(c.background).border(0.7.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), ContinuousShape(VibeRadius.field)), contentAlignment = Alignment.Center) { AuthProviderGlyph(p, 16.dp) }
            }
        }
        CapsuleButton(stringResource(R.string.ac_sign_in_up), Modifier.fillMaxWidth(), height = 50.dp) { model.openAuthSheet() }
    }
}

@Composable
private fun ProfileCard(model: AppModel, user: AuthUser, context: Context) {
    val c = Hub.colors
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(1800); copied = false } }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        AccountSectionLabel(stringResource(R.string.ac_profile))
        Row(Modifier.fillMaxWidth().accountCard(c).padding(18.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            UserAvatar(user, model.avatars, 54.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(user.primaryLabel, style = VibeType.system(17f, FontWeight.SemiBold).copy(letterSpacing = (-0.2).sp), color = c.foreground, maxLines = 1)
                user.email?.takeIf { it != user.primaryLabel }?.let { Text(it, style = VibeType.footnote, color = c.muted, maxLines = 1) }
                Row(
                    Modifier.padding(top = 2.dp).clickable {
                        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, user.id)); copied = true
                    },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Text("ID ${user.id.take(10)}…", style = VibeType.system(11.5f, FontWeight.Medium, mono = true), color = c.muted)
                    Icon(sfIcon(if (copied) "checkmark" else "doc.on.doc"), stringResource(R.string.ac_copy_id), tint = if (copied) VibeSystemColors.green.of(c.isLight) else c.muted.copy(alpha = 0.75f), modifier = Modifier.size(12.dp))
                }
            }
        }
    }
}

@Composable
private fun ConnectedAccounts(model: AppModel, busy: AuthProviderKind?, onLinkEmail: () -> Unit, onLink: (AuthProviderKind) -> Unit, onUnlink: (AuthProviderKind) -> Unit) {
    val c = Hub.colors
    val linked = model.authState.identities.associateBy { it.provider }
    val canUnlink = model.authState.identities.size > 1
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        AccountSectionLabel(stringResource(R.string.ac_connected_accounts))
        Column(Modifier.fillMaxWidth().accountCard(c)) {
            PROVIDERS.forEachIndexed { i, p ->
                val identity = linked[p]
                if (i > 0) Box(Modifier.padding(start = 62.dp).fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.5f)))
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(34.dp).clip(ContinuousShape(VibeRadius.field)).background(c.background).border(0.6.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), ContinuousShape(VibeRadius.field)), contentAlignment = Alignment.Center) { AuthProviderGlyph(p, 16.dp) }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(providerName(p), style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground)
                            if (identity != null) Box(Modifier.size(5.5.dp).clip(CircleShape).background(if (c.isLight) Color(0xFF16A34A) else Color(0xFF34D399)))
                        }
                        Text(identity?.email ?: identity?.displayName ?: if (identity != null) stringResource(R.string.ac_linked) else stringResource(R.string.ac_not_linked), style = VibeType.caption, color = c.muted, maxLines = 1)
                    }
                    when {
                        busy == p || (model.oauthBusyProvider == p) -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = c.foreground)
                        identity != null && canUnlink -> SmallCapsule(stringResource(R.string.ac_unlink), c.muted, 12.dp, 30.dp, FontWeight.Medium, 0.7.dp) { onUnlink(p) }
                        identity != null -> Text(stringResource(R.string.ac_primary), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = c.muted, modifier = Modifier.height(26.dp).clip(CircleShape).background(c.foreground.copy(alpha = if (c.isLight) 0.05f else 0.06f)).padding(horizontal = 10.dp).wrapContentHeight(Alignment.CenterVertically))
                        // Apple cannot be added on Android (the backend only checks Apple's native identity token).
                        p == AuthProviderKind.Apple -> {}
                        else -> SmallCapsule(stringResource(R.string.ac_connect), c.foreground, 13.dp, 30.dp, FontWeight.SemiBold, 0.8.dp) { if (p == AuthProviderKind.EmailOtp) onLinkEmail() else onLink(p) }
                    }
                }
            }
        }
        Text(stringResource(R.string.ac_apple_note), style = VibeType.system(11.5f), color = c.muted, modifier = Modifier.padding(horizontal = 8.dp))
    }
}

@Composable
private fun SmallCapsule(text: String, color: Color, horizontal: Dp, height: Dp, weight: FontWeight, line: Dp, border: Color? = null, onClick: () -> Unit) {
    val c = Hub.colors
    val edge = border ?: c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight))
    Box(Modifier.height(height).clip(CircleShape).background(c.background).border(line, edge, CircleShape).clickable(onClick = onClick).padding(horizontal = horizontal), contentAlignment = Alignment.Center) {
        Text(text, style = VibeType.caption.copy(fontWeight = weight), color = color)
    }
}

@Composable
private fun SubscriptionCard(model: AppModel) {
    val c = Hub.colors
    // Only a plan the backend's signature vouches for is shown (a cached or tampered value reads as the free preview).
    val ent = run { model.authState; model.auth.verifiedPlan() }
    val title = when (ent?.status) {
        "trialing" -> stringResource(R.string.ac_plan_trialing)
        "active" -> stringResource(R.string.ac_plan_active)
        "grace_period" -> stringResource(R.string.ac_plan_grace)
        "expired" -> stringResource(R.string.ac_plan_expired)
        else -> stringResource(R.string.ac_plan_free)
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        AccountSectionLabel(stringResource(R.string.ac_plan))
        Column(Modifier.fillMaxWidth().accountCard(c).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(title, Modifier.weight(1f), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.foreground)
                Row(Modifier.clip(CircleShape).background(c.background).border(0.7.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), CircleShape).padding(horizontal = 9.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    val dot = if (ent?.isEntitled == true) (if (c.isLight) Color(0xFF16A34A) else Color(0xFF34D399)) else (if (c.isLight) Color(139, 70, 246) else Color(161, 95, 252))
                    Box(Modifier.size(5.5.dp).clip(CircleShape).background(dot))
                    Text(if (ent?.isEntitled == true) stringResource(R.string.ac_plan_badge_active) else stringResource(R.string.ac_plan_badge_preview), style = VibeType.caption2.copy(fontWeight = FontWeight.Medium), color = c.foreground.copy(alpha = 0.84f))
                }
            }
            val exp = ent?.effectiveExpirationMs
            if (exp != null) Text(stringResource(R.string.ac_valid_until, formatDate(exp)), style = VibeType.caption, color = c.muted)
            else if (ent?.trialEligible == true) Text(stringResource(R.string.ac_trial_eligible), style = VibeType.caption.copy(lineHeight = 18.sp), color = c.muted)
        }
    }
}

@Composable
private fun DevicesCard(model: AppModel, onSignOutOthers: () -> Unit, onRevoke: (AuthDeviceSession) -> Unit) {
    val c = Hub.colors
    val sessions = model.authState.sessions
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { AccountSectionLabel(stringResource(R.string.ac_active_devices)) }
            if (sessions.size > 1) Text(stringResource(R.string.ac_sign_out_others), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = c.muted, modifier = Modifier.clickable(onClick = onSignOutOthers).padding(horizontal = 8.dp))
        }
        Column(Modifier.fillMaxWidth().accountCard(c)) {
            if (sessions.isEmpty()) Text(stringResource(R.string.ac_no_sessions), Modifier.padding(16.dp), style = VibeType.footnote, color = c.muted)
            sessions.forEachIndexed { i, s ->
                if (i > 0) Box(Modifier.padding(start = 62.dp).fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.5f)))
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.size(34.dp).clip(ContinuousShape(VibeRadius.field)).background(c.background).border(0.6.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), ContinuousShape(VibeRadius.field)), contentAlignment = Alignment.Center) {
                        Icon(platformIcon(s.platform), null, tint = c.foreground.copy(alpha = 0.78f), modifier = Modifier.size(15.dp))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(s.deviceName ?: s.platform.uppercase(), style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 1, modifier = Modifier.weight(1f, fill = false))
                            if (s.current) Text(stringResource(R.string.ac_this_device), style = VibeType.caption2.copy(fontWeight = FontWeight.Medium), color = c.muted, modifier = Modifier.clip(CircleShape).background(c.foreground.copy(alpha = if (c.isLight) 0.055f else 0.075f)).padding(horizontal = 7.dp, vertical = 2.dp))
                        }
                        Text(formatDate(s.lastUsedAt), style = VibeType.caption, color = c.muted)
                    }
                    if (!s.current) {
                        val d = dangerColor(c.isLight)
                        Box(Modifier.height(28.dp).clip(CircleShape).background(c.background).border(0.7.dp, d.copy(alpha = 0.28f), CircleShape).clickable { onRevoke(s) }.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                            Text(stringResource(R.string.ac_revoke), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = d)
                        }
                    }
                }
            }
        }
    }
}

private fun platformIcon(platform: String) = when (platform.lowercase()) {
    "ios" -> sfIcon("iphone")
    "android" -> Icons.Default.PhoneAndroid // no SF symbol: the iPhone has no Android row
    "mac" -> sfIcon("laptopcomputer")
    "host" -> sfIcon("server.rack")
    else -> sfIcon("globe")
}

/** Adds an email sign-in to the signed-in account (the code goes to the address, as for a sign-in). */
@Composable
private fun LinkEmailDialog(model: AppModel, onDone: () -> Unit, onCancel: () -> Unit) {
    val c = Hub.colors
    val palette = remember(c.isLight) { WelcomePalette(c.isLight) }
    val flow = rememberEmailFlow(model, link = true, onSuccess = onDone)
    Dialog(onDismissRequest = onCancel, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(palette.background).statusBarsPadding().imePadding().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.ac_cancel), style = VibeType.system(15f), color = palette.muted, modifier = Modifier.clip(CircleShape).clickable { if (flow.step == EmailStep.OtpVerify) flow.back() else onCancel() }.padding(horizontal = 12.dp, vertical = 8.dp))
            }
            if (flow.step == EmailStep.OtpVerify) OtpStep(flow, palette, stringResource(R.string.ac_verify_link))
            else EmailInputStep(flow, palette, stringResource(R.string.ac_add_email), stringResource(R.string.ac_link_email_blurb))
        }
    }
}
