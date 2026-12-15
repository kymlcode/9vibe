package cc.ninevibe.android.ui

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.border
import androidx.compose.ui.draw.alpha
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import kotlinx.coroutines.launch

/** One row of a [VibeMenuSheet] (the iPhone's `VibeMenuItem`). */
data class MenuItem(
    val id: String,
    val title: String,
    val subtitle: String? = null,
    val icon: ImageVector? = null,
    val tint: Color? = null,
    val selected: Boolean = false,
    val destructive: Boolean = false,
    val disabled: Boolean = false,
    val action: () -> Unit,
)

data class MenuSection(val id: String, val items: List<MenuItem>, val title: String? = null, val info: List<String> = emptyList())

data class MenuSpec(val title: String, val sections: List<MenuSection>, val subtitle: String? = null, val icon: ImageVector? = null)

/**
 * A bottom sheet of grouped actions: the one menu shape of the hub, the canvas and the blocks (the iPhone's `VibeMenuSheet`). The
 * header is the surface colour with a hairline under it, the body the background colour with elevated, bordered, 12 rounded groups.
 * The iPhone picks the detents from the number of rows (`preferredDetents`): a short menu is exactly as high as its rows, a middle one
 * 62 percent, a long one half the screen and then full.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VibeMenuSheet(spec: MenuSpec, onDismiss: () -> Unit) {
    val c = Hub.colors
    val visible = spec.sections.filter { it.items.isNotEmpty() || it.info.isNotEmpty() }
    val rows = visible.sumOf { it.items.size + if (it.info.isEmpty()) 0 else 1 }
    val estimated = 112f + visible.count { it.title != null } * 26f + rows * 52f + maxOf(0, visible.size - 1) * 14f
    val short = estimated <= 360f
    val middle = !short && estimated <= 540f
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = short || middle)
    val scope = rememberCoroutineScope()
    fun close(then: (() -> Unit)? = null) { scope.launch { state.hide() }.invokeOnCompletion { onDismiss(); then?.invoke() } }
    val iconTint = c.accent
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = state, containerColor = c.background, contentColor = c.foreground, shape = androidx.compose.foundation.shape.RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)) {
        val size = when {
            short -> Modifier.height(maxOf(220f, estimated).dp - 20.dp)
            middle -> Modifier.fillMaxHeight(0.62f)
            else -> Modifier.fillMaxHeight(0.92f)
        }
        Column(Modifier.navigationBarsPadding().then(size)) {
            Row(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 18.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                spec.icon?.let { Icon(it, null, tint = iconTint, modifier = Modifier.size(19.5.dp)) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(spec.title, style = VibeType.headline.with(c.foreground, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    spec.subtitle?.takeIf { it.isNotEmpty() }?.let { Text(it, style = VibeType.caption2.with(c.muted), maxLines = 1, overflow = TextOverflow.MiddleEllipsis) }
                }
                Box(Modifier.size(30.dp).clip(CircleShape).background(c.elevated).clickable { close() }, contentAlignment = Alignment.Center) {
                    SfIcon("xmark", 14f, c.muted, description = stringResource(R.string.close))
                }
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
            Column(Modifier.weight(1f, fill = true).verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                visible.forEach { section ->
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        section.title?.takeIf { it.isNotEmpty() }?.let { Text(it, style = VibeType.caption.with(c.muted, FontWeight.SemiBold), modifier = Modifier.padding(horizontal = 4.dp)) }
                        if (section.info.isNotEmpty()) Column(
                            Modifier.fillMaxWidth().clip(ContinuousShape(12.dp)).background(c.elevated).border(1.dp, c.border, ContinuousShape(12.dp)).padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) { section.info.forEach { line -> Text(line, style = VibeType.caption.with(c.muted)) } }
                        if (section.items.isNotEmpty()) Column(Modifier.fillMaxWidth().clip(ContinuousShape(12.dp)).background(c.elevated).border(1.dp, c.border, ContinuousShape(12.dp))) {
                            section.items.forEachIndexed { i, item ->
                                MenuRow(item) { close(item.action) }
                                if (i < section.items.size - 1) Box(Modifier.fillMaxWidth().padding(start = 50.dp).height(0.5.dp).background(c.border.copy(alpha = 0.75f)))
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun MenuRow(item: MenuItem, onClick: () -> Unit) {
    val c = Hub.colors
    val red = VibeSystemColors.red.of(c.isLight)
    val tint = if (item.destructive) red else item.tint ?: c.accent
    Row(
        Modifier.fillMaxWidth().alpha(if (item.disabled) 0.42f else 1f)
            .background(if (item.selected) c.accent.copy(alpha = 0.08f) else Color.Transparent)
            .clickable(enabled = !item.disabled, onClick = onClick)
            .padding(horizontal = 13.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(11.dp),
    ) {
        if (item.icon != null) Box(Modifier.size(28.dp).clip(ContinuousShape(7.dp)).background(tint.copy(alpha = if (item.destructive) 0.14f else 0.12f)), contentAlignment = Alignment.Center) {
            Icon(item.icon, null, tint = tint, modifier = Modifier.size(17.5.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
            Text(item.title, style = VibeType.subheadline.with(if (item.destructive) red else c.foreground, if (item.selected) FontWeight.SemiBold else FontWeight.Medium), maxLines = 1, overflow = TextOverflow.Ellipsis)
            item.subtitle?.takeIf { it.isNotEmpty() }?.let { Text(it, style = VibeType.caption2.with(c.muted), maxLines = 2, overflow = TextOverflow.Ellipsis) }
        }
        if (item.selected) SfIcon("checkmark.circle.fill", 16f, c.accent)
    }
}
