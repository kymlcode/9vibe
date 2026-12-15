package cc.ninevibe.android.design

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R

/**
 * The typeface. The iPhone uses Apple's San Francisco (SF Pro, SF Mono), which is Apple-licensed and may not be bundled; the iPhone app
 * itself bundles no font. The Android app bundles Inter (SIL OFL 1.1, `res/font/inter_variable.ttf`), the open typeface drawn closest to
 * SF Pro, as one variable font so that every weight the iPhone uses (regular, medium, semibold, bold) comes from one file. Scripts
 * Inter does not have (Chinese, Japanese, Korean, Arabic, Hebrew, Thai, Hindi) fall back to the system's font, as on the iPhone.
 */
object VibeFonts {
    private fun inter(weight: FontWeight) = Font(R.font.inter_variable, weight, variationSettings = FontVariation.Settings(FontVariation.weight(weight.weight)))

    val sans = FontFamily(inter(FontWeight.Normal), inter(FontWeight.Medium), inter(FontWeight.SemiBold), inter(FontWeight.Bold))

    /** `.monospaced` on the iPhone is SF Mono: the system's monospace font here (Roboto Mono or Droid Sans Mono). */
    val mono: FontFamily = FontFamily.Monospace

    /** `.monospacedDigit()`: digits of one width, the letters unchanged. */
    const val TABULAR_DIGITS = "tnum"
}

/**
 * SwiftUI's text styles at the default Dynamic Type size, as size/line height/weight. The line heights are Apple's for these sizes.
 * Sizes are sp, so the system's font scale plays the part of Dynamic Type. The iPhone also applies a size-dependent tracking inside SF;
 * Inter has its own spacing, so no letter spacing is added.
 */
object VibeType {
    private fun style(size: Float, line: Float, weight: FontWeight = FontWeight.Normal) =
        TextStyle(fontFamily = VibeFonts.sans, fontSize = size.sp, lineHeight = line.sp, fontWeight = weight)

    val largeTitle = style(34f, 41f)
    val title = style(28f, 34f)
    val title2 = style(22f, 28f)
    val title3 = style(20f, 25f)
    val headline = style(17f, 22f, FontWeight.SemiBold)
    val body = style(17f, 22f)
    val callout = style(16f, 21f)
    val subheadline = style(15f, 20f)
    val footnote = style(13f, 18f)
    val caption = style(12f, 16f)
    val caption2 = style(11f, 13f)

    /** `.font(.system(size:weight:))`: the iPhone's explicit sizes (11, 11.5, 12, 13, 13.5, 14, 15, 16 and 17 are the common ones). */
    fun system(size: Float, weight: FontWeight = FontWeight.Normal, mono: Boolean = false, line: TextUnit = TextUnit.Unspecified) =
        TextStyle(fontFamily = if (mono) VibeFonts.mono else VibeFonts.sans, fontSize = size.sp, fontWeight = weight, lineHeight = line)

    /** `.font(.caption2.monospacedDigit())` and its kin. */
    fun TextStyle.tabular() = copy(fontFeatureSettings = VibeFonts.TABULAR_DIGITS)
    fun TextStyle.monospaced() = copy(fontFamily = VibeFonts.mono)

    /** The Material slots, assigned to the iPhone's styles; code that takes the default text style then gets the iPhone's body. */
    fun material() = Typography(
        displayLarge = largeTitle, displayMedium = largeTitle, displaySmall = largeTitle,
        headlineLarge = title, headlineMedium = title2, headlineSmall = title3,
        titleLarge = title2.copy(fontWeight = FontWeight.SemiBold), titleMedium = headline, titleSmall = subheadline.copy(fontWeight = FontWeight.SemiBold),
        bodyLarge = body, bodyMedium = subheadline, bodySmall = footnote,
        labelLarge = callout.copy(fontWeight = FontWeight.Medium), labelMedium = caption.copy(fontWeight = FontWeight.Medium), labelSmall = caption2.copy(fontWeight = FontWeight.Medium),
    )
}
