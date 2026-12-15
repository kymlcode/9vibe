package cc.ninevibe.android.desktop

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.VibeStroke
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.ui.Hub
import androidx.compose.ui.text.style.TextAlign
import cc.ninevibe.android.look.FoldLayoutPolicy
import cc.ninevibe.android.look.LocalFoldState
import cc.ninevibe.transport.DesktopControls
import cc.ninevibe.transport.Modifier as Key
import cc.ninevibe.transport.RemoteDesktopSession
import cc.ninevibe.transport.RemoteDesktopSession.ScrollPhase
import cc.ninevibe.transport.TapSequencer
import cc.ninevibe.transport.TouchPolicy
import cc.ninevibe.transport.TrackpadScrollEngine
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.max

private fun nowSeconds() = android.os.SystemClock.uptimeMillis() / 1000.0

/**
 * Splits a page across the horizontal hinge of a half-open folding phone (the iPhone's `DuoFlexSplitContainer`): [upper] above the crease,
 * a divider that straddles it, [lower] below. The crease is where the window manager says the hinge is; without that, at the middle of the
 * screen. Both parts keep at least a third of the room.
 */
@Composable
fun FlexSplitContainer(title: String, subtitle: String?, upper: @Composable () -> Unit, lower: @Composable () -> Unit) {
    val fold = LocalFoldState.current
    val screenHeightDp = LocalConfiguration.current.screenHeightDp.toFloat()
    val density = LocalDensity.current.density
    var topDp by remember { mutableStateOf(0f) }
    BoxWithConstraints(Modifier.fillMaxSize().onGloballyPositioned { topDp = it.positionInWindow().y / density }) {
        val totalDp = maxHeight.value
        val hingeHeight = if (fold.horizontal && fold.hasHinge) fold.heightDp else 0f
        val gutter = max(14f, max(FoldLayoutPolicy.FLEX_HINGE_GUTTER_DP, hingeHeight))
        val upperDp = FoldLayoutPolicy.upperHeightDp(
            totalDp, FoldLayoutPolicy.FLEX_HINGE_GUTTER_DP, if (fold.horizontal && fold.hasHinge) fold.topDp else null, hingeHeight,
            FoldLayoutPolicy.FLEX_UPPER_SPLIT_RATIO, topDp, screenHeightDp,
        )
        val lowerDp = max(0f, totalDp - gutter - upperDp)
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxWidth().height(upperDp.dp)) { upper() }
            FlexHingeDivider(title, subtitle, Modifier.fillMaxWidth().height(gutter.dp))
            Box(Modifier.fillMaxWidth().height(lowerDp.dp)) { lower() }
        }
    }
}

/** The bar along the crease: the computer's name and the clarity. */
@Composable
private fun FlexHingeDivider(title: String, subtitle: String?, modifier: Modifier) {
    val c = Tone
    Box(modifier.background(c.elevated.copy(alpha = if (Hub.colors.isLight) 0.92f else 0.96f)), contentAlignment = Alignment.Center) {
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.65f)))
            Box(Modifier.weight(1f))
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.65f)))
        }
        Row(Modifier.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(24.dp, 3.dp).clip(CircleShape).background(c.muted.copy(alpha = 0.35f)))
            Text(title, style = VibeType.system(9.5f, FontWeight.SemiBold, mono = true), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 160.dp))
            if (!subtitle.isNullOrEmpty()) {
                Text("·", style = VibeType.system(9.5f, FontWeight.Bold), color = c.muted.copy(alpha = 0.55f))
                Text(subtitle, style = VibeType.system(9.5f, mono = true), color = c.muted.copy(alpha = 0.8f), maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
            Box(Modifier.size(24.dp, 3.dp).clip(CircleShape).background(c.muted.copy(alpha = 0.35f)))
        }
    }
}

/**
 * The lower half in laptop posture (the iPhone's `DuoFlexTrackpadDeck`): a row of shortcuts, a trackpad (one finger moves, a tap clicks, two
 * taps double click, two fingers tap for a right click and drag to scroll) and the Left Click, Drag, Right Click and Keyboard buttons.
 */
@Composable
internal fun FlexTrackpadDeck(model: RemoteDesktopModel, controlling: Boolean, keyboardActive: Boolean, onToggleKeyboard: () -> Unit) {
    val c = Tone
    val haptics = LocalHapticFeedback.current
    val context = LocalContext.current
    var armed by remember { mutableStateOf(emptyList<Key>()) }
    var dragLocked by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { while (true) { armed = model.controls.armed(nowSeconds()); delay(200) } }
    LaunchedEffect(controlling) { if (!controlling && dragLocked) { model.input { release(model.cursor.first, model.cursor.second) }; dragLocked = false } }
    fun key(name: String, extra: List<Key> = emptyList()) {
        when (val r = model.controls.resolve(name, extra, nowSeconds())) {
            is DesktopControls.Resolution.Send -> model.input { press(r.chord.key, r.chord.modifiers) }
            is DesktopControls.Resolution.Refused -> model.showToast(context.getString(R.string.desktop_not_sent, r.label))
            DesktopControls.Resolution.Blocked -> {}
        }
        armed = model.controls.armed(nowSeconds())
    }
    fun toggle(m: Key) { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove); model.controls.toggle(m, nowSeconds()); armed = model.controls.armed(nowSeconds()) }
    fun click(button: RemoteDesktopSession.Button, double: Boolean = false) {
        val at = model.cursor
        model.lastClick = at
        model.input { boostStream(); click(at.first, at.second, button, double) }
    }
    val primary = if (model.controlShortcuts) Key.Control else Key.Command
    val mark = if (model.controlShortcuts) "⌃" else "⌘"

    Column(Modifier.fillMaxSize().background(c.background).padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().height(32.dp).horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            DeckKey("Esc") { key("escape") }
            DeckKey("Tab") { key("tab") }
            DeckKey("⌘", armed = Key.Command in armed, chip = true) { toggle(Key.Command) }
            DeckKey("⌃", armed = Key.Control in armed, chip = true) { toggle(Key.Control) }
            DeckKey("⌥", armed = Key.Alt in armed, chip = true) { toggle(Key.Alt) }
            DeckKey("⇧", armed = Key.Shift in armed, chip = true) { toggle(Key.Shift) }
            Box(Modifier.width(VibeStroke.hairline).height(18.dp).background(c.border))
            DeckKey("${mark}C") { key("c", listOf(primary)) }
            DeckKey("${mark}V") { key("v", listOf(primary)) }
            DeckKey("${mark}Z") { key("z", listOf(primary)) }
            DeckKey("${mark}␣") { key("space", listOf(primary)) }
            Box(Modifier.width(VibeStroke.hairline).height(18.dp).background(c.border))
            DeckKey("arrow.left", symbol = true) { key("left") }
            DeckKey("arrow.down", symbol = true) { key("down") }
            DeckKey("arrow.up", symbol = true) { key("up") }
            DeckKey("arrow.right", symbol = true) { key("right") }
            DeckKey("⌫") { key("backspace") }
            DeckKey("↵") { key("enter") }
        }
        val shape = ContinuousShape(16.dp)
        Box(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 12.dp).clip(shape).background(c.elevated.copy(alpha = if (Hub.colors.isLight) 0.88f else 0.92f)).border(1.dp, c.border, shape)) {
            TrackpadSurface(model, controlling)
            Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                SfIcon("hand.point.up.left", 18f, c.muted.copy(alpha = 0.32f))
                Text(stringResource(R.string.fx_trackpad_hint), style = VibeType.system(10.5f, FontWeight.Medium), color = c.muted.copy(alpha = 0.45f), textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 16.dp))
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            DeckButton(stringResource(R.string.fx_left_click), Modifier.weight(1f), symbol = "cursorarrow.click") { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove); click(RemoteDesktopSession.Button.Left) }
            DeckButton(stringResource(if (dragLocked) R.string.fx_drop else R.string.fx_drag), Modifier.width(74.dp), active = dragLocked, symbol = if (dragLocked) "hand.pinch.fill" else "hand.draw") {
                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                val at = model.cursor
                if (dragLocked) { model.input { release(at.first, at.second) }; dragLocked = false } else { model.input { press(at.first, at.second) }; dragLocked = true }
            }
            DeckButton(stringResource(R.string.fx_right_click), Modifier.weight(1f), symbol = "cursorarrow.click.2") { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove); click(RemoteDesktopSession.Button.Right) }
            DeckButton(null, Modifier.width(44.dp), active = keyboardActive, symbol = if (keyboardActive) "keyboard.chevron.compact.down" else "keyboard", symbolSize = 15f, description = stringResource(R.string.dk_keyboard), onClick = onToggleKeyboard)
        }
    }
}

/** `shortcutKey` (11.5 semibold mono, padding 7), `modifierChip` (13 semibold, padding 6) and `arrowKey` (a 30 by 28 symbol): 8 radius, 0.7 border. */
@Composable
private fun DeckKey(label: String, armed: Boolean = false, chip: Boolean = false, symbol: Boolean = false, onClick: () -> Unit) {
    val c = Tone
    val shape = ContinuousShape(8.dp)
    val ink = if (armed) Color.White else c.foreground
    val base = Modifier.clip(shape).background(if (armed) c.accent else c.elevated).border(0.7.dp, c.border, shape).plainClick(onClick = onClick)
    if (symbol) {
        Box(base.size(width = 30.dp, height = 28.dp), contentAlignment = Alignment.Center) { SfIcon(label, 11.5f, ink) }
        return
    }
    Box(base.heightIn(min = 28.dp).widthIn(min = 32.dp).padding(horizontal = if (chip) 6.dp else 7.dp), contentAlignment = Alignment.Center) {
        Text(label, style = if (chip) VibeType.system(13f, FontWeight.SemiBold) else VibeType.system(11.5f, FontWeight.SemiBold, mono = true), color = ink, maxLines = 1)
    }
}

/** `trackpadButton`: a symbol and a title (12 semibold) in a 38 high, radius 11 box with a 0.8 border. */
@Composable
private fun DeckButton(title: String?, modifier: Modifier, active: Boolean = false, symbol: String, symbolSize: Float = 12f, description: String? = null, onClick: () -> Unit) {
    val c = Tone
    val shape = ContinuousShape(11.dp)
    val ink = if (active) Color.White else c.foreground
    Row(
        modifier.height(38.dp).clip(shape).background(if (active) c.accent else c.elevated).border(0.8.dp, c.border, shape)
            .plainClick(label = description, onClick = onClick),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (title != null) 5.dp else 0.dp, Alignment.CenterHorizontally),
    ) {
        SfIcon(symbol, symbolSize, ink)
        if (title != null) Text(title, style = VibeType.system(12f, FontWeight.SemiBold), color = ink, maxLines = 1)
    }
}

/** The multi-touch surface of the trackpad. Gains are the iPhone's: a swipe over the whole pad crosses the screen one and a half times. */
@Composable
private fun TrackpadSurface(model: RemoteDesktopModel, controlling: Boolean) {
    val density = LocalDensity.current.density
    val haptics = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val taps = remember { TapSequencer() }
    val currentModel by rememberUpdatedState(model)
    Box(Modifier.fillMaxSize().pointerInput(controlling) {
        if (!controlling) return@pointerInput
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            val m = currentModel
            val startedAt = nowSeconds()
            var maxFingers = 1
            var travel = 0f
            var scrolling = false
            var lastCentroid = down.position
            var lastCount = 1
            val engine = TrackpadScrollEngine()
            val width = max(size.width.toFloat() / density, 200f)
            val height = max(size.height.toFloat() / density, 140f)
            do {
                val event = awaitPointerEvent()
                val pressed = event.changes.filter { it.pressed }
                if (pressed.size > maxFingers) maxFingers = pressed.size
                if (pressed.size == 1 && maxFingers == 1) {
                    val change = pressed[0]
                    val d = change.position - change.previousPosition
                    travel += d.getDistance()
                    if (d != Offset.Zero) {
                        val (cx, cy) = m.cursor
                        val at = (cx + d.x / density / width * 145.0).coerceIn(0.0, 100.0) to (cy + d.y / density / height * 145.0).coerceIn(0.0, 100.0)
                        m.cursor = at
                        m.input { moveMouse(at.first, at.second) }
                    }
                    change.consume()
                } else if (pressed.size >= 2) {
                    val centroid = pressed.fold(Offset.Zero) { acc, p -> acc + p.position } / pressed.size.toFloat()
                    if (lastCount < 2) lastCentroid = centroid
                    val dd = centroid - lastCentroid
                    lastCentroid = centroid
                    travel += dd.getDistance()
                    if (travel > TouchPolicy.TAP_SLOP.toFloat() * density) {
                        if (!scrolling) { scrolling = true; m.input { boostStream(); moveMouse(m.cursor.first, m.cursor.second) } }
                        val step = engine.add(dd.x / density.toDouble(), dd.y / density.toDouble(), nowSeconds())
                        if (step.dx != 0 || step.dy != 0) m.input { scrollTrackpad(step.dx, step.dy, ScrollPhase.Changed) }
                    }
                    pressed.forEach { it.consume() }
                }
                lastCount = pressed.size
            } while (event.changes.any { it.pressed })
            val duration = nowSeconds() - startedAt
            val slop = TouchPolicy.TAP_SLOP.toFloat() * density
            when {
                scrolling -> m.input { scrollTrackpad(0, 0, ScrollPhase.Ended) }
                maxFingers == 1 && travel < slop && duration < TouchPolicy.TAP_MAX_DURATION -> {
                    when (val outcome = taps.tap(m.cursor.first, m.cursor.second, nowSeconds())) {
                        is TapSequencer.Outcome.Double -> {
                            m.lastClick = m.cursor
                            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                            m.input { boostStream(); click(m.cursor.first, m.cursor.second, RemoteDesktopSession.Button.Left, true) }
                        }
                        is TapSequencer.Outcome.DeferSingle -> scope.launch {
                            delay((TouchPolicy.DOUBLE_TAP_WINDOW * 1000).toLong())
                            if (taps.windowEnded(outcome.token)) {
                                currentModel.lastClick = currentModel.cursor
                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                currentModel.let { mm -> mm.input { boostStream(); click(mm.cursor.first, mm.cursor.second, RemoteDesktopSession.Button.Left, false) } }
                            }
                        }
                    }
                }
                maxFingers == 2 && travel < slop && duration < TouchPolicy.TAP_MAX_DURATION -> {
                    m.lastClick = m.cursor
                    haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    m.input { boostStream(); click(m.cursor.first, m.cursor.second, RemoteDesktopSession.Button.Right, false) }
                }
            }
        }
    })
}
