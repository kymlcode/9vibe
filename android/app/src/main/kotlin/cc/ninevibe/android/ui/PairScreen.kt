package cc.ninevibe.android.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.R
import cc.ninevibe.android.account.InstallGuideCard
import cc.ninevibe.android.account.OnboardingDotMatrixBackdrop
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.TaoVertical
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeMotion
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeShadows
import cc.ninevibe.android.design.VibeStroke
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.PairingStorageError
import cc.ninevibe.android.store.Computer
import cc.ninevibe.transport.BackendError
import cc.ninevibe.transport.PairingError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private enum class PairMode { Code, InstallGuide }

private fun sf(name: String) = requireNotNull(VibeIcons.sf(name)) { "no icon for $name" }

/**
 * The iPhone's `AddHostView` (the pairing page): the TAO lock-up and one sentence, a card with the scan button and, under a hairline,
 * the code field with its Pair button, then the link to the install guide. The iPhone's "Address and key" page needs a manual add
 * the Android model does not have (docs/android-design-parity.md, section 6).
 */
@Composable
fun PairScreen(model: AppModel, onDone: (Computer) -> Unit, onBack: () -> Unit) {
    // The code is not saved across process death on purpose: it is a secret for a few minutes only.
    var code by remember { mutableStateOf("") }
    var name by rememberSaveable { mutableStateOf("") }
    var showName by rememberSaveable { mutableStateOf(false) }
    var mode by rememberSaveable { mutableStateOf(PairMode.Code) }
    var backend by rememberSaveable { mutableStateOf(model.backendUrl) }
    var showScanner by remember { mutableStateOf(false) }
    // Not saved: the coroutine that clears them does not survive a recreated activity either.
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val c = Hub.colors

    fun submit(text: String) {
        if (busy || text.isBlank()) return
        error = null
        // A Cloud Sync key (pasted or scanned from another phone) joins the vault instead of pairing.
        if (cc.ninevibe.protocol.SyncVaultKey.parse(text) != null) {
            busy = true
            scope.launch {
                try {
                    model.cloud.join(text)
                    code = ""
                    val hadNone = model.computers.isEmpty()
                    model.showPairing = false
                    if (hadNone) model.tab = cc.ninevibe.android.model.HubTab.Sessions else model.openCloudSyncSettings()
                } catch (e: cc.ninevibe.android.model.CloudSyncKeyException) {
                    error = context.getString(R.string.ac_sync_save_fail)
                } finally { busy = false }
            }
            return
        }
        val upper = text.trim().uppercase()
        if (upper.startsWith("9VSYNC") || upper.contains("VIBE9://SYNC") || upper.contains("/SYNC#")) { error = context.getString(R.string.ac_sync_bad_key); return }
        busy = true
        if (BuildConfig.DEBUG) model.setBackend(backend)
        scope.launch {
            try {
                val c = model.pair(text, name)
                onDone(c)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = context.getString(pairingErrorText(e).first, *pairingErrorText(e).second)
            } finally {
                busy = false
            }
        }
    }


    if (showScanner) QrScannerOverlay(onCode = { text -> showScanner = false; code = text; submit(text) }, onCancel = { showScanner = false })
    BackHandler(enabled = mode == PairMode.InstallGuide) { mode = PairMode.Code; error = null }

    Box(Modifier.fillMaxSize().background(c.background)) {
        OnboardingDotMatrixBackdrop(c.isLight, Modifier.fillMaxSize())
        Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().imePadding()) {
            TopBar(onClick = { if (mode == PairMode.InstallGuide) { mode = PairMode.Code; error = null } else onBack() })
            AnimatedContent(
                mode, Modifier.weight(1f).fillMaxWidth(), label = "pairMode",
                transitionSpec = {
                    val toGuide = targetState == PairMode.InstallGuide
                    (fadeIn(VibeMotion.sheetSpring()) + slideInHorizontally(VibeMotion.sheetSpring()) { if (toGuide) it / 4 else -it / 4 }) togetherWith
                        (fadeOut(VibeMotion.sheetSpring()) + slideOutHorizontally(VibeMotion.sheetSpring()) { if (toGuide) -it / 4 else it / 4 })
                },
            ) { m ->
                when (m) {
                    PairMode.Code -> PairingContent(
                        code, { code = it; error = null }, name, { name = it }, showName, { showName = true }, backend, { backend = it }, busy, error,
                        onScan = { showScanner = true }, onPair = { submit(code) }, onInstallGuide = { mode = PairMode.InstallGuide; error = null },
                    )
                    PairMode.InstallGuide -> Centered { InstallGuideCard { mode = PairMode.Code } }
                }
            }
        }
    }
}

/** The back button of the page: a chevron and "Back" (`chevron.left` 14 semibold, 15 medium), 20 pt from the side, 14 from the top. */
@Composable
private fun TopBar(onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 14.dp, bottom = 6.dp)) {
        Row(
            Modifier.clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onClick).padding(top = 6.dp, bottom = 6.dp, end = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(sf("chevron.left"), null, tint = c.foreground.copy(alpha = 0.84f), modifier = Modifier.size(15.dp))
            Text(stringResource(R.string.back), style = VibeType.system(15f, FontWeight.Medium), color = c.foreground.copy(alpha = 0.84f))
        }
    }
}

/**
 * The page body of the iPhone: a scroll view at least as tall as the space, its content between two spacers (the top one at least 8
 * percent of the height, the bottom one 28) that share what is left, so the content sits a little above the middle.
 */
@Composable
private fun Centered(content: @Composable () -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val h = maxHeight
        Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Box(Modifier.fillMaxWidth().heightIn(min = h), contentAlignment = Alignment.Center) {
                Column(Modifier.widthIn(max = 540.dp).fillMaxWidth().padding(horizontal = 22.dp).padding(top = maxOf(24.dp, h * 0.08f), bottom = 28.dp)) { content() }
            }
        }
    }
}

@Composable
private fun PairingContent(
    code: String, onCode: (String) -> Unit, name: String, onName: (String) -> Unit, showName: Boolean, onShowName: () -> Unit,
    backend: String, onBackend: (String) -> Unit, busy: Boolean, error: String?,
    onScan: () -> Unit, onPair: () -> Unit, onInstallGuide: () -> Unit,
) {
    val c = Hub.colors
    val context = LocalContext.current
    val border = c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight))
    val separator = c.border.copy(alpha = VibeAlpha.separator(c.isLight))
    val empty = code.isBlank()
    val card = ContinuousShape(VibeRadius.group)
    val red = VibeSystemColors.red.of(c.isLight)
    Centered {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            if (error != null) {
                Row(
                    Modifier.padding(bottom = 16.dp).fillMaxWidth().clip(ContinuousShape(VibeRadius.card)).background(red.copy(alpha = if (c.isLight) 0.08f else 0.14f))
                        .border(VibeStroke.thin, red.copy(alpha = 0.32f), ContinuousShape(VibeRadius.card)).padding(14.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(sf("exclamationmark.circle.fill"), null, tint = red, modifier = Modifier.padding(top = 1.dp).size(17.dp))
                    Text(error, Modifier.weight(1f), style = VibeType.footnote, color = c.foreground)
                }
            }
            // The TAO lock-up and one sentence.
            Column(Modifier.padding(bottom = 26.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                TaoVertical(c.isLight, 80.dp)
                Text(stringResource(R.string.pg_explain), Modifier.widthIn(max = 300.dp), style = VibeType.subheadline.copy(lineHeight = 22.sp), color = c.muted, textAlign = TextAlign.Center)
            }
            // The pairing card: the scan button, a hairline, the code field.
            Column(Modifier.fillMaxWidth().vibeShadow(VibeShadows.floating, c.isLight, card).clip(card).background(c.elevated).border(0.7.dp, border, card)) {
                Box(Modifier.padding(18.dp)) {
                    Row(
                        Modifier.fillMaxWidth().height(52.dp).vibeShadow(VibeShadows.raised, c.isLight, CircleShape).clip(CircleShape).background(c.foreground).clickable(enabled = !busy, onClick = onScan),
                        horizontalArrangement = Arrangement.spacedBy(9.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(sf("qrcode.viewfinder"), null, tint = c.background, modifier = Modifier.size(18.dp))
                        Text(stringResource(R.string.pair_scan), style = VibeType.system(16f, FontWeight.SemiBold), color = c.background)
                    }
                }
                Box(Modifier.fillMaxWidth().height(0.6.dp).background(separator))
                Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(stringResource(R.string.pg_or_enter), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.foreground)
                        Text(stringResource(R.string.pg_or_enter_sub), style = VibeType.caption, color = c.muted)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(
                            Modifier.weight(1f).height(46.dp).clip(CircleShape).background(c.background).border(VibeStroke.thin, border, CircleShape).padding(start = 14.dp, end = 8.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            val fieldStyle = VibeType.system(15f, FontWeight.Medium, mono = true).copy(letterSpacing = 0.8.sp, color = c.foreground)
                            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                                if (code.isEmpty()) Text("XXXX-XXXXXX", style = fieldStyle, color = c.muted.copy(alpha = 0.6f), maxLines = 1)
                                BasicTextField(
                                    code, onCode, Modifier.fillMaxWidth(), enabled = !busy, singleLine = true, textStyle = fieldStyle, cursorBrush = SolidColor(c.accent),
                                    // A password field to the keyboard, so it does not learn or suggest the code (it holds the tail and the check); shown in clear, since it is read off the computer's screen.
                                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                                    keyboardActions = KeyboardActions(onDone = { if (!empty) onPair() }),
                                )
                            }
                            Box(
                                Modifier.size(28.dp).clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {
                                    val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
                                    val pasted = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.trim()
                                    if (!pasted.isNullOrEmpty()) onCode(pasted)
                                },
                                contentAlignment = Alignment.Center,
                            ) { Icon(sf("doc.on.clipboard"), stringResource(R.string.pg_paste), tint = c.muted, modifier = Modifier.size(16.dp)) }
                        }
                        val off = empty || busy
                        Row(
                            Modifier.height(46.dp).clip(CircleShape).background(if (off) c.surface else c.foreground)
                                .then(if (off) Modifier.border(VibeStroke.thin, border, CircleShape) else Modifier)
                                .clickable(enabled = !off, onClick = onPair).padding(horizontal = 16.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            val fg = if (off) c.foreground.copy(alpha = 0.65f) else c.background
                            if (busy) GeometricLoader(16.dp, if (empty) c.foreground else c.background)
                            else {
                                Icon(sf("keyboard"), null, tint = fg, modifier = Modifier.size(16.dp))
                                Text(stringResource(R.string.pair_button), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = fg)
                            }
                        }
                    }
                    if (showName) {
                        val style = VibeType.subheadline.copy(color = c.foreground)
                        Box(Modifier.fillMaxWidth().height(42.dp).clip(CircleShape).background(c.background).border(VibeStroke.thin, border, CircleShape).padding(horizontal = 14.dp), contentAlignment = Alignment.CenterStart) {
                            if (name.isEmpty()) Text(stringResource(R.string.pair_name_label), style = style, color = c.muted.copy(alpha = 0.6f))
                            BasicTextField(name, onName, Modifier.fillMaxWidth(), enabled = !busy, singleLine = true, textStyle = style, cursorBrush = SolidColor(c.accent))
                        }
                    } else {
                        Row(
                            Modifier.padding(top = 2.dp).clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onShowName),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(sf("plus"), null, tint = c.muted, modifier = Modifier.size(12.dp))
                            Text(stringResource(R.string.pair_name_label), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = c.muted)
                        }
                    }
                    if (BuildConfig.DEBUG) {
                        val style = VibeType.system(13f, mono = true).copy(color = c.foreground)
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(stringResource(R.string.pair_backend_label), style = VibeType.caption, color = c.muted)
                            Box(Modifier.fillMaxWidth().height(40.dp).clip(CircleShape).background(c.background).border(VibeStroke.thin, border, CircleShape).padding(horizontal = 14.dp), contentAlignment = Alignment.CenterStart) {
                                BasicTextField(backend, onBackend, Modifier.fillMaxWidth(), enabled = !busy, singleLine = true, textStyle = style, cursorBrush = SolidColor(c.accent), keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
                            }
                        }
                    }
                }
            }
            // The secondary link under the card.
            Text(
                stringResource(R.string.pg_no_install),
                Modifier.padding(top = 22.dp).clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onInstallGuide).padding(vertical = 4.dp),
                style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium, textDecoration = TextDecoration.Underline), color = c.foreground.copy(alpha = 0.78f), textAlign = TextAlign.Center,
            )
        }
    }
}

/** The message for a failed pairing, as a string resource and its arguments. */
fun pairingErrorText(e: Throwable): Pair<Int, Array<Any>> = when (e) {
    is PairingStorageError -> R.string.err_storage to emptyArray()
    PairingError.NotACode -> R.string.err_not_a_code to emptyArray()
    PairingError.MissingCheck -> R.string.err_missing_check to emptyArray()
    PairingError.HostKeysMissing -> R.string.err_host_keys_missing to emptyArray()
    PairingError.CheckMismatch -> R.string.err_check_mismatch to emptyArray()
    PairingError.WrongComputer -> R.string.err_wrong_computer to emptyArray()
    is PairingError.Backend -> when (e.error) {
        BackendError.InvalidCode -> R.string.err_invalid_code to emptyArray()
        BackendError.ExpiredCode -> R.string.err_expired_code to emptyArray()
        BackendError.NoSession -> R.string.err_no_session to emptyArray()
        BackendError.NotReady, BackendError.HostOffline -> R.string.err_offline to emptyArray()
        BackendError.TooManyAttempts -> R.string.err_too_many to emptyArray()
        is BackendError.Unreachable -> R.string.err_unreachable to emptyArray()
        is BackendError.BadReply -> R.string.err_other to arrayOf(e.error.message ?: "")
    }
    else -> R.string.err_other to arrayOf(cc.ninevibe.transport.ErrorText.UNEXPECTED)
}
