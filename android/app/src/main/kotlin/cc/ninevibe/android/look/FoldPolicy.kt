package cc.ninevibe.android.look

/** The state of a folding phone's hinge, from the window manager (`FoldingFeature`): the iPhone's `DuoHingeStatus`. */
enum class HingeStatus { Unavailable, Unknown, Closed, PartiallyOpen, FullyOpen }

/** Which screen of a folding phone the app is on: the iPhone's `DuoDisplaySurface`. */
enum class DisplaySurface {
    /** A flat phone or tablet. */
    Standard,
    /** The small outer screen of a folded phone. */
    FoldOuter,
    /** The inner screen, fully open. */
    FoldInnerFull,
    /** The inner screen, half open (the laptop or tabletop posture). */
    FoldInnerHalfFolded,
}

/** Where the dock of the hub sits. */
enum class NavPlacement { BottomBar, LeadingRail, TrailingRail }

/** The layout the hub uses on this screen and posture: the iPhone's `DuoLayoutState`. */
data class FoldLayoutState(
    val displaySurface: DisplaySurface,
    val isLandscape: Boolean,
    val navigationPlacement: NavPlacement,
    /** True only on the inner screen half open and upright: the remote desktop shows the computer above the hinge and its controls below. */
    val isFlexLaptopMode: Boolean,
    val hingeSplitRatio: Float,
    val hingeGutterHeightDp: Float,
) {
    val isFoldDevice: Boolean get() = displaySurface != DisplaySurface.Standard
    val isNavVertical: Boolean get() = navigationPlacement != NavPlacement.BottomBar
    val isNavTrailing: Boolean get() = navigationPlacement == NavPlacement.TrailingRail
    val isNavLeading: Boolean get() = navigationPlacement == NavPlacement.LeadingRail
    val isNavBottom: Boolean get() = navigationPlacement == NavPlacement.BottomBar
}

/**
 * The layout rules of the iPhone Duo (`DuoLayoutPolicy`) for folding Android phones, with the same product rules:
 * 1. The outer screen is laid out as an ordinary phone (owner, 2026-12-15): bottom bar in portrait.
 * 2. The inner screen, open or half open: trailing side in landscape, bottom in portrait.
 * 3. The inner screen half open and upright: the remote desktop splits across the hinge (flex mode); every other page is as when flat.
 * 4. The remote desktop in landscape, on any screen: a leading rail, so the desktop's own control rail on the right has that side alone.
 */
object FoldLayoutPolicy {
    /** The outer screen's short side is far below the inner one's; 560 dp tells them apart (the iPhone's threshold, in points). */
    const val INNER_SHORT_SIDE_DP = 560f
    const val FLEX_HINGE_GUTTER_DP = 18f
    const val FLEX_UPPER_SPLIT_RATIO = 0.5f

    fun resolve(isFoldHardware: Boolean, hingeStatus: HingeStatus, widthDp: Float, heightDp: Float, activeTabIsDesktop: Boolean): FoldLayoutState {
        val isLandscape = widthDp > heightDp
        val hasLiveHinge = hingeStatus == HingeStatus.Closed || hingeStatus == HingeStatus.PartiallyOpen || hingeStatus == HingeStatus.FullyOpen
        val isFold = isFoldHardware || hasLiveHinge

        val surface = if (!isFold) DisplaySurface.Standard else when (hingeStatus) {
            HingeStatus.Closed -> DisplaySurface.FoldOuter
            HingeStatus.PartiallyOpen -> DisplaySurface.FoldInnerHalfFolded
            HingeStatus.FullyOpen -> DisplaySurface.FoldInnerFull
            HingeStatus.Unknown, HingeStatus.Unavailable -> {
                val shortSide = minOf(widthDp, heightDp)
                if (shortSide > 0 && shortSide < INNER_SHORT_SIDE_DP) DisplaySurface.FoldOuter else DisplaySurface.FoldInnerFull
            }
        }

        val placement = when {
            activeTabIsDesktop && isLandscape -> NavPlacement.LeadingRail
            surface == DisplaySurface.FoldInnerFull || surface == DisplaySurface.FoldInnerHalfFolded -> if (isLandscape) NavPlacement.TrailingRail else NavPlacement.BottomBar
            else -> if (isLandscape && surface == DisplaySurface.FoldOuter) NavPlacement.TrailingRail else NavPlacement.BottomBar
        }
        val flex = surface == DisplaySurface.FoldInnerHalfFolded && !isLandscape
        return FoldLayoutState(surface, isLandscape, placement, flex, if (flex) FLEX_UPPER_SPLIT_RATIO else 1f, if (flex) FLEX_HINGE_GUTTER_DP else 0f)
    }

    /** What the window manager reports of a fold: flat is the open screen, half open the laptop or book posture. */
    fun hingeStatus(flat: Boolean, halfOpened: Boolean): HingeStatus = when {
        halfOpened -> HingeStatus.PartiallyOpen
        flat -> HingeStatus.FullyOpen
        else -> HingeStatus.Unknown
    }

    /**
     * Where the upper part of the split ends: at the hinge when the window manager gives one, else at [splitRatio] of the screen.
     * Both parts keep at least a third of the room (at most 140 dp), as on the iPhone. Heights in dp.
     */
    fun upperHeightDp(totalHeightDp: Float, gutterDp: Float, hingeTopDp: Float?, hingeHeightDp: Float, splitRatio: Float = FLEX_UPPER_SPLIT_RATIO, screenTopOffsetDp: Float = 0f, screenHeightDp: Float = totalHeightDp): Float {
        val safeGutter = maxOf(14f, maxOf(gutterDp, hingeHeightDp))
        val available = maxOf(0f, totalHeightDp - safeGutter)
        if (available <= 220f) return kotlin.math.floor(available * splitRatio)
        val minSection = minOf(140f, available * 0.32f)
        val desired = if (hingeTopDp != null) hingeTopDp - screenTopOffsetDp + (hingeHeightDp - safeGutter) * 0.5f
        else screenHeightDp * splitRatio - screenTopOffsetDp - safeGutter * 0.5f
        return kotlin.math.floor(desired.coerceIn(minSection, available - minSection))
    }
}
