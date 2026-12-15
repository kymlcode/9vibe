package cc.ninevibe.android.look

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection

/**
 * Draws [content] left to right in a right-to-left language (the iPhone's `keepsLeftToRight`). The remote desktop, the terminal, a diff, a
 * code card and a brand mark show what belongs to another computer or to code: mirrored, they would be wrong.
 */
@Composable
fun KeepsLeftToRight(content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr, content = content)
}
