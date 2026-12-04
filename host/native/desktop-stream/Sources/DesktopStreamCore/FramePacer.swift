import Foundation

/// Holds a viewer to its own frame rate when the display is captured faster, for somebody else. Times are in milliseconds.
public struct FramePacer: Sendable {
    public enum Decision: Equatable, Sendable {
        /// Take this capture.
        case now
        /// Too early. When nothing newer was taken after this long, call `isDue` with the number and take the newest one: the last
        /// state of the screen must arrive.
        case wait(Double, number: Int)
        /// Too early, and a wait is running already.
        case covered
    }

    private var dueAt = 0.0
    private var waiting: Int?
    private var lastNumber = 0

    public init() {}

    public mutating func captured(at shownAt: Double, fps: Int) -> Decision {
        let interval = 1000 / Double(fps)
        let early = dueAt - shownAt
        // A little early is normal jitter. A clock that was set back must not stop the picture.
        if early < interval / 4 || early > interval {
            waiting = nil
            dueAt = shownAt + interval
            return .now
        }
        guard waiting == nil else { return .covered }
        lastNumber += 1
        waiting = lastNumber
        // A little late, so that a capture that comes just in time is taken instead of the older one.
        return .wait(early + interval / 4, number: lastNumber)
    }

    public mutating func isDue(_ number: Int, fps: Int) -> Bool {
        guard waiting == number else { return false }
        waiting = nil
        dueAt += 1000 / Double(fps)
        return true
    }
}
