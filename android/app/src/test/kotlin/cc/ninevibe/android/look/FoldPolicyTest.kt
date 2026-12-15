package cc.ninevibe.android.look

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The layout rules of the iPhone Duo (`DuoLayoutPolicy`), for folding Android phones. */
class FoldPolicyTest {
    private fun resolve(fold: Boolean, status: HingeStatus, w: Float, h: Float, desktop: Boolean = false) = FoldLayoutPolicy.resolve(fold, status, w, h, desktop)

    @Test fun aFlatPhoneKeepsTheBottomBarExceptForTheDesktopInLandscape() {
        assertEquals(NavPlacement.BottomBar, resolve(false, HingeStatus.Unavailable, 400f, 850f).navigationPlacement)
        assertEquals(NavPlacement.BottomBar, resolve(false, HingeStatus.Unavailable, 850f, 400f).navigationPlacement)
        assertEquals(NavPlacement.LeadingRail, resolve(false, HingeStatus.Unavailable, 850f, 400f, desktop = true).navigationPlacement)
        assertEquals(NavPlacement.BottomBar, resolve(false, HingeStatus.Unavailable, 400f, 850f, desktop = true).navigationPlacement)
        assertEquals(DisplaySurface.Standard, resolve(false, HingeStatus.Unavailable, 400f, 850f).displaySurface)
        assertFalse(resolve(false, HingeStatus.Unavailable, 400f, 850f).isFlexLaptopMode)
    }

    @Test fun theOuterScreenInPortraitIsLaidOutAsAnOrdinaryPhone() {
        val s = resolve(true, HingeStatus.Closed, 400f, 850f)
        assertEquals(DisplaySurface.FoldOuter, s.displaySurface); assertEquals(NavPlacement.BottomBar, s.navigationPlacement); assertFalse(s.isFlexLaptopMode)
        assertEquals(NavPlacement.BottomBar, resolve(true, HingeStatus.Unknown, 400f, 850f, desktop = true).navigationPlacement)
        assertEquals(NavPlacement.TrailingRail, resolve(true, HingeStatus.Closed, 850f, 400f).navigationPlacement)
    }

    @Test fun theRemoteDesktopInLandscapeDocksLeadingOnEveryScreen() {
        listOf(HingeStatus.Closed, HingeStatus.FullyOpen, HingeStatus.PartiallyOpen, HingeStatus.Unknown).forEach {
            assertEquals(NavPlacement.LeadingRail, resolve(true, it, 850f, 400f, desktop = true).navigationPlacement)
        }
    }

    @Test fun theInnerScreenDocksTrailingInLandscapeAndAtTheBottomInPortrait() {
        assertEquals(NavPlacement.BottomBar, resolve(true, HingeStatus.FullyOpen, 700f, 850f).navigationPlacement)
        assertEquals(NavPlacement.TrailingRail, resolve(true, HingeStatus.FullyOpen, 850f, 700f).navigationPlacement)
        assertEquals(DisplaySurface.FoldInnerFull, resolve(true, HingeStatus.FullyOpen, 700f, 850f).displaySurface)
        assertEquals(NavPlacement.TrailingRail, resolve(true, HingeStatus.PartiallyOpen, 850f, 700f).navigationPlacement)
    }

    @Test fun halfOpenAndUprightSplitsThePageAcrossTheHinge() {
        val s = resolve(true, HingeStatus.PartiallyOpen, 700f, 850f)
        assertEquals(DisplaySurface.FoldInnerHalfFolded, s.displaySurface); assertTrue(s.isFlexLaptopMode)
        assertEquals(0.5f, s.hingeSplitRatio); assertEquals(18f, s.hingeGutterHeightDp); assertEquals(NavPlacement.BottomBar, s.navigationPlacement)
        assertFalse("sideways it is not the laptop posture", resolve(true, HingeStatus.PartiallyOpen, 850f, 700f).isFlexLaptopMode)
        assertFalse(resolve(true, HingeStatus.FullyOpen, 700f, 850f).isFlexLaptopMode)
        assertEquals(1f, resolve(true, HingeStatus.FullyOpen, 700f, 850f).hingeSplitRatio)
    }

    @Test fun withoutAReadingTheScreensShortSideTellsInnerFromOuter() {
        assertEquals(DisplaySurface.FoldOuter, resolve(true, HingeStatus.Unknown, 360f, 800f).displaySurface)
        assertEquals(DisplaySurface.FoldInnerFull, resolve(true, HingeStatus.Unknown, 600f, 800f).displaySurface)
        assertEquals(DisplaySurface.FoldInnerFull, resolve(true, HingeStatus.Unavailable, 560f, 800f).displaySurface)
    }

    @Test fun aHingeReadingMakesAPhoneAFoldingOne() {
        assertEquals(DisplaySurface.FoldInnerFull, resolve(false, HingeStatus.FullyOpen, 700f, 850f).displaySurface)
    }

    @Test fun theWindowManagersStatesBecomeHingeStatuses() {
        assertEquals(HingeStatus.PartiallyOpen, FoldLayoutPolicy.hingeStatus(flat = false, halfOpened = true))
        assertEquals(HingeStatus.FullyOpen, FoldLayoutPolicy.hingeStatus(flat = true, halfOpened = false))
        assertEquals(HingeStatus.Unknown, FoldLayoutPolicy.hingeStatus(flat = false, halfOpened = false))
    }

    @Test fun theSplitPutsTheCreaseAtTheHingeAndKeepsBothPartsUsable() {
        // The hinge band 400 to 418 dp in a 800 dp window: the upper part ends at the hinge.
        assertEquals(400f, FoldLayoutPolicy.upperHeightDp(800f, 18f, 400f, 18f, screenTopOffsetDp = 0f, screenHeightDp = 800f))
        // No hinge reading: half the screen less half the gutter.
        assertEquals(391f, FoldLayoutPolicy.upperHeightDp(800f, 18f, null, 0f, screenTopOffsetDp = 0f, screenHeightDp = 800f))
        // The window starts 100 dp down the screen: the crease is 100 dp higher in the window.
        assertEquals(300f, FoldLayoutPolicy.upperHeightDp(700f, 18f, 400f, 18f, screenTopOffsetDp = 100f, screenHeightDp = 800f))
        // A hinge near the top cannot squash the upper part below a third (at most 140 dp).
        val upper = FoldLayoutPolicy.upperHeightDp(800f, 18f, 20f, 18f, screenTopOffsetDp = 0f, screenHeightDp = 800f)
        assertTrue(upper >= 140f)
        // Little room: just the ratio.
        assertEquals(100f, FoldLayoutPolicy.upperHeightDp(218f, 18f, null, 0f))
    }
}
