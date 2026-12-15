package cc.ninevibe.android.desktop

import cc.ninevibe.android.design.ContinuousShape
import android.graphics.SurfaceTexture
import android.view.HapticFeedbackConstants
import android.view.Surface
import android.view.TextureView
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.foundation.Image
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints
import kotlin.math.roundToInt
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import cc.ninevibe.android.R
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.CalmProgressTrack
import cc.ninevibe.android.ui.MenuItem
import cc.ninevibe.android.ui.MenuSection
import cc.ninevibe.android.ui.MenuSpec
import cc.ninevibe.android.ui.VibeMenuSheet
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.ToolsIcons
import cc.ninevibe.android.design.ToolsProminentButton
import cc.ninevibe.android.design.ToolsSegmented
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.VibeMaterial
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeShadows
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.monospaced
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.design.vibeShadow
import androidx.compose.ui.unit.Dp
import cc.ninevibe.android.look.FoldLayoutPolicy
import cc.ninevibe.android.look.LocalFoldState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.ReadOnlyComposable
import cc.ninevibe.transport.DesktopControls
import cc.ninevibe.transport.DirectPath
import cc.ninevibe.transport.DesktopRect
import cc.ninevibe.transport.DesktopWindow
import cc.ninevibe.transport.DesktopZoom
import cc.ninevibe.transport.LongPressDrag
import cc.ninevibe.transport.Modifier as Key
import cc.ninevibe.transport.PointerAcceleration
import cc.ninevibe.transport.RemoteDesktopSession
import cc.ninevibe.transport.RemoteDesktopSession.MomentumPhase
import cc.ninevibe.transport.RemoteDesktopSession.ScrollPhase
import cc.ninevibe.transport.ScreenMapping
import cc.ninevibe.transport.ScrollMomentum
import cc.ninevibe.transport.TapSequencer
import cc.ninevibe.transport.TouchPolicy
import cc.ninevibe.transport.TrackpadScrollEngine
import cc.ninevibe.transport.TwoFingerGesture
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.exp
import kotlin.math.hypot

private fun nowSeconds() = android.os.SystemClock.uptimeMillis() / 1000.0

/** The chrome of the remote desktop follows the app's look, as on the iPhone. */
internal object Tone {
    val background: Color @Composable @ReadOnlyComposable get() = Hub.colors.background
    val surface: Color @Composable @ReadOnlyComposable get() = Hub.colors.surface
    val elevated: Color @Composable @ReadOnlyComposable get() = Hub.colors.elevated
    val border: Color @Composable @ReadOnlyComposable get() = Hub.colors.border
    val foreground: Color @Composable @ReadOnlyComposable get() = Hub.colors.foreground
    val muted: Color @Composable @ReadOnlyComposable get() = Hub.colors.muted
    val accent: Color @Composable @ReadOnlyComposable get() = Hub.colors.accent
}

/** One request to move the picture: to a part of the computer's screen (percent), or back to the whole screen. */
private sealed class Reveal {
    data class Target(val rect: DesktopRect?, val x: Double, val y: Double) : Reveal()
    data class Typing(val rect: DesktopRect) : Reveal()
    data class Window(val rect: DesktopRect) : Reveal()
    object Fit : Reveal()
    object Fill : Reveal()
}

/** The screen's own UI state, shared by the inline view and the maximised one. */
private class DesktopUi {
    var keyboard by mutableStateOf(false)
    var landscape by mutableStateOf(false)
    /** True while the page is split across the hinge of a half-open folding phone (laptop posture). */
    var flex by mutableStateOf(false)
    var immersive by mutableStateOf(false)
    var reveal by mutableStateOf<Reveal?>(null)
    var revealSerial by mutableIntStateOf(0)
    var zoomedIn by mutableStateOf(false)
    var typingZoomed = false
    var sheet by mutableStateOf<Sheet?>(null)
    var composing by mutableStateOf("")
    fun request(r: Reveal) { reveal = r; revealSerial++ }
    enum class Sheet { Quality, More, Windows }
}

/**
 * The computer's screen, built like the iPhone app's remote desktop: a top bar (pointer mode, clarity, more,
 * maximise, keyboard), the picture (touchpad or direct pointer, pinch zoom, two-finger scroll with momentum), the key
 * row while the keyboard is up, a rail in landscape, and a maximised mode. `connected` says whether the computer's
 * connection is admitted; the stream follows it.
 */
@Composable
fun DesktopScreen(model: RemoteDesktopModel, connected: Boolean, computerKey: String, flexAllowed: Boolean = true) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val view = LocalView.current
    remember(computerKey) { model.settings = DesktopSettings(context.getSharedPreferences("settings", 0), computerKey); 0 }
    var visible by remember { mutableStateOf(lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) }
    var viewWidthDp by remember { mutableFloatStateOf(0f) }
    val ui = remember { DesktopUi() }

    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, e ->
            when (e) {
                Lifecycle.Event.ON_START -> visible = true
                Lifecycle.Event.ON_STOP -> { visible = false; model.controls.handle(DesktopControls.Event.AppLeftForeground) }
                else -> {}
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer); model.hidden(); view.keepScreenOn = false }
    }
    LaunchedEffect(connected, visible, viewWidthDp) {
        when {
            !connected -> { model.connectionLost(); model.controls.handle(DesktopControls.Event.ConnectionChanged) }
            !visible -> model.pause()
            viewWidthDp > 0 -> model.start(viewWidthDp.toDouble(), density.density.toDouble())
        }
    }
    // The phone stays awake while the picture is up, as on the iPhone.
    LaunchedEffect(visible, connected) { view.keepScreenOn = visible && connected }
    LaunchedEffect(model.state) {
        while (model.state == RemoteDesktopSession.State.Streaming) { model.refreshStats(); delay(1000) }
    }
    // Start watchdog: ask again when nothing started or the stream is on an old connection (0.22, 0.65, 1.3, 2.2 s), then every 2.5 s while shown.
    LaunchedEffect(connected, visible) {
        if (!connected || !visible) return@LaunchedEffect
        fun again() { if (model.needsStart() && viewWidthDp > 0) model.start(viewWidthDp.toDouble(), density.density.toDouble()) }
        for (gap in listOf(220L, 430L, 650L, 900L)) { delay(gap); again() }
        while (isActive) { delay(2500); again() }
    }
    LaunchedEffect(model.inputRejected) {
        if (model.inputRejected) { model.showToast(context.getString(R.string.dk_busy)); model.inputRejected = false }
    }
    // Typing follow: the computer says where somebody types while the keyboard is up and auto zoom is on.
    LaunchedEffect(ui.keyboard, model.autoZoom) { model.watchTyping(ui.keyboard && model.autoZoom) }
    // Many apps do not say where one types. It is where the last click went, if there was one: after 0.6 s without an answer, and when
    // the computer stops giving a place it did give.
    LaunchedEffect(ui.keyboard, model.autoZoom) {
        if (!(ui.keyboard && model.autoZoom)) return@LaunchedEffect
        delay(600)
        if (model.typingPlace == null) model.lastClickLine()?.let { ui.request(Reveal.Typing(it)) }
    }
    var hadPlace by remember { mutableStateOf(false) }
    LaunchedEffect(model.typingPlace) {
        val place = model.typingPlace
        val before = hadPlace
        hadPlace = place != null
        if (place != null) ui.request(Reveal.Typing(place.rect))
        else if (before && ui.keyboard && model.autoZoom) model.lastClickLine()?.let { ui.request(Reveal.Typing(it)) }
        else if (ui.typingZoomed) { ui.typingZoomed = false; ui.request(Reveal.Fit) }
    }
    LaunchedEffect(model.withheld) {
        val w = model.withheld ?: return@LaunchedEffect
        model.withheld = null
        ui.request(Reveal.Target(w.target, w.x, w.y))
        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        val settings = model.settings
        if (settings != null && settings.zoomHints < 3) {
            settings.zoomHints = settings.zoomHints + 1
            model.showToast(context.getString(R.string.dk_zoom_hint))
        }
    }

    val retry = { if (viewWidthDp > 0) model.retry(viewWidthDp.toDouble(), density.density.toDouble()) }
    if (ui.immersive) {
        Box(Modifier.fillMaxSize().background(Tone.background))
        Dialog(onDismissRequest = { ui.immersive = false; ui.request(Reveal.Fit) },
            properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
            val window = (LocalView.current.parent as? DialogWindowProvider)?.window
            DisposableEffect(window) {
                window?.let {
                    WindowCompat.setDecorFitsSystemWindows(it, false)
                    WindowInsetsControllerCompat(it, it.decorView).apply {
                        hide(WindowInsetsCompat.Type.systemBars())
                        systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                    }
                }
                onDispose {}
            }
            DesktopBody(model, ui, connected, flexAllowed, onWidth = { viewWidthDp = it }, retry = retry)
        }
    } else {
        DesktopBody(model, ui, connected, flexAllowed, onWidth = { viewWidthDp = it }, retry = retry)
    }
    if (ui.keyboard && !ui.immersive && !ui.landscape && !ui.flex) HiddenKeyboard(model, ui)
    Sheets(model, ui)
}

@Composable
private fun DesktopBody(model: RemoteDesktopModel, ui: DesktopUi, connected: Boolean, flexAllowed: Boolean, onWidth: (Float) -> Unit, retry: () -> Unit) {
    val density = LocalDensity.current
    val fold = LocalFoldState.current
    BoxWithConstraints(Modifier.fillMaxSize().background(Tone.background)) {
        val landscape = maxWidth > maxHeight && maxWidth >= 520.dp
        val flex = flexAllowed && !ui.immersive && !landscape &&
            FoldLayoutPolicy.resolve(fold.isFoldHardware, fold.status, maxWidth.value, maxHeight.value, true).isFlexLaptopMode
        SideEffect { ui.flex = flex }
        val sideWidth = (maxWidth * 0.47f).coerceIn(352.dp, 396.dp)
        LaunchedEffect(landscape, flex) { ui.landscape = landscape; delay(240); ui.request(if (ui.immersive) Reveal.Fill else Reveal.Fit) }
        // The side keyboard opening or closing changes the picture's room: fit again.
        LaunchedEffect(ui.keyboard && landscape) { delay(220); if (!ui.typingZoomed) ui.request(if (ui.immersive) Reveal.Fill else Reveal.Fit) }
        val topBar = !landscape && !ui.immersive
        val keyRow = ui.keyboard && !ui.immersive && !landscape
        if (flex) {
            // Laptop posture: the computer's screen above the crease; the bar, the trackpad (or the keyboard) below it.
            val streaming = model.state == RemoteDesktopSession.State.Streaming
            val tier = model.activeTier ?: model.quality.fixedTier
            FlexSplitContainer(
                title = stringResource(R.string.hub_tab_desktop), subtitle = tierBadge(tier),
                upper = {
                    BoxWithConstraints(Modifier.fillMaxSize()) {
                        val wPx = constraints.maxWidth.toFloat()
                        val hPx = constraints.maxHeight.toFloat()
                        LaunchedEffect(wPx) { onWidth(wPx / density.density) }
                        ScreenLayer(model, ui, connected, wPx, hPx, retry)
                    }
                },
                lower = {
                    Column(Modifier.fillMaxSize().background(Tone.background)) {
                        TopBar(model, ui)
                        if (ui.keyboard) LandscapeKeyboard(model, Modifier.fillMaxWidth().weight(1f)) { ui.keyboard = false }
                        else Box(Modifier.weight(1f)) { FlexTrackpadDeck(model, streaming, ui.keyboard) { ui.keyboard = !ui.keyboard } }
                    }
                },
            )
            return@BoxWithConstraints
        }
        Column(Modifier.fillMaxSize()) {
            if (topBar) TopBar(model, ui)
            Row(Modifier.weight(1f).fillMaxWidth()) {
                BoxWithConstraints(Modifier.weight(1f).fillMaxHeight()) {
                    val wPx = constraints.maxWidth.toFloat()
                    val hPx = constraints.maxHeight.toFloat()
                    LaunchedEffect(wPx) { onWidth(wPx / density.density) }
                    ScreenLayer(model, ui, connected, wPx, hPx, retry)
                }
                if (landscape && !ui.immersive) {
                    if (ui.keyboard) LandscapeKeyboard(model, Modifier.width(sideWidth)) { ui.keyboard = false }
                    else Box(Modifier.fillMaxHeight(), contentAlignment = Alignment.Center) { LandscapeRail(model, ui) }
                }
            }
            if (keyRow) KeyRow(model)
        }
        if (ui.immersive) RestoreButton(ui)
    }
}

// MARK: - Top bar and rail

@Composable
private fun TopBar(model: RemoteDesktopModel, ui: DesktopUi) {
    Column(Modifier.fillMaxWidth().background(Tone.surface)) {
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            // The segmented picker takes up to 170 and gives way to the other items on a narrow phone, as it does on the iPhone.
            val pickerMax = minOf(170.dp, maxWidth - 218.dp).coerceAtLeast(100.dp)
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.CenterVertically) {
                val pointerMode = stringResource(R.string.dk_pointer_mode)
                ToolsSegmented(listOf(stringResource(R.string.dk_touchpad), stringResource(R.string.dk_direct)), if (model.touchpad) 0 else 1,
                    { model.chooseTouchpad(it == 0) }, Modifier.widthIn(max = pickerMax).semantics { contentDescription = pointerMode }.testTag("desktop-mode"))
                ArmedBadge(model, compact = false)
                Spacer(Modifier.weight(1f))
                QualityButton(model, compact = false) { ui.sheet = DesktopUi.Sheet.Quality }
                MoreButton(model, 30.dp) { ui.sheet = DesktopUi.Sheet.More }
                BarButton("arrow.up.left.and.arrow.down.right", stringResource(R.string.dk_maximise), "desktop-fit") { enterImmersive(model, ui) }
                BarButton(if (ui.keyboard) "keyboard.chevron.compact.down" else "keyboard", stringResource(R.string.dk_keyboard), "desktop-keyboard", active = ui.keyboard) { ui.keyboard = !ui.keyboard }
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(Tone.border))
    }
}

private fun enterImmersive(model: RemoteDesktopModel, ui: DesktopUi) {
    ui.keyboard = false
    ui.immersive = true
    ui.request(Reveal.Fill)
    model.controls.handle(DesktopControls.Event.KeyboardHidden)
}

/** The right-hand control rail of the landscape layout: a capsule of 36-point buttons, vertically centred (`landscapeRightControlRail`). */
@Composable
private fun LandscapeRail(model: RemoteDesktopModel, ui: DesktopUi) {
    val light = Hub.colors.isLight
    Column(Modifier.padding(end = 6.dp).width(48.dp)
        .vibeShadow(VibeShadows.popover, light, CircleShape)
        .background(Tone.elevated.copy(alpha = 0.95f), CircleShape)
        .border(1.dp, Tone.border, CircleShape)
        .padding(vertical = 9.dp).testTag("desktop-landscape-right-rail"),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val modeLabel = stringResource(R.string.dk_pointer_mode)
        Column(Modifier.size(36.dp).background(Tone.surface, CircleShape).border(0.8.dp, Tone.border, CircleShape)
            .plainClick(label = modeLabel) { model.chooseTouchpad(!model.touchpad) }.testTag("desktop-mode"),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically)) {
            SfIcon(if (model.touchpad) "cursorarrow.motionlines" else "hand.tap", 14f, Tone.foreground)
            Text(stringResource(if (model.touchpad) R.string.dk_pad else R.string.dk_direct), color = Tone.foreground,
                style = VibeType.system(8.5f, FontWeight.SemiBold), maxLines = 1)
        }
        ArmedBadge(model, compact = true)
        QualityButton(model, compact = true) { ui.sheet = DesktopUi.Sheet.Quality }
        MoreButton(model, 36.dp) { ui.sheet = DesktopUi.Sheet.More }
        RailButton("arrow.up.left.and.arrow.down.right", stringResource(R.string.dk_maximise), "desktop-fit") { enterImmersive(model, ui) }
        RailButton(if (ui.keyboard) "keyboard.chevron.compact.down" else "keyboard", stringResource(R.string.dk_keyboard), "desktop-keyboard", active = ui.keyboard) { ui.keyboard = !ui.keyboard }
    }
}

/** `railButton`: a 36-point circle; the active one is filled with the accent and white. */
@Composable
private fun RailButton(symbol: String, label: String, tag: String, active: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.size(36.dp).background(if (active) Tone.accent else Color.Transparent, CircleShape).plainClick(label = label, onClick = onClick).testTag(tag),
        contentAlignment = Alignment.Center) {
        SfIcon(symbol, 15.5f, if (active) Color.White else Tone.foreground.copy(alpha = 0.9f))
    }
}

/** `barButton`: a 30 by 34 hit area, the symbol in the accent while active. */
@Composable
private fun BarButton(symbol: String, label: String, tag: String, active: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.size(width = 30.dp, height = 34.dp).plainClick(label = label, onClick = onClick).testTag(tag), contentAlignment = Alignment.Center) {
        SfIcon(symbol, 15.5f, if (active) Tone.accent else Tone.foreground.copy(alpha = 0.9f))
    }
}

/** `moreMenu`: `display.2` with several monitors, else `ellipsis.circle`, 16 medium in a [width] by 34 box. */
@Composable
private fun MoreButton(model: RemoteDesktopModel, width: Dp, onClick: () -> Unit) {
    Box(Modifier.size(width = width, height = 34.dp).plainClick(label = stringResource(R.string.dk_more), onClick = onClick).testTag("desktop-more"), contentAlignment = Alignment.Center) {
        SfIcon(if (model.monitors.size > 1) "display.2" else "ellipsis.circle", 16f, Tone.foreground.copy(alpha = 0.9f))
    }
}

@Composable
private fun ArmedBadge(model: RemoteDesktopModel, compact: Boolean) {
    var armed by remember { mutableStateOf(emptyList<Key>()) }
    LaunchedEffect(Unit) { while (true) { armed = model.controls.armed(nowSeconds()); delay(200) } }
    if (armed.isEmpty()) return
    val symbols = armed.joinToString("") { symbol(it) }
    val label = stringResource(R.string.dk_modifier_armed)
    if (compact) {
        Box(Modifier.size(width = 34.dp, height = 22.dp).background(Tone.accent, CircleShape).testTag("desktop-armed").semantics { contentDescription = label },
            contentAlignment = Alignment.Center) {
            Text(symbols, color = Color.White, style = VibeType.system(11f, FontWeight.Bold), maxLines = 1)
        }
        return
    }
    Box(Modifier.background(Tone.accent, CircleShape).testTag("desktop-armed").semantics { contentDescription = label }
        .padding(horizontal = 9.dp, vertical = 4.dp)) {
        Text("$symbols…", color = Color.White, style = VibeType.system(15f, FontWeight.SemiBold))
    }
}

private fun symbol(m: Key) = when (m) { Key.Control -> "⌃"; Key.Command -> "⌘"; Key.Alt -> "⌥"; Key.Shift -> "⇧" }

@Composable
private fun tierShort(tier: RemoteDesktopSession.QualityTier?): String = when (tier) {
    RemoteDesktopSession.QualityTier.Ultra, null -> stringResource(R.string.quality_ultra)
    RemoteDesktopSession.QualityTier.High -> stringResource(R.string.quality_high)
    RemoteDesktopSession.QualityTier.Standard -> stringResource(R.string.quality_standard)
    RemoteDesktopSession.QualityTier.Smooth -> stringResource(R.string.quality_smooth)
}

private fun tierBadge(tier: RemoteDesktopSession.QualityTier?) = when (tier) {
    RemoteDesktopSession.QualityTier.Ultra, null -> "UHD"
    RemoteDesktopSession.QualityTier.High -> "HD"
    RemoteDesktopSession.QualityTier.Standard -> "SD"
    RemoteDesktopSession.QualityTier.Smooth -> "Low"
}

@Composable
private fun QualityButton(model: RemoteDesktopModel, compact: Boolean, onClick: () -> Unit) {
    val auto = model.quality == RemoteDesktopSession.QualityMode.Auto
    val tier = model.activeTier ?: model.quality.fixedTier
    val label = stringResource(R.string.dk_clarity)
    if (compact) {
        Column(Modifier.size(36.dp).background(Tone.surface, CircleShape).border(0.8.dp, Tone.border, CircleShape)
            .plainClick(label = label, onClick = onClick).padding(horizontal = 2.dp).testTag("desktop-quality"),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically)) {
            Text(tierBadge(tier), color = Tone.foreground, style = VibeType.system(10f, FontWeight.Bold), maxLines = 1)
            if (auto) Text(stringResource(R.string.quality_auto), color = Tone.accent, style = VibeType.system(7.5f, FontWeight.SemiBold), maxLines = 1)
        }
        return
    }
    val text = if (auto) stringResource(R.string.dk_auto_short, tierShort(tier)) else tierShort(tier)
    Row(Modifier.background(Tone.elevated, CircleShape).border(0.8.dp, Tone.border, CircleShape).plainClick(label = label, onClick = onClick)
        .padding(horizontal = 8.dp, vertical = 5.dp).testTag("desktop-quality"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        Text(text, color = Tone.foreground, style = VibeType.system(11f, FontWeight.SemiBold), maxLines = 1)
        SfIcon("chevron.down", 8f, Tone.muted)
    }
}

/** The way back from the maximised view: a 38-point circle at the top right that dims after a while and can be dragged. */
@Composable
private fun RestoreButton(ui: DesktopUi) {
    val light = Hub.colors.isLight
    var dimmed by remember { mutableStateOf(false) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    LaunchedEffect(dimmed, offset) { if (!dimmed) { delay(2200); dimmed = true } }
    val alpha = remember { Animatable(0.92f) }
    LaunchedEffect(dimmed) { alpha.animateTo(if (dimmed) 0.44f else 0.92f, tween(if (dimmed) 450 else 150)) }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val maxX = constraints.maxWidth.toFloat()
        val maxY = constraints.maxHeight.toFloat()
        val d = LocalDensity.current.density
        Box(Modifier.align(Alignment.TopEnd).padding(top = if (ui.landscape) 10.dp else 6.dp, end = 12.dp)
            .offset { IntOffset(offset.x.toInt(), offset.y.toInt()) }
            .alpha(alpha.value)
            .size(38.dp)
            .vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.16f), Color.Black.copy(alpha = 0.45f), 8.dp, y = 2.dp), light, CircleShape)
            .background(Tone.elevated.copy(alpha = if (light) 0.88f else 0.72f), CircleShape).border(1.dp, Tone.border, CircleShape)
            .pointerInput(Unit) {
                detectDragGestures(onDragStart = { dimmed = false }) { change, drag ->
                    change.consume()
                    offset = Offset((offset.x + drag.x).coerceIn(-(maxX - 68 * d), 0f), (offset.y + drag.y).coerceIn(0f, maxY - 68 * d))
                }
            }
            .plainClick(label = stringResource(R.string.dk_restore)) { ui.immersive = false; ui.request(Reveal.Fit) }
            .testTag("desktop-restore"), contentAlignment = Alignment.Center) {
            SfIcon("arrow.down.right.and.arrow.up.left", 15f, Tone.foreground)
        }
    }
}

// MARK: - The picture and what lies on it

@Composable
private fun ScreenLayer(model: RemoteDesktopModel, ui: DesktopUi, connected: Boolean, wPx: Float, hPx: Float, retry: () -> Unit) {
    Box(Modifier.fillMaxSize()) {
        val screen = model.screen
        val streaming = model.state == RemoteDesktopSession.State.Streaming
        if (screen != null) Picture(model, ui, screen.width.toFloat(), screen.height.toFloat(), wPx, hPx, controlling = streaming)
        if (model.showsStats && streaming) StatsReadout(model, Modifier.align(Alignment.TopStart).padding(8.dp))
        val notice = notice(model, connected)
        if (notice != null) NoticeOverlay(notice, retry)
        if (notice == null && !ui.immersive && screen?.inputControlAllowed == false) AccessibilityBanner(model, Modifier.align(Alignment.TopCenter))
        model.toast?.let { Pill(it, Modifier.align(Alignment.BottomCenter).padding(bottom = 70.dp).testTag("desktop-refused")) }
        val pause = model.videoPause
        if (pause != null && pause.reason != "user-stopped" && notice == null && streaming)
            Pill(stringResource(if (pause.retryIn == null) R.string.dk_image_mode else R.string.dk_image_mode_back),
                Modifier.align(Alignment.BottomStart).padding(12.dp).testTag("desktop-image-mode"), small = true, icon = "photo")
        if (ui.composing.isNotEmpty()) Pill(ui.composing, Modifier.align(Alignment.BottomCenter).padding(bottom = 64.dp).testTag("desktop-composing"), mono = true)
        if (ui.zoomedIn && notice == null && streaming) {
            Box(Modifier.align(Alignment.BottomEnd).padding(12.dp).size(38.dp)
                .background(Tone.elevated.copy(alpha = if (Hub.colors.isLight) 0.88f else 0.72f), CircleShape).border(0.8.dp, Tone.border, CircleShape)
                .plainClick(label = stringResource(R.string.dk_whole_screen)) { ui.request(if (ui.immersive) Reveal.Fill else Reveal.Fit) }
                .testTag("desktop-whole-screen"), contentAlignment = Alignment.Center) {
                SfIcon("arrow.down.right.and.arrow.up.left.rectangle", 15f, Tone.foreground)
            }
        }
    }
}
/** The capsules over the picture (`.background(.thinMaterial, in: Capsule())`): a refusal toast, the image mode hint, the composing preview. */
@Composable
private fun Pill(text: String, modifier: Modifier, small: Boolean = false, mono: Boolean = false, icon: String? = null) {
    val light = Hub.colors.isLight
    Row(modifier.background(VibeMaterial.color(VibeMaterial.Thickness.Thin, light), CircleShape)
        .padding(horizontal = if (mono) 14.dp else if (small) 10.dp else 12.dp, vertical = if (mono) 8.dp else if (small) 5.dp else 7.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        val style = when {
            mono -> VibeType.title3.monospaced()
            small -> VibeType.caption.copy(fontWeight = FontWeight.Medium)
            else -> VibeType.footnote.copy(fontWeight = FontWeight.Medium)
        }
        if (icon != null) SfIcon(icon, if (small) 12f else 13f, Tone.foreground)
        Text(text, color = Tone.foreground, style = style)
    }
}

private sealed class Notice {
    object Connecting : Notice()
    object StillWaiting : Notice()
    object Reconnecting : Notice()
    object NothingArrived : Notice()
    data class Refused(val text: String?) : Notice()
}

@Composable
private fun notice(model: RemoteDesktopModel, connected: Boolean): Notice? {
    // A picture already shown stays up quietly while the stream comes back.
    val cached = model.hasCachedFrame
    if (!connected) return if (cached) null else Notice.Reconnecting
    return when (val s = model.state) {
        RemoteDesktopSession.State.Idle, RemoteDesktopSession.State.WaitingForHost -> if (cached) null else Notice.Connecting
        RemoteDesktopSession.State.StillWaiting -> if (cached) null else Notice.StillWaiting
        RemoteDesktopSession.State.Streaming -> null
        is RemoteDesktopSession.State.Unavailable -> when (val r = s.reason) {
            RemoteDesktopSession.Reason.NoFrames -> Notice.NothingArrived
            RemoteDesktopSession.Reason.HostUnavailable -> Notice.Refused(null)
            is RemoteDesktopSession.Reason.CaptureFailed -> Notice.Refused(r.error)
            RemoteDesktopSession.Reason.StoppedAtComputer -> Notice.Refused(stringResource(R.string.dk_stopped_text))
        }
    }
}

@Composable
private fun NoticeOverlay(notice: Notice, retry: () -> Unit) {
    // A near-transparent shield swallows touches behind the notice.
    Box(Modifier.fillMaxSize().background(if (notice == Notice.Reconnecting) Tone.background.copy(alpha = 0.72f) else Color.Black.copy(alpha = 0.01f))
        .pointerInput(Unit) { awaitEachGesture { awaitFirstDown().consume() } }.padding(horizontal = 16.dp),
        contentAlignment = Alignment.Center) {
        when (notice) {
            Notice.Connecting, Notice.StillWaiting, Notice.Reconnecting -> Loader(notice)
            Notice.NothingArrived -> Card("lock.display", stringResource(R.string.dk_nothing_title), stringResource(R.string.dk_nothing_detail), null, retry)
            is Notice.Refused -> Card("exclamationmark.triangle", stringResource(R.string.dk_refused_title), stringResource(R.string.dk_refused_detail), notice.text, retry)
        }
    }
}

@Composable
private fun Loader(notice: Notice) {
    var elapsed by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(notice) { val t0 = nowSeconds(); while (true) { elapsed = (nowSeconds() - t0).toFloat(); delay(900) } }
    val text = when {
        notice == Notice.Reconnecting -> stringResource(R.string.dk_reconnecting)
        notice == Notice.StillWaiting || elapsed >= 2.5f -> stringResource(R.string.dk_waking)
        else -> stringResource(R.string.dk_connecting)
    }
    Column(Modifier.padding(horizontal = 24.dp).testTag("desktop-status"), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(text, color = Tone.foreground.copy(alpha = 0.86f), style = VibeType.system(14f, FontWeight.Medium), maxLines = 1)
        val fraction = minOf(0.88f, 0.16f + 0.72f * (1 - exp(-elapsed / 4.0f)))
        CalmProgressTrack(Modifier.width(156.dp), 2.5.dp, fraction)
    }
}

@Composable
private fun Card(symbol: String, title: String, detail: String, extra: String?, retry: () -> Unit) {
    val light = Hub.colors.isLight
    val secondary = ToolsSystem.secondaryLabel(light)
    // `.padding(22).frame(maxWidth: 380).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(24)`
    Column(Modifier.padding(24.dp).widthIn(max = 380.dp).background(VibeMaterial.color(VibeMaterial.Thickness.Regular, light), RoundedCornerShape(16.dp)).padding(22.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.testTag("desktop-status"), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SfIcon(symbol, 38f, secondary)
            Text(title, color = Tone.foreground, style = VibeType.headline, textAlign = TextAlign.Center)
            Text(detail, color = secondary, style = VibeType.subheadline, textAlign = TextAlign.Center)
            if (!extra.isNullOrEmpty()) Text(extra, color = secondary, style = VibeType.footnote, textAlign = TextAlign.Center)
        }
        ToolsProminentButton(stringResource(R.string.dk_try_again), retry, Modifier.testTag("desktop-retry"))
    }
}

@Composable
private fun AccessibilityBanner(model: RemoteDesktopModel, modifier: Modifier) {
    val view = LocalView.current
    val light = Hub.colors.isLight
    val orange = VibeSystemColors.orange.of(light)
    val shape = ContinuousShape(14.dp)
    Row(modifier.padding(horizontal = 12.dp).padding(top = 8.dp)
        .vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.22f), Color.Black.copy(alpha = 0.22f), 10.dp, y = 4.dp), light, shape)
        .background(VibeMaterial.color(VibeMaterial.Thickness.Regular, light), shape)
        .border(0.9.dp, orange.copy(alpha = 0.45f), shape)
        .padding(horizontal = 12.dp, vertical = 8.dp).testTag("desktop-accessibility-banner"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        SfIcon("lock.shield.fill", 13f, orange)
        Text(stringResource(R.string.dk_ax_banner), color = Tone.foreground, style = VibeType.system(12f, FontWeight.Medium),
            maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        Spacer(Modifier.width(4.dp))
        Box(Modifier.background(Tone.accent, CircleShape).plainClick {
            view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP); model.requestMacAccessibility()
        }.padding(horizontal = 10.dp, vertical = 5.dp).testTag("desktop-open-mac-accessibility")) {
            Text(stringResource(R.string.dk_open_mac_settings), color = Color.White, style = VibeType.system(11.5f, FontWeight.SemiBold), maxLines = 1)
        }
    }
}

@Composable
private fun StatsReadout(model: RemoteDesktopModel, modifier: Modifier) {
    val s = model.stats ?: return
    @Composable fun line(text: String, alpha: Float = 1f) =
        Text(text, color = Color.White.copy(alpha = alpha), fontSize = 10.5.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Medium)
    Column(modifier.background(Color.Black.copy(alpha = 0.6f), ContinuousShape(8.dp)).padding(horizontal = 8.dp, vertical = 5.dp)
        .testTag("desktop-stats-readout"), verticalArrangement = Arrangement.spacedBy(1.dp)) {
        line(s.rateText)
        s.delayMs?.let { line(stringResource(R.string.dk_delay, it)) }
        line(stringResource(when (s.direct) {
            DirectPath.SameNetwork -> R.string.dk_path_lan
            DirectPath.Internet -> R.string.dk_path_wan
            null -> R.string.dk_path_relay
        }))
        line(s.pictureText, 0.75f)
    }
}

/** The picture, its zoom and pan, and every touch on it. Zoom 1 is the whole screen fitted to the view. */
@Composable
private fun Picture(model: RemoteDesktopModel, ui: DesktopUi, capW: Float, capH: Float, viewW: Float, viewH: Float, controlling: Boolean) {
    val view = LocalView.current
    val d = LocalDensity.current.density
    val fit = minOf(viewW / capW, viewH / capH)
    val baseW = capW * fit
    val baseH = capH * fit
    val baseX = (viewW - baseW) / 2
    val baseY = (viewH - baseH) / 2
    val fillZoom = maxOf(viewW / baseW, viewH / baseH)
    val maxZoom = maxOf(fillZoom * 8f, 2f / fit)
    var zoom by remember { mutableFloatStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }
    var outline by remember { mutableStateOf<DesktopRect?>(null) }
    var pulse by remember { mutableStateOf<Offset?>(null) }
    val pulseAnim = remember { Animatable(0f) }
    val outlineFade = remember { Animatable(1f) }
    val blue = VibeSystemColors.blue.of(Hub.colors.isLight)
    val scope = rememberCoroutineScope()

    fun clampPan(p: Offset, z: Float): Offset {
        fun along(v: Float, base: Float, size: Float, view: Float): Float {
            val shown = size * z
            return if (shown <= view) (view - shown) / 2 - base else v.coerceIn(view - shown - base, -base)
        }
        return Offset(along(p.x, baseX, baseW, viewW), along(p.y, baseY, baseH, viewH))
    }
    fun percent(p: Offset, clamped: Boolean = false) = ScreenMapping.percent(
        (p.x - baseX - pan.x).toDouble(), (p.y - baseY - pan.y).toDouble(), (baseW * zoom).toDouble(), (baseH * zoom).toDouble(), clamped)
    fun pointOf(px: Double, py: Double) = Offset(baseX + pan.x + (px / 100 * baseW * zoom).toFloat(), baseY + pan.y + (py / 100 * baseH * zoom).toFloat())
    fun reportZoom() { ui.zoomedIn = zoom > 1.02f }
    // DesktopZoom works in view points per computer point; one picture pixel counts as one phone pixel here.
    val geometry = DesktopZoom(DesktopZoom.Size(capW / d.toDouble(), capH / d.toDouble()), DesktopZoom.Size(viewW / d.toDouble(), viewH / d.toDouble()))
    fun absolute(z: Float) = (fit * z).toDouble()
    fun currentOffset() = DesktopZoom.Point(-(pan.x + baseX) / d.toDouble(), -(pan.y + baseY) / d.toDouble())
    fun moveTo(scale: Double, offset: DesktopZoom.Point) {
        val z = (scale / fit).toFloat().coerceIn(1f, maxZoom)
        val target = clampPan(Offset(-(offset.x * d).toFloat() - baseX, -(offset.y * d).toFloat() - baseY), z)
        val fromZ = zoom
        val fromPan = pan
        scope.launch {
            Animatable(0f).animateTo(1f, tween(260)) {
                zoom = fromZ + (z - fromZ) * value
                pan = fromPan + (target - fromPan) * value
            }
            reportZoom()
        }
    }

    LaunchedEffect(ui.revealSerial) {
        when (val r = ui.reveal ?: return@LaunchedEffect) {
            Reveal.Fit -> { ui.typingZoomed = false; moveTo(absolute(1f), DesktopZoom.Point(0.0, 0.0)) }
            Reveal.Fill -> {
                val z = fillZoom
                val p = clampPan(Offset(-(baseW * z - viewW) / 2 - baseX, -(baseH * z - viewH) / 2 - baseY), z)
                moveTo(absolute(z), DesktopZoom.Point(-(p.x + baseX) / d.toDouble(), -(p.y + baseY) / d.toDouble()))
            }
            is Reveal.Target -> {
                val scale = geometry.scaleForTarget(r.rect, absolute(zoom))
                val anchor = DesktopZoom.Point(viewW / d / 2.0, viewH / d / 2.0)
                moveTo(scale, geometry.offset(DesktopZoom.Point(r.x, r.y), anchor, scale))
                outlineFade.snapTo(1f)
                outline = r.rect ?: DesktopRect(r.x - 1, r.y - 1, 2.0, 2.0)
                // The frame stays 0.9 s, then fades over 0.4 s (`showTarget`).
                delay(900)
                outlineFade.animateTo(0f, tween(400))
                outline = null
            }
            is Reveal.Typing -> {
                val scale = geometry.scaleForLine(r.rect, absolute(zoom))
                ui.typingZoomed = ui.typingZoomed || scale > absolute(zoom) + 0.001
                moveTo(scale, geometry.offsetFollowing(r.rect, currentOffset(), scale))
            }
            is Reveal.Window -> {
                val scale = geometry.scaleForWindow(r.rect)
                if (scale > 0) moveTo(scale, geometry.offset(DesktopZoom.Point(r.rect.x, r.rect.y), DesktopZoom.Point(0.0, 0.0), scale))
            }
        }
    }
    // The part in view goes to the computer once the picture has stood still a moment, so that it sends only that part, sharper.
    val inView = VideoRegionPlan.visibleRegion(zoom, baseX + pan.x, baseY + pan.y, baseW * zoom, baseH * zoom, viewW, viewH)
    LaunchedEffect(inView) { delay((VideoRegionPlan.SETTLE_SECONDS * 1000).toLong()); model.shownRegionChanged(inView) }
    // The zoom goes to the computer so that it can send a sharper picture when zoomed in.
    LaunchedEffect(zoom) { delay(150); model.zoomChanged(zoom.toDouble()) }

    val taps = remember { TapSequencer() }
    val momentum = remember { ScrollMomentum() }
    val clickAtOnce = model.screen?.clickAtOnce == true

    fun smallest() = if (model.autoZoom) geometry.smallestTarget(absolute(zoom)) else null
    fun firePulse(at: Offset) {
        pulse = at
        scope.launch { pulseAnim.snapTo(0f); pulseAnim.animateTo(1f, tween(240)); pulse = null }
    }
    fun click(at: Pair<Double, Double>, double: Boolean = false, button: RemoteDesktopSession.Button = RemoteDesktopSession.Button.Left) {
        model.cursor = at
        model.lastClick = at
        val target = if (button == RemoteDesktopSession.Button.Left) smallest() else null
        model.input { boostStream(); click(at.first, at.second, button, double, target) }
        firePulse(pointOf(at.first, at.second))
    }

    Box(Modifier.fillMaxSize().pointerInput(capW, capH, viewW, viewH, controlling, model.touchpad, clickAtOnce) {
        if (!controlling) return@pointerInput
        val touchpad = model.touchpad
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            val downAt = nowSeconds()
            momentum.stop()
            var moved = 0f
            var twoFinger: TwoFingerGesture? = null
            var scrolling = false
            var scrollBegan = false
            var secondDownAt = 0.0
            var lastCentroid = Offset.Zero
            var lastDistance = 0f
            val scroll = TrackpadScrollEngine()
            val drag = LongPressDrag()
            var maxFingers = 1
            var lastMoveAt = downAt
            val startZoom = zoom
            val startPan = pan
            var buttonDown = false
            var ended = false
            try {
            while (true) {
                // A finger held perfectly still sends no events: the long press fires on time anyway.
                val waitMs = if (twoFinger == null && !drag.armed && moved < TouchPolicy.LONG_PRESS_SLOP)
                    ((TouchPolicy.LONG_PRESS_DURATION - (nowSeconds() - downAt)) * 1000).toLong() else Long.MAX_VALUE
                val event = if (waitMs == Long.MAX_VALUE) awaitPointerEvent() else withTimeoutOrNull(maxOf(waitMs, 1L)) { awaitPointerEvent() }
                if (event == null) {
                    if (touchpad || percent(down.position) != null) {
                        drag.fired()
                        if (!touchpad) percent(down.position, true)?.let { model.cursor = it }
                        view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                    }
                    continue
                }
                val pressed = event.changes.filter { it.pressed }
                if (pressed.isEmpty()) break
                maxFingers = maxOf(maxFingers, pressed.size)
                if (pressed.size >= 3 && touchpad) {
                    // Three fingers move the picture on the touchpad.
                    val delta = pressed.map { it.positionChange() }.reduce { a, b -> a + b } / pressed.size.toFloat()
                    pan = clampPan(pan + delta, zoom)
                    event.changes.forEach(PointerInputChange::consume)
                    continue
                }
                if (pressed.size >= 2) {
                    val a = pressed[0].position
                    val b = pressed[1].position
                    val centroid = (a + b) / 2f
                    val distance = hypot(a.x - b.x, a.y - b.y)
                    val gesture = twoFinger
                    if (gesture == null) {
                        twoFinger = TwoFingerGesture(distance / density.toDouble(), centroid.x / density.toDouble(), centroid.y / density.toDouble(), nowSeconds())
                        secondDownAt = nowSeconds(); lastCentroid = centroid; lastDistance = distance
                        if (drag.armed) drag.ended().forEach {
                            if (it is LongPressDrag.Action.Release) { buttonDown = false; model.input { release(model.cursor.first, model.cursor.second) } }
                        }
                        continue
                    }
                    when (gesture.update(distance / density.toDouble(), centroid.x / density.toDouble(), centroid.y / density.toDouble(), nowSeconds())) {
                        TwoFingerGesture.Intent.Pinch -> {
                            val newZoom = (zoom * distance / lastDistance.coerceAtLeast(1f)).coerceIn(1f, maxZoom)
                            val anchor = lastCentroid - Offset(baseX, baseY) - pan
                            val scaled = anchor * (newZoom / zoom)
                            pan = clampPan(pan + (centroid - lastCentroid) + anchor - scaled, newZoom)
                            zoom = newZoom
                            reportZoom()
                        }
                        TwoFingerGesture.Intent.Scroll -> {
                            if (!scrolling) {
                                // The picture stays where it was when the fingers came down.
                                zoom = startZoom; pan = startPan
                                scrolling = true
                                if (!touchpad) percent(centroid, true)?.let { at -> model.cursor = at; model.input { moveMouse(at.first, at.second) } }
                                model.input { boostStream() }
                            }
                            val dd = centroid - lastCentroid
                            val step = scroll.add(dd.x / density.toDouble(), dd.y / density.toDouble(), nowSeconds())
                            momentum.record(step.scaledDX, step.scaledDY, nowSeconds())
                            if (step.dx != 0 || step.dy != 0) {
                                val phase = if (scrollBegan) ScrollPhase.Changed else ScrollPhase.Began
                                scrollBegan = true
                                model.input { scrollTrackpad(step.dx, step.dy, phase) }
                            }
                        }
                        TwoFingerGesture.Intent.Undecided -> {}
                    }
                    lastCentroid = centroid; lastDistance = distance
                    event.changes.forEach(PointerInputChange::consume)
                    continue
                }
                val change = pressed[0]
                val delta = change.positionChange()
                moved += hypot(delta.x, delta.y) / density
                val now = nowSeconds()
                if (twoFinger == null && !drag.armed && maxFingers == 1 && now - downAt >= TouchPolicy.LONG_PRESS_DURATION && moved < TouchPolicy.LONG_PRESS_SLOP) {
                    if (touchpad || percent(change.position) != null) {
                        drag.fired()
                        if (!touchpad) percent(change.position, true)?.let { model.cursor = it }
                        view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                    }
                }
                if (drag.armed) {
                    for (action in drag.moved(delta.x / density.toDouble(), delta.y / density.toDouble())) when (action) {
                        LongPressDrag.Action.Press -> model.cursor.let { at -> buttonDown = true; model.input { press(at.first, at.second) } }
                        is LongPressDrag.Action.Move -> {
                            val at = if (touchpad) relative(model.cursor, delta, now - lastMoveAt, baseW * zoom, baseH * zoom, density)
                            else percent(change.position, true)
                            at?.let { model.cursor = it; model.input { moveMouse(it.first, it.second) } }
                        }
                        LongPressDrag.Action.Release -> {}
                    }
                } else if (twoFinger == null && touchpad && moved >= TouchPolicy.TAP_SLOP / 2) {
                    // One finger on the touchpad moves the pointer, further when the finger is fast.
                    val at = relative(model.cursor, delta, now - lastMoveAt, baseW * zoom, baseH * zoom, density)
                    model.cursor = at
                    model.input { moveMouse(at.first, at.second) }
                } else if (twoFinger == null && !touchpad && zoom > 1f && moved >= TouchPolicy.TAP_SLOP) {
                    pan = clampPan(pan + delta, zoom)
                }
                lastMoveAt = now
                change.consume()
            }
            ended = true
            } finally {
                // The gesture was cancelled (the view changed under the finger): never leave the button down.
                if (!ended && buttonDown) model.input { release(model.cursor.first, model.cursor.second) }
            }
            val duration = nowSeconds() - downAt
            val gesture = twoFinger
            if (drag.armed) {
                drag.ended().forEach { if (it is LongPressDrag.Action.Release) model.input { release(model.cursor.first, model.cursor.second) } }
            } else if (scrolling) {
                model.input { scrollTrackpad(0, 0, ScrollPhase.Ended) }
                if (momentum.beginCoast(nowSeconds())) scope.launch {
                    var last = withFrameNanos { it }
                    model.input { scrollTrackpad(0, 0, ScrollPhase.None, MomentumPhase.Begin) }
                    while (momentum.isCoasting) {
                        val t = withFrameNanos { it }
                        val tick = momentum.step(((t - last) / 1e9).coerceIn(0.004, 0.05))
                        last = t
                        if (tick.dx != 0 || tick.dy != 0) model.input { scrollTrackpad(tick.dx, tick.dy, ScrollPhase.None, MomentumPhase.Continue) }
                        if (tick.finished) break
                    }
                    model.input { scrollTrackpad(0, 0, ScrollPhase.None, MomentumPhase.End) }
                }
            } else if (gesture != null) {
                if (gesture.intent == TwoFingerGesture.Intent.Undecided && maxFingers == 2 &&
                    TouchPolicy.isTwoFingerTap(secondDownAt - downAt, 0.0, (lastDistance / density).toDouble(), 0.0, duration, false)) {
                    val at = if (touchpad) model.cursor else percent(lastCentroid)
                    at?.let { click(it, button = RemoteDesktopSession.Button.Right) }
                }
            } else if (maxFingers == 1 && TouchPolicy.isTap(moved.toDouble(), duration)) {
                val p = down.position
                // Direct aims at the touch-down spot; the touchpad clicks where the pointer is.
                val at = if (touchpad) model.cursor else (percent(p) ?: return@awaitEachGesture)
                when (val o = taps.tap(p.x / density.toDouble(), p.y / density.toDouble(), nowSeconds())) {
                    is TapSequencer.Outcome.DeferSingle -> if (clickAtOnce) click(at) else scope.launch {
                        delay((TouchPolicy.DOUBLE_TAP_WINDOW * 1000).toLong())
                        if (taps.windowEnded(o.token)) click(at)
                    }
                    TapSequencer.Outcome.Double -> click(at, double = true)
                }
            }
        }
    }) {
        val layer = Modifier
            .offset { IntOffset(baseX.toInt(), baseY.toInt()) }
            .size(with(LocalDensity.current) { baseW.toDp() }, with(LocalDensity.current) { baseH.toDp() })
            .graphicsLayer {
                transformOrigin = TransformOrigin(0f, 0f)
                scaleX = zoom; scaleY = zoom
                translationX = pan.x; translationY = pan.y
            }
        Box(layer.testTag("desktop-surface")) {
            val region = model.videoRegion
            val showsBackdrop = model.video && model.videoBackdrop != null && (region != null || model.videoAwaitsRegion)
            if (showsBackdrop) model.videoBackdrop?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
            // A picture of a part sits where that part is; while the picture of another one is on its way it is hidden.
            Box(Modifier.fillMaxSize().layout { measurable, constraints ->
                val w = constraints.maxWidth; val h = constraints.maxHeight
                val r = region
                val pw = if (r == null) w else (w * r.w).roundToInt().coerceAtLeast(1)
                val ph = if (r == null) h else (h * r.h).roundToInt().coerceAtLeast(1)
                val placeable = measurable.measure(Constraints.fixed(pw, ph))
                layout(w, h) { placeable.place(if (r == null) 0 else (w * r.x).roundToInt(), if (r == null) 0 else (h * r.y).roundToInt()) }
            }.alpha(if (model.videoAwaitsRegion && showsBackdrop) 0f else 1f)) { VideoSurface(model, Modifier.fillMaxSize()) }
            if (!model.video || model.videoRegion != null || model.videoAwaitsRegion) {
                @Suppress("UNUSED_EXPRESSION") model.canvasVersion
                Canvas(Modifier.fillMaxSize()) {
                    @Suppress("UNUSED_EXPRESSION") model.canvasVersion
                    model.canvas.bitmap?.let { b -> drawImage(b.asImageBitmap(), dstSize = IntSize(size.width.toInt(), size.height.toInt())) }
                }
            }
        }
        Canvas(Modifier.fillMaxSize()) {
            // The target the computer withheld a click on, outlined for a moment.
            outline?.let { r ->
                val tl = pointOf(r.x, r.y)
                val br = pointOf(r.x + r.width, r.y + r.height)
                val out = 3.dp.toPx()
                val boxH = br.y - tl.y + 2 * out
                drawRoundRect(blue.copy(alpha = outlineFade.value), Offset(tl.x - out, tl.y - out), Size(br.x - tl.x + 2 * out, boxH),
                    CornerRadius(minOf(6.dp.toPx(), boxH / 2)), style = Stroke(2.dp.toPx()))
            }
            pulse?.let { p ->
                val s = 0.45f + 0.9f * pulseAnim.value
                drawCircle(Color.White.copy(alpha = 0.9f * (1 - pulseAnim.value)), 9.dp.toPx() * s, p, style = Stroke(1.6.dp.toPx()))
            }
            // The local pointer: touchpad only, and only when the computer does not draw its own into the picture.
            if (model.touchpad && model.screen?.cursorCaptured != true) {
                val p = pointOf(model.cursor.first, model.cursor.second)
                translate(p.x, p.y) { drawPointer(density) }
            }
        }
    }
}

/** The pointer moved by a finger on the touchpad: percent of the picture, with acceleration. */
private fun relative(from: Pair<Double, Double>, delta: Offset, dt: Double, shownW: Float, shownH: Float, density: Float): Pair<Double, Double> {
    val points = hypot(delta.x, delta.y) / density
    val gain = PointerAcceleration.gain(points / maxOf(dt, 0.008))
    val x = (from.first + delta.x / shownW * 100 * gain).coerceIn(0.0, 100.0)
    val y = (from.second + delta.y / shownH * 100 * gain).coerceIn(0.0, 100.0)
    return x to y
}

/** The iPhone's pointer: black with a white outline and a soft shadow, tip at the origin; its path is in points (dp). */
private fun DrawScope.drawPointer(density: Float) {
    val u = density
    val path = Path().apply {
        moveTo(0f, 0f); lineTo(0f, 17.5f * u); lineTo(4.3f * u, 13.4f * u); lineTo(7.4f * u, 20.6f * u); lineTo(10.2f * u, 19.3f * u)
        lineTo(7.1f * u, 12.2f * u); lineTo(12.6f * u, 12.2f * u); close()
    }
    translate(0.5f * density, 1.5f * density) {
        drawPath(path, Color.Black.copy(alpha = 0.45f), style = Stroke(2.6f * density, cap = StrokeCap.Round, join = StrokeJoin.Round))
        drawPath(path, Color.Black.copy(alpha = 0.45f))
    }
    drawPath(path, Color.White, style = Stroke(2.6f * density, cap = StrokeCap.Round, join = StrokeJoin.Round))
    drawPath(path, Color.White)
    drawPath(path, Color.Black)
}

private const val STILL_LONG_SIDE = 1280

@Composable
private fun VideoSurface(model: RemoteDesktopModel, modifier: Modifier) {
    AndroidView(modifier = modifier, factory = { context ->
        TextureView(context).apply {
            isOpaque = false
            // The last whole picture, taken before a picture of a part replaces it (it goes underneath that part).
            // It only waits underneath until the sharper part is decoded, so it is taken at most STILL_LONG_SIDE px on its long side: a 4K screen costs a sixteenth.
            model.stillSource = {
                val long = maxOf(width, height)
                if (!isAvailable || long <= 0) null
                else if (long <= STILL_LONG_SIDE) getBitmap()
                else getBitmap(width * STILL_LONG_SIDE / long, height * STILL_LONG_SIDE / long)
            }
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                var surface: Surface? = null
                override fun onSurfaceTextureAvailable(st: SurfaceTexture, w: Int, h: Int) {
                    surface = Surface(st); model.setSurface(surface)
                }
                override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, w: Int, h: Int) {}
                override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                    // setSurface waits until the decoder no longer draws here; only then is the surface freed.
                    model.setSurface(null); surface?.release(); surface = null; return true
                }
                override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}
            }
        }
    }, onRelease = { model.stillSource = null })
}

// MARK: - Keys

/** Below the picture while the keyboard is up: Esc, Tab, the sticky modifiers, arrows, Enter, Copy, Paste and more. */
@Composable
private fun KeyRow(model: RemoteDesktopModel) {
    var armed by remember { mutableStateOf(emptyList<Key>()) }
    LaunchedEffect(Unit) { while (true) { armed = model.controls.armed(nowSeconds()); delay(200) } }
    val context = LocalContext.current
    fun key(name: String, extra: List<Key> = emptyList()) {
        when (val r = model.controls.resolve(name, extra, nowSeconds())) {
            is DesktopControls.Resolution.Send -> model.input { press(r.chord.key, r.chord.modifiers) }
            is DesktopControls.Resolution.Refused -> model.showToast(context.getString(R.string.desktop_not_sent, r.label))
            DesktopControls.Resolution.Blocked -> {}
        }
        armed = model.controls.armed(nowSeconds())
    }
    fun toggle(m: Key) { model.controls.toggle(m, nowSeconds()); armed = model.controls.armed(nowSeconds()) }
    val shortcut = if (model.controlShortcuts) Key.Control else Key.Command
    val mark = if (model.controlShortcuts) "⌃" else "⌘"
    Column(Modifier.fillMaxWidth().background(Tone.surface)) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(Tone.border))
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 10.dp, vertical = 6.dp)
            .testTag("desktop-keys"), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            KeyCap("Esc", "key-escape") { key("escape") }
            KeyCap("Tab", "key-tab") { key("tab") }
            KeyCap("Ctrl", "key-control", Key.Control in armed) { toggle(Key.Control) }
            KeyCap("Cmd", "key-command", Key.Command in armed) { toggle(Key.Command) }
            KeyCap("Opt", "key-alt", Key.Alt in armed) { toggle(Key.Alt) }
            KeyCap("Shift", "key-shift", Key.Shift in armed) { toggle(Key.Shift) }
            KeyCap("arrow.left", "key-left", symbol = true) { key("left") }
            KeyCap("arrow.up", "key-up", symbol = true) { key("up") }
            KeyCap("arrow.down", "key-down", symbol = true) { key("down") }
            KeyCap("arrow.right", "key-right", symbol = true) { key("right") }
            KeyCap("Enter", "key-enter") { key("enter") }
            KeyCap(stringResource(R.string.dk_copy) + " ${mark}C", "key-copy-c") { key("c", listOf(shortcut)) }
            KeyCap(stringResource(R.string.dk_paste) + " ${mark}V", "key-copy-v") { key("v", listOf(shortcut)) }
            KeyCap("Del", "key-delete") { key("delete") }
            KeyCap("Home", "key-home") { key("home") }
            KeyCap("End", "key-end") { key("end") }
            KeyCap("PgUp", "key-pageup") { key("pageup") }
            KeyCap("PgDn", "key-pagedown") { key("pagedown") }
        }
    }
}

/** `keyCap`: 14 medium, at least 40 by 34, radius 7 (a plain rounded rectangle), the accent while armed. */
@Composable
private fun KeyCap(label: String, tag: String, active: Boolean = false, symbol: Boolean = false, onClick: () -> Unit) {
    val shape = RoundedCornerShape(7.dp)
    val color = if (active) Color.White else Tone.foreground
    Box(Modifier.heightIn(min = 34.dp).widthIn(min = 40.dp)
        .background(if (active) Tone.accent else Tone.elevated, shape)
        .then(if (active) Modifier else Modifier.border(0.8.dp, Tone.border, shape))
        .plainClick(onClick = onClick).padding(horizontal = 11.dp).testTag(tag), contentAlignment = Alignment.Center) {
        if (symbol) SfIcon(label, 14f, color) else Text(label, color = color, style = VibeType.system(14f, FontWeight.Medium), maxLines = 1)
    }
}

/**
 * The phone's keyboard, typing into the computer. The field always holds one placeholder character: anything added to
 * it is typed, the placeholder disappearing is a Backspace, and an unfinished composition (pinyin) is only shown.
 */
@Composable
private fun HiddenKeyboard(model: RemoteDesktopModel, ui: DesktopUi) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    val context = LocalContext.current
    var value by remember { mutableStateOf(TextFieldValue(PLACEHOLDER, TextRange(1))) }
    LaunchedEffect(Unit) { focus.requestFocus(); keyboard?.show() }
    DisposableEffect(Unit) { onDispose { ui.composing = ""; model.controls.handle(DesktopControls.Event.KeyboardHidden) } }
    BasicTextField(
        value = value,
        onValueChange = { v ->
            val text = v.text
            when {
                text.isEmpty() -> { if (model.controls.plainBackspace()) model.input { press("backspace") } }
                v.composition != null -> { ui.composing = text.removePrefix(PLACEHOLDER); value = v; return@BasicTextField }
                text.startsWith(PLACEHOLDER) && text.length > 1 -> {
                    for (step in model.controls.steps(text.substring(1), nowSeconds())) when (step) {
                        is DesktopControls.Step.Text -> model.input { typeText(step.text) }
                        is DesktopControls.Step.Key -> model.input { press(step.name) }
                        is DesktopControls.Step.Chord -> model.input { press(step.chord.key, step.chord.modifiers) }
                        is DesktopControls.Step.Refused -> model.showToast(context.getString(R.string.desktop_not_sent, step.label))
                    }
                }
            }
            ui.composing = ""
            value = TextFieldValue(PLACEHOLDER, TextRange(1))
        },
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text, autoCorrectEnabled = false),
        modifier = Modifier.focusRequester(focus).width(1.dp).height(1.dp),
    )
}

// MARK: - Sheets

/** The three menus of the screen are `VibeMenuSheet`s, as on the iPhone: Clarity, More actions and Windows. */
@Composable
private fun Sheets(model: RemoteDesktopModel, ui: DesktopUi) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var windows by remember { mutableStateOf<List<DesktopWindow>>(emptyList()) }
    val sheet = ui.sheet ?: return
    fun icon(name: String) = ToolsIcons.sf(name)
    val spec = when (sheet) {
        DesktopUi.Sheet.Quality -> {
            fun item(mode: RemoteDesktopSession.QualityMode, title: String, symbol: String) =
                MenuItem(id = "desktop-quality-${mode.wire}", title = title, icon = icon(symbol), selected = mode == model.quality) { model.chooseQuality(mode) }
            MenuSpec(
                title = stringResource(R.string.dk_clarity), icon = icon("sparkles.tv"),
                sections = listOf(
                    MenuSection("quality", listOf(
                        item(RemoteDesktopSession.QualityMode.Auto, stringResource(R.string.quality_auto) + " (" + tierShort(model.activeTier) + ")", "wand.and.stars"),
                        item(RemoteDesktopSession.QualityMode.Ultra, stringResource(R.string.quality_ultra), "4k.tv"),
                        item(RemoteDesktopSession.QualityMode.High, stringResource(R.string.quality_high), "tv"),
                        item(RemoteDesktopSession.QualityMode.Standard, stringResource(R.string.quality_standard), "rectangle.on.rectangle"),
                        item(RemoteDesktopSession.QualityMode.Smooth, stringResource(R.string.quality_smooth), "bolt"),
                    )),
                    MenuSection("stats", listOf(
                        MenuItem("desktop-stats", stringResource(R.string.dk_show_stats), icon = icon("gauge.with.dots.needle.67percent"), selected = model.showsStats) { model.chooseStats(!model.showsStats) },
                    )),
                ),
            )
        }
        DesktopUi.Sheet.More -> {
            val sections = mutableListOf<MenuSection>()
            if (model.monitors.size > 1) sections += MenuSection("monitors", title = stringResource(R.string.dk_monitors), items = model.monitors.map { m ->
                MenuItem("desktop-monitor-${m.index}", m.name.ifEmpty { "#${m.index + 1}" }, subtitle = if (m.width > 0 && m.height > 0) "${m.width}×${m.height}" else null,
                    icon = icon("display"), selected = m.index == model.activeMonitor) { model.selectMonitor(m.index) }
            })
            sections += MenuSection("fit", listOf(MenuItem("desktop-fit-window", stringResource(R.string.dk_fit), icon = icon("viewfinder")) { ui.request(Reveal.Fit) }))
            val view = mutableListOf<MenuItem>()
            if (model.screen?.assist != null) view += MenuItem("desktop-windows", stringResource(R.string.dk_windows_item), icon = icon("macwindow.on.rectangle")) {
                scope.launch {
                    val list = model.windows()
                    if (list == null) model.showToast(context.getString(R.string.dk_no_windows)) else { windows = list; ui.sheet = DesktopUi.Sheet.Windows }
                }
            }
            view += MenuItem("desktop-auto-zoom", stringResource(R.string.dk_auto_zoom), icon = icon("plus.magnifyingglass"), selected = model.autoZoom) { model.chooseAutoZoom(!model.autoZoom) }
            sections += MenuSection("view", view)
            sections += MenuSection("copy", listOf(MenuItem("desktop-select-all-copy", stringResource(R.string.dk_select_all_copy), icon = icon("doc.on.doc")) { model.selectAllAndCopy() }))
            MenuSpec(title = stringResource(R.string.dk_more_actions), icon = icon(if (model.monitors.size > 1) "display.2" else "ellipsis.circle"), sections = sections)
        }
        DesktopUi.Sheet.Windows -> {
            val items = windows.map { w ->
                val untitled = w.title.isEmpty()
                val subtitle = when {
                    !untitled -> if (w.isMinimized) stringResource(R.string.dk_app_minimised, w.app) else w.app
                    w.isMinimized -> stringResource(R.string.dk_minimised)
                    else -> null
                }
                MenuItem("desktop-window-${w.id}", if (untitled) w.app else w.title, subtitle = subtitle,
                    icon = icon(if (w.isMinimized) "menubar.dock.rectangle" else "macwindow")) {
                    scope.launch {
                        val shown = model.show(w)
                        if (shown == null) model.showToast(context.getString(R.string.dk_window_not_front))
                        else {
                            if (shown.first != model.activeMonitor) model.selectMonitor(shown.first)
                            ui.request(Reveal.Window(shown.second))
                        }
                    }
                }
            }
            MenuSpec(title = stringResource(R.string.dk_windows), icon = icon("macwindow.on.rectangle"), sections = listOf(MenuSection("windows", items)))
        }
    }
    VibeMenuSheet(spec, onDismiss = { ui.sheet = null })
}

private fun qualityLabel(mode: RemoteDesktopSession.QualityMode) = when (mode) {
    RemoteDesktopSession.QualityMode.Auto -> R.string.quality_auto
    RemoteDesktopSession.QualityMode.Ultra -> R.string.quality_ultra
    RemoteDesktopSession.QualityMode.High -> R.string.quality_high
    RemoteDesktopSession.QualityMode.Standard -> R.string.quality_standard
    RemoteDesktopSession.QualityMode.Smooth -> R.string.quality_smooth
}

private const val PLACEHOLDER = "​"
