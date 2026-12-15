package cc.ninevibe.android.account

import cc.ninevibe.android.design.VibeFonts
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.transport.auth.AuthError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

enum class EmailStep { Landing, EmailInput, OtpVerify }

/**
 * The state of signing in (or linking an email) with a 6-digit code: the address, the code, which step, the resend countdown.
 * The text of a refusal is the backend's own `error` (an [AuthError]'s text), as on the iPhone.
 */
class EmailFlowState(private val model: AppModel, private val link: Boolean, private val scope: CoroutineScope, private val onSuccess: () -> Unit) {
    var step by mutableStateOf(if (link) EmailStep.EmailInput else EmailStep.Landing)
    var email by mutableStateOf("")
    var code by mutableStateOf("")
    var countdown by mutableIntStateOf(0)
    var busy by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    var info by mutableStateOf<String?>(null)

    val canSend: Boolean get() { val t = email.trim(); return t.contains("@") && t.contains(".") && t.length >= 5 }

    fun send(codeSentText: (String) -> String) {
        if (busy) return
        busy = true; error = null; info = null
        scope.launch {
            try {
                val res = model.auth.startEmailOtp(email, link)
                step = EmailStep.OtpVerify
                countdown = maxOf(15, res.resendAfterSeconds)
                res.devCode?.let { code = it; info = codeSentText(res.email) }
            } catch (e: CancellationException) { throw e } catch (e: AuthError) { error = e.text } finally { busy = false }
        }
    }

    fun verify() {
        if (busy || code.length != 6) return
        busy = true; error = null
        scope.launch {
            try {
                model.auth.verifyEmailOtp(email, code, link)
                onSuccess()
            } catch (e: CancellationException) { throw e } catch (e: AuthError) { error = e.text } finally { busy = false }
        }
    }

    fun back() {
        error = null; info = null
        if (step == EmailStep.OtpVerify) { step = EmailStep.EmailInput; code = "" } else step = if (link) EmailStep.EmailInput else EmailStep.Landing
    }
}

@Composable
fun rememberEmailFlow(model: AppModel, link: Boolean, onSuccess: () -> Unit): EmailFlowState {
    val scope = rememberCoroutineScope()
    val state = remember(model, link) { EmailFlowState(model, link, scope, onSuccess) }
    LaunchedEffect(state.countdown) {
        if (state.countdown > 0) { delay(1000); if (state.countdown > 0) state.countdown -= 1 }
    }
    return state
}

/** A dismissible banner, red for an error and green for a note. */
@Composable
fun StatusBanner(text: String, isError: Boolean, palette: WelcomePalette, onDismiss: () -> Unit) {
    val tint = if (isError) palette.danger else palette.success
    Row(
        Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.tile)).background(tint.copy(alpha = if (palette.isLight) 0.09f else 0.15f))
            .border(1.dp, tint.copy(alpha = 0.32f), ContinuousShape(VibeRadius.tile)).padding(horizontal = 14.dp, vertical = 11.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top,
    ) {
        Icon(requireNotNull(VibeIcons.sf(if (isError) "exclamationmark.triangle.fill" else "checkmark.circle.fill")), null, tint = tint, modifier = Modifier.padding(top = 1.dp).size(15.dp))
        Text(text, Modifier.weight(1f), style = VibeType.footnote, color = palette.foreground)
        Icon(requireNotNull(VibeIcons.sf("xmark")), null, tint = palette.muted, modifier = Modifier.size(11.dp).clickable(onClick = onDismiss))
    }
}

@Composable
private fun SubmitButton(label: String, enabled: Boolean, busy: Boolean, palette: WelcomePalette, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth().height(52.dp).clip(CircleShape).background(if (enabled) palette.submitFill else palette.submitFill.copy(alpha = 0.35f))
            .pillClickable(enabled = enabled && !busy, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (busy) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = palette.submitForeground)
            Text(label, style = VibeType.system(16f, FontWeight.SemiBold), color = palette.submitForeground)
        }
    }
}

/** Step 2: the address. */
@Composable
fun EmailInputStep(flow: EmailFlowState, palette: WelcomePalette, title: String, blurb: String) {
    val focus = remember { FocusRequester() }
    var focused by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        Spacer(Modifier.height(2.dp))
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = VibeType.system(26f, FontWeight.SemiBold), color = palette.foreground)
            Text(blurb, style = VibeType.subheadline, color = palette.muted)
        }
        flow.error?.let { StatusBanner(it, true, palette) { flow.error = null } }
        BasicTextField(
            value = flow.email, onValueChange = { flow.email = it }, enabled = !flow.busy, singleLine = true,
            textStyle = VibeType.system(16f).copy(color = palette.foreground), cursorBrush = SolidColor(palette.accent),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Go, autoCorrectEnabled = false),
            keyboardActions = KeyboardActions(onGo = { if (flow.canSend) flow.send { "" } }),
            modifier = Modifier.fillMaxWidth().height(54.dp).clip(CircleShape).background(palette.emailFill)
                .border(if (focused) 1.5.dp else 1.dp, if (focused) palette.accent else palette.outline, CircleShape)
                .focusRequester(focus).onFocusChanged { focused = it.isFocused },
            decorationBox = { inner ->
                Box(Modifier.padding(horizontal = 18.dp), contentAlignment = Alignment.CenterStart) {
                    if (flow.email.isEmpty()) Text(stringResource(R.string.ac_email_pill), style = VibeType.system(16f), color = palette.emailPlaceholder)
                    inner()
                }
            },
        )
        val sentText = stringResource(R.string.ac_code_sent, "%s")
        SubmitButton(stringResource(R.string.ac_continue_email), flow.canSend, flow.busy, palette) { flow.send { sentText.replace("%s", it) } }
    }
}

/** Step 3: the 6-digit code. */
@Composable
fun OtpStep(flow: EmailFlowState, palette: WelcomePalette, submitLabel: String) {
    val sentText = stringResource(R.string.ac_code_sent, "%s")
    Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        Spacer(Modifier.height(2.dp))
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.ac_check_email), style = VibeType.system(26f, FontWeight.SemiBold), color = palette.foreground)
            Text(stringResource(R.string.ac_otp_blurb), style = VibeType.subheadline, color = palette.muted)
        }
        flow.error?.let { StatusBanner(it, true, palette) { flow.error = null } }
        flow.info?.let { StatusBanner(it, false, palette) { flow.info = null } }
        Row(
            Modifier.clip(CircleShape).background(palette.subtle).border(1.dp, palette.outline, CircleShape).padding(horizontal = 14.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(flow.email.trim(), style = VibeType.footnote.copy(fontWeight = FontWeight.Medium), color = palette.foreground, maxLines = 1)
            Icon(requireNotNull(VibeIcons.sf("pencil")), null, tint = palette.accent, modifier = Modifier.size(13.dp).clickable { flow.back() })
        }
        OtpBoxes(flow, palette)
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.ac_no_code), style = VibeType.system(13f), color = palette.muted)
            if (flow.countdown > 0) Text(stringResource(R.string.ac_resend_count, flow.countdown), style = VibeType.footnote.copy(fontWeight = FontWeight.Medium, fontFeatureSettings = VibeFonts.TABULAR_DIGITS), color = palette.muted)
            else Text(stringResource(R.string.ac_resend), style = VibeType.system(13f, FontWeight.SemiBold), color = palette.accent, modifier = Modifier.clickable(enabled = !flow.busy) { flow.send { sentText.replace("%s", it) } })
        }
        SubmitButton(submitLabel, flow.code.length == 6, flow.busy, palette) { flow.verify() }
    }
}

@Composable
private fun OtpBoxes(flow: EmailFlowState, palette: WelcomePalette) {
    val focus = remember { FocusRequester() }
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    var focused by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val digits = flow.code.take(6)
    Box(Modifier.fillMaxWidth()) {
        // The real field is invisible and takes the typing (and the one-time-code suggestion); the boxes only show it.
        BasicTextField(
            value = flow.code,
            onValueChange = { next -> val cleaned = next.filter(Char::isDigit).take(6); flow.code = cleaned; if (cleaned.length == 6) flow.verify() },
            enabled = !flow.busy, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, imeAction = ImeAction.Done),
            textStyle = TextStyle(color = Color.Transparent), cursorBrush = SolidColor(Color.Transparent),
            modifier = Modifier.fillMaxWidth().height(54.dp).alpha(0.02f).focusRequester(focus).onFocusChanged { focused = it.isFocused },
        )
        Row(Modifier.fillMaxWidth().clickable(indication = null, interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }) {
            // The field keeps focus after the keyboard is dismissed, so asking for focus alone does not bring it back.
            focus.requestFocus(); keyboard?.show()
        }, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (i in 0 until 6) {
                val active = focused && (i == digits.length || (digits.length == 6 && i == 5))
                Box(
                    Modifier.weight(1f).height(54.dp).clip(ContinuousShape(VibeRadius.tile)).background(palette.emailFill)
                        .border(BorderStroke(if (active) 1.5.dp else 1.dp, if (active) palette.accent else palette.outline), ContinuousShape(VibeRadius.tile)),
                    contentAlignment = Alignment.Center,
                ) { Text(if (i < digits.length) digits[i].toString() else "", style = VibeType.title3.copy(fontWeight = FontWeight.SemiBold, fontFamily = VibeFonts.mono), color = palette.foreground, textAlign = TextAlign.Center) }
            }
        }
    }
}
