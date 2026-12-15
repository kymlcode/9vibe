package cc.ninevibe.android.conversation

import android.content.Context
import android.graphics.Typeface
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.content.res.ResourcesCompat
import cc.ninevibe.android.R
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.look.LocalLook
import cc.ninevibe.android.ui.Hub

// Pieces the conversation screens share to draw the iPhone's numbers (docs/android-design-parity.md, the conversation group).

/** `IOSConversationView.compact` (`mode != .tabs`): a conversation in a canvas window uses the smaller paddings. The phone's tab view is not compact. */
val LocalConversationCompact = compositionLocalOf { false }

/** `guiFontSize` of the iPhone: the font size of the terminal settings (default 14, 10 to 22). */
val conversationFontSize: Float
    @Composable get() = LocalLook.current.fontSize.toFloat()

/** SwiftUI `.green`, `.purple`, `.orange`, `.yellow`, `.red` in the current look. */
object ConvColors {
    val green: Color @Composable get() = VibeSystemColors.green.of(Hub.colors.isLight)
    val purple: Color @Composable get() = VibeSystemColors.purple.of(Hub.colors.isLight)
    val orange: Color @Composable get() = VibeSystemColors.orange.of(Hub.colors.isLight)
    val yellow: Color @Composable get() = VibeSystemColors.yellow.of(Hub.colors.isLight)
    val red: Color @Composable get() = VibeSystemColors.red.of(Hub.colors.isLight)
    val cyan: Color @Composable get() = VibeSystemColors.cyan.of(Hub.colors.isLight)

    /** `t3PrimaryBlue`: T3's primary (#2757E8 light, #4673FF dark). */
    val primaryBlue: Color @Composable get() = if (Hub.colors.isLight) Color(0xFF2757E8) else Color(0xFF4673FF)

    /** `t3DestructiveRed`: #EF4444 light, #F15757 dark. */
    val destructiveRed: Color @Composable get() = if (Hub.colors.isLight) Color(0xFFEF4444) else Color(0xFFF15757)
}

/**
 * An SF Symbol drawn at the iPhone's font size. A Material glyph fills about 80 percent of its box where an SF Symbol fills about the
 * whole of its point size, so the box is the point size times [ICON_SCALE]; the iPhone's number stays the number written at the call.
 */
@Composable
fun SfIcon(name: String, pointSize: Float, tint: Color, modifier: Modifier = Modifier, description: String? = null) {
    val icon = VibeIcons.sf(name) ?: return
    Icon(icon, description, modifier.size((pointSize * ICON_SCALE).dp), tint = tint)
}

const val ICON_SCALE = 1.2f

/** `.overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 1.5) }`: a bar on the left edge over the full height of the box. */
fun Modifier.leadingBar(color: Color, width: Dp = 1.5.dp): Modifier = drawBehind { drawRect(color, size = Size(width.toPx(), size.height)) }

/** `.font(.system(size:weight:design:))` as a Compose text style, in sp (the Android font scale plays the part of Dynamic Type). */
fun sysFont(size: Float, weight: FontWeight = FontWeight.Normal, mono: Boolean = false): TextStyle = VibeType.system(size, weight, mono)

/** Inter for the platform's text views (the selectable text): regular as a typeface, the heavier weights from it where the system can. */
object ConversationTypeface {
    @Volatile private var regular: Typeface? = null

    fun regular(ctx: Context): Typeface = regular ?: (ResourcesCompat.getFont(ctx, R.font.inter_variable) ?: Typeface.DEFAULT).also { regular = it }

    fun weight(ctx: Context, weight: Int, italic: Boolean = false): Typeface {
        val base = regular(ctx)
        return if (android.os.Build.VERSION.SDK_INT >= 28) Typeface.create(base, weight, italic)
        else Typeface.create(base, when { weight >= 600 && italic -> Typeface.BOLD_ITALIC; weight >= 600 -> Typeface.BOLD; italic -> Typeface.ITALIC; else -> Typeface.NORMAL })
    }
}

/** A sheet at the large detent with its own header (`.presentationDetents([.large])`, drag indicator, the theme background); the content fills it. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
internal fun LargeSheet(onDismiss: () -> Unit, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    val c = Hub.colors
    androidx.compose.material3.ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = androidx.compose.material3.rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = c.background, contentColor = c.foreground,
    ) {
        Column(
            Modifier.navigationBarsPadding().fillMaxHeight(0.94f), content = content,
        )
    }
}
