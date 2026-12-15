package cc.ninevibe.android.desktop

import cc.ninevibe.transport.DesktopVideoPacket.Region
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

/**
 * Which part of the computer's display the video picture shows (roadmap 1.7), the rules of the iPhone's `RemoteDesktopModel`. Enlarged
 * past [REGION_ZOOM] the computer is told which part is in view and sends only that, sharper; the picture of a part is laid over the
 * whole screen where [Region] says, and while a picture of another part is on its way the last whole picture stays underneath.
 */
class VideoRegionPlan {
    /** What the model does with the backdrop (the whole screen as it was) for a packet. */
    enum class Backdrop { Keep, TakeStill, Clear }

    /** The part the last picture handed to the player is of: unknown until a packet, then a part or the whole. */
    private var playedKnown = false
    private var played: Region? = null

    /** The part the shown picture is of; null is the whole screen. */
    var shownRegion: Region? = null
        private set
    /** A picture of another part is on its way: the video waits for it and the backdrop shows. */
    var awaits = false
        private set
    /** The player's last picture is a whole one shown since video last (re)started, so it may go underneath a part. */
    var hasWholePicture = false
        private set

    /** A packet goes to the player. */
    fun packet(region: Region?): Backdrop {
        var action = Backdrop.Keep
        if (!(playedKnown && played == region)) {
            action = when {
                playedKnown && played == null && region != null && hasWholePicture -> Backdrop.TakeStill
                playedKnown && played != null && region != null -> Backdrop.Keep      // from one part to another: the same whole picture underneath
                region != null -> Backdrop.Clear                                     // no whole picture of now: the tile canvas shows around the part
                else -> Backdrop.Keep                                                // the whole screen again: the backdrop goes once it shows
            }
            playedKnown = true
            played = region
            awaits = true
        }
        return action
    }

    /** A picture of [region] is on the screen. True when the backdrop goes. */
    fun shown(region: Region?): Boolean {
        var clearBackdrop = false
        if (awaits && playedKnown && played == region) {
            shownRegion = region
            awaits = false
            if (region == null) clearBackdrop = true
        }
        if (region == null && playedKnown && played == null) hasWholePicture = true
        return clearBackdrop
    }

    /** Video stopped: whatever comes next is new. */
    fun stopped() { playedKnown = false; played = null; awaits = false; hasWholePicture = false }

    /** The tiles are on screen, or the screen reset: nothing of the video picture stays. */
    fun forget() { stopped(); shownRegion = null }

    companion object {
        /** This much larger than the whole screen, or more, and the computer is told which part shows. */
        const val REGION_ZOOM = 1.3f
        /** How long the picture has to stand still before that. */
        const val SETTLE_SECONDS = 0.15

        /**
         * The part of the computer's display in view, with a quarter of it more on each side for small moves; null when the picture is
         * not enlarged, or that is all of it. [originX] and [originY] are where the picture's top left corner is in the view; [shownW] and
         * [shownH] its size at the present zoom (all in the same unit); [zoom] is relative to the whole screen fitted in the view.
         */
        fun visibleRegion(zoom: Float, originX: Float, originY: Float, shownW: Float, shownH: Float, viewW: Float, viewH: Float): Region? {
            if (shownW <= 0f || shownH <= 0f || viewW <= 0f || viewH <= 0f || zoom < REGION_ZOOM) return null
            val left = max(-originX, 0f); val top = max(-originY, 0f)
            val right = min(viewW - originX, shownW); val bottom = min(viewH - originY, shownH)
            if (right <= left || bottom <= top) return null
            val w = (right - left) / shownW; val h = (bottom - top) / shownH
            val x0 = max(left / shownW - w / 4, 0f); val y0 = max(top / shownH - h / 4, 0f)
            val x1 = min(right / shownW + w / 4, 1f); val y1 = min(bottom / shownH + h / 4, 1f)
            if (!(x1 - x0 < 0.999f || y1 - y0 < 0.999f)) return null
            fun r(v: Float) = (v.toDouble() * 1000).roundToLong() / 1000.0
            return Region(r(x0), r(y0), r(x1 - x0), r(y1 - y0))
        }
    }
}
