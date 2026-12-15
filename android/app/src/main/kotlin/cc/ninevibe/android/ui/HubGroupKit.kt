package cc.ninevibe.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeType

// Small helpers of the hub / canvas / terminal screens (group "hub-canvas-terminal" of docs/android-design-parity.md). Nothing here is
// shared with other screen groups; the shared design layer stays in `design/`.

/** SwiftUI's `.secondary` label colour in the two looks (the app forces one look). */
fun secondaryLabel(isLight: Boolean): Color = if (isLight) Color(0x993C3C43) else Color(0x99EBEBF5)

/** SwiftUI's `.tertiary` label colour (30 percent). */
fun tertiaryLabel(isLight: Boolean): Color = if (isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5)

/** `.font(.system(size:weight:design:))` with a colour: the one call the screens use for an explicit size. */
fun ts(size: Float, color: Color, weight: FontWeight = FontWeight.Normal, mono: Boolean = false): TextStyle =
    VibeType.system(size, weight, mono).copy(color = color)

/** A SwiftUI text style (`.subheadline`, `.caption` ...) with a colour and optionally another weight. */
fun TextStyle.with(color: Color, weight: FontWeight? = null, mono: Boolean = false): TextStyle =
    copy(color = color, fontWeight = weight ?: fontWeight, fontFamily = if (mono) cc.ninevibe.android.design.VibeFonts.mono else fontFamily)

/**
 * `Image(systemName:)` at `.font(.system(size: pt))`. An SF Symbol of font size N draws about 1.1 N wide; Material's glyph fills 20 of
 * its 24 box, so the box is 1.3 N. The weight (`.semibold`, `.medium`) cannot be set on a Material icon: it stays regular.
 */
@Composable
fun SfIcon(name: String, pt: Float, tint: Color, modifier: Modifier = Modifier, description: String? = null) {
    val v = VibeIcons.sf(name) ?: return
    Icon(v, description, tint = tint, modifier = modifier.size((pt * 1.3f).dp))
}

/** `Image(systemName:).frame(width:height:)`: the symbol centred in a fixed frame (a tap target of the iPhone's bars). */
@Composable
fun SfIconFrame(name: String, pt: Float, tint: Color, width: Float, height: Float, modifier: Modifier = Modifier, description: String? = null) {
    Box(modifier.size(width.dp, height.dp), contentAlignment = Alignment.Center) { SfIcon(name, pt, tint, description = description) }
}

/** The second, tight shadow under the floating dock (`.shadow(radius: 3, y: 1.5)`). */
val DockContactShadow = VibeShadowSpec(Color.Black.copy(alpha = 0.04f), Color.Black.copy(alpha = 0.22f), 3.dp, y = 1.5.dp)

/** A symbol button with a fixed frame (the iPhone's `.frame(width:height:)` tap target); the tap flashes a round ripple. */
@Composable
fun SfButton(name: String, pt: Float, tint: Color, width: Float, height: Float, description: String?, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Box(
        modifier.size(width.dp, height.dp).clip(androidx.compose.foundation.shape.CircleShape)
            .clickable(onClickLabel = description, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { SfIcon(name, pt, tint, description = description) }
}

/** The Android icon of an SF Symbol the iPhone names (see `VibeIcons`); the name must be in the table. */
fun sfv(name: String): androidx.compose.ui.graphics.vector.ImageVector = requireNotNull(VibeIcons.sf(name)) { "no icon for $name" }
