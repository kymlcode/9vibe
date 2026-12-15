package cc.ninevibe.android.account

import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.TaoHorizontal
import cc.ninevibe.android.design.ContinuousShape
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.account.hero.HeroStage
import cc.ninevibe.android.account.hero.LoginHero
import cc.ninevibe.android.account.hero.LoginHeroController
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.auth.AuthProviderKind

internal enum class LegalDocument { Terms, Privacy }

/**
 * The welcome page: the first screen of a person who is not signed in (with "Skip"), and the sign-in gate that opens over the app when
 * something needs an account (with a close button and the reason). Landing with the animation, then the address, then the 6-digit code.
 * Sign-in with Apple is left out on Android (docs/android-app.md, A11).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WelcomeAuthScreen(model: AppModel, gate: Boolean, reason: String?) {
    val c = Hub.colors
    val palette = remember(c.isLight) { WelcomePalette(c.isLight) }
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val flow = rememberEmailFlow(model, link = false) { /* the account change closes the gate (AppModel.completePostAuthTransition) */ }
    var legal by remember { mutableStateOf<LegalDocument?>(null) }
    val hero = remember { LoginHeroController() }
    var stageTop by remember { mutableFloatStateOf(0f) }
    var stageBottom by remember { mutableFloatStateOf(0f) }
    var originX by remember { mutableFloatStateOf(0f) }
    var originY by remember { mutableFloatStateOf(0f) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    val reduceMotion = remember { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
    val oauthBusy = model.oauthBusyProvider
    val working = flow.busy || oauthBusy != null
    val shownError = errorMessage ?: model.oauthMessage

    LaunchedEffect(Unit) { model.auth.loadProviders() }
    BackHandler(enabled = flow.step != EmailStep.Landing || gate) {
        if (flow.step != EmailStep.Landing) flow.back() else { model.cancelOAuth(); model.dismissAuthSheet() }
    }

    Box(Modifier.fillMaxSize().background(palette.background)) {
        if (flow.step == EmailStep.Landing) {
            LoginHero(hero, palette.isLight, isActive = true, reduceMotion = reduceMotion, stageTopDp = stageTop / density, stageBottomDp = stageBottom / density, modifier = Modifier.fillMaxSize())
        }
        Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().imePadding()) {
            TopBar(model, gate, flow, palette)
            when (flow.step) {
                EmailStep.Landing -> Column(Modifier.weight(1f)) {
                    // The free part of the screen: the animation lives here, and a finger on it plays with it.
                    Box(
                        Modifier.weight(1f).fillMaxWidth().heightIn(min = 200.dp)
                            .onGloballyPositioned { pos ->
                                val p = pos.positionInRoot(); originX = p.x; originY = p.y
                                stageTop = p.y; stageBottom = p.y + pos.size.height
                            }
                            .pointerInput(Unit) {
                                awaitEachGesture {
                                    val down = awaitFirstDown()
                                    hero.send(HeroStage.Pointer.Down, (originX + down.position.x) / density.toDouble(), (originY + down.position.y) / density.toDouble())
                                    var last = down.position
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val change = event.changes.firstOrNull() ?: break
                                        last = change.position
                                        if (!change.pressed) break
                                        hero.send(HeroStage.Pointer.Move, (originX + last.x) / density.toDouble(), (originY + last.y) / density.toDouble())
                                    }
                                    hero.send(HeroStage.Pointer.Up, (originX + last.x) / density.toDouble(), (originY + last.y) / density.toDouble())
                                }
                            },
                    )
                    Column(Modifier.padding(bottom = 16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(stringResource(R.string.ac_welcome_tagline), style = VibeType.system(14.5f, FontWeight.Medium), color = palette.muted, textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 24.dp))
                        if (gate && !reason.isNullOrEmpty()) {
                            Row(
                                Modifier.padding(horizontal = 24.dp).clip(CircleShape).background(palette.subtle).border(0.8.dp, palette.outline, CircleShape).padding(horizontal = 14.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Icon(requireNotNull(VibeIcons.sf("lock.shield")), null, tint = palette.accent, modifier = Modifier.size(13.dp))
                                Text(reason, style = VibeType.system(13f, FontWeight.Medium), color = palette.muted, textAlign = TextAlign.Center)
                            }
                        }
                    }
                    Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(11.dp)) {
                        shownError?.let { StatusBanner(it, true, palette) { errorMessage = null; model.oauthMessage = null } }
                        ProviderPill(AuthProviderKind.Google, stringResource(R.string.ac_continue_google), oauthBusy == AuthProviderKind.Google, working, palette) {
                            errorMessage = null
                            model.startOAuth(AuthProviderKind.Google, link = false) { openInCustomTab(context, it) }
                        }
                        ProviderPill(AuthProviderKind.Github, stringResource(R.string.ac_continue_github), oauthBusy == AuthProviderKind.Github, working, palette) {
                            errorMessage = null
                            model.startOAuth(AuthProviderKind.Github, link = false) { openInCustomTab(context, it) }
                        }
                        if (oauthBusy != null) {
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                                Text(stringResource(R.string.ac_oauth_wait), style = VibeType.system(12f), color = palette.muted)
                                Text(stringResource(R.string.ac_oauth_cancel), style = VibeType.system(12f, FontWeight.SemiBold), color = palette.accent, modifier = Modifier.padding(start = 8.dp).clickable { model.cancelOAuth() })
                            }
                        }
                        Box(
                            Modifier.fillMaxWidth().height(52.dp).clip(CircleShape).background(palette.emailFill).border(1.dp, palette.outline, CircleShape)
                                .alpha(if (working) 0.55f else 1f).pillClickable(enabled = !working) { errorMessage = null; flow.error = null; flow.info = null; flow.step = EmailStep.EmailInput },
                            contentAlignment = Alignment.Center,
                        ) { Text(stringResource(R.string.ac_email_pill), style = VibeType.system(16f), color = palette.emailPlaceholder) }
                        TermsFooter(palette) { legal = it }
                    }
                }
                EmailStep.EmailInput -> Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                    EmailInputStep(flow, palette, stringResource(R.string.ac_sign_in_email), stringResource(R.string.ac_email_blurb))
                    Spacer(Modifier.height(32.dp))
                }
                EmailStep.OtpVerify -> Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                    OtpStep(flow, palette, stringResource(R.string.ac_continue))
                    Spacer(Modifier.height(32.dp))
                }
            }
        }
    }
    legal?.let { doc ->
        ModalBottomSheet(onDismissRequest = { legal = null }, containerColor = c.background) { LegalSheet(doc, c) { legal = null } }
    }
}

@Composable
private fun TopBar(model: AppModel, gate: Boolean, flow: EmailFlowState, palette: WelcomePalette) {
    Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 10.dp, bottom = 8.dp), contentAlignment = Alignment.Center) {
        TaoHorizontal(palette.isLight, 30.dp)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            if (flow.step != EmailStep.Landing) {
                Icon(requireNotNull(VibeIcons.sf("chevron.left")), stringResource(R.string.ac_back), tint = palette.foreground, modifier = Modifier.size(36.dp).clickable { flow.back() }.padding(9.dp))
            } else if (gate) {
                Icon(requireNotNull(VibeIcons.sf("xmark")), stringResource(R.string.ac_close), tint = palette.muted, modifier = Modifier.size(36.dp).clip(CircleShape).background(palette.subtle).clickable { model.cancelOAuth(); model.dismissAuthSheet() }.padding(10.dp))
            }
            Spacer(Modifier.weight(1f))
            if (!gate && flow.step == EmailStep.Landing) {
                Text(stringResource(R.string.ac_skip), style = VibeType.system(15f, FontWeight.Medium), color = palette.muted, modifier = Modifier.clip(ContinuousShape(18.dp)).clickable { model.cancelOAuth(); model.skipAuthOnboarding() }.padding(horizontal = 12.dp, vertical = 8.dp))
            }
        }
    }
}

@Composable
private fun ProviderPill(provider: AuthProviderKind, title: String, busy: Boolean, working: Boolean, palette: WelcomePalette, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth().height(52.dp).vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.05f), Color.Transparent, 4.dp, y = 1.5.dp), palette.isLight, CircleShape)
            .clip(CircleShape).background(palette.pillFill).border(if (palette.isLight) 1.dp else 0.dp, palette.pillBorder, CircleShape)
            .alpha(if (working && !busy) 0.55f else 1f).pillClickable(enabled = !working, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = palette.pillForeground)
            else AuthProviderGlyph(provider, 19.dp, tint = palette.pillForeground)
            Text(title, style = VibeType.system(16f, FontWeight.Medium), color = palette.pillForeground)
        }
    }
}

/** One sentence with the two links inside, so each language puts them where its grammar wants them. */
@Composable
private fun TermsFooter(palette: WelcomePalette, open: (LegalDocument) -> Unit) {
    val sentence = stringResource(R.string.ac_terms_sentence)
    val text = remember(sentence, palette) {
        buildAnnotatedString {
            val link = Regex("\\[([^\\]]+)]\\(tao-legal://(terms|privacy)\\)")
            var at = 0
            for (m in link.findAll(sentence)) {
                append(sentence.substring(at, m.range.first))
                val doc = if (m.groupValues[2] == "terms") LegalDocument.Terms else LegalDocument.Privacy
                withLink(LinkAnnotation.Clickable("legal-${m.groupValues[2]}", TextLinkStyles(SpanStyle(textDecoration = TextDecoration.Underline, color = palette.muted))) { open(doc) }) { append(m.groupValues[1]) }
                at = m.range.last + 1
            }
            append(sentence.substring(at))
        }
    }
    Text(text, style = VibeType.system(11.5f), color = palette.muted, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 0.dp).padding(top = 8.dp))
}

@Composable
internal fun LegalSheet(doc: LegalDocument, c: cc.ninevibe.android.ui.HubColors, close: () -> Unit) {
    val sections = if (doc == LegalDocument.Terms) listOf(
        R.string.ac_legal_service_h to R.string.ac_legal_service_b, R.string.ac_legal_acct_h to R.string.ac_legal_acct_b, R.string.ac_legal_use_h to R.string.ac_legal_use_b,
    ) else listOf(
        R.string.ac_legal_data_h to R.string.ac_legal_data_b, R.string.ac_legal_pair_h to R.string.ac_legal_pair_b, R.string.ac_legal_code_h to R.string.ac_legal_code_b,
    )
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp).navigationBarsPadding(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(if (doc == LegalDocument.Terms) R.string.ac_terms else R.string.ac_privacy), Modifier.weight(1f), style = VibeType.headline, color = c.foreground)
            Text(stringResource(R.string.ac_done), style = VibeType.body.copy(fontWeight = FontWeight.SemiBold), color = c.accent, modifier = Modifier.clickable(onClick = close).padding(8.dp))
        }
        sections.forEach { (h, b) ->
            Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.panel)).background(c.elevated).padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(h), style = VibeType.headline, color = c.foreground)
                Text(stringResource(b), style = VibeType.subheadline, color = c.muted)
            }
        }
    }
}
