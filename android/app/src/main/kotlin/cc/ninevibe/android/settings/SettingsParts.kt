package cc.ninevibe.android.settings

import cc.ninevibe.android.design.ContinuousShape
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
import androidx.compose.foundation.layout.widthIn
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
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeSystemColors
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.LocalIndication
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.text.TextStyle
import cc.ninevibe.android.ui.Hub

/** The icon the iPhone names by SF Symbol (docs/android-design-parity.md, section 4). */
internal fun sfIcon(name: String): ImageVector = requireNotNull(VibeIcons.sf(name)) { "no icon for $name" }

/** `.font(.footnote.weight(.medium))` and the other SwiftUI styles the settings use. */
internal val FootnoteMedium: TextStyle get() = VibeType.footnote.copy(fontWeight = FontWeight.Medium)

/** The fill of a grouped card: the surface in the light look, the raised one in the dark (the iPhone's `T3SettingsSection`). */
@Composable
internal fun groupedCardColor(): Color = Hub.colors.let { if (it.isLight) it.surface else it.elevated }

/** The grouped card container of the iPhone's settings: a title above, the rows in a card of radius 24, a footer below. */
@Composable
internal fun SettingsSection(title: String? = null, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    val c = Hub.colors
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (title != null) Text(title, Modifier.padding(horizontal = 8.dp), style = FootnoteMedium, color = c.muted)
        Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.group)).background(groupedCardColor()), content = content)
        if (footer != null) Text(footer, Modifier.padding(horizontal = 14.dp), style = VibeType.footnote, color = c.muted)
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
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val base = modifier.fillMaxWidth().alpha(if (disabled) VibeAlpha.disabled else 1f)
    val clickable = if (onClick != null && !disabled) base.clickable(source, null, onClick = onClick) else base
    // `T3SettingsRowButtonStyle`: a pressed row is tinted 5 percent black (day) or 6 percent white (night).
    val tint = if (pressed) Modifier.background(VibeAlpha.pressedOverlay(c.isLight)) else Modifier
    Row(
        clickable.then(tint).defaultMinSize(minHeight = if (description == null) 56.dp else 68.dp).padding(horizontal = 16.dp, vertical = if (description == null) 12.dp else 13.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) { leading() }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, style = VibeType.body, color = if (isDanger) VibeSystemColors.red.of(c.isLight) else c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (description != null) Text(description, style = VibeType.footnote, color = c.muted)
        }
        Spacer(Modifier.width(8.dp))
        if (!detail.isNullOrEmpty()) Text(detail, Modifier.widthIn(max = IntrinsicWidthLimit), style = VibeType.footnote, color = c.muted, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, textAlign = androidx.compose.ui.text.style.TextAlign.End)
        // `.font(.system(size: 13.5, weight: .semibold))`, muted at 0.45
        if (showChevron) Icon(sfIcon("chevron.right"), null, tint = c.muted.copy(alpha = 0.45f), modifier = Modifier.size(15.dp))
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
    Icon(icon, null, tint = if (isDanger) VibeSystemColors.red.of(c.isLight) else c.foreground.copy(alpha = 0.92f), modifier = Modifier.size(21.dp))
}

/** A row with a switch (the iPhone's `T3SettingsSwitchRow`). */
@Composable
internal fun SettingsSwitchRow(icon: ImageVector, label: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit, disabled: Boolean = false) {
    val c = Hub.colors
    Row(
        Modifier.fillMaxWidth().alpha(if (disabled) VibeAlpha.disabled else 1f).defaultMinSize(minHeight = if (subtitle == null) 56.dp else 68.dp).padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) { MonochromeIcon(icon) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, style = VibeType.body, color = c.foreground)
            if (subtitle != null) Text(subtitle, style = VibeType.footnote, color = c.muted)
        }
        Spacer(Modifier.width(10.dp))
        IosSwitch(checked, onChange, enabled = !disabled)
    }
}

/** A `Toggle` tinted with the accent: a white thumb, the accent track when on, a grey one when off, no outline. */
@Composable
internal fun IosSwitch(checked: Boolean, onChange: (Boolean) -> Unit, enabled: Boolean = true) {
    val c = Hub.colors
    Switch(
        checked, onChange, enabled = enabled,
        colors = SwitchDefaults.colors(
            checkedTrackColor = c.accent, checkedThumbColor = Color.White, checkedBorderColor = Color.Transparent,
            uncheckedTrackColor = (if (c.isLight) Color.Black else Color.White).copy(alpha = if (c.isLight) 0.16f else 0.22f), uncheckedThumbColor = Color.White, uncheckedBorderColor = Color.Transparent,
            disabledCheckedTrackColor = c.accent, disabledCheckedThumbColor = Color.White, disabledCheckedBorderColor = Color.Transparent,
            disabledUncheckedTrackColor = (if (c.isLight) Color.Black else Color.White).copy(alpha = 0.16f), disabledUncheckedThumbColor = Color.White, disabledUncheckedBorderColor = Color.Transparent,
        ),
    )
}
