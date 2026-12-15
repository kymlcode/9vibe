package cc.ninevibe.android.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.ui.Hub

/** The fill of a grouped card: the surface in the light look, the raised one in the dark (the iPhone's `T3SettingsSection`). */
@Composable
internal fun groupedCardColor(): Color = Hub.colors.let { if (it.isLight) it.surface else it.elevated }

/** The grouped card container of the iPhone's settings: a title above, the rows in a card of radius 24, a footer below. */
@Composable
internal fun SettingsSection(title: String? = null, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    val c = Hub.colors
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (title != null) Text(title, Modifier.padding(horizontal = 8.dp), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = c.muted)
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(groupedCardColor()), content = content)
        if (footer != null) Text(footer, Modifier.padding(horizontal = 14.dp), fontSize = 13.sp, color = c.muted)
    }
}

/** The thin line between rows of a card, inset to the text. */
@Composable
internal fun SettingsDivider(leadingInset: Dp = 52.dp) {
    val c = Hub.colors
    HorizontalDivider(Modifier.padding(start = leadingInset), thickness = 0.5.dp, color = c.border.copy(alpha = if (c.isLight) 0.6f else 0.45f))
}

/** A row of a card: a 24 dp icon (or any leading view), a label with an optional description, a muted value and a chevron. */
@Composable
internal fun SettingsRow(
    label: String,
    modifier: Modifier = Modifier,
    description: String? = null,
    detail: String? = null,
    showChevron: Boolean = true,
    isDanger: Boolean = false,
    disabled: Boolean = false,
    onClick: (() -> Unit)? = null,
    leading: @Composable () -> Unit,
) {
    val c = Hub.colors
    val base = modifier.fillMaxWidth().alpha(if (disabled) 0.45f else 1f)
    val clickable = if (onClick != null && !disabled) base.clickable(onClick = onClick) else base
    Row(
        clickable.defaultMinSize(minHeight = if (description == null) 56.dp else 68.dp).padding(horizontal = 16.dp, vertical = if (description == null) 12.dp else 13.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) { leading() }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, fontSize = 16.sp, color = if (isDanger) Color(0xFFFF3B30) else c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (description != null) Text(description, fontSize = 13.sp, color = c.muted)
        }
        if (!detail.isNullOrEmpty()) Text(detail, Modifier.width(IntrinsicWidthLimit), fontSize = 13.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, textAlign = androidx.compose.ui.text.style.TextAlign.End)
        if (showChevron) Icon(Icons.Default.ChevronRight, null, tint = c.muted.copy(alpha = 0.45f), modifier = Modifier.size(18.dp))
    }
}

private val IntrinsicWidthLimit = 160.dp

@Composable
internal fun SettingsRow(
    icon: ImageVector,
    label: String,
    modifier: Modifier = Modifier,
    description: String? = null,
    detail: String? = null,
    showChevron: Boolean = true,
    isDanger: Boolean = false,
    disabled: Boolean = false,
    onClick: (() -> Unit)? = null,
) = SettingsRow(label, modifier, description, detail, showChevron, isDanger, disabled, onClick) { MonochromeIcon(icon, isDanger) }

@Composable
internal fun MonochromeIcon(icon: ImageVector, isDanger: Boolean = false) {
    val c = Hub.colors
    Icon(icon, null, tint = if (isDanger) Color(0xFFFF3B30) else c.foreground.copy(alpha = 0.92f), modifier = Modifier.size(22.dp))
}

/** A row with a switch (the iPhone's `T3SettingsSwitchRow`). */
@Composable
internal fun SettingsSwitchRow(icon: ImageVector, label: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit, disabled: Boolean = false) {
    val c = Hub.colors
    Row(
        Modifier.fillMaxWidth().alpha(if (disabled) 0.45f else 1f).defaultMinSize(minHeight = if (subtitle == null) 56.dp else 68.dp).padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) { MonochromeIcon(icon) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, fontSize = 16.sp, color = c.foreground)
            if (subtitle != null) Text(subtitle, fontSize = 13.sp, color = c.muted)
        }
        Spacer(Modifier.width(2.dp))
        Switch(checked, onChange, enabled = !disabled, colors = SwitchDefaults.colors(checkedTrackColor = c.accent, checkedThumbColor = Color.White))
    }
}
