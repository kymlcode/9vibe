package cc.ninevibe.android.look

import android.app.Activity
import android.content.pm.PackageManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker

/** The hinge as the window manager reports it, in dp, in the coordinates of the window. */
data class FoldState(
    val isFoldHardware: Boolean = false,
    val status: HingeStatus = HingeStatus.Unavailable,
    val horizontal: Boolean = false,
    /** True when the hinge splits the window into two screens (or hides a strip of it). */
    val separating: Boolean = false,
    val leftDp: Float = 0f,
    val topDp: Float = 0f,
    val widthDp: Float = 0f,
    val heightDp: Float = 0f,
) {
    val hasHinge: Boolean get() = status == HingeStatus.PartiallyOpen || status == HingeStatus.FullyOpen
}

val LocalFoldState = staticCompositionLocalOf { FoldState() }
val LocalLook = staticCompositionLocalOf<LookSettings> { error("no look settings") }

/** Watches the folding state of the window (Jetpack WindowManager) and tells the layout (the iPhone's `DuoPostureManager`). */
object FoldTracker {
    @Composable
    fun rememberState(): FoldState {
        val context = LocalContext.current
        val activity = context as? Activity ?: return FoldState()
        val density = LocalDensity.current.density
        val flow = remember(activity) { WindowInfoTracker.getOrCreate(activity).windowLayoutInfo(activity) }
        val info by flow.collectAsState(initial = null)
        var seenFold by remember { mutableStateOf(false) }
        val feature = info?.displayFeatures?.filterIsInstance<FoldingFeature>()?.firstOrNull()
        if (feature != null) seenFold = true
        val hardware = seenFold || context.packageManager.hasSystemFeature(HINGE_SENSOR_FEATURE)
        if (feature == null) return FoldState(isFoldHardware = hardware, status = if (hardware) HingeStatus.Unknown else HingeStatus.Unavailable)
        val b = feature.bounds
        return FoldState(
            isFoldHardware = true,
            status = FoldLayoutPolicy.hingeStatus(flat = feature.state == FoldingFeature.State.FLAT, halfOpened = feature.state == FoldingFeature.State.HALF_OPENED),
            horizontal = feature.orientation == FoldingFeature.Orientation.HORIZONTAL,
            separating = feature.isSeparating,
            leftDp = b.left / density, topDp = b.top / density, widthDp = b.width() / density, heightDp = b.height() / density,
        )
    }

    /** The feature name of the hinge angle sensor, which only a folding phone has. */
    const val HINGE_SENSOR_FEATURE = "android.hardware.sensor.hinge_angle"
}
