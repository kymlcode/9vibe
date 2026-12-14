package cc.ninevibe.android.ui

import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.shape.RoundedCornerShape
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

private val Destructive = Color(0xFFFF3B30)

/** A bottom sheet of grouped actions: the one menu shape of the hub, the canvas and the blocks (the iPhone's `VibeMenuSheet`). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VibeMenuSheet(spec: MenuSpec, onDismiss: () -> Unit) {
    val c = Hub.colors
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scope = rememberCoroutineScope()
    fun close(then: (() -> Unit)? = null) { scope.launch { state.hide() }.invokeOnCompletion { onDismiss(); then?.invoke() } }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = state, containerColor = c.background, contentColor = c.foreground) {
        Column(Modifier.navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                spec.icon?.let { Icon(it, null, tint = c.accent, modifier = Modifier.size(20.dp)); Spacer(Modifier.width(10.dp)) }
                Column(Modifier.weight(1f)) {
                    Text(spec.title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    spec.subtitle?.takeIf { it.isNotEmpty() }?.let { Text(it, fontSize = 12.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                }
                Box(
                    Modifier.size(30.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).clickable { close() },
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Default.Close, stringResource(R.string.close), tint = c.muted, modifier = Modifier.size(16.dp)) }
            }
            HorizontalDivider(color = c.border, thickness = 0.5.dp)
            Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                spec.sections.filter { it.items.isNotEmpty() || it.info.isNotEmpty() }.forEach { section ->
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        section.title?.let { Text(it.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.padding(horizontal = 4.dp)) }
                        section.info.forEach { line ->
                            Text(line, fontSize = 12.sp, color = c.muted, modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(c.elevated).padding(horizontal = 14.dp, vertical = 10.dp))
                        }
                        if (section.items.isNotEmpty()) {
                            Surface(shape = RoundedCornerShape(12.dp), color = c.elevated, border = BorderStroke(1.dp, c.border)) {
                                Column {
                                    section.items.forEachIndexed { i, item ->
                                        if (i > 0) HorizontalDivider(Modifier.padding(start = 50.dp), color = c.border.copy(alpha = 0.75f), thickness = 0.5.dp)
                                        MenuRow(item) { close(item.action) }
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
        }
    }
}

@Composable
private fun MenuRow(item: MenuItem, onClick: () -> Unit) {
    val c = Hub.colors
    val tint = if (item.destructive) Destructive else item.tint ?: c.accent
    Row(
        Modifier.fillMaxWidth()
            .background(if (item.selected) c.accent.copy(alpha = 0.08f) else Color.Transparent)
            .let { if (item.disabled) it else it.clickable(onClick = onClick) }
            .padding(horizontal = 13.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (item.icon != null) {
            Box(Modifier.size(28.dp).clip(RoundedCornerShape(7.dp)).background(tint.copy(alpha = if (item.destructive) 0.14f else 0.12f)), contentAlignment = Alignment.Center) {
                Icon(item.icon, null, tint = tint, modifier = Modifier.size(16.dp))
            }
            Spacer(Modifier.width(10.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(
                item.title, fontSize = 15.sp, fontWeight = if (item.selected) FontWeight.SemiBold else FontWeight.Medium,
                color = if (item.destructive) Destructive else c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            item.subtitle?.let { Text(it, fontSize = 11.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        if (item.selected) Icon(Icons.Default.Check, null, tint = c.accent, modifier = Modifier.size(18.dp))
    }
    if (item.disabled) Box(Modifier.fillMaxWidth().height(0.dp))
}
