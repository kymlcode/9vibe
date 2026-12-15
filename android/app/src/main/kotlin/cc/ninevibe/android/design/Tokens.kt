package cc.ninevibe.android.design

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.spring
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

// The design tokens of the iPhone app (ios/App/Sources/Views, counted over the whole source: docs/android-design-parity.md, section 2),
// the single place the Android screens read them from. Points on the iPhone are dp here.

/** Corner radii. The iPhone draws nearly every rounded rectangle with `style: .continuous` (324 of them): use [ContinuousShape]. */
object VibeRadius {
    val r2 = 2.dp
    val r3 = 3.dp
    val r4 = 4.dp
    val r5 = 5.dp
    val r6 = 6.dp
    val r7 = 7.dp
    val r8 = 8.dp
    val r9 = 9.dp
    val r10 = 10.dp
    val r11 = 11.dp
    val r12 = 12.dp
    val r14 = 14.dp
    val r16 = 16.dp
    val r20 = 20.dp
    val r22 = 22.dp
    val r24 = 24.dp

    /** The roles the numbers play, by how often the iPhone uses them. */
    val chip = r6          // small tags, key caps
    val iconTile = r7      // the 28 dp tinted square behind a menu icon
    val control = r8       // buttons and small fields
    val field = r10        // text fields, rows, the most used radius
    val row = r12          // grouped rows, banners
    val tile = r14         // OTP boxes, cards in a grid
    val card = r16         // sheets of content
    val panel = r20
    val hero = r22         // large cards and the composer
    val group = r24        // the grouped card of the settings, the sheet's top corners
}

/** Spacing: the gaps of stacks (`VStack(spacing:)`) and the paddings the iPhone uses most. */
object VibeSpace {
    val s1 = 1.dp
    val s2 = 2.dp
    val s3 = 3.dp
    val s4 = 4.dp
    val s5 = 5.dp
    val s6 = 6.dp
    val s7 = 7.dp
    val s8 = 8.dp
    val s10 = 10.dp
    val s12 = 12.dp
    val s14 = 14.dp
    val s16 = 16.dp
    val s18 = 18.dp
    val s20 = 20.dp
    val s24 = 24.dp

    /** The horizontal padding of a screen's content. */
    val screen = s16
}

/** Line widths. Borders on the iPhone are mostly 0.6 to 1 pt hairlines. */
object VibeStroke {
    val hairline = 0.5.dp   // dividers
    val thin = 0.8.dp       // the most used border width (56 uses)
    val normal = 1.dp
    val active = 1.5.dp     // the focused box of the code field
}

/** The alphas the iPhone puts on the palette colours (`swiftUIBorder.opacity(...)` and so on). */
object VibeAlpha {
    fun cardBorder(isLight: Boolean) = if (isLight) 0.55f else 0.72f
    fun separator(isLight: Boolean) = if (isLight) 0.5f else 0.45f
    const val accentTint = 0.12f        // a tinted icon tile or a selected row
    const val accentTintStrong = 0.14f
    const val foregroundSubtle = 0.06f  // a pill or a chip on the canvas
    const val foregroundStrong = 0.85f  // body text over the foreground colour
    const val disabled = 0.45f
    fun pressedOverlay(isLight: Boolean) = if (isLight) Color.Black.copy(alpha = 0.05f) else Color.White.copy(alpha = 0.06f)
}

/** One shadow the iPhone draws: `.shadow(color:radius:x:y:)`. [light] and [dark] are the colours of the two looks. */
class VibeShadowSpec(val light: Color, val dark: Color, val radius: Dp, val x: Dp = 0.dp, val y: Dp)

object VibeShadows {
    private val clear = Color.Transparent
    private fun black(a: Float) = Color.Black.copy(alpha = a)

    /** A card on the canvas: a whisper in the day look, none at night (13 uses; the 12 and 3 variant is `cardSoft`). */
    val card = VibeShadowSpec(black(0.035f), clear, 14.dp, y = 4.dp)
    val cardSoft = VibeShadowSpec(black(0.035f), clear, 12.dp, y = 3.dp)
    /** A control that lifts (a prominent button, a floating key). */
    val raised = VibeShadowSpec(black(0.08f), clear, 10.dp, y = 4.dp)
    /** A floating panel (the composer, the tab dock). */
    val floating = VibeShadowSpec(black(0.05f), black(0.28f), 22.dp, y = 10.dp)
    /** A popover over content (menus, the model picker). */
    val popover = VibeShadowSpec(black(0.14f), black(0.45f), 14.dp, y = 5.dp)
    val overlay = VibeShadowSpec(black(0.09f), black(0.44f), 22.dp, y = 9.dp)
    val small = VibeShadowSpec(black(0.08f), black(0.34f), 6.dp, y = 2.dp)
    /** The edge under a key cap (7 uses). */
    val keyCap = VibeShadowSpec(black(0.07f), black(0.22f), 0.5.dp, y = 1.dp)
}

/** Motion: the iPhone's `.spring(response:dampingFraction:)` and eased durations. */
object VibeMotion {
    /** SwiftUI's spring: [response] is the period in seconds, so the stiffness is (2π / response)^2 and the damping ratio is the fraction. */
    fun <T> spring(response: Float, dampingFraction: Float): SpringSpec<T> {
        val w = (2.0 * Math.PI / response)
        return spring(dampingRatio = dampingFraction, stiffness = (w * w).toFloat().coerceAtLeast(Spring.StiffnessVeryLow))
    }

    fun <T> sheetSpring(): SpringSpec<T> = spring(0.30f, 0.88f)
    fun <T> pressSpring(): SpringSpec<T> = spring(0.20f, 0.78f)    // WelcomePillButtonStyle
    fun <T> tabPressSpring(): SpringSpec<T> = spring(0.25f, 0.54f) // T3FloatingTabButtonStyle

    const val QUICK_MS = 160   // easeInOut(0.16), the most used
    const val EASE_MS = 200
    const val SLOW_MS = 320

    /** The scale and opacity of a pressed pill button (`WelcomePillButtonStyle`) and of a pressed dock tab. */
    const val PILL_PRESSED_SCALE = 0.98f
    const val PILL_PRESSED_ALPHA = 0.90f
    const val TAB_PRESSED_SCALE = 0.88f
}

/** The system colours SwiftUI's `.red`, `.green` and so on resolve to, in the light and the dark look (the app forces one of the two). */
object VibeSystemColors {
    val red = pair(0xFF3B30, 0xFF453A)
    val orange = pair(0xFF9500, 0xFF9F0A)
    val yellow = pair(0xFFCC00, 0xFFD60A)
    val green = pair(0x34C759, 0x30D158)
    val cyan = pair(0x32ADE6, 0x64D2FF)
    val blue = pair(0x007AFF, 0x0A84FF)
    val purple = pair(0xAF52DE, 0xBF5AF2)
    val pink = pair(0xFF2D55, 0xFF375F)
    val gray = pair(0x8E8E93, 0x8E8E93)

    class Pair(val light: Color, val dark: Color) {
        fun of(isLight: Boolean) = if (isLight) light else dark
    }

    private fun pair(light: Int, dark: Int) = Pair(Color(0xFF000000.toInt() or light), Color(0xFF000000.toInt() or dark))
}

/** The brand colours of the logo (the mark's square) and the accents the iPhone writes as literals. */
object VibeBrand {
    /** The purple square of the mark on a dark background, and on a light one. */
    val purpleOnDark = Color(0xFFA15FFC)
    val purpleOnLight = Color(0xFF8B46F6)
    val inkOnLight = Color(0xFF14151B)
    /** The launch colour (`LaunchBackground`): light and dark. */
    val launchLight = Color(0xFFFAF9F5)
    val launchDark = Color(0xFF141413)
    /** The welcome page's spark (`WelcomeAuthPalette.sparkAccent`). */
    val spark = Color(0xFFD97757)
    val destructive = Color(0xFFFF3B30)
}

/**
 * The Material shape slots, set to the iPhone's radii for the same jobs. They stay circular arcs on purpose: Material's bottom sheet
 * takes the top corners of `extraLarge` only from a corner-based shape, and a sheet with four rounded corners would round the screen's
 * own corners. Surfaces the screens draw themselves use [ContinuousShape].
 */
val VibeShapes = androidx.compose.material3.Shapes(
    extraSmall = androidx.compose.foundation.shape.RoundedCornerShape(VibeRadius.r6),
    small = androidx.compose.foundation.shape.RoundedCornerShape(VibeRadius.r10),
    medium = androidx.compose.foundation.shape.RoundedCornerShape(VibeRadius.r14),
    large = androidx.compose.foundation.shape.RoundedCornerShape(VibeRadius.r20),
    extraLarge = androidx.compose.foundation.shape.RoundedCornerShape(28.dp),
)

/**
 * SwiftUI's materials (`.ultraThinMaterial`, `.thinMaterial`, `.regularMaterial`: a blurred, tinted copy of what is behind). Compose has no
 * backdrop blur, so a material is the tint alone, as a translucent fill; what is behind shows through sharp. The alphas follow how
 * opaque the iPhone's materials look in the day and the night look.
 */
object VibeMaterial {
    enum class Thickness(val lightAlpha: Float, val darkAlpha: Float) { UltraThin(0.55f, 0.50f), Thin(0.72f, 0.70f), Regular(0.86f, 0.85f) }

    fun color(thickness: Thickness, isLight: Boolean): Color =
        if (isLight) Color.White.copy(alpha = thickness.lightAlpha) else Color(0xFF1E1E20).copy(alpha = thickness.darkAlpha)
}
