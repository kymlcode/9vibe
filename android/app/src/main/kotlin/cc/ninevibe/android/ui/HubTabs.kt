package cc.ninevibe.android.ui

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
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.VibeShadows
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.desktop.DesktopScreen
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.CanvasRules
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.store.Computer

/** A `.buttonStyle(.borderedProminent)` button tinted with the accent: white label, 104 wide at least. */
@Composable
private fun ProminentButton(text: String, onClick: () -> Unit) {
    val c = Hub.colors
    Box(
        Modifier.widthIn(min = 104.dp).clip(ContinuousShape(10.dp)).background(c.accent).clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) { Text(text, style = VibeType.body.with(Color.White), maxLines = 1) }
}

/**
 * Why a computer is not usable yet, in the place its content would be (the desktop tab's states on the iPhone): the loader, the approval
 * card with its bar, the failure with its way out. The column is centred with 16 between its parts.
 */
@Composable
internal fun ComputerStateView(model: AppModel, computer: Computer, session: ComputerSession?, onPairAgain: (Computer) -> Unit, loading: LoadingKind = LoadingKind.Computer(displayName(computer))) {
    val c = Hub.colors
    val sec = secondaryLabel(c.isLight)
    val phase = session?.phase ?: Phase.Idle
    Column(Modifier.fillMaxSize().padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
        when {
            phase == Phase.Connecting || (phase is Phase.Failed && session?.reconnecting == true) ->
                PatientLoading(if (phase == Phase.Connecting) loading else LoadingKind.Reconnecting)
            phase == Phase.AwaitingApproval -> {
                SfIcon("lock.shield", 40f, c.accent)
                Text(stringResource(R.string.hub_awaiting_title), style = VibeType.headline.with(c.foreground))
                session?.let { Text(CalmStatus.deviceCode(it.deviceId), style = VibeType.title3.with(c.foreground, mono = true)) }
                CalmProgressTrack(Modifier.widthIn(max = 200.dp), height = 3.5.dp, ink = c.accent)
            }
            session == null -> {
                SfIcon("display", 42f, sec)
                Text(stringResource(R.string.hubp_connect_to, displayName(computer)), style = VibeType.subheadline.with(sec))
                ProminentButton(stringResource(R.string.hub_connect)) { model.connect(computer) }
            }
            else -> {
                SfIcon("display", 40f, c.muted)
                Text(displayName(computer), style = VibeType.headline.with(c.foreground))
                if (phase is Phase.Failed) Text(failureText(phase.failure), style = VibeType.subheadline.with(sec), textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 4.dp))
                else Text(stringResource(R.string.hubp_not_connected), style = VibeType.subheadline.with(sec))
                if (phase is Phase.Failed && phase.failure.needsPairing) ProminentButton(stringResource(R.string.pair_again)) { onPairAgain(computer) }
                else ProminentButton(stringResource(R.string.hub_reconnect)) { model.connect(computer) }
            }
        }
    }
}

/** The remote desktop of the primary computer, with the strip that switches computers (the iPhone's `desktopTab`). */
@Composable
internal fun DesktopTab(model: AppModel, onAdd: () -> Unit, onPairAgain: (Computer) -> Unit) {
    val computer = model.active ?: model.computers.firstOrNull()
    if (!model.canUseConnectedFeatures) {
        Column(Modifier.fillMaxSize()) { HubTopBar(model, onAdd, showSessionActions = false); DesktopBrowseGate(model, onAdd) }
        return
    }
    if (computer == null) {
        Column(Modifier.fillMaxSize()) { HubTopBar(model, onAdd, showSessionActions = false); cc.ninevibe.android.account.EmptyComputersView(model) }
        return
    }
    val session = model.session(computer.id)
    LaunchedEffect(computer.id, session == null) { if (session == null) model.activate(computer) }
    if (session != null) {
        val phase = session.phase
        // The desktop stays up while the relay comes back if a direct connection carries it or a picture is on the screen (as on iOS).
        val keep = CanvasRules.desktopStaysUp(phase, session.reconnecting, session.directLive, session.desktop.hasCachedFrame)
        if (phase == Phase.Connected || keep) {
            Column(Modifier.fillMaxSize().statusBarsPadding()) {
                if (model.computers.size > 1) ComputerSwitchStrip(model)
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    cc.ninevibe.android.look.KeepsLeftToRight { DesktopScreen(session.desktop, connected = session.hasDesktopConnection, computerKey = computer.id) }
                }
                Spacer(Modifier.height(64.dp))
            }
            return
        }
    }
    Column(Modifier.fillMaxSize()) {
        HubTopBar(model, onAdd, showSessionActions = false)
        if (model.computers.size > 1) ComputerSwitchStrip(model)
        Box(Modifier.weight(1f).fillMaxWidth()) { ComputerStateView(model, computer, session, onPairAgain) }
        Spacer(Modifier.height(72.dp))
    }
}

/** One capsule per computer, the active one in the accent colour (`desktopComputerSwitchStrip`). */
@Composable
private fun ComputerSwitchStrip(model: AppModel) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        model.computers.forEach { comp ->
            val active = comp.id == (model.active ?: model.computers.first()).id
            val fg = if (active) Color.White else c.foreground
            Row(
                Modifier.clip(CircleShape).background(if (active) c.accent else c.elevated).then(if (active) Modifier else Modifier.border(1.dp, c.border, CircleShape))
                    .clickable { model.activate(comp) }.padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                StatusDot(CalmStatus.tone(model.session(comp.id)), 7.dp)
                Text(displayName(comp), style = VibeType.caption.with(fg, if (active) FontWeight.SemiBold else FontWeight.Medium), maxLines = 1)
            }
        }
    }
}

/** What the desktop tab shows to someone who is not signed in (`desktopBrowseGateView`). */
@Composable
private fun DesktopBrowseGate(model: AppModel, onAdd: () -> Unit) {
    val c = Hub.colors
    val card = ContinuousShape(22.dp)
    val reason = stringResource(R.string.hubp_gate_reason)
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 108.dp),
        verticalArrangement = Arrangement.spacedBy(26.dp), horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        HostLinkIllustration(Modifier.padding(top = 20.dp))
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.hubp_gate_title), style = ts(24f, c.foreground, FontWeight.SemiBold).copy(letterSpacing = (-0.4).sp), textAlign = TextAlign.Center)
            Text(stringResource(R.string.hubp_gate_body), style = VibeType.subheadline.with(c.muted), textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 290.dp))
        }
        Row(
            Modifier.fillMaxWidth().height(52.dp).vibeShadow(cc.ninevibe.android.design.VibeShadowSpec(Color.Black.copy(alpha = 0.08f), Color.Transparent, 10.dp, y = 4.dp), c.isLight, CircleShape)
                .clip(CircleShape).background(c.foreground).clickable {
                    model.requireSignIn(reason) { if (model.computers.isEmpty()) onAdd() }
                },
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        ) {
            Text(stringResource(R.string.hubp_gate_signin), style = ts(16f, c.background, FontWeight.SemiBold))
            SfIcon("arrow.right", 14f, c.background)
        }
        Row(
            Modifier.fillMaxWidth().vibeShadow(VibeShadows.card, c.isLight, card)
                .clip(card).background(c.elevated).border(0.6.dp, c.border.copy(alpha = if (c.isLight) 0.55f else 0.72f), card).padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(Modifier.height(22.dp).widthIn(min = 22.dp), contentAlignment = Alignment.Center) { SfIcon("display", 14.5f, c.foreground.copy(alpha = 0.75f)) }
            Text(stringResource(R.string.hubp_gate_feature), style = VibeType.footnote.with(c.foreground.copy(alpha = 0.88f)), modifier = Modifier.weight(1f))
        }
    }
}
