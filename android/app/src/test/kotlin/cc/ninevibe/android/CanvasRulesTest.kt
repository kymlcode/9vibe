package cc.ninevibe.android

import cc.ninevibe.android.model.CanvasRules
import cc.ninevibe.android.model.Failure
import cc.ninevibe.android.model.Phase
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CanvasRulesTest {
    @Test fun blankBlocksStartShellsOnlyOnTheCanvasOnScreen() {
        assertTrue(CanvasRules.mayFillBlankTerminals(true, "a", "a"))
        assertFalse("the hub alone", CanvasRules.mayFillBlankTerminals(false, "a", "a"))
        assertFalse("the canvas of another computer is open", CanvasRules.mayFillBlankTerminals(true, "b", "a"))
        assertFalse("no active computer", CanvasRules.mayFillBlankTerminals(true, null, "a"))
    }

    @Test fun theDesktopStaysUpWhileTheLinkComesBackBySelfOnlyWithADirectLinkOrAPicture() {
        val lost = Phase.Failed(Failure.Lost)
        assertFalse("connected needs no keeping", CanvasRules.desktopStaysUp(Phase.Connected, false, true, true))
        assertTrue(CanvasRules.desktopStaysUp(Phase.Connecting, false, false, true))
        assertTrue(CanvasRules.desktopStaysUp(lost, true, true, false))
        assertFalse("nothing to show", CanvasRules.desktopStaysUp(Phase.Connecting, false, false, false))
        assertFalse("failed and not retrying", CanvasRules.desktopStaysUp(lost, false, true, true))
        assertFalse("waiting for approval", CanvasRules.desktopStaysUp(Phase.AwaitingApproval, false, true, true))
        assertFalse("idle", CanvasRules.desktopStaysUp(Phase.Idle, false, true, true))
    }
}
