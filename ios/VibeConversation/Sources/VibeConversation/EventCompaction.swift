import Foundation
import VibeTransport

/// The live events are kept so the timeline can be made again from them (older messages put in front, a rewind, a reset),
/// but an answer comes as many small pieces, each its own event: in a long conversation they were most of the memory the
/// conversation took (400 turns: about 19 of 23 MB). Once the pieces are complete they are put together, one event for a
/// run of `delta` (or of `thinking`) pieces, which makes exactly the same items when it is applied.
enum EventCompaction {
    /// The last `seq` a put-together event stands for; its own `seq` is the first one's, which the item's id comes from.
    static let throughKey = "__throughSeq"
    private static let mergeable: Set<String> = ["delta", "thinking"]

    /// Only the turns that ended. The one still running stays as it came: a window taken again on a reconnect can start in
    /// its middle, and the older part is kept only when it ends right before that start (a run across it would be let go).
    static func compactFinished(_ events: [RemoteAI.WireEvent]) -> [RemoteAI.WireEvent] {
        guard let end = events.lastIndex(where: { $0.event == "stopped" || $0.event == "turn_complete" }) else { return events }
        return compact(Array(events[...end])) + events[(end + 1)...]
    }

    /// Runs of pieces put together. A run is one kind, one after another; pieces without text do nothing and go into the
    /// run they are in. Events without `seq` are left as they are.
    static func compact(_ events: [RemoteAI.WireEvent]) -> [RemoteAI.WireEvent] {
        var out: [RemoteAI.WireEvent] = []
        out.reserveCapacity(events.count)
        var run: (first: RemoteAI.WireEvent, text: String, through: Int, count: Int)?

        func flush() {
            guard let r = run else { return }
            run = nil
            guard r.count > 1 else { out.append(r.first); return }
            var data = r.first.data
            data["text"] = r.text
            data[throughKey] = r.through
            out.append(.init(sessionId: r.first.sessionId, event: r.first.event, data: data,
                             seq: r.first.seq, epoch: r.first.epoch, timestamp: r.first.timestamp))
        }

        for event in events {
            let text = event.data["text"] as? String ?? ""
            guard mergeable.contains(event.event), event.seq != nil else {
                flush()
                out.append(event)
                continue
            }
            if run?.first.event == event.event {
                // In place: a long answer is thousands of pieces.
                run!.text += text
                run!.through = event.throughSeq ?? run!.through
                run!.count += 1
            } else if text.isEmpty {
                // Not the start of a run: an empty first piece would give the item another id than the original does.
                flush()
                out.append(event)
            } else {
                flush()
                run = (event, text, event.throughSeq ?? event.seq!, 1)
            }
        }
        flush()
        return out
    }
}

extension RemoteAI.WireEvent {
    /// The newest `seq` this event stands for (more than its own `seq` once pieces were put together).
    var throughSeq: Int? { (data[EventCompaction.throughKey] as? Int) ?? seq }
}
