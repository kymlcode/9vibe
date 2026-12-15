package cc.ninevibe.android.desktop

import cc.ninevibe.android.desktop.VideoRegionPlan.Backdrop
import cc.ninevibe.transport.DesktopVideoPacket.Region
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoRegionTest {
    private val part = Region(0.2, 0.2, 0.5, 0.5)
    private val other = Region(0.3, 0.3, 0.5, 0.5)

    @Test fun notEnlargedMeansNoRegion() {
        assertNull(VideoRegionPlan.visibleRegion(1f, 0f, 0f, 400f, 800f, 400f, 800f))
        assertNull(VideoRegionPlan.visibleRegion(1.29f, 0f, 0f, 520f, 1040f, 400f, 800f))
        assertNull("zero sizes", VideoRegionPlan.visibleRegion(2f, 0f, 0f, 0f, 0f, 400f, 800f))
    }

    @Test fun enlargedShowsThePartInViewWithAQuarterMoreOnEachSide() {
        // Twice as large, the top left quarter in view: x and y from 0 to 0.5, plus a quarter of that to the right and below.
        val r = VideoRegionPlan.visibleRegion(2f, 0f, 0f, 800f, 1600f, 400f, 800f)!!
        assertEquals(0.0, r.x, 1e-9); assertEquals(0.0, r.y, 1e-9); assertEquals(0.625, r.w, 1e-9); assertEquals(0.625, r.h, 1e-9)
        // Panned to the middle: seen 0.25 to 0.75 each way, and a quarter of 0.5 more on each side makes 0.125 to 0.875.
        val m = VideoRegionPlan.visibleRegion(2f, -200f, -400f, 800f, 1600f, 400f, 800f)!!
        assertEquals(0.125, m.x, 1e-9); assertEquals(0.125, m.y, 1e-9); assertEquals(0.75, m.w, 1e-9); assertEquals(0.75, m.h, 1e-9)
    }

    @Test fun almostAllOfItIsAllOfIt() {
        // 1.3 times, the whole width in view and most of the height: the part is the full width, a slice of the height.
        val r = VideoRegionPlan.visibleRegion(1.3f, 0f, 0f, 520f, 1040f, 520f, 800f)!!
        assertEquals(1.0, r.w, 1e-9)
        assertTrue(r.h < 1.0)
        // A view larger than the picture shows all of it: no region.
        assertNull(VideoRegionPlan.visibleRegion(1.5f, 0f, 0f, 600f, 1200f, 800f, 1400f))
    }

    @Test fun aPictureOutsideTheViewHasNoRegion() {
        assertNull(VideoRegionPlan.visibleRegion(2f, -5000f, 0f, 800f, 1600f, 400f, 800f))
    }

    @Test fun aPartWaitsUntilItIsShownAndTheWholeScreenGoesUnderneath() {
        val plan = VideoRegionPlan()
        assertEquals(Backdrop.Keep, plan.packet(null)); assertTrue(plan.awaits)
        assertTrue("the whole picture shows: the backdrop is cleared", plan.shown(null)); assertTrue(!plan.awaits && plan.hasWholePicture)
        assertEquals("a whole picture is there to go underneath", Backdrop.TakeStill, plan.packet(part)); assertTrue(plan.awaits)
        plan.shown(part); assertEquals(part, plan.shownRegion); assertFalse(plan.awaits)
        assertEquals("from one part to another: the same whole picture stays", Backdrop.Keep, plan.packet(other)); assertTrue(plan.awaits)
        assertEquals("a picture of the old part changes nothing", part, plan.shownRegion)
        plan.shown(part); assertTrue("still waiting for the new part", plan.awaits)
        plan.shown(other); assertEquals(other, plan.shownRegion)
        assertEquals(Backdrop.Keep, plan.packet(null)); assertTrue(plan.shown(null)); assertNull(plan.shownRegion)
    }

    @Test fun withoutAWholePictureOfNowThePartClearsTheBackdrop() {
        val plan = VideoRegionPlan()
        assertEquals(Backdrop.Clear, plan.packet(part))
        plan.stopped()
        assertEquals("after a stop whatever comes is new", Backdrop.Clear, plan.packet(part))
        plan.shown(part)
        plan.forget(); assertNull(plan.shownRegion); assertFalse(plan.awaits); assertFalse(plan.hasWholePicture)
    }

    @Test fun theSameRegionAgainIsNotAChange() {
        val plan = VideoRegionPlan()
        plan.packet(part); plan.shown(part)
        assertEquals(Backdrop.Keep, plan.packet(part)); assertFalse(plan.awaits)
    }
}
