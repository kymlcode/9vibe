import Foundation

/// One `output` event from the host, decoded (shared/protocol.md section 9).
public struct OutputChunk: Equatable, Sendable {
    public var seq: Int?
    public var data: Data
    /// Scrollback replay after (re)joining; `seq` is then a SNAPSHOT of the live position, not a chunk number.
    public var replay: Bool
    /// A chunk re-sent in answer to `requestGap`. The host may coalesce consecutive chunks into a single packet
    /// carrying `seq` = last seq in the packet (and optionally `fromSeq` = first seq in the packet).
    public var gap: Bool
    /// First sequence number covered by a coalesced `gap` packet (nil on legacy hosts that only send `seq`).
    public var fromSeq: Int?

    public init(seq: Int?, data: Data, replay: Bool = false, gap: Bool = false, fromSeq: Int? = nil) {
        self.seq = seq
        self.data = data
        self.replay = replay
        self.gap = gap
        self.fromSeq = fromSeq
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
    /// Out-of-order coalesced gap packets keyed by their `fromSeq` (for ranges covering multiple seqs).
    private var mergedGapStash: [Int: MergedGap] = [:]
    private var requestedThrough: Int?
    private var overlapRetrySeq: Int?

    private struct MergedGap: Equatable, Sendable {
        var toSeq: Int
        var data: Data
    }

    public init(lastSeq: Int? = nil) { self.lastSeq = lastSeq }

    public var stashedCount: Int { stash.count + mergedGapStash.count }

    /// Call when the terminal is about to be reset and replayed (every join). Forgets everything.
    public mutating func reset() {
        lastSeq = nil
        stash.removeAll()
        mergedGapStash.removeAll()
        requestedThrough = nil
        overlapRetrySeq = nil
    }

    /// After `joinSession` the host's current live position (`peekSeq`) is the baseline: anything at or below it is
    /// already covered by the replay.
    public mutating func baseline(_ seq: Int) {
        if lastSeq == nil || seq > lastSeq! { lastSeq = seq }
    }

    /// Records that the caller explicitly asked the host for gap recovery up through `seq` (e.g. `catchUp()`),
    /// avoiding duplicate overlapping gap requests while chunks are in flight.
    public mutating func noteGapRequested(through seq: Int) {
        if let existing = requestedThrough {
            requestedThrough = max(existing, seq)
        } else {
            requestedThrough = seq
        }
    }

    public mutating func accept(_ chunk: OutputChunk) -> [Action] {
        if chunk.replay {
            // Replay bytes go to the terminal as they are. Its seq is where the live stream stands now.
            stash.removeAll()
            mergedGapStash.removeAll()
            requestedThrough = nil
            overlapRetrySeq = nil
            if let s = chunk.seq { lastSeq = s }
            return [.deliverReplay(chunk.data)]
        }
        guard let seq = chunk.seq else { return [.deliver(chunk.data)] }   // unsequenced: nothing to order
        guard let last = lastSeq else {                                      // first chunk of a fresh stream
            lastSeq = seq
            return [.deliver(chunk.data)]
        }
        if seq <= last { return [] }                                         // duplicate or already replayed

        // Gap-recovery packets may be coalesced by the host (`seqStore.getGap` merges consecutive chunks into one
        // packet carrying `seq` = last seq in the batch, and `fromSeq` = first seq). Treat them as range deliveries
        // rather than single-seq live chunks so they never stall the stream or trigger overlapping duplicate fetches.
        if chunk.gap {
            if let from = chunk.fromSeq {
                if from == last + 1 {
                    overlapRetrySeq = nil
                    return deliverRun(through: seq, chunk.data)
                }
                if from <= last {
                    // Partial overlap with chunks already delivered (e.g. live chunk arrived while requestGap was
                    // in flight): never feed overlapping bytes. Ask once for the exact remaining tail, else rejoin.
                    if overlapRetrySeq == seq { return [.needRejoin] }
                    overlapRetrySeq = seq
                    noteGapRequested(through: seq)
                    return [.requestGap(from: last + 1, to: seq)]
                }
                // from > last + 1: an earlier gap packet is still missing. Hold this packet and ask if unrequested.
                guard stashedCount < Self.maxStashed else { return [.needRejoin] }
                if from == seq {
                    stash[seq] = chunk.data
                } else {
                    mergedGapStash[from] = MergedGap(toSeq: seq, data: chunk.data)
                }
                return requestMissingRange(after: last, before: from)
            } else {
                // Legacy host without `fromSeq`: host `getGap` always emits contiguous coalesced batches starting at
                // the requested `fromSeq` (`last + 1`) and ending at `seq`.
                overlapRetrySeq = nil
                return deliverRun(through: seq, chunk.data)
            }
        }

        if seq == last + 1 {
            overlapRetrySeq = nil
            return deliverRun(through: seq, chunk.data)
        }
        // seq > last + 1: a hole. Hold this chunk; ask for what is missing (once per range).
        guard stashedCount < Self.maxStashed else { return [.needRejoin] }
        stash[seq] = chunk.data
        return requestMissingRange(after: last, before: seq)
    }

    private mutating func requestMissingRange(after last: Int, before seq: Int) -> [Action] {
        // Ask only for what was not asked for before, and skip the chunks already held back.
        var needFrom = max(last + 1, (requestedThrough ?? last) + 1)
        while needFrom < seq, stash[needFrom] != nil { needFrom += 1 }
        let needTo = seq - 1
        guard needFrom <= needTo else { return [] }
        requestedThrough = needTo
        return [.requestGap(from: needFrom, to: needTo)]
    }

    private mutating func deliverRun(through endSeq: Int, _ data: Data) -> [Action] {
        var out: [Action] = [.deliver(data)]
        var cursor = endSeq
        // Drop any previously stashed chunks already covered by a coalesced gap delivery.
        if !stash.isEmpty {
            for key in stash.keys where key <= cursor { stash.removeValue(forKey: key) }
        }
        if !mergedGapStash.isEmpty {
            for key in mergedGapStash.keys where mergedGapStash[key]!.toSeq <= cursor {
                mergedGapStash.removeValue(forKey: key)
            }
        }
        while true {
            if let next = stash.removeValue(forKey: cursor + 1) {
                out.append(.deliver(next))
                cursor += 1
            } else if let merged = mergedGapStash.removeValue(forKey: cursor + 1) {
                out.append(.deliver(merged.data))
                cursor = merged.toSeq
                if !stash.isEmpty {
                    for key in stash.keys where key <= cursor { stash.removeValue(forKey: key) }
                }
            } else {
                break
            }
        }
        lastSeq = cursor
        if let r = requestedThrough, r <= cursor { requestedThrough = nil }
        return out
    }
}
