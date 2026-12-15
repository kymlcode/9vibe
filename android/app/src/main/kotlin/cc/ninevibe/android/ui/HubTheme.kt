package cc.ninevibe.android.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Failure
import cc.ninevibe.android.model.Phase

/** The iPhone app's palette (`AppTheme` night and day), so the hub and the canvas look the same on both. */
data class HubColors(
    val background: Color,
    val surface: Color,
    val elevated: Color,
    val border: Color,
    val foreground: Color,
    val muted: Color,
    val accent: Color,
    val isLight: Boolean,
) {
    companion object {
        /** The colours of one of the app's looks (the iPhone's `AppTheme`). */
        fun of(t: cc.ninevibe.android.look.AppTheme) = HubColors(Color(t.background or 0xFF000000.toInt()), Color(t.surface or 0xFF000000.toInt()), Color(t.surfaceElevated or 0xFF000000.toInt()),
            Color(t.border or 0xFF000000.toInt()), Color(t.foreground or 0xFF000000.toInt()), Color(t.muted or 0xFF000000.toInt()), Color(t.accent or 0xFF000000.toInt()), t.isLight)

        val Night = HubColors(Color(0xFF0A0A0D), Color(0xFF111116), Color(0xFF1A1A22), Color(0xFF2C2C36), Color(0xFFF2F2F7), Color(0xFF8E8E98), Color(0xFF3B82F6), false)
        val Day = HubColors(Color(0xFFF4F4F7), Color(0xFFEAEAEF), Color(0xFFFFFFFF), Color(0xFFD5D5DC), Color(0xFF1C1C1E), Color(0xFF6E6E73), Color(0xFF007AFF), true)
    }
}

val LocalHubColors = staticCompositionLocalOf { HubColors.Night }

/** Where the colours of the current theme are read in a composable. */
object Hub {
    val colors: HubColors @Composable @ReadOnlyComposable get() = LocalHubColors.current
}

/** How a computer's link looks in one colour (the iPhone's `CalmStatusTone`). */
enum class Tone { Connected, Connecting, Offline, Attention, Idle }

object CalmStatus {
    /** `CalmStatusColor`: connected is green (0.22, 0.78, 0.45), connecting (also while it retries by itself) the accent, lost or unreachable the system orange at 0.72, a refusal (0.88, 0.40, 0.36), nothing the muted colour at 0.6. */
    fun tone(phase: Phase?, reconnecting: Boolean): Tone = when (phase) {
        null, Phase.Idle -> Tone.Idle
        Phase.Connected -> Tone.Connected
        Phase.Connecting, Phase.AwaitingApproval -> Tone.Connecting
        is Phase.Failed -> when {
            reconnecting -> Tone.Connecting
            phase.failure == Failure.Lost || phase.failure == Failure.Unreachable || phase.failure == Failure.HostOffline || phase.failure == Failure.TimedOut -> Tone.Offline
            else -> Tone.Attention
        }
    }

    fun tone(session: ComputerSession?): Tone = tone(session?.phase, session?.reconnecting == true)

    fun color(tone: Tone, c: HubColors): Color = when (tone) {
        Tone.Connected -> Color(0.22f, 0.78f, 0.45f)
        Tone.Connecting -> c.accent
        Tone.Offline -> VibeSystemColors.orange.of(c.isLight).copy(alpha = 0.72f)
        Tone.Attention -> Color(0.88f, 0.40f, 0.36f)
        Tone.Idle -> c.muted.copy(alpha = 0.6f)
    }

    /** The first 12 characters of this device's id: what the computer shows when it asks to approve it. */
    fun deviceCode(deviceId: String): String = deviceId.take(12)
}
