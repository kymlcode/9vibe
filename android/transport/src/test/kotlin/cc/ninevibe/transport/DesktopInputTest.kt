package cc.ninevibe.transport

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The rules that turn touches and keys into what the computer receives (same cases as the iOS `DesktopInputTests`). */
class DesktopInputTest {
    private val enter = KeyText.Piece.Key("enter")
    private fun text(s: String) = KeyText.Piece.Text(s)

    @Test fun lineBreaksBecomeOneEnterAndControlCharactersAreDropped() {
        assertEquals(listOf(text("a"), enter, text("b"), enter, text("c")), KeyText.pieces("a\r\nb\nc"))
        assertEquals(listOf(enter, enter), KeyText.pieces("\r\r"))
        assertEquals(listOf(text("x"), KeyText.Piece.Key("tab"), text("y")), KeyText.pieces("x\ty"))
        assertEquals(listOf(text("ab")), KeyText.pieces("a\u0007\u0085b"))
        assertEquals(listOf(text("😀")), KeyText.pieces("😀"))
        assertEquals(listOf(text("a"), enter), KeyText.pieces("a "))
    }

    @Test fun modifierLatchIsUsedUpAndLapses() {
        val latch = ModifierLatch()
        latch.toggle(Modifier.Shift, 0.0)
        latch.toggle(Modifier.Control, 1.0)
        assertEquals(listOf(Modifier.Control, Modifier.Shift), latch.armed(2.0))
        assertEquals(emptyList<Modifier>(), latch.armed(9.0))
        assertTrue(latch.expire(9.0))
        latch.toggle(Modifier.Command, 10.0)
        assertEquals(listOf(Modifier.Command), latch.consume(11.0))
        assertTrue(latch.isEmpty)
    }

    @Test fun dangerousQuickKeysAreRefused() {
        assertTrue(QuickKeyPolicy.isRefused("q", listOf(Modifier.Command)))
        assertTrue(QuickKeyPolicy.isRefused("W", listOf(Modifier.Control)))
        assertTrue(QuickKeyPolicy.isRefused("f4", listOf(Modifier.Alt)))
        assertTrue(QuickKeyPolicy.isRefused("backspace", listOf(Modifier.Control, Modifier.Alt)))
        assertTrue(QuickKeyPolicy.isRefused("escape", listOf(Modifier.Command, Modifier.Alt)))
        assertFalse(QuickKeyPolicy.isRefused("c", listOf(Modifier.Command)))
        assertFalse(QuickKeyPolicy.isRefused("escape", listOf(Modifier.Command)))
        assertEquals(KeyChord("A", listOf(Modifier.Command, Modifier.Shift)), QuickKeyPolicy.chord("a", listOf(Modifier.Shift, Modifier.Command)))
        assertNull(QuickKeyPolicy.chord("q", listOf(Modifier.Command)))
        assertEquals("⌃⌥DELETE", QuickKeyPolicy.label("delete", listOf(Modifier.Alt, Modifier.Control)))
    }

    @Test fun controlsOnlyActWhileStreamingAndArmedModifiersMakeTheFirstCharacterAShortcut() {
        val c = DesktopControls()
        c.toggle(Modifier.Control, 0.0)
        assertTrue("nothing armed while not streaming", c.armed(0.0).isEmpty())
        assertEquals(DesktopControls.Resolution.Blocked, c.resolve("enter", now = 0.0))
        c.streamingChanged(RemoteDesktopSession.State.Streaming)
        c.toggle(Modifier.Control, 1.0)
        assertEquals(listOf(DesktopControls.Step.Chord(KeyChord("c", listOf(Modifier.Control))), DesktopControls.Step.Text("at")),
            c.steps("cat", 1.5))
        assertEquals(listOf(DesktopControls.Step.Text("ls"), DesktopControls.Step.Key("enter")), c.steps("ls\n", 2.0))
        c.toggle(Modifier.Command, 3.0)
        assertEquals(DesktopControls.Resolution.Refused("⌘Q"), c.resolve("q", now = 3.0))
        assertTrue("used up even when refused", c.armed(3.0).isEmpty())
        c.toggle(Modifier.Command, 4.0)
        assertTrue(c.plainBackspace())
        assertTrue(c.armed(4.0).isEmpty())
        c.toggle(Modifier.Shift, 5.0)
        c.streamingChanged(RemoteDesktopSession.State.WaitingForHost)
        assertTrue(c.armed(5.0).isEmpty())
    }

    @Test fun tapsAndDoubleTaps() {
        assertTrue(TouchPolicy.isTap(5.0, 0.1))
        assertFalse(TouchPolicy.isTap(13.0, 0.1))
        assertFalse(TouchPolicy.isTap(1.0, 0.5))
        assertFalse(TouchPolicy.isTap(Double.NaN, 0.1))
        val s = TapSequencer()
        val first = s.tap(10.0, 10.0, 0.0) as TapSequencer.Outcome.DeferSingle
        assertEquals(TapSequencer.Outcome.Double, s.tap(20.0, 15.0, 0.2))
        assertFalse("the double took it", s.windowEnded(first.token))
        val lone = s.tap(10.0, 10.0, 1.0) as TapSequencer.Outcome.DeferSingle
        assertTrue(s.tap(100.0, 100.0, 1.1) is TapSequencer.Outcome.DeferSingle)
        assertFalse("a newer tap replaced it", s.windowEnded(lone.token))
    }

    @Test fun twoFingerTapNeedsBothFingersTogetherAndAwayFromTheEdge() {
        assertTrue(TouchPolicy.isTwoFingerTap(0.05, 0.05, 100.0, 3.0, 0.15, false))
        assertFalse(TouchPolicy.isTwoFingerTap(0.2, 0.05, 100.0, 3.0, 0.15, false))
        assertFalse(TouchPolicy.isTwoFingerTap(0.05, 0.05, 300.0, 3.0, 0.15, false))
        assertFalse(TouchPolicy.isTwoFingerTap(0.05, 0.05, 100.0, 3.0, 0.15, true))
    }

    @Test fun longPressDragPressesOnlyOnRealMovement() {
        val d = LongPressDrag()
        assertTrue(d.moved(10.0, 10.0).isEmpty())
        d.fired()
        assertTrue(d.moved(1.0, 1.0).isEmpty())
        assertTrue("held and lifted: nothing pressed", d.ended().isEmpty())
        d.fired()
        assertEquals(listOf(LongPressDrag.Action.Press, LongPressDrag.Action.Move(3.0, 4.0)), d.moved(3.0, 4.0))
        assertEquals(listOf(LongPressDrag.Action.Move(1.0, 0.0)), d.moved(1.0, 0.0))
        assertEquals(listOf(LongPressDrag.Action.Release), d.ended())
    }

    @Test fun twoFingersDecideOnceBetweenPinchAndScroll() {
        val g = TwoFingerGesture(100.0, 50.0, 50.0, 0.0)
        assertEquals(TwoFingerGesture.Intent.Undecided, g.update(100.0, 52.0, 50.0, 0.01))
        assertEquals(TwoFingerGesture.Intent.Scroll, g.update(101.0, 50.0, 57.0, 0.05))
        assertEquals("stays decided", TwoFingerGesture.Intent.Scroll, g.update(150.0, 50.0, 57.0, 0.1))
        assertEquals(TwoFingerGesture.Intent.Pinch, TwoFingerGesture(100.0, 0.0, 0.0, 0.0).update(120.0, 0.0, 0.0, 0.01))
    }

    @Test fun scrollAccumulatorAndTrackpadGain() {
        val a = ScrollAccumulator()
        assertNull(a.add(10.0))
        assertEquals(-23, a.add(-25.0))
        assertEquals(2.8, TrackpadScrollEngine.gain(50.0), 0.0)
        assertEquals(7.2, TrackpadScrollEngine.gain(600.0), 1e-9)
        assertEquals(13.5, TrackpadScrollEngine.gain(5000.0), 1e-9)
        val e = TrackpadScrollEngine()
        val s = e.add(0.0, 1.0, 0.0)
        assertEquals(2, s.dy)
        assertEquals("the remainder carries", 3, e.add(0.0, 1.0, 1.0 / 60).dy)
    }

    @Test fun momentumCoastsAndStops() {
        val m = ScrollMomentum()
        m.record(0.0, 20.0, 0.0)
        m.record(0.0, 20.0, 0.016)
        assertTrue(m.beginCoast(0.02))
        var total = 0
        var ticks = 0
        while (true) { val t = m.step(1.0 / 60); total += t.dy; ticks++; if (t.finished || ticks > 1000) break }
        assertTrue(total > 0)
        assertTrue(ticks * (1.0 / 60) <= ScrollMomentum.MAX_DURATION + 0.05)
        val paused = ScrollMomentum()
        paused.record(0.0, 20.0, 0.0); paused.record(0.0, 20.0, 0.016)
        assertFalse("fingers paused before lifting", paused.beginCoast(0.5))
    }

    @Test fun pointerAccelerationMatchesIosCurve() {
        assertEquals(0.65, PointerAcceleration.gain(0.0), 1e-9)
        assertEquals(0.65, PointerAcceleration.gain(Double.NaN), 1e-9)
        assertEquals(0.85, PointerAcceleration.gain(90.0), 1e-9)
        assertEquals(1.40, PointerAcceleration.gain(360.0), 1e-9)
        assertEquals(2.25, PointerAcceleration.gain(1000.0), 1e-9)
        assertEquals(2.25, PointerAcceleration.gain(5000.0), 1e-9)
    }

    @Test fun screenMappingRefusesTheMargin() {
        assertEquals(50.0 to 25.0, ScreenMapping.percent(100.0, 50.0, 200.0, 200.0))
        assertNull(ScreenMapping.percent(-1.0, 50.0, 200.0, 200.0))
        assertEquals(0.0 to 25.0, ScreenMapping.percent(-1.0, 50.0, 200.0, 200.0, clamped = true))
        assertNull(ScreenMapping.percent(1.0, 1.0, 0.0, 200.0))
    }

    @Test fun wireNumbers() {
        assertEquals(5, WireNumber.int(5.9, 0..10))
        assertEquals(-5, WireNumber.int(-5.9, -10..10))
        assertNull(WireNumber.int(11, 0..10))
        assertNull(WireNumber.int("5", 0..10))
        assertNull(WireNumber.int(Double.NaN, 0..10))
        assertNull(WireNumber.double(Double.POSITIVE_INFINITY))
        assertEquals(3.5, WireNumber.double(java.math.BigDecimal("3.5"))!!, 0.0)
    }

    @Test fun zoomRules() {
        val z = DesktopZoom(DesktopZoom.Size(1728.0, 1117.0), DesktopZoom.Size(390.0, 252.0))
        assertNull("nothing smaller here than there", z.smallestTarget(1.0))
        val s = z.smallestTarget(0.25)!!
        assertEquals(14.0 / 0.25 / 1728 * 100, s.width, 1e-9)
        assertEquals(1.6, z.scaleForTarget(DesktopRect(0.0, 0.0, 0.1, 0.1), 0.3), 1e-9)
        assertEquals("a usual control when unknown", 30.0 / 22, z.scaleForTarget(null, 0.3), 1e-9)
        assertEquals("the whole screen fits", minOf(390.0 / 1728, 252.0 / 1117), z.scaleForWindow(DesktopRect(0.0, 0.0, 100.0, 100.0)), 1e-9)
        val o = z.offset(DesktopZoom.Point(50.0, 50.0), DesktopZoom.Point(195.0, 126.0), 1.0)
        assertEquals(864.0 - 195.0, o.x, 1e-9)
        assertEquals("clamped at the far edge", DesktopZoom.Point(1728.0 - 390.0, 1117.0 - 252.0),
            z.offset(DesktopZoom.Point(100.0, 100.0), DesktopZoom.Point(0.0, 0.0), 1.0))
    }

    @Test fun windowsOfAProject() {
        val ws = listOf(
            DesktopWindow(1, "Code", title = "notes — other"),
            DesktopWindow(2, "Terminal", title = "9vibe — zsh", isMinimized = true),
            DesktopWindow(3, "Code", title = "main.kt — 9vibe"),
            DesktopWindow(4, "9Vibe", bundle = DesktopWindow.OWN_BUNDLE, title = "9vibe"),
            DesktopWindow(5, "Code", title = "my9vibe2"))
        assertEquals(listOf(3, 2), DesktopWindow.belonging(listOf("/Users/me/src/9vibe"), ws).map { it.id })
    }
}
