import Foundation

/// Decides which captured pictures are encoded. Video pictures build on each other, so nothing may be dropped AFTER
/// encoding: while the viewer has no credit left, newer captures replace the waiting one and only the newest is encoded
/// when credit returns. The picture is therefore always current, however slow the link is.
///
/// When the screen stops moving, the last picture is encoded a few more times: the encoder then spends its bits on
/// sharpness, which is what makes text crisp again after scrolling.
public struct FrameGate: Sendable {
    public private(set) var credits: Int
    /// A capture is waiting for credit.
    public private(set) var hasWaiting = false
    public private(set) var refinementsLeft = 0
    private let refinements: Int
    private let maxCredits: Int

    public enum Decision: Equatable, Sendable { case encode, hold }

    public init(credits: Int, refinements: Int = 3, maxCredits: Int = 64) {
        self.credits = credits
        self.refinements = refinements
        self.maxCredits = maxCredits
    }

    /// The screen changed and a new capture is here.
    public mutating func captured() -> Decision {
        refinementsLeft = refinements
        guard credits > 0 else { hasWaiting = true; return .hold }
        credits -= 1
        hasWaiting = false
        return .encode
    }

    /// The viewer took pictures. True when the waiting capture should be encoded now.
    public mutating func credited(_ n: Int) -> Bool {
        credits = min(credits + n, maxCredits)
        guard hasWaiting, credits > 0 else { return false }
        credits -= 1
        hasWaiting = false
        return true
    }

    /// Nothing moved for a moment. True when the last picture should be encoded once more. A refinement keeps one credit
    /// in reserve so that a real change never waits behind it.
    public mutating func idle() -> Bool {
        guard refinementsLeft > 0, !hasWaiting, credits > 1 else { return false }
        refinementsLeft -= 1
        credits -= 1
        return true
    }

    /// The encoder may spend more now than it could on the picture that is shown.
    public mutating func sharpen() { refinementsLeft = refinements }

    /// The viewer needs a key frame although nothing moved. True when it can be encoded now; otherwise it goes with the
    /// next credit.
    public mutating func keyRequested() -> Bool {
        refinementsLeft = refinements
        guard credits > 0 else { hasWaiting = true; return false }
        credits -= 1
        hasWaiting = false
        return true
    }

    /// The picture was handed to the encoder but never came out: its credit was not used, and it still has to be shown.
    public mutating func encodeSkipped() {
        credits = min(credits + 1, maxCredits)
        hasWaiting = true
    }
}
