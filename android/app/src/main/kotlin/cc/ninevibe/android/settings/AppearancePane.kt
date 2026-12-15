package cc.ninevibe.android.settings

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.LightMode
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.look.AppThemePreset
import cc.ninevibe.android.look.LookSettings
import cc.ninevibe.android.look.PreviewSpec
import cc.ninevibe.android.look.TerminalTheme
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeFonts
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow

private enum class ThemeFilter { All, Dark, Light }

/** Settings, Appearance (the iPhone's theme gallery): colour scheme cards, the six app themes with a day and a night orb each, and the terminal. */
@Composable
internal fun AppearancePane(look: LookSettings) {
    val c = Hub.colors
    var slot by remember { mutableStateOf(look.activeSlot) }
    var filter by remember { mutableStateOf(ThemeFilter.All) }
    var showAll by remember { mutableStateOf(false) }
    // The slot being edited follows the system look while the mode is "system", as on the iPhone.
    LaunchedEffect(look.systemIsLight, look.appearanceMode) { if (look.appearanceMode == LookSettings.AppearanceMode.System) slot = look.activeSlot }
    val haptics = LocalHapticFeedback.current
    fun tick() = haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 18.dp, end = 18.dp, top = 14.dp, bottom = 96.dp), verticalArrangement = Arrangement.spacedBy(26.dp)) {
        // 1. Colour scheme
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SectionLabel(stringResource(R.string.ap_color_scheme))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                listOf(
                    Triple(LookSettings.AppearanceMode.System, R.string.st_system, Unit), Triple(LookSettings.AppearanceMode.Day, R.string.ap_light, Unit), Triple(LookSettings.AppearanceMode.Night, R.string.ap_dark, Unit),
                ).forEach { (mode, label, _) ->
                    val selected = look.appearanceMode == mode
                    val (press, pressMod) = rememberPressScale(0.97f)
                    Column(
                        Modifier.weight(1f).then(pressMod).clip(ContinuousShape(VibeRadius.hero))
                            .background(if (selected) c.accent.copy(alpha = if (c.isLight) 0.08f else VibeAlpha.accentTintStrong) else c.elevated)
                            .border(if (selected) 2.dp else 1.dp, if (selected) c.accent else c.border.copy(alpha = 0.85f), ContinuousShape(VibeRadius.hero))
                            .semantics { this.selected = selected }
                            .clickable(press, null, role = Role.RadioButton) {
                                tick(); look.chooseAppearanceMode(mode)
                                slot = when (mode) { LookSettings.AppearanceMode.Day -> LookSettings.Slot.Day; LookSettings.AppearanceMode.Night -> LookSettings.Slot.Night; else -> if (look.systemIsLight) LookSettings.Slot.Day else LookSettings.Slot.Night }
                            }.padding(horizontal = 8.dp, vertical = 11.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(9.dp),
                    ) {
                        PhoneModePreview(mode, look.lightAppPreset.lightPreview, look.darkAppPreset.darkPreview, c.border, c.surface)
                        Text(stringResource(label), style = VibeType.system(14f, if (selected) FontWeight.SemiBold else FontWeight.Normal), color = if (selected) c.foreground else c.muted, maxLines = 1)
                    }
                }
            }
        }
        // 2. Themes
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SectionLabel(stringResource(R.string.ap_themes))
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                AppThemePreset.catalog.chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        pair.forEach { preset -> PresetCard(preset, look, Modifier.weight(1f), ::tick) }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
            }
        }
        // 3. Terminal
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SectionLabel(stringResource(R.string.ap_terminal))
            val shape = ContinuousShape(VibeRadius.panel)
            Column(Modifier.fillMaxWidth().clip(shape).background(c.elevated).border(1.dp, c.border.copy(alpha = 0.85f), shape)) {
                val editing = if (slot == LookSettings.Slot.Day) look.dayTheme else look.nightTheme
                LiveTerminalPreview(editing, look)
                RowLine()
                FontSizeRow(look, ::tick)
                RowLine()
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.width(22.dp), contentAlignment = Alignment.Center) { Icon(sfIcon("terminal"), null, tint = c.muted, modifier = Modifier.size(17.dp)) }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(stringResource(R.string.ap_preserve), style = VibeType.system(15f), color = c.foreground)
                        Text(stringResource(R.string.ap_preserve_sub), style = VibeType.caption, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    IosSwitch(look.preserveNativeCliColors, { tick(); look.choosePreserveNativeCliColors(it) })
                }
                RowLine()
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SlotCard(LookSettings.Slot.Day, slot == LookSettings.Slot.Day, stringResource(R.string.ap_day_terminal), look.dayTheme, Modifier.weight(1f)) { tick(); slot = LookSettings.Slot.Day }
                        SlotCard(LookSettings.Slot.Night, slot == LookSettings.Slot.Night, stringResource(R.string.ap_night_terminal), look.nightTheme, Modifier.weight(1f)) { tick(); slot = LookSettings.Slot.Night }
                    }
                    val all = TerminalTheme.catalog
                    val filtered = when (filter) { ThemeFilter.All -> all; ThemeFilter.Dark -> all.filter { !it.isLight }; ThemeFilter.Light -> all.filter { it.isLight } }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        FilterPill(stringResource(R.string.ap_all), all.size, filter == ThemeFilter.All) { tick(); filter = ThemeFilter.All }
                        FilterPill(stringResource(R.string.ap_dark), all.count { !it.isLight }, filter == ThemeFilter.Dark) { tick(); filter = ThemeFilter.Dark }
                        FilterPill(stringResource(R.string.ap_light), all.count { it.isLight }, filter == ThemeFilter.Light) { tick(); filter = ThemeFilter.Light }
                        Spacer(Modifier.weight(1f))
                        if (filtered.size > 6) Row(Modifier.clickable { showAll = !showAll }.padding(4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(if (showAll) stringResource(R.string.ap_show_less) else stringResource(R.string.ap_all_count, filtered.size), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = c.accent)
                            Icon(sfIcon(if (showAll) "chevron.up" else "chevron.down"), null, tint = c.accent, modifier = Modifier.size(11.dp))
                        }
                    }
                    val shown = if (showAll) filtered else filtered.take(6)
                    val selectedId = if (slot == LookSettings.Slot.Day) look.dayThemeId else look.nightThemeId
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        shown.chunked(2).forEach { pair ->
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                pair.forEach { theme -> ThemeCard(theme, theme.id == selectedId, Modifier.weight(1f)) { tick(); look.assign(theme, slot) } }
                                if (pair.size == 1) Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionLabel(text: String) = Text(text, Modifier.padding(horizontal = 4.dp), style = VibeType.system(13.5f, FontWeight.Medium), color = Hub.colors.muted)

@Composable
private fun RowLine() = Box(Modifier.fillMaxWidth().height(0.6.dp).background(Hub.colors.border.copy(alpha = 0.65f)))

@Composable
private fun LiveTerminalPreview(theme: TerminalTheme, look: LookSettings) {
    val keep = look.preserveNativeCliColors
    val fg = argb(theme.effectiveForeground(keep))
    fun ansi(i: Int) = argb(theme.previewColor(i, keep))
    val size = look.fontSize.coerceIn(11, 17).sp
    val lh = (look.fontSize.coerceIn(11, 17) * 1.2f + 3f).sp // `.lineSpacing(3)` on a line of about 1.2 times the size
    val mono = FontFamily.Monospace
    Column(Modifier.fillMaxWidth().background(argb(theme.background)).padding(horizontal = 16.dp, vertical = 15.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = ansi(2))) { append("→ ") }; withStyle(SpanStyle(color = ansi(6))) { append("tao ") }
                withStyle(SpanStyle(color = ansi(4))) { append("git:(") }; withStyle(SpanStyle(color = ansi(1))) { append("main") }
                withStyle(SpanStyle(color = ansi(4))) { append(") ") }; withStyle(SpanStyle(color = ansi(3))) { append("✗ ") }
                withStyle(SpanStyle(color = fg)) { append("swift test") }
            }, fontSize = size, lineHeight = lh, fontFamily = mono,
        )
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = ansi(2))) { append("✓ 85 passed") }; withStyle(SpanStyle(color = ansi(3))) { append("  △ 0 warnings") }
                withStyle(SpanStyle(color = argb(theme.muted))) { append("  ✗ 0 failed") }
            }, fontSize = size, lineHeight = lh, fontFamily = mono,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(" READY ", Modifier.clip(ContinuousShape(VibeRadius.r3)).background(ansi(2)).padding(horizontal = 3.dp, vertical = 1.dp), fontSize = maxOf(10f, size.value - 1.5f).sp, fontWeight = FontWeight.Bold, fontFamily = mono, color = argb(theme.background))
            Text(theme.name, fontSize = size, lineHeight = lh, fontFamily = mono, color = argb(theme.muted))
            Text("▏", fontSize = size, lineHeight = lh, fontFamily = mono, color = argb(theme.accent))
        }
    }
}

@Composable
private fun FontSizeRow(look: LookSettings, tick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.width(22.dp), contentAlignment = Alignment.Center) { Icon(sfIcon("textformat.size"), null, tint = c.muted, modifier = Modifier.size(17.dp)) }
        Text(stringResource(R.string.ap_font_size), Modifier.weight(1f), style = VibeType.system(15f), color = c.foreground)
        Text("${look.fontSize} pt", Modifier.clip(ContinuousShape(VibeRadius.iconTile)).background(c.surface).padding(horizontal = 8.dp, vertical = 3.dp), style = VibeType.system(13f, FontWeight.Medium, mono = true), color = c.muted)
        val shape = ContinuousShape(VibeRadius.control)
        Row(Modifier.clip(shape).background(c.surface).border(0.8.dp, c.border, shape), verticalAlignment = Alignment.CenterVertically) {
            val canLess = look.fontSize > LookSettings.MIN_FONT_SIZE
            val canMore = look.fontSize < LookSettings.MAX_FONT_SIZE
            Box(Modifier.size(34.dp, 30.dp).clickable(enabled = canLess) { tick(); look.chooseFontSize(look.fontSize - 1) }, contentAlignment = Alignment.Center) { Icon(sfIcon("minus"), null, tint = if (canLess) c.foreground else c.muted.copy(alpha = 0.4f), modifier = Modifier.size(14.dp)) }
            Box(Modifier.size(0.6.dp, 16.dp).background(c.border))
            Box(Modifier.size(34.dp, 30.dp).clickable(enabled = canMore) { tick(); look.chooseFontSize(look.fontSize + 1) }, contentAlignment = Alignment.Center) { Icon(sfIcon("plus"), null, tint = if (canMore) c.foreground else c.muted.copy(alpha = 0.4f), modifier = Modifier.size(14.dp)) }
        }
    }
}

@Composable
private fun SlotCard(slot: LookSettings.Slot, editing: Boolean, title: String, bound: TerminalTheme, modifier: Modifier, onClick: () -> Unit) {
    val c = Hub.colors
    val shape = ContinuousShape(12.dp)
    Row(
        modifier.clip(shape).background(if (editing) c.accent.copy(alpha = if (c.isLight) 0.09f else 0.15f) else c.surface)
            .border(if (editing) 1.5.dp else 0.8.dp, if (editing) c.accent else c.border.copy(alpha = 0.8f), shape)
            .semantics { selected = editing }.clickable(role = Role.Tab, onClick = onClick).padding(horizontal = 10.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(Modifier.size(24.dp).clip(CircleShape).background(argb(bound.background)).border(1.dp, argb(bound.border), CircleShape), contentAlignment = Alignment.Center) { Box(Modifier.size(8.dp).clip(CircleShape).background(argb(bound.accent))) }
        Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(sfIcon(if (slot == LookSettings.Slot.Day) "sun.max" else "moon"), null, tint = if (editing) c.accent else c.muted, modifier = Modifier.size(11.dp))
                Text(title, style = VibeType.system(11f, FontWeight.Medium), color = c.muted, maxLines = 1)
            }
            Text(bound.name, style = VibeType.system(12.5f, FontWeight.SemiBold), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun FilterPill(title: String, count: Int, selected: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    Row(
        Modifier.clip(CircleShape).background(if (selected) c.surface else Color.Transparent).border(0.8.dp, if (selected) c.border else Color.Transparent, CircleShape)
            .semantics { this.selected = selected }.clickable(role = Role.Tab, onClick = onClick).padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(title, style = VibeType.caption.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium), color = if (selected) c.foreground else c.muted)
        Text("$count", style = VibeType.caption2.copy(fontFeatureSettings = VibeFonts.TABULAR_DIGITS), color = (if (selected) c.foreground else c.muted).copy(alpha = 0.75f))
    }
}

@Composable
private fun ThemeCard(theme: TerminalTheme, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Hub.colors
    val shape = ContinuousShape(VibeRadius.row)
    val (press, pressMod) = rememberPressScale(0.97f)
    Row(
        modifier.then(pressMod).clip(shape).background(if (selected) c.accent.copy(alpha = if (c.isLight) 0.08f else VibeAlpha.accentTintStrong) else c.surface)
            .border(if (selected) 1.5.dp else 0.8.dp, if (selected) c.accent else c.border.copy(alpha = 0.7f), shape)
            .semantics { this.selected = selected }.clickable(press, null, role = Role.RadioButton, onClick = onClick).padding(horizontal = 10.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Box(Modifier.size(26.dp).clip(CircleShape).background(argb(theme.background)).border(0.9.dp, argb(theme.border), CircleShape), contentAlignment = Alignment.Center) {
            Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                Box(Modifier.size(4.5.dp).clip(CircleShape).background(argb(theme.ansi.getOrElse(2) { theme.accent })))
                Box(Modifier.size(4.5.dp).clip(CircleShape).background(argb(theme.accent)))
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
            Text(theme.name, style = VibeType.system(12.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(if (theme.isLight) stringResource(R.string.ap_light) else stringResource(R.string.ap_dark), style = VibeType.system(10f), color = c.muted, maxLines = 1)
        }
        if (selected) Icon(sfIcon("checkmark.circle.fill"), null, tint = c.accent, modifier = Modifier.size(15.dp))
    }
}

@Composable
private fun PresetCard(preset: AppThemePreset, look: LookSettings, modifier: Modifier, tick: () -> Unit) {
    val c = Hub.colors
    val lightSelected = look.lightAppPresetId == preset.id
    val darkSelected = look.darkAppPresetId == preset.id
    val both = lightSelected && darkSelected
    val shape = ContinuousShape(22.dp)
    val borderColor by animateColorAsState(if (lightSelected || darkSelected) c.accent.copy(alpha = if (both) 0.9f else 0.45f) else c.border.copy(alpha = 0.85f), label = "presetBorder")
    Column(
        modifier.clip(shape).background(if (both) c.accent.copy(alpha = if (c.isLight) 0.07f else 0.12f) else c.elevated).border(if (both) 1.6.dp else 1.dp, borderColor, shape)
            .clickable { tick(); look.assignAppPreset(preset.id, null) }.padding(horizontal = 10.dp, vertical = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OrbChoice(stringResource(R.string.ap_preset_light, preset.name), preset.lightPreview, true, lightSelected) { tick(); look.assignAppPreset(preset.id, LookSettings.Slot.Day) }
            OrbChoice(stringResource(R.string.ap_preset_dark, preset.name), preset.darkPreview, false, darkSelected) { tick(); look.assignAppPreset(preset.id, LookSettings.Slot.Night) }
        }
        Text(preset.name, Modifier.padding(horizontal = 6.dp), style = VibeType.system(15f, FontWeight.Medium), color = c.foreground, maxLines = 1)
    }
}

@Composable
private fun OrbChoice(label: String, spec: PreviewSpec, isLight: Boolean, selected: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    val (press, pressMod) = rememberPressScale(0.94f)
    Box(
        Modifier.size(60.dp).then(pressMod).semantics { contentDescription = label; this.selected = selected }
            .clickable(interactionSource = press, indication = null, role = Role.RadioButton, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        PreviewOrb(spec, isLight, Modifier.size(52.dp))
        if (selected) Box(Modifier.size(60.dp).border(2.5.dp, c.accent, CircleShape))
        if (selected) Box(Modifier.align(Alignment.BottomEnd).offset(1.dp, 1.dp).vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.12f), Color.Black.copy(alpha = 0.12f), 2.dp, y = 1.dp), c.isLight, CircleShape).size(20.dp).clip(CircleShape).background(c.elevated).border(1.dp, c.border, CircleShape), contentAlignment = Alignment.Center) {
            Icon(sfIcon(if (isLight) "sun.max" else "moon"), null, tint = c.accent, modifier = Modifier.size(12.dp))
        }
    }
}

/** The theme's two glows on a canvas mixed 80 percent toward white or near black (the iPhone's `T3ThemePreviewOrb`); no blur, the gradients are soft already. */
@Composable
private fun PreviewOrb(spec: PreviewSpec, isLight: Boolean, modifier: Modifier) {
    val base = remember(spec, isLight) {
        fun ch(shift: Int, target: Float) = ((spec.canvas shr shift) and 0xFF) / 255f * 0.8f + target * 0.2f
        Color(ch(16, if (isLight) 1f else 9f / 255f), ch(8, if (isLight) 1f else 9f / 255f), ch(0, if (isLight) 1f else 11f / 255f))
    }
    val accent = argb(spec.accent)
    val action = argb(spec.messageAction)
    val c = Hub.colors
    val shadow = VibeShadowSpec(Color.Black.copy(alpha = 0.07f), Color.Black.copy(alpha = 0.22f), 2.dp, y = 1.dp)
    Canvas(modifier.vibeShadow(shadow, c.isLight, CircleShape).clip(CircleShape).border(1.dp, if (isLight) Color.Black.copy(alpha = 0.10f) else Color.White.copy(alpha = 0.15f), CircleShape)) {
        // The view is drawn 1.12 times larger than its 52 pt box (`scaleEffect(1.12)`) and clipped to the circle; the blur of 2.6 pt cannot be drawn (docs/android-design-parity.md, section 6).
        val w = size.width
        val k = 1.12f
        fun at(x: Float, y: Float) = Offset(w / 2 + (x * w - w / 2) * k, w / 2 + (y * w - w / 2) * k)
        val accentCenter = if (isLight) at(0.72f, 0.22f) else at(0.28f, 0.78f)
        val actionCenter = if (isLight) at(0.18f, 0.82f) else at(0.82f, 0.18f)
        val middle = if (isLight) 0.72f else 0.62f
        drawRect(base)
        drawRect(Brush.radialGradient(0f to action.copy(alpha = 0.52f), 0.62f to action.copy(alpha = 0f), center = actionCenter, radius = 34.dp.toPx() * k))
        drawRect(Brush.radialGradient(0f to accent, 0.30f to accent.copy(alpha = middle), 0.64f to accent.copy(alpha = 0f), center = accentCenter, radius = 36.dp.toPx() * k))
    }
}

/** A small phone drawn in the colours of an app theme: a split of day and night for "system", or one of them. */
@Composable
private fun PhoneModePreview(mode: LookSettings.AppearanceMode, lightSpec: PreviewSpec, darkSpec: PreviewSpec, bezelBorder: Color, bezelFill: Color) {
    val shape = ContinuousShape(15.dp)
    Box(Modifier.size(56.dp, 92.dp).clip(shape).background(bezelFill).border(1.4.dp, bezelBorder, shape), contentAlignment = Alignment.BottomCenter) {
        Box(Modifier.fillMaxSize().padding(3.dp).clip(ContinuousShape(11.5.dp))) {
            when (mode) {
                LookSettings.AppearanceMode.System -> Row(Modifier.fillMaxSize()) {
                    Box(Modifier.weight(1f).fillMaxHeight()) { PhoneScreenHalf(lightSpec, true, true) }
                    Box(Modifier.width(0.8.dp).fillMaxHeight().background(Color.Gray.copy(alpha = 0.28f)))
                    Box(Modifier.weight(1f).fillMaxHeight()) { PhoneScreenHalf(darkSpec, false, true) }
                }
                LookSettings.AppearanceMode.Day -> PhoneScreenHalf(lightSpec, true, false)
                LookSettings.AppearanceMode.Night -> PhoneScreenHalf(darkSpec, false, false)
            }
        }
        Box(Modifier.padding(bottom = 5.5.dp).size(16.dp, 3.dp).clip(CircleShape).background(Color.Gray.copy(alpha = 0.45f)))
    }
}

@Composable
private fun PhoneScreenHalf(spec: PreviewSpec, isLight: Boolean, compact: Boolean) {
    val mutedBar = if (isLight) Color.Black.copy(alpha = 0.22f) else Color.White.copy(alpha = 0.26f)
    val subtle = argb(spec.subtleStrong)
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().height(17.dp).background(argb(spec.card)).padding(horizontal = if (compact) 3.5.dp else 5.5.dp).padding(top = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (compact) 2.5.dp else 4.dp)) {
            Box(Modifier.size(5.dp).clip(CircleShape).background(argb(spec.primaryDot)))
            Box(Modifier.weight(1f).height(3.2.dp).clip(CircleShape).background(mutedBar))
        }
        Column(Modifier.fillMaxWidth().weight(1f).background(argb(spec.canvas)).padding(horizontal = if (compact) 3.5.dp else 5.5.dp)) {
            Column(Modifier.padding(top = 7.dp), verticalArrangement = Arrangement.spacedBy(3.5.dp)) {
                Box(Modifier.size(if (compact) 16.dp else 32.dp, 4.5.dp).clip(CircleShape).background(subtle))
                Box(Modifier.size(if (compact) 11.dp else 21.dp, 4.5.dp).clip(CircleShape).background(subtle.copy(alpha = 0.8f)))
            }
            Spacer(Modifier.weight(1f))
            Column(Modifier.fillMaxWidth().padding(bottom = 10.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Box(Modifier.size(if (compact) 18.dp else 35.dp, 9.5.dp).clip(CircleShape).background(argb(spec.userBubble)))
                Box(Modifier.size(if (compact) 9.dp else 17.dp, 3.dp).clip(CircleShape).background(mutedBar))
            }
        }
    }
}
