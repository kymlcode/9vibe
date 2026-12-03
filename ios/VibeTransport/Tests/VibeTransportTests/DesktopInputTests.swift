import XCTest
@testable import VibeTransport

/// The rules behind the remote desktop's gestures and keys. Each one decides whether something is done to a real computer.
final class DesktopInputTests: XCTestCase {
    typealias Modifier = RemoteDesktopSession.Modifier

    // MARK: text

    func testLineBreaksBecomeEnterAndTabsBecomeTab() {
        XCTAssertEqual(KeyText.pieces(from: "ls\r\npwd"), [.text("ls"), .key("enter"), .text("pwd")], "CR LF is one line break")
        XCTAssertEqual(KeyText.pieces(from: "a\rb"), [.text("a"), .key("enter"), .text("b")])
        XCTAssertEqual(KeyText.pieces(from: "a\nb"), [.text("a"), .key("enter"), .text("b")])
        XCTAssertEqual(KeyText.pieces(from: "a\r\n\r\nb"), [.text("a"), .key("enter"), .key("enter"), .text("b")], "two blank lines are two Enters")
        XCTAssertEqual(KeyText.pieces(from: "a\n\rb"), [.text("a"), .key("enter"), .key("enter"), .text("b")], "LF CR is two breaks")
        XCTAssertEqual(KeyText.pieces(from: "a\tb"), [.text("a"), .key("tab"), .text("b")])
        XCTAssertEqual(KeyText.pieces(from: "a\u{2028}b\u{2029}c"), [.text("a"), .key("enter"), .text("b"), .key("enter"), .text("c")])
        XCTAssertEqual(KeyText.pieces(from: "\n"), [.key("enter")])
    }

    func testOtherControlCharactersAreDropped() {
        XCTAssertEqual(KeyText.pieces(from: "a\u{0}b\u{7}c\u{8}d\u{1B}e\u{7F}f\u{85}g\u{9F}h"), [.text("abcdefgh")])
        XCTAssertEqual(KeyText.pieces(from: "\u{1}\u{2}"), [])
        XCTAssertEqual(KeyText.pieces(from: ""), [])
    }

    func testOrdinaryTextIsUntouched() {
        XCTAssertEqual(KeyText.pieces(from: "héllo 世界 😀 👨‍👩‍👧 \u{301}"), [.text("héllo 世界 😀 👨‍👩‍👧 \u{301}")])
        XCTAssertEqual(KeyText.pieces(from: "rm -rf ./build"), [.text("rm -rf ./build")])
    }

    func testNoControlCharacterSurvivesInAnyTextPiece() {
        var state: UInt64 = 7
        func next() -> UInt32 { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return UInt32(truncatingIfNeeded: state >> 33) % 0xA0 }
        for _ in 0..<500 {
            let text = String(String.UnicodeScalarView((0..<40).compactMap { _ in Unicode.Scalar(next()) }))
            for case .text(let t) in KeyText.pieces(from: text) {
                XCTAssertFalse(t.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }, t.debugDescription)
            }
        }
    }

    func testHardwareKeyCharactersAreMappedToKeyNames() {
        XCTAssertEqual(HardwareKeyName.name(forCharacters: "\u{8}"), "backspace")
        XCTAssertEqual(HardwareKeyName.name(forCharacters: "\u{7F}"), "backspace")
        XCTAssertEqual(HardwareKeyName.name(forCharacters: "\r"), "enter")
        XCTAssertEqual(HardwareKeyName.name(forCharacters: "\n"), "enter")
        XCTAssertEqual(HardwareKeyName.name(forCharacters: "\t"), "tab")
        XCTAssertEqual(HardwareKeyName.name(forCharacters: "\u{1B}"), "escape")
        XCTAssertEqual(HardwareKeyName.name(forCharacters: " "), "space")
        XCTAssertNil(HardwareKeyName.name(forCharacters: "c"))
        XCTAssertNil(HardwareKeyName.name(forCharacters: ""))
    }

    // MARK: sticky modifiers

    func testAModifierIsUsedUpByTheNextKey() {
        var latch = ModifierLatch()
        latch.toggle(.command, now: 100)
        latch.toggle(.shift, now: 101)
        XCTAssertEqual(latch.armed(now: 102), [.command, .shift])
        XCTAssertEqual(latch.consume(now: 102), [.command, .shift])
        XCTAssertEqual(latch.armed(now: 102), [])
        XCTAssertTrue(latch.isEmpty)
        XCTAssertEqual(latch.consume(now: 103), [])
    }

    func testTappingAModifierAgainDisarmsIt() {
        var latch = ModifierLatch()
        latch.toggle(.control, now: 0)
        latch.toggle(.control, now: 1)
        XCTAssertEqual(latch.armed(now: 2), [])
    }

    func testAModifierLapsesAfterEightSeconds() {
        var latch = ModifierLatch()
        XCTAssertEqual(ModifierLatch.defaultLifetime, 8)
        latch.toggle(.command, now: 100)
        XCTAssertEqual(latch.armed(now: 107.9), [.command])
        XCTAssertEqual(latch.armed(now: 108), [], "gone at 8 s")
        XCTAssertEqual(latch.consume(now: 109), [], "a lapsed modifier is never sent")
    }

    func testArmingAnotherModifierRestartsTheClock() {
        var latch = ModifierLatch()
        latch.toggle(.command, now: 100)
        latch.toggle(.shift, now: 106)
        XCTAssertEqual(latch.armed(now: 112), [.command, .shift])
        XCTAssertEqual(latch.armed(now: 114), [])
    }

    func testExpireClearsAndReportsOnce() {
        var latch = ModifierLatch()
        latch.toggle(.alt, now: 10)
        XCTAssertFalse(latch.expire(now: 17))
        XCTAssertTrue(latch.expire(now: 18))
        XCTAssertFalse(latch.expire(now: 19))
        XCTAssertTrue(latch.isEmpty)
    }

    func testClearDisarmsEverything() {
        var latch = ModifierLatch()
        latch.toggle(.command, now: 1); latch.toggle(.control, now: 1)
        latch.clear()
        XCTAssertEqual(latch.armed(now: 2), [])
    }

    func testAnExpiredModifierIsNotRevivedByToggling() {
        var latch = ModifierLatch()
        latch.toggle(.command, now: 0)
        latch.toggle(.shift, now: 20)                       // command lapsed long ago
        XCTAssertEqual(latch.armed(now: 21), [.shift])
    }

    func testModifiersAreReportedInTheHostsOrder() {
        var latch = ModifierLatch()
        for m in [Modifier.shift, .alt, .command, .control] { latch.toggle(m, now: 0) }
        XCTAssertEqual(latch.armed(now: 1), [.control, .command, .alt, .shift])
    }

    // MARK: dangerous keys

    func testTheDangerousCombinationsAreRefused() {
        let refused: [(String, [Modifier])] = [
            ("q", [.command]), ("Q", [.command]), ("w", [.command]), ("q", [.control, .command]), ("q", [.command, .shift]),
            ("escape", [.command, .alt]), ("backspace", [.command]), ("delete", [.command]),
            ("backspace", [.command, .alt]), ("backspace", [.command, .alt, .shift]),
            ("delete", [.control, .alt]), ("w", [.command, .shift]),
            // The Windows and Linux equivalents: the phone does not know which computer it is talking to.
            ("w", [.control]), ("q", [.control]), ("W", [.control]), ("f4", [.alt]), ("F4", [.alt]), ("f4", [.alt, .shift]),
        ]
        for (key, mods) in refused {
            XCTAssertTrue(QuickKeyPolicy.isRefused(key: key, modifiers: mods), "\(mods) + \(key)")
            XCTAssertNil(QuickKeyPolicy.chord(key: key, modifiers: mods), "\(mods) + \(key)")
        }
    }

    func testEverydayCombinationsAreAllowed() {
        let allowed: [(String, [Modifier])] = [
            ("c", [.command]), ("v", [.command]), ("c", [.control]), ("v", [.control]), ("a", [.command]), ("z", [.command]),
            ("tab", [.command]), ("tab", [.shift]), ("escape", []), ("escape", [.command]), ("backspace", []), ("delete", [.alt]),
            ("q", []), ("w", []), ("q", [.shift]), ("left", [.alt]), ("enter", [.control]), ("f5", [.alt]), ("f4", []), ("e", [.control]), ("tab", [.alt]),
        ]
        for (key, mods) in allowed {
            XCTAssertFalse(QuickKeyPolicy.isRefused(key: key, modifiers: mods), "\(mods) + \(key)")
            XCTAssertNotNil(QuickKeyPolicy.chord(key: key, modifiers: mods))
        }
    }

    func testShiftPlusALetterIsSentAsTheCapital() {
        XCTAssertEqual(QuickKeyPolicy.chord(key: "c", modifiers: [.shift]), KeyChord(key: "C", modifiers: [.shift]))
        XCTAssertEqual(QuickKeyPolicy.chord(key: "é", modifiers: [.shift]), KeyChord(key: "É", modifiers: [.shift]))
        XCTAssertEqual(QuickKeyPolicy.chord(key: "c", modifiers: []), KeyChord(key: "c", modifiers: []))
        XCTAssertEqual(QuickKeyPolicy.chord(key: "c", modifiers: [.command, .shift]), KeyChord(key: "C", modifiers: [.command, .shift]))
        XCTAssertEqual(QuickKeyPolicy.chord(key: "tab", modifiers: [.shift]), KeyChord(key: "tab", modifiers: [.shift]), "named keys keep their name")
        XCTAssertEqual(QuickKeyPolicy.chord(key: "1", modifiers: [.shift]), KeyChord(key: "1", modifiers: [.shift]), "digits are not letters")
    }

    func testChordOrdersModifiersAndRefusesEmptyKeys() {
        XCTAssertEqual(QuickKeyPolicy.chord(key: "c", modifiers: [.shift, .control])?.modifiers, [.control, .shift])
        XCTAssertNil(QuickKeyPolicy.chord(key: "", modifiers: []))
    }

    // MARK: touch classification

    func testATapIsShortAndStill() {
        XCTAssertTrue(TouchPolicy.isTap(movement: 0, duration: 0.1))
        XCTAssertTrue(TouchPolicy.isTap(movement: 11.9, duration: 0.29))
        XCTAssertFalse(TouchPolicy.isTap(movement: 12, duration: 0.1), "a nudge of 12 pt is not a tap")
        XCTAssertFalse(TouchPolicy.isTap(movement: 3, duration: 0.3), "a finger that rested 0.3 s clicks nothing")
        XCTAssertFalse(TouchPolicy.isTap(movement: 3, duration: 1.2))
        XCTAssertFalse(TouchPolicy.isTap(movement: .nan, duration: 0.1))
        XCTAssertFalse(TouchPolicy.isTap(movement: 1, duration: .infinity))
        XCTAssertFalse(TouchPolicy.isTap(movement: 1, duration: -1))
    }

    func testTwoFingerTapRequiresSimultaneousCloseNonEdgeTouches() {
        // Genuine simultaneous two-finger tap -> right click allowed.
        XCTAssertTrue(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.03, liftOffDelta: 0.04, fingerDistance: 48, maxMovement: 3, duration: 0.12, nearEdge: false
        ))
        // Resting finger/palm + single tap -> staggered touchdown or liftoff rejected.
        XCTAssertFalse(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.20, liftOffDelta: 0.02, fingerDistance: 48, maxMovement: 2, duration: 0.22, nearEdge: false
        ))
        XCTAssertFalse(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.02, liftOffDelta: 0.20, fingerDistance: 48, maxMovement: 2, duration: 0.22, nearEdge: false
        ))
        // Bezel grip + tap -> edge inset rejects it.
        XCTAssertFalse(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.02, liftOffDelta: 0.02, fingerDistance: 48, maxMovement: 2, duration: 0.10, nearEdge: true
        ))
        // Opposite ends of landscape screen -> distance cap rejects it.
        XCTAssertFalse(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.02, liftOffDelta: 0.02, fingerDistance: 320, maxMovement: 2, duration: 0.10, nearEdge: false
        ))
        // Dragging or long hold -> rejected.
        XCTAssertFalse(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.02, liftOffDelta: 0.02, fingerDistance: 48, maxMovement: 14, duration: 0.10, nearEdge: false
        ))
        XCTAssertFalse(TouchPolicy.isTwoFingerTap(
            touchDownDelta: 0.02, liftOffDelta: 0.02, fingerDistance: 48, maxMovement: 2, duration: 0.35, nearEdge: false
        ))
    }

    func testTwoTapsCloseTogetherAreADoubleClickAndNeverAlsoASingleOne() {
        var seq = TapSequencer()
        guard case .deferSingle(let token) = seq.tap(x: 100, y: 100, time: 10) else { return XCTFail("first tap waits") }
        XCTAssertEqual(seq.tap(x: 105, y: 102, time: 10.2), .double)
        XCTAssertFalse(seq.windowEnded(token: token), "the single click for the first tap must not be sent")
    }

    func testALoneTapBecomesASingleClickWhenTheWindowEnds() {
        var seq = TapSequencer()
        guard case .deferSingle(let token) = seq.tap(x: 1, y: 1, time: 5) else { return XCTFail() }
        XCTAssertTrue(seq.windowEnded(token: token))
        XCTAssertFalse(seq.windowEnded(token: token), "once")
    }

    func testASecondTapTooLateOrTooFarIsANewTap() {
        var seq = TapSequencer()
        guard case .deferSingle(let t1) = seq.tap(x: 0, y: 0, time: 0) else { return XCTFail() }
        guard case .deferSingle(let t2) = seq.tap(x: 0, y: 0, time: 0.4) else { return XCTFail("too late") }
        XCTAssertNotEqual(t1, t2)
        XCTAssertFalse(seq.windowEnded(token: t1), "the first window was superseded")
        XCTAssertTrue(seq.windowEnded(token: t2))
        guard case .deferSingle = seq.tap(x: 0, y: 0, time: 1) else { return XCTFail() }
        guard case .deferSingle = seq.tap(x: 200, y: 0, time: 1.1) else { return XCTFail("too far apart") }
    }

    func testAStaleWindowTimerDoesNotConsumeALaterTap() {
        var seq = TapSequencer()
        guard case .deferSingle(let t1) = seq.tap(x: 0, y: 0, time: 0) else { return XCTFail() }
        XCTAssertEqual(seq.tap(x: 0, y: 0, time: 0.1), .double)
        guard case .deferSingle(let t3) = seq.tap(x: 50, y: 50, time: 5) else { return XCTFail() }
        XCTAssertFalse(seq.windowEnded(token: t1), "the first tap's timer fires late: it must not send the third tap's click")
        XCTAssertTrue(seq.windowEnded(token: t3))
    }

    func testHoldAndLiftPressesNothing() {
        var drag = LongPressDrag()
        drag.fired()
        XCTAssertEqual(drag.moved(dx: 1, dy: 1), [], "under the slop")
        XCTAssertEqual(drag.ended(), [], "nothing was pressed, nothing is released")
        XCTAssertFalse(drag.armed)
    }

    func testTheButtonGoesDownOnTheFirstRealMovementAfterTheHold() {
        var drag = LongPressDrag()
        XCTAssertEqual(drag.moved(dx: 50, dy: 0), [], "not armed yet: moves do nothing")
        drag.fired()
        XCTAssertEqual(drag.moved(dx: 2, dy: 0), [])
        XCTAssertEqual(drag.moved(dx: 3, dy: 0), [.press, .move(dx: 5, dy: 0)], "press, then catch up with everything moved so far")
        XCTAssertEqual(drag.moved(dx: 1, dy: 2), [.move(dx: 1, dy: 2)])
        XCTAssertEqual(drag.ended(), [.release])
        XCTAssertEqual(drag.ended(), [], "released once")
        XCTAssertEqual(drag.moved(dx: 10, dy: 10), [], "and disarmed")
    }

    func testANonFiniteMovementIsIgnored() {
        var drag = LongPressDrag()
        drag.fired()
        XCTAssertEqual(drag.moved(dx: .nan, dy: 5), [])
        XCTAssertEqual(drag.moved(dx: 5, dy: .infinity), [])
        XCTAssertEqual(drag.ended(), [])
    }

    func testAPinchIsNeverAScroll() {
        // Two fingers moving apart while drifting down: the distance change decides, nothing is scrolled.
        var g = TwoFingerGesture(distance: 100, centroidX: 0, centroidY: 0, time: 0)
        XCTAssertEqual(g.update(distance: 105, centroidX: 0, centroidY: 4, time: 0.05), .undecided)
        XCTAssertEqual(g.update(distance: 120, centroidX: 0, centroidY: 12, time: 0.2), .pinch)
        XCTAssertEqual(g.update(distance: 120, centroidX: 0, centroidY: 80, time: 0.5), .pinch, "stays a pinch however far the centre then moves")
    }

    func testTwoFingersMovingTogetherAreAScrollAfterTheyHaveBeenDownAMoment() {
        var g = TwoFingerGesture(distance: 100, centroidX: 0, centroidY: 0, time: 0)
        XCTAssertEqual(g.update(distance: 101, centroidX: 0, centroidY: 30, time: 0.015), .undecided, "a third finger may still land")
        XCTAssertEqual(g.update(distance: 102, centroidX: 0, centroidY: 40, time: 0.03), .scroll)
        XCTAssertEqual(g.update(distance: 160, centroidX: 0, centroidY: 40, time: 0.3), .scroll, "stays a scroll")
    }

    func testTwoStillFingersAreUndecided() {
        var g = TwoFingerGesture(distance: 100, centroidX: 0, centroidY: 0, time: 0)
        XCTAssertEqual(g.update(distance: 104, centroidX: 3, centroidY: 3, time: 1), .undecided)
    }

    func testScrollingWaitsForTheThresholdAndKeepsTheRemainder() {
        var acc = ScrollAccumulator()
        XCTAssertNil(acc.add(6))
        XCTAssertNil(acc.add(6))
        XCTAssertEqual(acc.add(6), 27, "18 points times 1.5")
        XCTAssertNil(acc.add(14.9))
        XCTAssertNil(acc.add(-20), "14.9 - 20 = -5.1 is under the threshold: kept, not sent")
        XCTAssertEqual(acc.add(-12), -26, "-17.1 times 1.5")
    }

    func testScrollDirectionFollowsTheSign() {
        var acc = ScrollAccumulator()
        XCTAssertEqual(acc.add(20), 30)
        XCTAssertEqual(acc.add(-20), -30)
        XCTAssertEqual(acc.add(.nan), nil)
        acc.reset()
        XCTAssertNil(acc.add(14))
    }

    func testTrackpadScrollEngineScalesWithSpeedAndKeepsSubpixelRemainder() {
        var slow = TrackpadScrollEngine()
        var fast = TrackpadScrollEngine()
        // Slow 1pt/frame movement (60 pt/s): gain ~2.8x, zero 15pt deadzone -> produces pixels immediately.
        let s1 = slow.add(dx: 0, dy: 1.0, time: 0.0)
        let s2 = slow.add(dx: 0, dy: 1.0, time: 1.0 / 60.0)
        XCTAssertGreaterThanOrEqual(s1.dy + s2.dy, 5, "slow 2pt drag should produce ~5-6px without deadzone")

        // Brisk flick (15pt in 16ms = 900+ pt/s): significantly higher per-point gain than slow drag.
        _ = fast.add(dx: 0, dy: 15.0, time: 0.0)
        let f2 = fast.add(dx: 0, dy: 15.0, time: 1.0 / 60.0)
        XCTAssertGreaterThan(Double(f2.dy) / 15.0, Double(s2.dy) / 1.0, "faster swipe accelerates like Apple Trackpad")
        XCTAssertGreaterThan(f2.dy, 100, "brisk flick moves generous distance")
    }

    func testScrollMomentumCoastsWithAppleDecelerationAndBrakesOnStopOrPause() {
        var mom = ScrollMomentum()
        mom.record(scaledDX: 0, scaledDY: -30, time: 0.0)
        mom.record(scaledDX: 0, scaledDY: -35, time: 0.016)
        mom.record(scaledDX: 0, scaledDY: -40, time: 0.032)
        XCTAssertTrue(mom.beginCoast(at: 0.040), "lifting after a brisk flick launches momentum")
        XCTAssertTrue(mom.isCoasting)

        var totalDY = 0
        var ticks = 0
        var lastMag: Int? = nil
        while mom.isCoasting && ticks < 400 {
            let tick = mom.step(dt: 1.0 / 60.0)
            totalDY += tick.dy
            let mag = abs(tick.dy)
            if let prev = lastMag {
                XCTAssertLessThanOrEqual(mag, prev + 1, "momentum monotonically decelerates")
            }
            lastMag = mag
            ticks += 1
        }
        XCTAssertFalse(mom.isCoasting, "momentum comes cleanly to rest")
        XCTAssertLessThan(totalDY, -200, "coasting covers substantial distance")

        // Resting fingers >95ms before lift does NOT launch momentum.
        mom.reset()
        mom.record(scaledDX: 0, scaledDY: -40, time: 1.0)
        XCTAssertFalse(mom.beginCoast(at: 1.20), "pausing before lift suppresses inertia")

        // Touch-down brake stops momentum immediately.
        mom.reset()
        mom.record(scaledDX: 0, scaledDY: -40, time: 2.0)
        mom.record(scaledDX: 0, scaledDY: -40, time: 2.016)
        XCTAssertTrue(mom.beginCoast(at: 2.020))
        mom.stop()
        XCTAssertFalse(mom.isCoasting)
        XCTAssertEqual(mom.step(dt: 1.0 / 60.0).finished, true)
    }

    // MARK: mapping a touch onto the screen

    func testAPointInsideThePictureMapsToPercent() {
        let p = ScreenMapping.percent(x: 50, y: 25, width: 200, height: 100)
        XCTAssertEqual(p?.x, 25)
        XCTAssertEqual(p?.y, 25)
        XCTAssertEqual(ScreenMapping.percent(x: 0, y: 0, width: 200, height: 100)?.x, 0)
        XCTAssertEqual(ScreenMapping.percent(x: 200, y: 100, width: 200, height: 100)?.y, 100)
    }

    func testAPointInTheMarginIsNotOnTheScreen() {
        XCTAssertNil(ScreenMapping.percent(x: -1, y: 10, width: 200, height: 100))
        XCTAssertNil(ScreenMapping.percent(x: 10, y: 101, width: 200, height: 100))
        XCTAssertNil(ScreenMapping.percent(x: 201, y: 10, width: 200, height: 100))
        let clamped = ScreenMapping.percent(x: 250, y: -20, width: 200, height: 100, clamped: true)
        XCTAssertEqual(clamped?.x, 100)
        XCTAssertEqual(clamped?.y, 0)
    }

    func testAPictureWithNoSizeMapsNothing() {
        XCTAssertNil(ScreenMapping.percent(x: 0, y: 0, width: 0, height: 0), "before the first size: not (0,0), the Apple menu")
        XCTAssertNil(ScreenMapping.percent(x: 0, y: 0, width: 0, height: 0, clamped: true))
        XCTAssertNil(ScreenMapping.percent(x: .nan, y: 0, width: 10, height: 10))
        XCTAssertNil(ScreenMapping.percent(x: 1, y: 1, width: .infinity, height: 10))
        XCTAssertNil(ScreenMapping.percent(x: 1, y: 1, width: -5, height: 10))
    }

    // MARK: numbers from the host

    func testWireNumbersRejectWhatDoesNotFit() {
        XCTAssertEqual(WireNumber.int(5, in: 0...10), 5)
        XCTAssertEqual(WireNumber.int(5.0, in: 0...10), 5)
        XCTAssertEqual(WireNumber.int(5.9, in: 0...10), 5, "a fraction is cut")
        XCTAssertNil(WireNumber.int(11, in: 0...10))
        XCTAssertNil(WireNumber.int(-1, in: 0...10))
        for bad in [1e300, 9.3e18, -1e19, Double.nan, Double.infinity, -Double.infinity] as [Double] {
            XCTAssertNil(WireNumber.int(bad, in: Int.min...Int.max), "\(bad)")
        }
        XCTAssertNil(WireNumber.int(Int.max, in: 0...1000))
        XCTAssertNil(WireNumber.int("5", in: 0...10))
        XCTAssertNil(WireNumber.int(nil, in: 0...10))
        XCTAssertEqual(WireNumber.double(0.5, in: 0...16), 0.5)
        XCTAssertNil(WireNumber.double(17.0, in: 0...16))
        XCTAssertNil(WireNumber.double(Double.nan, in: 0...16))
        XCTAssertNil(WireNumber.double(Double.infinity, in: 0...Double.greatestFiniteMagnitude))
    }

    // MARK: the keyboard rules the app's model forwards to

    func streamingControls() -> DesktopControls {
        var c = DesktopControls()
        c.streamingChanged(.streaming)
        return c
    }

    func testNothingIsArmedOrSentUnlessTheScreenIsShowing() {
        var c = DesktopControls()
        XCTAssertFalse(c.allowsInput)
        c.toggle(.command, now: 0)
        XCTAssertEqual(c.armed(now: 1), [], "a modifier tapped before the picture shows is ignored")
        XCTAssertEqual(c.resolve(key: "c", now: 1), .blocked)
        XCTAssertEqual(c.steps(forText: "hello", now: 1), [])
        XCTAssertFalse(c.plainBackspace())
        for state: RemoteDesktopSession.State in [.idle, .waitingForHost, .stillWaiting, .unavailable(.noFrames)] {
            c.streamingChanged(state)
            XCTAssertFalse(c.allowsInput, "\(state)")
        }
        c.streamingChanged(.streaming)
        XCTAssertTrue(c.allowsInput)
    }

    func testArmedModifiersClearWhenTheScreenStopsStreaming() {
        var c = streamingControls()
        c.toggle(.control, now: 0)
        XCTAssertEqual(c.armed(now: 1), [.control])
        c.streamingChanged(.unavailable(.noFrames))
        c.streamingChanged(.streaming)
        XCTAssertEqual(c.armed(now: 2), [], "not revived when the picture comes back")
    }

    func testEveryEventClearsTheArmedModifiers() {
        for event: DesktopControls.Event in [.keyboardHidden, .appLeftForeground, .connectionChanged, .monitorPicked, .screenClosed] {
            var c = streamingControls()
            c.toggle(.command, now: 0); c.toggle(.shift, now: 0)
            XCTAssertEqual(c.armed(now: 1), [.command, .shift])
            c.handle(event)
            XCTAssertEqual(c.armed(now: 1), [], "\(event)")
            XCTAssertTrue(c.latch.isEmpty)
        }
    }

    func testAKeyUsesUpTheArmedModifiersAndAnArmedCmdMakesCmdC() {
        var c = streamingControls()
        c.toggle(.command, now: 0)
        XCTAssertEqual(c.resolve(key: "c", now: 1), .send(KeyChord(key: "c", modifiers: [.command])))
        XCTAssertEqual(c.armed(now: 1), [])
        XCTAssertEqual(c.resolve(key: "c", now: 2), .send(KeyChord(key: "c", modifiers: [])), "used up: the next key is plain")
    }

    func testAnExpiredModifierIsNotSent() {
        var c = streamingControls()
        c.toggle(.command, now: 0)
        XCTAssertEqual(c.resolve(key: "tab", now: 9), .send(KeyChord(key: "tab", modifiers: [])))
    }

    func testARefusedCombinationIsNotSentAndDoesNotStayArmed() {
        var c = streamingControls()
        c.toggle(.command, now: 0)
        XCTAssertEqual(c.resolve(key: "q", now: 1), .refused(label: "⌘Q"))
        XCTAssertEqual(c.armed(now: 1), [], "not left armed to be retried by accident")
        c.toggle(.control, now: 2)
        XCTAssertEqual(c.resolve(key: "w", extra: [], now: 3), .refused(label: "⌃W"))
        XCTAssertEqual(c.resolve(key: "backspace", extra: [.command], now: 4), .refused(label: "⌘BACKSPACE"))
    }

    func testCopyAndPasteAddTheirOwnModifierToTheArmedOnes() {
        var c = streamingControls()
        c.toggle(.shift, now: 0)
        XCTAssertEqual(c.resolve(key: "v", extra: [.command], now: 1), .send(KeyChord(key: "V", modifiers: [.command, .shift])))
    }

    func testSystemBackspaceIsAlwaysPlainEvenWithCmdArmed() {
        var c = streamingControls()
        c.toggle(.command, now: 0)
        XCTAssertTrue(c.plainBackspace())
        XCTAssertEqual(c.armed(now: 0.1), [], "Cmd armed earlier must not become Cmd+Backspace (Trash)")
    }

    func testTypedTextIsPlainWithNothingArmed() {
        var c = streamingControls()
        XCTAssertEqual(c.steps(forText: "ls\npwd", now: 0), [.text("ls"), .key("enter"), .text("pwd")])
        XCTAssertEqual(c.steps(forText: "a\tb", now: 0), [.text("a"), .key("tab"), .text("b")])
    }

    func testWithAModifierArmedTheFirstCharacterIsTheShortcutAndTheRestIsTyped() {
        var c = streamingControls()
        c.toggle(.control, now: 0)
        XCTAssertEqual(c.steps(forText: "cat", now: 1),
                       [.chord(KeyChord(key: "c", modifiers: [.control])), .text("at")])
        XCTAssertEqual(c.armed(now: 1), [], "used up")
        c.toggle(.command, now: 2)
        XCTAssertEqual(c.steps(forText: "\nx", now: 2), [.chord(KeyChord(key: "enter", modifiers: [.command])), .text("x")], "a line break first: Cmd+Enter")
        c.toggle(.command, now: 3)
        XCTAssertEqual(c.steps(forText: "q", now: 3), [.refused(label: "⌘Q")])
        c.toggle(.shift, now: 4)
        XCTAssertEqual(c.steps(forText: "ab", now: 4), [.chord(KeyChord(key: "A", modifiers: [.shift])), .text("b")])
    }

    func testTextThatIsOnlyControlCharactersTypesNothingAndLeavesTheModifierArmed() {
        var c = streamingControls()
        c.toggle(.command, now: 0)
        XCTAssertEqual(c.steps(forText: "\u{1}\u{7}", now: 1), [])
        XCTAssertEqual(c.armed(now: 1), [.command], "nothing used it")
        XCTAssertEqual(c.steps(forText: "c", now: 2), [.chord(KeyChord(key: "c", modifiers: [.command]))])
    }

    func testTheLatchStillExpiresInsideTheControls() {
        var c = streamingControls()
        c.toggle(.command, now: 0)
        XCTAssertTrue(c.expire(now: 8))
        XCTAssertEqual(c.armed(now: 8), [])
    }

    func testLabelsNameTheCombination() {
        XCTAssertEqual(QuickKeyPolicy.label(key: "q", modifiers: [.shift, .command]), "⌘⇧Q")
        XCTAssertEqual(QuickKeyPolicy.label(key: "f4", modifiers: [.alt]), "⌥F4")
    }
}
