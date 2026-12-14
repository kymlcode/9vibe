package cc.ninevibe.android.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider

@Composable
fun VibeTheme(content: @Composable () -> Unit) {
    val c = hubColorsForSystem()
    val scheme = if (c.isLight) {
        lightColorScheme(primary = c.accent, background = c.background, surface = c.background, surfaceContainer = c.surface, surfaceContainerHigh = c.elevated,
            onBackground = c.foreground, onSurface = c.foreground, onSurfaceVariant = c.muted, outline = c.border, outlineVariant = c.border)
    } else {
        darkColorScheme(primary = c.accent, background = c.background, surface = c.background, surfaceContainer = c.surface, surfaceContainerHigh = c.elevated,
            onBackground = c.foreground, onSurface = c.foreground, onSurfaceVariant = c.muted, outline = c.border, outlineVariant = c.border)
    }
    CompositionLocalProvider(LocalHubColors provides c) { MaterialTheme(colorScheme = scheme, content = content) }
}
