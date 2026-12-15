package cc.ninevibe.android.account

import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.settings.sfIcon
import cc.ninevibe.android.design.ContinuousShape
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.text.format.DateUtils
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.Image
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.CloudError
import cc.ninevibe.android.model.CloudSyncKeyException
import cc.ninevibe.android.model.CloudSyncStatus
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.protocol.SyncVaultKey
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The text of a failed sync pass (the iPhone's `cloudErrorMessage`). */
@Composable
fun cloudErrorText(s: CloudSyncStatus.Error): String = when (s.kind) {
    CloudError.Unauthorized -> stringResource(R.string.ac_err_unauthorized)
    CloudError.PayloadTooLarge -> stringResource(R.string.ac_err_too_large)
    CloudError.RateLimited -> stringResource(R.string.ac_err_rate)
    CloudError.DecryptFailed -> stringResource(R.string.ac_err_decrypt)
    CloudError.Unreachable -> stringResource(R.string.ac_err_unreachable)
    CloudError.BadReply -> stringResource(R.string.ac_err_bad_reply)
    CloudError.Unreadable -> stringResource(R.string.ac_err_unreadable)
    CloudError.Other -> stringResource(R.string.ac_err_other)
}

/** A QR code of [text] as a bitmap of black and white modules (white margin of two modules). */
fun qrBitmap(text: String): androidx.compose.ui.graphics.ImageBitmap {
    val hints = mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 2)
    val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, hints)
    val bmp = android.graphics.Bitmap.createBitmap(matrix.width, matrix.height, android.graphics.Bitmap.Config.ARGB_8888)
    for (x in 0 until matrix.width) for (y in 0 until matrix.height) bmp.setPixel(x, y, if (matrix[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
    return bmp.asImageBitmap()
}

/** Settings, Cloud Sync: the encrypted vault of the computer list, layouts and notes. */
@Composable
fun CloudSyncSettingsPane(model: AppModel) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val cloud = model.cloud
    var joinText by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var reveal by remember { mutableStateOf(false) }
    var showQr by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    var confirmWipe by remember { mutableStateOf(false) }
    val scanPrompt = stringResource(R.string.ac_scan_sync_prompt)
    val bad = stringResource(R.string.ac_sync_bad_key)
    val saveFail = stringResource(R.string.ac_sync_save_fail)
    val needComputer = stringResource(R.string.ac_sync_need_computer)
    val gateJoin = stringResource(R.string.ac_gate_sync_join)
    val gateEnable = stringResource(R.string.ac_gate_sync_enable)
    val scroll = rememberScrollState()

    fun join(text: String) {
        error = null
        scope.launch {
            try { cloud.join(text); joinText = "" }
            catch (e: CloudSyncKeyException) { error = if (e.kind == CloudSyncKeyException.Kind.InvalidKey) bad else saveFail }
        }
    }
    var showScanner by remember { mutableStateOf(false) }
    if (showScanner) cc.ninevibe.android.ui.QrScannerOverlay(prompt = scanPrompt, onCode = { text -> showScanner = false; joinText = text.trim(); model.requireSignIn(gateJoin) { join(text.trim()) } }, onCancel = { showScanner = false })
    LaunchedEffect(showQr) { if (showQr) { delay(60); scroll.animateScrollTo(scroll.maxValue) } }
    LaunchedEffect(copied) { if (copied) { delay(2000); copied = false } }

    Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 108.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        val key = cloud.key
        if (key != null) EnabledCards(model, key, reveal, { reveal = it }, showQr, { showQr = it }, copied, { copied = true }, onWipe = { confirmWipe = true }) { reveal = false; showQr = false; scope.launch { cloud.disable(false) } }
        else {
            val hasComputers = model.computers.isNotEmpty()
            val create: @Composable () -> Unit = {
                CreateCard(hasComputers, error, onEnable = {
                    model.requireSignIn(gateEnable) {
                        error = null
                        scope.launch { try { cloud.enableNew() } catch (e: CloudSyncKeyException) { error = if (e.kind == CloudSyncKeyException.Kind.NoComputers) needComputer else saveFail } }
                    }
                }, onAdd = { model.requestAddComputer() })
            }
            val joinCard: @Composable (Boolean) -> Unit = { prominent ->
                JoinCard(prominent, joinText, { joinText = it; error = null }, error,
                    onScan = { model.requireSignIn(gateJoin) { showScanner = true } },
                    onJoin = { model.requireSignIn(gateJoin) { join(joinText.trim()) } })
            }
            if (hasComputers) { create(); joinCard(false) } else { joinCard(true); create() }
        }
    }
    if (confirmWipe) AlertDialog(
        onDismissRequest = { confirmWipe = false },
        title = { Text(stringResource(R.string.ac_wipe_q)) }, text = { Text(stringResource(R.string.ac_wipe_msg)) },
        confirmButton = { TextButton(onClick = { confirmWipe = false; reveal = false; showQr = false; scope.launch { cloud.disable(true) } }) { Text(stringResource(R.string.ac_wipe), color = dangerColor(c.isLight)) } },
        dismissButton = { TextButton(onClick = { confirmWipe = false }) { Text(stringResource(R.string.ac_cancel)) } },
    )
}

@Composable
private fun FeatureRow(icon: ImageVector, text: String) {
    val c = Hub.colors
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = c.foreground.copy(alpha = 0.72f), modifier = Modifier.size(18.dp))
        Text(text, style = VibeType.system(12f), color = c.foreground.copy(alpha = 0.86f))
    }
}

@Composable
private fun CreateCard(hasComputers: Boolean, error: String?, onEnable: () -> Unit, onAdd: () -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().accountCard(c).padding(18.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(42.dp).clip(ContinuousShape(VibeRadius.row)).background(c.background).border(0.7.dp, c.border, ContinuousShape(VibeRadius.row)), contentAlignment = Alignment.Center) {
                Icon(sfIcon("lock.icloud"), null, tint = c.foreground.copy(alpha = if (hasComputers) 1f else 0.62f), modifier = Modifier.size(21.dp))
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(R.string.ac_sync_card_title), style = VibeType.system(16.5f, FontWeight.SemiBold), color = c.foreground)
                Text(stringResource(R.string.ac_sync_card_sub), style = VibeType.system(12f), color = c.muted)
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            FeatureRow(sfIcon("laptopcomputer"), stringResource(R.string.ac_sync_f1))
            FeatureRow(sfIcon("key"), stringResource(R.string.ac_sync_f2))
            FeatureRow(sfIcon("lock.shield"), stringResource(R.string.ac_sync_f3))
        }
        if (hasComputers) {
            CapsuleButton(stringResource(R.string.ac_sync_enable), Modifier.fillMaxWidth(), icon = sfIcon("icloud.and.arrow.up"), onClick = onEnable)
            error?.let { Text(it, style = VibeType.system(12f), color = dangerColor(c.isLight)) }
        } else {
            Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(c.background).border(0.6.dp, c.border, ContinuousShape(VibeRadius.card)).padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
                    Icon(sfIcon("info.circle"), null, tint = c.muted, modifier = Modifier.padding(top = 1.5.dp).size(13.dp))
                    Text(stringResource(R.string.ac_sync_need_computer), style = VibeType.system(12f), color = c.muted)
                }
                CapsuleButton(stringResource(R.string.ac_add_computer), Modifier.fillMaxWidth(), filled = false, height = 44.dp, icon = sfIcon("qrcode.viewfinder"), onClick = onAdd)
            }
        }
    }
}

@Composable
private fun JoinCard(prominent: Boolean, text: String, onText: (String) -> Unit, error: String?, onScan: () -> Unit, onJoin: () -> Unit) {
    val c = Hub.colors
    val trimmed = text.trim()
    Column(Modifier.fillMaxWidth().accountCard(c).padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(stringResource(R.string.ac_join_title), style = VibeType.system(16f, FontWeight.SemiBold), color = c.foreground)
            Text(stringResource(R.string.ac_join_body), style = VibeType.system(12f), color = c.muted)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
            androidx.compose.foundation.text.BasicTextField(
                value = text, onValueChange = onText, singleLine = true,
                textStyle = VibeType.system(13.5f, FontWeight.Medium, mono = true).copy(color = c.foreground),
                cursorBrush = androidx.compose.ui.graphics.SolidColor(c.accent),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false),
                modifier = Modifier.weight(1f).height(46.dp).clip(CircleShape).background(c.background).border(0.8.dp, c.border, CircleShape),
                decorationBox = { inner -> Box(Modifier.padding(horizontal = 14.dp), contentAlignment = Alignment.CenterStart) { if (text.isEmpty()) Text(stringResource(R.string.ac_join_field), style = VibeType.system(13.5f, FontWeight.Normal, mono = true), color = c.muted); inner() } },
            )
            Box(
                Modifier.size(46.dp).clip(CircleShape).background(if (prominent) c.foreground else c.background).then(if (prominent) Modifier else Modifier.border(0.8.dp, c.border, CircleShape)).clickable(onClick = onScan),
                contentAlignment = Alignment.Center,
            ) { Icon(sfIcon("qrcode.viewfinder"), stringResource(R.string.ac_scan_qr), tint = if (prominent) c.background else c.foreground, modifier = Modifier.size(20.dp)) }
        }
        error?.let { Text(it, style = VibeType.system(12f), color = dangerColor(c.isLight)) }
        val enabled = trimmed.isNotEmpty()
        Box(
            Modifier.fillMaxWidth().height(46.dp).clip(CircleShape)
                .background(if (!enabled) c.background else if (prominent) c.foreground else c.surface)
                .then(if (!enabled || !prominent) Modifier.border(0.8.dp, c.border, CircleShape) else Modifier).clickable(enabled = enabled, onClick = onJoin),
            contentAlignment = Alignment.Center,
        ) { Text(stringResource(R.string.ac_join_button), style = VibeType.system(15f, FontWeight.SemiBold), color = if (!enabled) c.muted else if (prominent) c.background else c.foreground) }
    }
}

@Composable
private fun MetaRow(label: String, value: String) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), style = VibeType.system(12f), color = c.muted)
        Text(value, style = VibeType.system(12f, FontWeight.Medium, mono = true), color = c.foreground)
    }
}

@Composable
private fun EnabledCards(
    model: AppModel, key: SyncVaultKey, reveal: Boolean, setReveal: (Boolean) -> Unit, showQr: Boolean, setShowQr: (Boolean) -> Unit,
    copied: Boolean, onCopied: () -> Unit, onWipe: () -> Unit, onDisconnect: () -> Unit,
) {
    val c = Hub.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val cloud = model.cloud
    val status = cloud.status
    val syncing = status == CloudSyncStatus.Syncing
    val vaultHasContent = model.computers.isNotEmpty() || cloud.computerCount > 0
    val violet = if (c.isLight) Color(139, 70, 246) else Color(161, 95, 252)
    val green = if (c.isLight) Color(0xFF16A34A) else Color(0xFF34D399)
    val dot = when (status) {
        is CloudSyncStatus.Synced -> if (vaultHasContent) green else Color(0xFFFF9500)
        CloudSyncStatus.Syncing -> violet
        is CloudSyncStatus.Error -> Color(0xFFFF9500)
        else -> Color.Gray
    }
    var feedback by remember { mutableStateOf<String?>(null) }
    val emptyHint = stringResource(R.string.ac_vault_empty_hint)
    val upToDate = stringResource(R.string.ac_up_to_date, 0)
    LaunchedEffect(feedback) { if (feedback != null) { delay(3000); feedback = null } }

    Column(Modifier.fillMaxWidth().accountCard(c).padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(8.dp).clip(CircleShape).background(dot))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    if (!vaultHasContent) stringResource(R.string.ac_vault_empty) else when (status) {
                        is CloudSyncStatus.Synced -> if (status.revision > 0) stringResource(R.string.ac_head_synced, status.revision) else stringResource(R.string.ac_head_active)
                        CloudSyncStatus.Syncing -> stringResource(R.string.ac_head_syncing)
                        is CloudSyncStatus.Error -> stringResource(R.string.ac_head_error)
                        CloudSyncStatus.Idle -> stringResource(R.string.ac_head_ready)
                        CloudSyncStatus.Disabled -> stringResource(R.string.ac_sync_title)
                    }, style = VibeType.system(14f, FontWeight.SemiBold), color = c.foreground,
                )
                Text(
                    when {
                        syncing -> stringResource(R.string.ac_checking)
                        status is CloudSyncStatus.Synced && status.atMs != null -> DateUtils.getRelativeTimeSpanString(status.atMs, System.currentTimeMillis(), DateUtils.SECOND_IN_MILLIS).toString()
                        else -> stringResource(R.string.ac_ready)
                    }, style = VibeType.system(11f), color = c.muted, modifier = Modifier.height(14.dp),
                )
            }
            if (syncing) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = c.foreground)
        }
        if (status is CloudSyncStatus.Error) {
            val orange = Color(0xFFFF9500)
            Row(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.tile)).background(orange.copy(alpha = 0.10f)).border(0.7.dp, orange.copy(alpha = 0.26f), ContinuousShape(VibeRadius.tile)).padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(sfIcon("exclamationmark.triangle.fill"), null, tint = orange, modifier = Modifier.size(13.dp))
                Text(cloudErrorText(status), style = VibeType.system(12f), color = c.foreground.copy(alpha = 0.9f))
            }
        }
        if (!vaultHasContent) {
            Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(c.background).border(0.6.dp, c.border, ContinuousShape(VibeRadius.card)).padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(stringResource(R.string.ac_empty_vault_note), style = VibeType.system(12f), color = c.foreground.copy(alpha = 0.86f))
                CapsuleButton(stringResource(R.string.ac_add_computer), filled = false, height = 30.dp, icon = sfIcon("qrcode.viewfinder")) { model.requestAddComputer() }
            }
        } else if (model.computers.isEmpty() && cloud.workspaceCount > 0) {
            Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(c.background).border(0.6.dp, c.border, ContinuousShape(VibeRadius.card)).padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(stringResource(R.string.ac_ready_ws_note), style = VibeType.system(12f), color = c.foreground.copy(alpha = 0.88f))
                CapsuleButton(stringResource(R.string.ac_add_computer), filled = false, height = 30.dp, icon = sfIcon("laptopcomputer")) { model.requestAddComputer() }
            }
        }
        Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(c.background).border(0.6.dp, c.border, ContinuousShape(VibeRadius.card)).padding(14.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            MetaRow(stringResource(R.string.ac_vault_id), "#${key.shortFingerprint}")
            HorizontalDivider(color = c.border.copy(alpha = 0.5f), thickness = 0.5.dp)
            MetaRow(stringResource(R.string.ac_synced_computers), "${cloud.computerCount}")
            HorizontalDivider(color = c.border.copy(alpha = 0.5f), thickness = 0.5.dp)
            MetaRow(stringResource(R.string.ac_synced_workspaces), "${cloud.workspaceCount}")
            HorizontalDivider(color = c.border.copy(alpha = 0.5f), thickness = 0.5.dp)
            MetaRow(stringResource(R.string.ac_encryption), "AES-256-GCM · Ed25519")
        }
        CapsuleButton(if (syncing) stringResource(R.string.ac_syncing) else stringResource(R.string.ac_sync_now), Modifier.fillMaxWidth(), height = 46.dp, enabled = !syncing, icon = sfIcon("arrow.triangle.2.circlepath")) {
            feedback = null
            scope.launch {
                cloud.syncNow(silent = false)
                feedback = when (val s = cloud.status) {
                    is CloudSyncStatus.Synced -> if (cloud.computerCount == 0 && cloud.workspaceCount == 0) emptyHint else upToDate.replace("0", s.revision.toString())
                    is CloudSyncStatus.Error -> null
                    else -> null
                }
            }
        }
        feedback?.let { Text(it, Modifier.fillMaxWidth(), style = VibeType.system(12f), color = c.muted, textAlign = TextAlign.Center) }
    }

    // The key and its QR code are not shown when the vault is empty, so that nobody shares a key to nothing.
    if (vaultHasContent) Column(Modifier.fillMaxWidth().accountCard(c).padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(stringResource(R.string.ac_sync_key), style = VibeType.system(16f, FontWeight.SemiBold), color = c.foreground)
            Text(stringResource(R.string.ac_sync_key_warn), style = VibeType.system(12f), color = c.muted)
        }
        Row(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(c.background).border(0.7.dp, c.border, ContinuousShape(VibeRadius.card)).padding(horizontal = 14.dp, vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(if (reveal) key.formatted else "9VSYNC-•••••-•••••-•••••-…-${key.shortFingerprint}", Modifier.weight(1f), style = VibeType.system(12f, FontWeight.Normal, mono = true), color = c.foreground, maxLines = if (reveal) 3 else 1)
            Icon(sfIcon(if (reveal) "eye.slash" else "eye"), stringResource(if (reveal) R.string.ac_hide else R.string.ac_reveal), tint = c.muted, modifier = Modifier.size(30.dp).clickable { setReveal(!reveal) }.padding(6.dp))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            CapsuleButton(if (copied) stringResource(R.string.ac_copied) else stringResource(R.string.ac_copy_key), Modifier.weight(1f), filled = false, height = 42.dp, icon = sfIcon(if (copied) "checkmark" else "doc.on.doc"), tint = if (copied) Color(0xFF16A34A) else null) {
                (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, key.formatted)); onCopied()
            }
            CapsuleButton(if (showQr) stringResource(R.string.ac_hide_qr) else stringResource(R.string.ac_show_qr), Modifier.weight(1f), filled = showQr, height = 42.dp, icon = sfIcon("qrcode")) { setShowQr(!showQr) }
        }
        if (showQr) {
            val qr = remember(key.formatted) { qrBitmap(key.formatted) }
            Column(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Image(qr, null, Modifier.size(200.dp).clip(ContinuousShape(VibeRadius.card)).background(Color.White).padding(12.dp), filterQuality = androidx.compose.ui.graphics.FilterQuality.None)
                Text(stringResource(R.string.ac_scan_other), style = VibeType.system(12f), color = c.muted)
            }
        }
    }

    Column(Modifier.fillMaxWidth().accountCard(c)) {
        Row(Modifier.fillMaxWidth().clickable(onClick = onDisconnect).padding(horizontal = 18.dp, vertical = 15.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(sfIcon("icloud.slash"), null, tint = c.foreground.copy(alpha = 0.8f), modifier = Modifier.size(18.dp))
            Text(stringResource(R.string.ac_disconnect), style = VibeType.system(14f, FontWeight.Medium), color = c.foreground)
        }
        HorizontalDivider(Modifier.padding(start = 46.dp), color = c.border.copy(alpha = 0.5f), thickness = 0.5.dp)
        Row(Modifier.fillMaxWidth().clickable(onClick = onWipe).padding(horizontal = 18.dp, vertical = 15.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(sfIcon("trash"), null, tint = dangerColor(c.isLight), modifier = Modifier.size(18.dp))
            Text(stringResource(R.string.ac_wipe), style = VibeType.system(14f, FontWeight.Medium), color = dangerColor(c.isLight))
        }
    }
}
