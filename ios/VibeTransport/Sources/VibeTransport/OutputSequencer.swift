import Foundation

/// One `output` event from the host, decoded (shared/protocol.md section 9).
public struct OutputChunk: Equatable, Sendable {
    public var seq: Int?
    public var data: Data
    /// Scrollback replay after (re)joining; `seq` is then a SNAPSHOT of the live position, not a chunk number.
    public var replay: Bool
    /// A chunk re-sent in answer to `requestGap`.
    public var gap: Bool

    public init(seq: Int?, data: Data, replay: Bool = false, gap: Bool = false) {
        self.seq = seq
        self.data = data
        self.replay = replay
        self.gap = gap
    }
}

/// Puts terminal output back in order, drops duplicates, and notices holes.
///
/// Live chunks are numbered +1 each. A hole means chunks were lost (a dropped packet, a stalled link) or arrived
/// late; the host keeps a ring of recent chunks and re-sends a range on request, so a hole becomes a
/// `requestGap` action and the later chunks wait until it is filled. If the hole cannot be filled the owner falls
/// back to a full re-join (`needRejoin`), which resets the terminal and replays the scrollback.
public struct OutputSequencer: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Feed these bytes to the terminal, in this order.
        case deliver(Data)
        /// Scrollback the host replays after a join: old output. Feed it like `deliver`, but whatever the terminal answers
        /// to it (device attributes, version, cursor reports) must not reach the host: the program that asked may be gone,
        /// and the shell would read the answer as typed text.
        case deliverReplay(Data)
        /// Ask the host for chunks `from...to` (inclusive).
        case requestGap(from: Int, to: Int)
        /// Too far behind to patch: clear the terminal and join again.
        case needRejoin
    }

    /// Chunks held back while earlier ones are missing. Bounded: past this the stream is considered broken.
    public static let maxStashed = 256

    /// Highest live sequence number delivered (or the snapshot after a replay); nil until anything arrived.
    public private(set) var lastSeq: Int?
    private var stash: [Int: Data] = [:]
    private var requestedThrough: Int?

    public init(lastSeq: Int? = nil) { self.lastSeq = lastSeq }

    public var stashedCount: Int { stash.count }

    /// Call when the terminal is about to be reset and replayed (every join). Forgets everything.
    public mutating func reset() {
        lastSeq = nil
        stash.removeAll()
        requestedThrough = nil
    }

    /// After `joinSession` the host's current live position (`peekSeq`) is the baseline: anything at or below it is
    /// already covered by the replay.
    public mutating func baseline(_ seq: Int) {
        if lastSeq == nil || seq > lastSeq! { lastSeq = seq }
    }

    public mutating func accept(_ chunk: OutputChunk) -> [Action] {
        if chunk.replay {
            // Replay bytes go to the terminal as they are. Its seq is where the live stream stands now.
            stash.removeAll()
            requestedThrough = nil
            if let s = chunk.seq { lastSeq = s }
            return [.deliverReplay(chunk.data)]
        }
        guard let seq = chunk.seq else { return [.deliver(chunk.data)] }   // unsequenced: nothing to order
        guard let last = lastSeq else {                                      // first chunk of a fresh stream
            lastSeq = seq
            return [.deliver(chunk.data)]
        }
        if seq <= last { return [] }                                         // duplicate or already replayed
        if seq == last + 1 { return deliverRun(seq, chunk.data) }
        // seq > last + 1: a hole. Hold this chunk; ask for what is missing (once per range).
        guard stash.count < Self.maxStashed else { return [.needRejoin] }
        stash[seq] = chunk.data
        var actions: [Action] = []
        // Ask only for what was not asked for before, and skip the chunks already held back.
        var needFrom = max(last + 1, (requestedThrough ?? last) + 1)
        while needFrom < seq, stash[needFrom] != nil { needFrom += 1 }
        let needTo = seq - 1
        if needFrom <= needTo {
            requestedThrough = needTo
            actions.append(.requestGap(from: needFrom, to: needTo))
        }
        return actions
    }

    private mutating func deliverRun(_ seq: Int, _ data: Data) -> [Action] {
        var out: [Action] = [.deliver(data)]
        var cursor = seq
        while let next = stash.removeValue(forKey: cursor + 1) {
            out.append(.deliver(next))
            cursor += 1
        }
        lastSeq = cursor
        if let r = requestedThrough, r <= cursor { requestedThrough = nil }
        return out
    }
}
