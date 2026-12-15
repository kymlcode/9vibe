package cc.ninevibe.android.ui

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.text.font.FontWeight
import cc.ninevibe.android.design.VibeMaterial
import cc.ninevibe.android.design.VibeType
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.key
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.res.stringResource
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.store.Computer
import cc.ninevibe.workspace.Axis
import cc.ninevibe.workspace.Block
import cc.ninevibe.workspace.DockEdge
import cc.ninevibe.workspace.Point
import cc.ninevibe.workspace.Rect
import cc.ninevibe.workspace.Size
import cc.ninevibe.workspace.StructuredDivider
import cc.ninevibe.workspace.TiledLayout
import cc.ninevibe.workspace.TiledSizing
import cc.ninevibe.workspace.Workspace
import cc.ninevibe.workspace.WorkspaceModel
import cc.ninevibe.workspace.applyDividerDrag
import cc.ninevibe.workspace.resetTiledSizing
import cc.ninevibe.workspace.structuredTiledLayout
import java.util.UUID

private val MIN_WINDOW_DP = Size(150.0, 120.0)

private fun Double.dp(): Dp = this.toFloat().dp

private fun Modifier.place(r: Rect): Modifier = this.offset(r.x.dp(), r.y.dp()).size(r.width.dp(), r.height.dp())

/** The canvas: the blocks of the workspace laid out by its mode (tabs, tiled in one of its shapes, floating windows). */
@Composable
internal fun CanvasBody(model: AppModel, ws: WorkspaceModel, onPairAgain: (Computer) -> Unit, showMenu: (MenuSpec) -> Unit, onHud: (ResizeHud?) -> Unit, modifier: Modifier = Modifier) {
    @Suppress("UNUSED_EXPRESSION") model.workspaceTick
    BoxWithConstraints(modifier.fillMaxSize()) {
        val rect = Rect(0.0, 0.0, maxWidth.value.toDouble(), maxHeight.value.toDouble())
        val w = ws.workspace
        fun block(id: UUID): Block? = w.block(id)
        @Composable
        fun view(id: UUID, frame: Rect?, modifier: Modifier = Modifier, chrome: WindowChrome? = null) {
            val b = block(id) ?: return
            key(id) {
                BlockView(model, ws, b, focused = w.focused == id || (w.mode == Workspace.Mode.Tabs && w.activeTabId == id), mode = w.mode, maximised = w.maximised == id,
                    onPairAgain = onPairAgain, modifier = (if (frame != null) Modifier.place(frame) else Modifier.fillMaxSize()).then(modifier), chrome = chrome, showMenu = showMenu)
            }
        }
        when (w.mode) {
            Workspace.Mode.Tabs -> {
                val id = w.activeTabId
                val density = LocalDensity.current
                val isDesktop = id?.let { block(it)?.kind?.isDesktop } == true
                Box(Modifier.fillMaxSize().then(if (isDesktop) Modifier else Modifier.pointerInput(id) {
                    var total = 0f
                    detectHorizontalDragGestures(
                        onDragStart = { total = 0f },
                        onDragEnd = { if (total < -with(density) { 90.dp.toPx() }) ws.selectAdjacentBlock(1) else if (total > with(density) { 90.dp.toPx() }) ws.selectAdjacentBlock(-1) },
                        onDragCancel = { total = 0f },
                    ) { _, delta -> total += delta }
                })) { if (id != null) view(id, null) }
            }
            Workspace.Mode.Tiled -> {
                val structured = w.structuredTiledLayout(rect)
                if (structured != null) StructuredCanvas(model, ws, structured, rect, onHud) { id, frame -> view(id, frame) }
                else ClassicTiled(ws, rect, onHud) { id, frame, chrome -> view(id, frame, chrome = chrome) }
            }
            Workspace.Mode.Windows -> WindowsCanvas(model, ws, rect) { id, frame, chrome -> view(id, frame, chrome = chrome) }
        }
    }
}

// structured tiled layouts: stacked, grid, main and stack

@Composable
private fun StructuredCanvas(
    model: AppModel, ws: WorkspaceModel, layout: cc.ninevibe.workspace.StructuredTiledLayout, canvas: Rect, onHud: (ResizeHud?) -> Unit,
    block: @Composable (UUID, Rect) -> Unit,
) {
    layout.pinnedFrames.forEach { block(it.id, it.frame) }
    val vp = layout.scrollViewport
    Box(Modifier.offset(vp.x.dp(), vp.y.dp()).size(vp.width.dp(), vp.height.dp()).verticalScroll(rememberScrollState())) {
        Box(Modifier.size(layout.scrollContentSize.width.dp(), layout.scrollContentSize.height.dp())) {
            layout.scrollFrames.forEach { block(it.id, it.frame) }
            layout.scrollDividers.forEach { StructuredDividerHandle(model, ws, it, onHud) }
        }
    }
    layout.pinnedDividers.forEach { StructuredDividerHandle(model, ws, it, onHud) }
}

/** What the live label of a border drag shows: the mode, and the metric (a row height in points, or the two shares in percent). */
internal data class ResizeHud(val synced: Boolean, val metric: String?)

internal fun dividerMetric(div: StructuredDivider, sizing: TiledSizing): String? = when (val role = div.role) {
    is StructuredDivider.Role.RowBoundary -> {
        val units = sizing.normalizedRowUnits(role.rowCount)
        units.getOrNull(minOf(role.index, maxOf(0, role.rowCount - 1)))?.let { "${Math.round(div.baseSlotHeight * it)}pt" }
    }
    is StructuredDivider.Role.GridColumn -> {
        val ratios = sizing.normalizedColumnRatios(role.rowCount)
        ratios.getOrNull(minOf(role.rowIndex, maxOf(0, role.rowCount - 1)))?.let { val pct = Math.round(it * 100); "$pct% / ${100 - pct}%" }
    }
    StructuredDivider.Role.MainColumn -> { val pct = Math.round(TiledSizing.clampMainRatio(sizing.mainColumnRatio) * 100); "$pct% / ${100 - pct}%" }
}

@Composable
private fun StructuredDividerHandle(model: AppModel, ws: WorkspaceModel, divider: StructuredDivider, onHud: (ResizeHud?) -> Unit) {
    val c = Hub.colors
    val current by rememberUpdatedState(divider)
    val synced = model.syncAllBorders
    val syncedNow by rememberUpdatedState(synced)
    val density = LocalDensity.current
    val vertical = divider.axis == Axis.Vertical          // a horizontal line between rows
    val f = divider.frame
    var active by remember(divider.id) { mutableStateOf(false) }
    // The touch area is 28 by 64..120 (or 84..144 by 28) around the middle of the gap; the pill grows from 4 by 44 to 5.5 by 56 while held.
    val hitW = if (vertical) (f.width * 0.48).coerceIn(84.0, 144.0).dp() else 28.dp
    val hitH = if (vertical) 28.dp else (f.height * 0.55).coerceIn(64.0, 120.0).dp()
    val pillLong by animateDpAsState(if (active) 56.dp else 44.dp, tween(120), label = "pillLong")
    val pillThick by animateDpAsState(if (active) 5.5.dp else 4.dp, tween(120), label = "pillThick")
    val pillColor = if (active) c.accent else if (synced) c.accent.copy(alpha = 0.68f) else c.foreground.copy(alpha = 0.48f)
    val centreX = (f.x + f.width / 2).dp()
    val centreY = (f.y + f.height / 2).dp()
    if (active) {
        // The line the border will have, drawn under the pill while it is held.
        val line = Modifier.offset(centreX - (if (vertical) (f.width.dp() - 8.dp).coerceAtLeast(0.dp) else 2.5.dp) / 2, centreY - (if (vertical) 2.5.dp else (f.height.dp() - 8.dp).coerceAtLeast(0.dp)) / 2)
            .size(if (vertical) (f.width.dp() - 8.dp).coerceAtLeast(0.dp) else 2.5.dp, if (vertical) 2.5.dp else (f.height.dp() - 8.dp).coerceAtLeast(0.dp))
        Box(line.clip(RoundedCornerShape(1.5.dp)).background(c.accent.copy(alpha = 0.55f)))
    }
    Box(
        Modifier.offset(centreX - hitW / 2, centreY - hitH / 2).size(hitW, hitH)
            .pointerInput(divider.id) { detectTapGestures(onDoubleTap = { ws.update { it.resetTiledSizing() } }) }
            .pointerInput(divider.id) {
                var start = TiledSizing(); var tx = 0f; var ty = 0f
                detectDragGestures(
                    onDragStart = { start = ws.workspace.tiledSizing; tx = 0f; ty = 0f; active = true; onHud(ResizeHud(syncedNow, dividerMetric(current, start))) },
                    onDragEnd = { ws.persist(); active = false; onHud(null) },
                    onDragCancel = { ws.persist(); active = false; onHud(null) },
                ) { change, amount ->
                    change.consume(); tx += amount.x; ty += amount.y
                    ws.update(save = false) { it.applyDividerDrag(current, tx.toDouble() / density.density, ty.toDouble() / density.density, start, syncedNow) }
                    onHud(ResizeHud(syncedNow, dividerMetric(current, ws.workspace.tiledSizing)))
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(if (vertical) pillLong else pillThick, if (vertical) pillThick else pillLong).clip(CircleShape).background(pillColor))
    }
}

// the classic split tree (a layout made before, or by docking)

@Composable
private fun ClassicTiled(ws: WorkspaceModel, rect: Rect, onHud: (ResizeHud?) -> Unit, block: @Composable (UUID, Rect, WindowChrome) -> Unit) {
    val c = Hub.colors
    val layout = ws.workspace.tiledLayout(rect.insetBy(4.0, 4.0))
    val layoutNow by rememberUpdatedState(layout)
    // A block's title dragged onto another docks it to the nearest edge of that one; the half it would take is shaded meanwhile.
    var docking by remember { mutableStateOf<Pair<UUID, Pair<UUID, DockEdge>?>?>(null) }
    val density = LocalDensity.current
    layout.frames.forEach { placement ->
        val id = placement.id
        val origin by rememberUpdatedState(placement.frame)
        val header = Modifier.pointerInput(id) {
            if (ws.workspace.maximised == null) detectDragGestures(
                onDragStart = { docking = id to null },
                onDragEnd = {
                    val target = docking?.second
                    docking = null
                    if (target != null && target.first != id) ws.update { it.dock(id, target.first, target.second) }
                },
                onDragCancel = { docking = null },
            ) { change, _ ->
                change.consume()
                val at = Point(origin.x + change.position.x / density.density, origin.y + change.position.y / density.density)
                docking = id to layoutNow.dropTarget(at)
            }
        }
        block(id, placement.frame, WindowChrome(header, Modifier) {})
    }
    docking?.second?.takeIf { it.first != docking?.first }?.let { (targetId, edge) ->
        layout.frameOf(targetId)?.let { f ->
            val half = when (edge) {
                DockEdge.Leading -> Rect(f.x, f.y, f.width / 2, f.height)
                DockEdge.Trailing -> Rect(f.x + f.width / 2, f.y, f.width / 2, f.height)
                DockEdge.Top -> Rect(f.x, f.y, f.width, f.height / 2)
                DockEdge.Bottom -> Rect(f.x, f.y + f.height / 2, f.width, f.height / 2)
            }
            Box(Modifier.place(half).clip(ContinuousShape(8.dp)).background(c.accent.copy(alpha = 0.3f)).border(2.dp, c.accent, ContinuousShape(8.dp)))
        }
    }
    layout.dividers.forEach { div ->
        key(div.path) {
            val current by rememberUpdatedState(div)
            val density = LocalDensity.current
            val f = div.frame
            val horizontal = div.axis == Axis.Horizontal
            // 22 across and at most 76 along, centred on the gap (the iPhone's `classicDividerHandle`).
            val hitW = if (horizontal) 22.dp else minOf(f.width, 76.0).dp()
            val hitH = if (horizontal) minOf(f.height, 76.0).dp() else 22.dp
            val box = Modifier.offset((f.x + f.width / 2).dp() - hitW / 2, (f.y + f.height / 2).dp() - hitH / 2).size(hitW, hitH)
            Box(
                box.pointerInput(div.path) {
                    var tx = 0f; var ty = 0f
                    detectDragGestures(onDragStart = { tx = 0f; ty = 0f }, onDragEnd = { ws.persist() }, onDragCancel = { ws.persist() }) { change, amount ->
                        change.consume(); tx += amount.x; ty += amount.y
                        val start = current.frame
                        val point = Point(start.midX + tx / density.density, start.midY + ty / density.density)
                        ws.update(save = false) { it.setRatio(current.ratio(point), current.path) }
                    }
                },
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.size(if (horizontal) 4.dp else 40.dp, if (horizontal) 40.dp else 4.dp).clip(CircleShape).background(c.accent.copy(alpha = 0.65f)))
            }
        }
    }
}

// floating windows

@Composable
private fun androidx.compose.foundation.layout.BoxScope.WindowsCanvas(model: AppModel, ws: WorkspaceModel, rect: Rect, window: @Composable (UUID, Rect, WindowChrome) -> Unit) {
    val density = LocalDensity.current
    val w = ws.workspace
    w.windowLayout(rect).forEach { placement ->
        val id = placement.id
        val header = Modifier.pointerInput(id) {
            var start = Point(0.0, 0.0); var tx = 0f; var ty = 0f
            detectDragGestures(
                onDragStart = {
                    tx = 0f; ty = 0f
                    ws.update(save = false) { it.raise(id) }
                    start = ws.workspace.window(id)?.frame?.origin ?: Point(0.0, 0.0)
                },
                onDragEnd = { ws.persist() },
                onDragCancel = { ws.persist() },
            ) { change, amount ->
                change.consume(); tx += amount.x; ty += amount.y
                ws.update(save = false) { it.moveWindow(id, Point(start.x + tx / density.density / rect.width, start.y + ty / density.density / rect.height)) }
            }
        }
        val resize = Modifier.pointerInput(id) {
            var start = Size(0.0, 0.0); var tx = 0f; var ty = 0f
            detectDragGestures(
                onDragStart = { tx = 0f; ty = 0f; start = ws.workspace.window(id)?.frame?.size ?: Size(0.0, 0.0) },
                onDragEnd = { ws.persist() },
                onDragCancel = { ws.persist() },
            ) { change, amount ->
                change.consume(); tx += amount.x; ty += amount.y
                ws.update(save = false) {
                    it.resizeWindow(id, Size(start.width + tx / density.density / rect.width, start.height + ty / density.density / rect.height),
                        Size(MIN_WINDOW_DP.width / rect.width, MIN_WINDOW_DP.height / rect.height))
                }
            }
        }
        window(id, placement.frame, WindowChrome(header, resize) { ws.update { it.minimise(id) } })
    }
    val minimised = w.minimisedIds
    if (minimised.isNotEmpty()) {
        val c = Hub.colors
        // Thin-material capsules, footnote medium, 12 by 7, 8 apart, 8 above the bottom edge.
        Row(Modifier.align(Alignment.BottomCenter).horizontalScroll(rememberScrollState()).padding(start = 12.dp, end = 12.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            minimised.forEach { id ->
                val b = w.block(id) ?: return@forEach
                Row(
                    Modifier.clip(CircleShape).background(VibeMaterial.color(VibeMaterial.Thickness.Thin, c.isLight)).clickable { ws.update { it.restore(id) } }.padding(horizontal = 12.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    BlockMark(model, ws, b, c.foreground, 13f)
                    Text(blockTitle(model, ws, b), style = VibeType.footnote.with(c.foreground, FontWeight.Medium), maxLines = 1)
                }
            }
        }
    }
}
