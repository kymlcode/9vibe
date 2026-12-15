package cc.ninevibe.android.design

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.HighQuality
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub

// Shared parts of the "tools" screens (remote desktop, files, git, port page): what SwiftUI draws for them that the shared layer does not
// have yet. Section 7 of docs/android-design-parity.md says which numbers come from where.

/** What UIKit's semantic system colours resolve to (values of the platform's public palette), light and dark. */
object ToolsSystem {
    // The tools screens open as sheets, and a sheet is the "elevated" level of the system's colours: at night its backgrounds are the lighter grays.
    fun groupedBackground(isLight: Boolean) = if (isLight) Color(0xFFF2F2F7) else Color(0xFF1C1C1E)
    fun groupedCell(isLight: Boolean) = if (isLight) Color.White else Color(0xFF2C2C2E)
    /** `systemBackground` inside a sheet. */
    fun sheetBackground(isLight: Boolean) = if (isLight) Color.White else Color(0xFF1C1C1E)
    /** `separator`: 29 percent of (60, 60, 67) in the day look, 60 percent of (84, 84, 88) at night. */
    fun separator(isLight: Boolean) = if (isLight) Color(0x4A3C3C43) else Color(0x99545458)
    /** `secondaryLabel` (`.secondary`, `.foregroundStyle(.secondary)`). */
    fun secondaryLabel(isLight: Boolean) = if (isLight) Color(0x993C3C43) else Color(0x99EBEBF5)
    /** `tertiaryLabel` (the sheet's grabber). */
    fun tertiaryLabel(isLight: Boolean) = if (isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5)
    /** `tertiarySystemFill`: the track of a segmented control. */
    fun tertiaryFill(isLight: Boolean) = if (isLight) Color(0x1F767680) else Color(0x3D767680)
    fun segmentThumb(isLight: Boolean) = if (isLight) Color.White else Color(0xFF636366)
}

/** [VibeIcons] plus the few symbols only the tools screens name (`4k.tv`). */
object ToolsIcons {
    fun sf(name: String): ImageVector? = VibeIcons.sf(name) ?: when (name) {
        "4k.tv" -> Icons.Outlined.HighQuality
        else -> null
    }

    /** A symbol drawn at SwiftUI font size [size]: a Material glyph fills 20 of its 24 box, an SF Symbol about 0.95 of its font size. */
    fun box(size: Float): Dp = (size * 1.15f).dp
}

/** An SF Symbol (by name) at SwiftUI font size [size], as the Android icon the table of section 4 maps it to. */
@Composable
fun SfIcon(name: String, size: Float, tint: Color, modifier: Modifier = Modifier, description: String? = null) {
    val vector = ToolsIcons.sf(name) ?: return
    Icon(vector, description, tint = tint, modifier = modifier.size(ToolsIcons.box(size)))
}

/** The loader of the iPhone at its named sizes (`TaoGeometricLoader.Size`): mini 10, small 13, regular 17, large 24. */
object ToolsLoaderSize {
    val mini = 10.dp
    val small = 13.dp
    val regular = 17.dp
    val large = 24.dp
}

/** `TaoGeometricLoader(size:)` with no colour given: it fills with the foreground style. */
@Composable
fun ToolsLoader(size: Dp, color: Color = Hub.colors.foreground) = GeometricLoader(size, color)

/** A button with no visible chrome (`.buttonStyle(.plain)`): the whole box is the hit area; no ripple, as on the iPhone. */
fun Modifier.plainClick(enabled: Boolean = true, label: String? = null, onClick: () -> Unit): Modifier = composed(
    inspectorInfo = {},
) {
    val source = remember { MutableInteractionSource() }
    this.clickable(interactionSource = source, indication = null, enabled = enabled, role = Role.Button, onClick = onClick)
        .then(if (label != null) Modifier.semantics { contentDescription = label } else Modifier)
}

/**
 * A sheet with a `NavigationStack` inside it: the grabber, an inline title (17 semibold, centred) and toolbar items, over [container].
 * [medium] is `presentationDetents([.medium, .large])` (opens at half height and pulls up), otherwise the sheet opens large.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ToolsNavSheet(
    title: String,
    onDismiss: () -> Unit,
    container: Color,
    medium: Boolean = false,
    leading: @Composable RowScope.() -> Unit = {},
    trailing: @Composable RowScope.() -> Unit = {},
    content: @Composable ColumnScope.() -> Unit,
) {
    val c = Hub.colors
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = !medium),
        containerColor = container,
        contentColor = c.foreground,
        dragHandle = { ToolsGrabber() },
    ) {
        Column(Modifier.navigationBarsPadding().fillMaxHeight(0.92f)) {
            Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 8.dp)) {
                Row(Modifier.align(Alignment.CenterStart), verticalAlignment = Alignment.CenterVertically, content = leading)
                Text(
                    title, modifier = Modifier.align(Alignment.Center).widthIn(max = 220.dp), style = VibeType.headline, color = c.foreground,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center,
                )
                Row(Modifier.align(Alignment.CenterEnd), verticalAlignment = Alignment.CenterVertically, content = trailing)
            }
            content()
        }
    }
}

/** The sheet's drag indicator (`presentationDragIndicator(.visible)`): 36 by 5, tertiary label colour, 5 below the top edge. */
@Composable
fun ToolsGrabber() {
    Box(Modifier.padding(top = 5.dp, bottom = 5.dp).width(36.dp).height(5.dp).clip(CircleShape).background(ToolsSystem.tertiaryLabel(Hub.colors.isLight)))
}

/** A text item of a navigation bar (`Button("Done")`): tint colour, body size. */
@Composable
fun ToolsBarText(text: String, onClick: () -> Unit, enabled: Boolean = true, bold: Boolean = false, color: Color = Hub.colors.accent) {
    Box(Modifier.heightIn(min = 44.dp).plainClick(enabled = enabled, onClick = onClick).padding(horizontal = 8.dp), contentAlignment = Alignment.Center) {
        Text(text, style = VibeType.body, fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal, color = if (enabled) color else color.copy(alpha = 0.4f), maxLines = 1)
    }
}

/** An icon item of a navigation bar (`Button { Image(systemName:) }`): tint colour, body size, a 44 point hit area. */
@Composable
fun ToolsBarIcon(name: String, description: String, onClick: () -> Unit, enabled: Boolean = true, color: Color = Hub.colors.accent) {
    Box(Modifier.size(44.dp).plainClick(enabled = enabled, onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(name, 17f, if (enabled) color else color.copy(alpha = 0.4f), description = description)
    }
}

/** `.buttonStyle(.borderedProminent)`: a capsule in the tint colour with a white label (regular size 34 high, small 28). */
@Composable
fun ToolsProminentButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, small: Boolean = false) {
    val c = Hub.colors
    Box(
        modifier.height(if (small) 28.dp else 34.dp).clip(CircleShape).background(c.accent.copy(alpha = if (enabled) 1f else 0.4f))
            .plainClick(enabled = enabled, onClick = onClick).padding(horizontal = if (small) 12.dp else 16.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text, color = Color.White, maxLines = 1,
            style = if (small) VibeType.caption.copy(fontWeight = FontWeight.SemiBold) else VibeType.body,
        )
    }
}

/** `.buttonStyle(.bordered)`: a capsule filled with the tint at 15 percent and a tint label (34 high). */
@Composable
fun ToolsBorderedButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val c = Hub.colors
    Box(
        modifier.height(34.dp).clip(CircleShape).background(c.accent.copy(alpha = 0.15f)).plainClick(enabled = enabled, onClick = onClick).padding(horizontal = 16.dp),
        contentAlignment = Alignment.Center,
    ) { Text(text, style = VibeType.body, color = if (enabled) c.accent else c.accent.copy(alpha = 0.4f), maxLines = 1) }
}

/** `ContentUnavailableView`: a symbol, a bold title and a description, centred. */
@Composable
fun ToolsUnavailable(symbol: String, title: String, description: String?, modifier: Modifier = Modifier) {
    val secondary = ToolsSystem.secondaryLabel(Hub.colors.isLight)
    Column(modifier.fillMaxSize().padding(horizontal = 24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        SfIcon(symbol, 46f, secondary)
        Spacer(Modifier.height(10.dp))
        Text(title, style = VibeType.title2.copy(fontWeight = FontWeight.Bold), color = Hub.colors.foreground, textAlign = TextAlign.Center)
        if (description != null) {
            Spacer(Modifier.height(4.dp))
            Text(description, style = VibeType.subheadline, color = secondary, textAlign = TextAlign.Center)
        }
    }
}

/** `Picker(...).pickerStyle(.segmented)`: a rounded track with a lifted thumb under the chosen segment. */
@Composable
fun ToolsSegmented(items: List<String>, selected: Int, onSelect: (Int) -> Unit, modifier: Modifier = Modifier, testTag: String? = null) {
    val light = Hub.colors.isLight
    val shape = ContinuousShape(16.dp)
    Row(modifier.height(32.dp).clip(shape).background(ToolsSystem.tertiaryFill(light)).padding(2.dp), horizontalArrangement = Arrangement.spacedBy(0.dp)) {
        items.forEachIndexed { index, label ->
            val on = index == selected
            Box(
                Modifier.weight(1f).fillMaxHeight().clip(ContinuousShape(14.dp))
                    .background(if (on) ToolsSystem.segmentThumb(light) else Color.Transparent)
                    .plainClick { onSelect(index) },
                contentAlignment = Alignment.Center,
            ) {
                Text(label, fontSize = 13.sp, fontWeight = if (on) FontWeight.Medium else FontWeight.Normal, color = Hub.colors.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(horizontal = 4.dp))
            }
        }
    }
}

/** A grouped list section of the system (`List` in the inset grouped style): an upper-case header, rounded cells, hairline separators. */
@Composable
fun ToolsInsetGroup(header: String? = null, footer: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val light = Hub.colors.isLight
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        if (header != null) Text(header.uppercase(), style = VibeType.footnote, color = ToolsSystem.secondaryLabel(light), modifier = Modifier.padding(start = 16.dp, top = 24.dp, bottom = 7.dp))
        Column(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.group)).background(ToolsSystem.groupedCell(light)), content = content)
        if (footer != null) Box(Modifier.padding(start = 16.dp, top = 7.dp)) { footer() }
    }
}

/** The hairline between two cells of a [ToolsInsetGroup], inset 16 from the leading edge. */
@Composable
fun ToolsCellDivider() {
    Box(Modifier.padding(start = 16.dp).fillMaxWidth().height(VibeStroke.hairline).background(ToolsSystem.separator(Hub.colors.isLight)))
}

/** A bordered rounded box as the iPhone draws a field: fill, then `strokeBorder` (inside the edge). */
fun Modifier.toolsBox(fill: Color, border: Color, radius: Dp, line: Dp): Modifier {
    val shape = ContinuousShape(radius)
    return this.clip(shape).background(fill, shape).border(line, border, shape)
}
