package cc.ninevibe.android.ui

import android.app.Activity
import android.graphics.drawable.ColorDrawable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import cc.ninevibe.android.design.VibeShapes
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.look.FoldTracker
import cc.ninevibe.android.look.LocalFoldState
import cc.ninevibe.android.look.LocalLook
import cc.ninevibe.android.model.AppModel

/** The app's colours: the day or night look and the app theme the person picked (Settings, Appearance), or the system's. */
@Composable
fun VibeTheme(model: AppModel, content: @Composable () -> Unit) {
    val look = model.look
    // The system's look, kept for "System": read here so a change of the system's day or night redraws everything.
    look.systemIsLight = !isSystemInDarkTheme()
    val c = HubColors.of(look.appTheme)
    val scheme = if (c.isLight) {
        lightColorScheme(primary = c.accent, background = c.background, surface = c.background, surfaceContainer = c.surface, surfaceContainerHigh = c.elevated,
            onBackground = c.foreground, onSurface = c.foreground, onSurfaceVariant = c.muted, outline = c.border, outlineVariant = c.border)
    } else {
        darkColorScheme(primary = c.accent, background = c.background, surface = c.background, surfaceContainer = c.surface, surfaceContainerHigh = c.elevated,
            onBackground = c.foreground, onSurface = c.foreground, onSurfaceVariant = c.muted, outline = c.border, outlineVariant = c.border)
    }
    // The status bar and the navigation bar draw dark icons on a light look, light icons on a dark one, whatever the system is in.
    val view = LocalView.current
    SideEffect {
        val window = (view.context as? Activity)?.window ?: return@SideEffect
        WindowCompat.getInsetsController(window, view).apply { isAppearanceLightStatusBars = c.isLight; isAppearanceLightNavigationBars = c.isLight }
        // Behind the app: its own background, so a resize or the keyboard never shows the launch colour of the other look.
        window.setBackgroundDrawable(ColorDrawable(c.background.toArgb()))
    }
    val fold = FoldTracker.rememberState()
    CompositionLocalProvider(LocalHubColors provides c, LocalLook provides look, LocalFoldState provides fold) {
        MaterialTheme(colorScheme = scheme, typography = VibeType.material(), shapes = VibeShapes, content = content)
    }
}
