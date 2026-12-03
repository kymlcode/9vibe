import Foundation

// Pure rules for turning touches and keys into what the computer receives. They live here, not in the views, so
// `swift test` covers them: a mistake in any of them clicks, types or scrolls on a real computer.

// MARK: text

/// Text from the phone's keyboard, split into what the computer should TYPE and what it should PRESS.
///
/// The host types `type-text` as is, and its own filter keeps Tab, LF and CR: a pasted "\r\n" (one Character in Swift) or a
/// dictated line break would press Return in the middle of a text. Here every line break becomes one Enter key press, a Tab
/// becomes a Tab key press, and every other control character is dropped.
public enum KeyText {
    public enum Piece: Equatable, Sendable {
        case text(String)
        /// A robotjs key name: `enter` or `tab`.
        case key(String)
    }

    public static func pieces(from text: String) -> [Piece] {
        var pieces: [Piece] = []
        var buffer = String.UnicodeScalarView()
        func flush() {
            if !buffer.isEmpty { pieces.append(.text(String(buffer))); buffer = String.UnicodeScalarView() }
        }
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            defer { previousWasCR = scalar == "\r" }
            switch scalar {
            case "\r":
                flush(); pieces.append(.key("enter"))
            case "\n":
                if previousWasCR { continue }                  // the LF of a CR LF
                flush(); pieces.append(.key("enter"))
            case "\u{2028}", "\u{2029}":
                flush(); pieces.append(.key("enter"))
            case "\t":
                flush(); pieces.append(.key("tab"))
            default:
                if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) { continue }
                buffer.append(scalar)
            }
        }
        flush()
        return pieces
    }
}

/// What a hardware keyboard reports as characters, as robotjs key names (a control character is not a key name).
public enum HardwareKeyName {
    public static func name(forCharacters characters: String) -> String? {
        switch characters {
        case "\u{8}", "\u{7F}": return "backspace"
        case "\r", "\n", "\u{3}": return "enter"
        case "\t": return "tab"
        case "\u{1B}": return "escape"
        case " ": return "space"
        default: return nil
        }
    }
}

// MARK: modifiers

/// A modifier tapped on the phone's key row waits for the next key, and not for ever. It is used up by that key, it
/// lapses after `lifetime`, and the owner clears it when the keyboard is hidden, the app leaves the foreground or the
/// connection is replaced. Time is passed in, so the rules are tested without waiting.
public struct ModifierLatch: Equatable, Sendable {
    public typealias Modifier = RemoteDesktopSession.Modifier

    public static let defaultLifetime: TimeInterval = 8
    public let lifetime: TimeInterval
    private var latched: Set<Modifier> = []
    private var armedAt: TimeInterval = 0

    public init(lifetime: TimeInterval = ModifierLatch.defaultLifetime) { self.lifetime = lifetime }

    /// Arm or disarm one. Arming restarts the clock for all of them.
    public mutating func toggle(_ modifier: Modifier, now: TimeInterval) {
        expire(now: now)
        if latched.contains(modifier) { latched.remove(modifier) } else { latched.insert(modifier); armedAt = now }
    }

    /// Armed right now (in the order the host receives them).
    public func armed(now: TimeInterval) -> [Modifier] {
        guard now - armedAt < lifetime else { return [] }
        return Self.order.filter(latched.contains)
    }

    public func isArmed(_ modifier: Modifier, now: TimeInterval) -> Bool { armed(now: now).contains(modifier) }

    /// What the next key is sent with; clears the latch.
    public mutating func consume(now: TimeInterval) -> [Modifier] {
        let result = armed(now: now)
        latched = []
        return result
    }

    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool {
        guard !latched.isEmpty, now - armedAt >= lifetime else { return false }
        latched = []
        return true
    }

    public mutating func clear() { latched = [] }
    public var isEmpty: Bool { latched.isEmpty }

    public static let order: [Modifier] = [.control, .command, .alt, .shift]
}

/// A key and the modifiers it is sent with.
public struct KeyChord: Equatable, Sendable {
    public var key: String
    public var modifiers: [RemoteDesktopSession.Modifier]
}

/// What the phone's quick keys and sticky modifiers may send. One-tap and armed-then-tap combinations that close a window,
/// quit an app, log out, empty or trash things, or reboot are refused here: they are a tap away from a slip of the finger.
/// The system keyboard and a hardware keyboard are NOT filtered by this (the person types what they type).
///
/// The list is about the macOS keys (Cmd), and about their Windows and Linux equivalents (Ctrl, Alt), because the phone does
/// not know which computer it is talking to (the host's `platform` is not read). The cost: Ctrl+W (delete a word in a
/// terminal) and Ctrl+Q are refused as quick or sticky keys on every computer; type them on a hardware keyboard.
public enum QuickKeyPolicy {
    public typealias Modifier = RemoteDesktopSession.Modifier

    /// Cmd+Q, Cmd+W, Ctrl+Cmd+Q (lock) and Cmd+Shift+Q (log out), Cmd+Opt+Esc (force quit), Cmd+Backspace and Cmd+Delete
    /// (move to trash), Cmd+Opt+Backspace (delete), Cmd+Opt+Shift+Backspace (empty the trash); Ctrl+Opt+Delete (security
    /// screen, Task Manager); Ctrl+W and Ctrl+Q (close a tab or window, quit), Alt+F4 (close the window on Windows and Linux).
    public static func isRefused(key: String, modifiers: [Modifier]) -> Bool {
        let k = key.lowercased()
        let mods = Set(modifiers)
        if mods.contains(.command) {
            if k == "q" || k == "w" { return true }
            if k == "backspace" || k == "delete" { return true }
            if k == "escape" && mods.contains(.alt) { return true }
        }
        if mods.contains(.control) && mods.contains(.alt) && (k == "delete" || k == "backspace") { return true }
        if mods.contains(.control) && (k == "w" || k == "q") { return true }
        if mods.contains(.alt) && k == "f4" { return true }
        return false
    }

    /// The key as the host should get it, or nil when it is refused. Shift plus a letter is sent as the capital: the host
    /// types a single character as text, and `shift` alone would give the lower case letter.
    public static func chord(key: String, modifiers: [Modifier]) -> KeyChord? {
        guard !key.isEmpty, !isRefused(key: key, modifiers: modifiers) else { return nil }
        let ordered = ModifierLatch.order.filter(Set(modifiers).contains)
        var sent = key
        if ordered.contains(.shift), key.count == 1, key.first?.isLetter == true { sent = key.uppercased() }
        return KeyChord(key: sent, modifiers: ordered)
    }

    /// A short label for a combination, for the "Not sent" notice.
    public static func label(key: String, modifiers: [Modifier]) -> String {
        let symbols: [Modifier: String] = [.control: "⌃", .command: "⌘", .alt: "⌥", .shift: "⇧"]
        return ModifierLatch.order.filter(Set(modifiers).contains).compactMap { symbols[$0] }.joined() + key.uppercased()
    }
}

/// What happens on the phone's keyboard side, decided without UIKit: whether anything may act on the computer, when the
/// armed modifiers are cleared, and what a key or a piece of typed text turns into. The app's model only forwards events
/// to this and executes what it returns.
public struct DesktopControls: Equatable, Sendable {
    public typealias Modifier = RemoteDesktopSession.Modifier

    /// Why the armed modifiers are cleared.
    public enum Event: Equatable, Sendable {
        case keyboardHidden, appLeftForeground, connectionChanged, monitorPicked, screenClosed
    }

    /// What to do with a key that was asked for.
    public enum Resolution: Equatable, Sendable {
        /// Not streaming: nothing is sent, nothing stays armed.
        case blocked
        case send(KeyChord)
        /// A dangerous combination: not sent; the label says what was refused.
        case refused(label: String)
    }

    public enum Step: Equatable, Sendable {
        case text(String)
        case key(String)
        case chord(KeyChord)
        case refused(label: String)
    }

    public private(set) var latch = ModifierLatch()
    /// True while the picture is showing (`RemoteDesktopSession.State.streaming`).
    public private(set) var streaming = false

    public init() {}

    /// Touches and keys act on the computer only while the picture is showing.
    public var allowsInput: Bool { streaming }

    public mutating func streamingChanged(_ state: RemoteDesktopSession.State) {
        streaming = state == .streaming
        if !streaming { latch.clear() }
    }

    public mutating func handle(_ event: Event) { latch.clear() }

    /// Tapping Ctrl, Cmd, Opt or Shift on the key row. Ignored (nothing armed) unless the picture is showing.
    public mutating func toggle(_ modifier: Modifier, now: TimeInterval) {
        guard streaming else { latch.clear(); return }
        latch.toggle(modifier, now: now)
    }

    public func armed(now: TimeInterval) -> [Modifier] { latch.armed(now: now) }

    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool { latch.expire(now: now) }

    /// A named key or shortcut from the key row, with `extra` modifiers of its own. The armed ones are used up, whatever
    /// the outcome: a refused combination does not stay armed to be retried by accident.
    public mutating func resolve(key: String, extra: [Modifier] = [], now: TimeInterval) -> Resolution {
        let used = latch.consume(now: now)
        guard streaming else { return .blocked }
        let mods = ModifierLatch.order.filter(Set(used + extra).contains)
        guard let chord = QuickKeyPolicy.chord(key: key, modifiers: mods) else {
            return .refused(label: QuickKeyPolicy.label(key: key, modifiers: mods))
        }
        return .send(chord)
    }

    /// Backspace from the system keyboard is always plain Backspace: an armed Cmd must not turn it into Cmd+Backspace.
    public mutating func plainBackspace() -> Bool {
        latch.clear()
        return streaming
    }

    /// Text the system keyboard committed. With a modifier armed, the first character (or the first line break) is the
    /// shortcut key (Ctrl + c) and the rest is typed; the armed modifiers are then used up. Text that is nothing but control
    /// characters types nothing and leaves the armed modifiers armed.
    public mutating func steps(forText text: String, now: TimeInterval) -> [Step] {
        guard streaming else { latch.clear(); return [] }
        var pieces = KeyText.pieces(from: text)
        guard let first = pieces.first else { return [] }
        let armed = latch.armed(now: now)
        guard !armed.isEmpty else { return pieces.map(Self.plain) }
        _ = latch.consume(now: now)
        pieces.removeFirst()
        var result: [Step] = []
        func shortcut(_ key: String) {
            if let chord = QuickKeyPolicy.chord(key: key, modifiers: armed) { result.append(.chord(chord)) }
            else { result.append(.refused(label: QuickKeyPolicy.label(key: key, modifiers: armed))) }
        }
        switch first {
        case .key(let name): shortcut(name)
        case .text(let string):
            shortcut(String(string.prefix(1)))
            if string.count > 1 { result.append(.text(String(string.dropFirst()))) }
        }
        result += pieces.map(Self.plain)
        return result
    }

    private static func plain(_ piece: KeyText.Piece) -> Step {
        switch piece {
        case .text(let s): return .text(s)
        case .key(let k): return .key(k)
        }
    }
}

// MARK: touch

/// Numbers for the gestures. Taps and long presses are judged by what the finger did, not by what UIKit's recognisers allow
/// (a tap recogniser accepts a finger that rested for a second, and a long press that crept 11 points).
public enum TouchPolicy {
    /// A tap: the finger stayed within this many points...
    public static let tapSlop = 12.0
    /// ...and was down for less than this many seconds. A finger that rests and lifts clicks nothing.
    public static let tapMaxDuration = 0.3
    public static let doubleTapWindow = 0.28
    public static let doubleTapSlop = 30.0
    /// Press and hold: the finger must be still (within this many points) for `longPressDuration` before a drag can arm.
    public static let longPressDuration = 0.45
    public static let longPressSlop = 6.0
    /// After arming, the button goes down only when the finger moves this far: holding and lifting presses nothing.
    public static let dragStartSlop = 4.0
    /// Two fingers: the distance between them changing this much is a pinch, the pair moving together this far is a scroll.
    public static let pinchThreshold = 14.0
    public static let scrollThreshold = 5.0
    /// A scroll begins after two fingers have been down briefly, fast enough to feel instant like a trackpad
    /// while still giving a third finger time to land for a 3-finger pan.
    public static let scrollMinHold = 0.025
    /// Two fingers must land within this window to count as a simultaneous two-finger tap (right-click).
    public static let twoFingerTouchDownWindow = 0.14
    /// Two fingers must also lift within this window (prevents a resting thumb/palm + single tap from right-clicking).
    public static let twoFingerLiftOffWindow = 0.16
    /// Maximum separation between the two fingers in points (rejects opposite-edge grip + tap).
    public static let twoFingerMaxDistance = 260.0
    /// Minimum distance from any viewport edge in points (rejects bezel/palm brushes).
    public static let twoFingerEdgeInset = 12.0

    public static func isTap(movement: Double, duration: Double) -> Bool {
        movement.isFinite && duration.isFinite && movement < tapSlop && duration >= 0 && duration < tapMaxDuration
    }

    public static func isTwoFingerTap(
        touchDownDelta: Double,
        liftOffDelta: Double,
        fingerDistance: Double,
        maxMovement: Double,
        duration: Double,
        nearEdge: Bool
    ) -> Bool {
        guard !nearEdge,
              touchDownDelta.isFinite, liftOffDelta.isFinite, fingerDistance.isFinite,
              maxMovement.isFinite, duration.isFinite else { return false }
        return touchDownDelta >= 0 && touchDownDelta <= twoFingerTouchDownWindow
            && liftOffDelta >= 0 && liftOffDelta <= twoFingerLiftOffWindow
            && fingerDistance > 0 && fingerDistance <= twoFingerMaxDistance
            && maxMovement < tapSlop
            && duration >= 0 && duration < tapMaxDuration
    }
}

/// One tap, or two close together: a double click must not be preceded by a single click, so the single click waits for the window.
public struct TapSequencer: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Wait `TouchPolicy.doubleTapWindow`, then call `windowEnded(token:)`; click if it says so.
        case deferSingle(token: Int)
        case double
    }
    private var pending: (token: Int, time: Double, x: Double, y: Double)?
    private var counter = 0

    public init() {}

    public mutating func tap(x: Double, y: Double, time: Double) -> Outcome {
        if let p = pending, time - p.time <= TouchPolicy.doubleTapWindow,
           ((x - p.x) * (x - p.x) + (y - p.y) * (y - p.y)).squareRoot() <= TouchPolicy.doubleTapSlop {
            pending = nil
            return .double
        }
        counter += 1
        pending = (counter, time, x, y)
        return .deferSingle(token: counter)
    }

    /// True when this token's tap is still alone: send the single click now.
    public mutating func windowEnded(token: Int) -> Bool {
        guard let p = pending, p.token == token else { return false }
        pending = nil
        return true
    }

    public mutating func cancel() { pending = nil }
}

/// Press and hold, then drag. The button goes down on the first real movement after the hold, not at the hold itself, so
/// a finger that rests and lifts clicks nothing and a finger that is not moving never starts dragging by accident.
public struct LongPressDrag: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case press
        /// Movement in the same unit the caller feeds in (points).
        case move(dx: Double, dy: Double)
        case release
    }
    public private(set) var armed = false
    public private(set) var pressed = false
    private var sx = 0.0, sy = 0.0

    public init() {}

    public mutating func fired() { armed = true; pressed = false; sx = 0; sy = 0 }

    /// A movement of the finger since the last call.
    public mutating func moved(dx: Double, dy: Double) -> [Action] {
        guard armed, dx.isFinite, dy.isFinite else { return [] }
        if pressed { return [.move(dx: dx, dy: dy)] }
        sx += dx; sy += dy
        guard (sx * sx + sy * sy).squareRoot() >= TouchPolicy.dragStartSlop else { return [] }
        pressed = true
        let total = Action.move(dx: sx, dy: sy)
        return [.press, total]
    }

    /// The finger lifted or the gesture was cancelled: let go if (and only if) the button is down.
    public mutating func ended() -> [Action] {
        defer { armed = false; pressed = false; sx = 0; sy = 0 }
        return pressed ? [.release] : []
    }
}

/// Two fingers: a scroll, a pinch, or not decided yet. Once decided it stays decided until the fingers lift. While the
/// answer is "pinch" or "undecided" nothing is sent to the computer: no scroll and no mouse move.
public struct TwoFingerGesture: Sendable {
    public enum Intent: Equatable, Sendable { case undecided, scroll, pinch }
    public private(set) var intent: Intent = .undecided
    private let d0: Double
    private let x0: Double, y0: Double
    private let t0: Double

    public init(distance: Double, centroidX: Double, centroidY: Double, time: Double) {
        d0 = distance; x0 = centroidX; y0 = centroidY; t0 = time
    }

    public mutating func update(distance: Double, centroidX: Double, centroidY: Double, time: Double) -> Intent {
        guard intent == .undecided else { return intent }
        if abs(distance - d0) >= TouchPolicy.pinchThreshold {
            intent = .pinch
        } else {
            let travel = ((centroidX - x0) * (centroidX - x0) + (centroidY - y0) * (centroidY - y0)).squareRoot()
            if travel >= TouchPolicy.scrollThreshold, time - t0 >= TouchPolicy.scrollMinHold { intent = .scroll }
        }
        return intent
    }
}

/// Finger travel in points becomes scroll steps for the host: nothing until `threshold`, then travel times `multiplier`
/// (the web client's `edgeScrollThreshold` and `edgeScrollMultiplier`).
public struct ScrollAccumulator: Sendable {
    public var threshold = 15.0
    public var multiplier = 1.5
    private var accumulated = 0.0

    public init() {}

    /// A signed step to send (the sign is the travel direction), or nil while below the threshold.
    public mutating func add(_ delta: Double) -> Int? {
        guard delta.isFinite else { return nil }
        let total = accumulated + delta
        guard abs(total) >= threshold else { accumulated = total; return nil }
        accumulated = 0
        let amount = max(1, Int((abs(total) * multiplier).rounded()))
        return total > 0 ? amount : -amount
    }

    public mutating func reset() { accumulated = 0 }
}

/// 1:1 Apple Trackpad two-finger scroll physics: velocity-adaptive acceleration curve, sub-pixel remainder
/// accumulation (zero deadzone), and gentle off-axis wobble damping that still permits smooth 2D scrolling.
public struct TrackpadScrollEngine: Sendable {
    public struct Step: Equatable, Sendable {
        /// Signed pixel deltas in natural trackpad space (+Y = finger down / scroll up, +X = finger right / scroll left).
        public var dx: Int
        public var dy: Int
        /// Unrounded scaled pixel deltas for feeding velocity into `ScrollMomentum`.
        public var scaledDX: Double
        public var scaledDY: Double
    }

    private var remainderX = 0.0
    private var remainderY = 0.0
    private var totalX = 0.0
    private var totalY = 0.0
    private var lastTime: TimeInterval?

    public init() {}

    /// Apple Trackpad-inspired velocity gain: responsive precision at low speed, sweeping distance on brisk flicks.
    public static func gain(pointsPerSecond speed: Double) -> Double {
        let v = max(0, speed.isFinite ? speed : 0)
        if v <= 90 {
            return 2.8
        }
        if v <= 600 {
            let t = (v - 90) / 510.0
            return 2.8 + 4.4 * (t * t * (3 - 2 * t))
        }
        let t = min(1.0, (v - 600) / 1100.0)
        return 7.2 + 6.3 * (1 - pow(1 - t, 1.8))
    }

    public mutating func reset() {
        remainderX = 0
        remainderY = 0
        totalX = 0
        totalY = 0
        lastTime = nil
    }

    /// Consumes a two-finger translation delta in iOS screen points and returns pixel deltas to send to the host.
    public mutating func add(dx: Double, dy: Double, time: TimeInterval) -> Step {
        guard dx.isFinite, dy.isFinite, time.isFinite else {
            return Step(dx: 0, dy: 0, scaledDX: 0, scaledDY: 0)
        }
        let dt = lastTime.map { max(0.004, min(0.12, time - $0)) } ?? (1.0 / 60.0)
        lastTime = time

        totalX += dx
        totalY += dy

        // Gentle off-axis stabilization for straight vertical or horizontal reading without locking out diagonal 2D scroll.
        var effDX = dx
        var effDY = dy
        let absTotalX = abs(totalX)
        let absTotalY = abs(totalY)
        if absTotalY > 10, absTotalX < 10, abs(dx) < abs(dy) * 0.25 {
            effDX = 0
        } else if absTotalX > 10, absTotalY < 10, abs(dy) < abs(dx) * 0.25 {
            effDY = 0
        }

        let speed = hypot(effDX, effDY) / dt
        let g = Self.gain(pointsPerSecond: speed)
        let sx = effDX * g
        let sy = effDY * g

        remainderX += sx
        remainderY += sy

        let outX = remainderX >= 0 ? Int(floor(remainderX)) : Int(ceil(remainderX))
        let outY = remainderY >= 0 ? Int(floor(remainderY)) : Int(ceil(remainderY))
        remainderX -= Double(outX)
        remainderY -= Double(outY)

        return Step(dx: outX, dy: outY, scaledDX: sx, scaledDY: sy)
    }
}

/// Apple UIScrollView / macOS Trackpad inertia physics using exact exponential deceleration
/// (`0.998` per millisecond, matching `UIScrollView.DecelerationRate.normal`).
public struct ScrollMomentum: Sendable {
    public struct Tick: Equatable, Sendable {
        public var dx: Int
        public var dy: Int
        public var finished: Bool
    }

    /// Apple's canonical normal deceleration rate per millisecond.
    public static let decelerationRatePerMs = 0.998
    /// Minimum velocity (host scroll px/sec) required to launch momentum on finger lift.
    public static let minLaunchSpeed = 140.0
    /// Velocity cap (host scroll px/sec) to prevent runaway teleports from noisy touch timestamps.
    public static let maxLaunchSpeed = 14_000.0
    /// Speed threshold (px/sec) at which inertia glides cleanly to rest.
    public static let stopSpeed = 18.0
    /// Hard duration cap (seconds) for any single inertia coast.
    public static let maxDuration = 3.8
    /// If fingers pause longer than this before lifting, inertia does NOT launch (matches real macOS trackpad).
    public static let pauseCutoff: TimeInterval = 0.095

    public private(set) var isCoasting = false
    public private(set) var velocityX = 0.0
    public private(set) var velocityY = 0.0

    private var lastSampleTime: TimeInterval?
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var coastElapsed = 0.0

    public init() {}

    public mutating func reset() {
        isCoasting = false
        velocityX = 0
        velocityY = 0
        lastSampleTime = nil
        remainderX = 0
        remainderY = 0
        coastElapsed = 0
    }

    /// Records a scaled host-pixel delta during active finger tracking to estimate lift-off velocity.
    public mutating func record(scaledDX: Double, scaledDY: Double, time: TimeInterval) {
        guard scaledDX.isFinite, scaledDY.isFinite, time.isFinite else { return }
        if let prev = lastSampleTime {
            let dt = time - prev
            if dt > 0.002 {
                if dt > Self.pauseCutoff {
                    velocityX = 0
                    velocityY = 0
                }
                let clampedDt = min(dt, 0.08)
                let instVX = scaledDX / clampedDt
                let instVY = scaledDY / clampedDt
                // Exponential moving average favoring the most recent ~30ms of finger motion.
                let alpha = min(1.0, clampedDt / 0.032)
                velocityX = velocityX * (1 - alpha) + instVX * alpha
                velocityY = velocityY * (1 - alpha) + instVY * alpha
                lastSampleTime = time
            }
        } else {
            lastSampleTime = time
            velocityX = scaledDX * 60.0
            velocityY = scaledDY * 60.0
        }
    }

    /// Attempts to start momentum coast at finger lift. Returns `true` if inertia engaged.
    @discardableResult
    public mutating func beginCoast(at time: TimeInterval) -> Bool {
        if let last = lastSampleTime, time - last > Self.pauseCutoff {
            stop()
            return false
        }
        let speed = hypot(velocityX, velocityY)
        guard speed.isFinite, speed >= Self.minLaunchSpeed else {
            stop()
            return false
        }
        if speed > Self.maxLaunchSpeed {
            let scale = Self.maxLaunchSpeed / speed
            velocityX *= scale
            velocityY *= scale
        }
        isCoasting = true
        coastElapsed = 0
        remainderX = 0
        remainderY = 0
        return true
    }

    /// Advances inertia by `dt` seconds using the exact integral of `v0 * d^(1000*t)`.
    public mutating func step(dt: TimeInterval) -> Tick {
        guard isCoasting, dt.isFinite, dt > 0 else {
            return Tick(dx: 0, dy: 0, finished: true)
        }
        let clampedDt = min(dt, 0.05)
        coastElapsed += clampedDt

        let dtMs = clampedDt * 1000.0
        let d = Self.decelerationRatePerMs
        let factor = pow(d, dtMs)
        let lnD = log(d)
        // Exact displacement integral over [0, dt] in seconds: v * (d^(1000*dt) - 1) / (1000 * ln(d))
        let integralScale = (factor - 1.0) / (1000.0 * lnD)

        remainderX += velocityX * integralScale
        remainderY += velocityY * integralScale

        let outX = remainderX >= 0 ? Int(floor(remainderX)) : Int(ceil(remainderX))
        let outY = remainderY >= 0 ? Int(floor(remainderY)) : Int(ceil(remainderY))
        remainderX -= Double(outX)
        remainderY -= Double(outY)

        velocityX *= factor
        velocityY *= factor

        let speed = hypot(velocityX, velocityY)
        if speed < Self.stopSpeed || coastElapsed >= Self.maxDuration {
            isCoasting = false
            velocityX = 0
            velocityY = 0
            return Tick(dx: outX, dy: outY, finished: true)
        }
        return Tick(dx: outX, dy: outY, finished: false)
    }

    /// Immediately stops inertia (called on touch-down brake or disconnect).
    public mutating func stop() {
        isCoasting = false
        velocityX = 0
        velocityY = 0
        remainderX = 0
        remainderY = 0
        coastElapsed = 0
    }
}

/// A point on the picture as percent of the screen. The picture sits in a window with black margins: a point in the margin
/// is not on the screen, and clicking the nearest edge pixel for it (the Apple menu, the Dock) is never what was meant.
public enum ScreenMapping {
    /// nil when the picture has no size yet, or the point is outside it (unless `clamped`).
    public static func percent(x: Double, y: Double, width: Double, height: Double, clamped: Bool = false) -> (x: Double, y: Double)? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        if !clamped, x < 0 || y < 0 || x > width || y > height { return nil }
        return (min(max(x / width * 100, 0), 100), min(max(y / height * 100, 0), 100))
    }
}

// MARK: numbers from the host

/// Every number from the host is untrusted: a huge, fractional or non-finite one must become "no number", never a trap.
public enum WireNumber {
    public static func int(_ any: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let value = RemoteFiles.int(any), range.contains(value) else { return nil }
        return value
    }

    public static func double(_ any: Any?, in range: ClosedRange<Double>) -> Double? {
        guard let value = RemoteFiles.double(any), range.contains(value) else { return nil }
        return value
    }
}
