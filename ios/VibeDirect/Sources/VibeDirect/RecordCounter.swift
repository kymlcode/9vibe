import Foundation

/// How many of the computer's packets were lost on the way. The encrypted records (DTLS 1.2) carry a running number in the clear.
/// Nothing here is verified: anybody who can send to this port can spoil the count, and nothing else.
struct RecordCounter {
    private(set) var received = 0
    private var first: Int?
    private var highest = 0
    private static let headBytes = 13, applicationData: UInt8 = 23
    /// More than this between two records is not loss: the count starts again.
    private static let maxJump = 10_000

    mutating func add(_ packet: UnsafeRawBufferPointer) {
        var at = 0
        while at + Self.headBytes <= packet.count {
            let length = Int(packet[at + 11]) << 8 | Int(packet[at + 12])
            if packet[at] == Self.applicationData {
                // 48 bits, behind the two of the epoch.
                add(packet[(at + 5)..<(at + 11)].reduce(0) { $0 << 8 | Int($1) })
            }
            at += Self.headBytes + length
        }
    }

    private mutating func add(_ number: Int) {
        if first != nil, abs(number - highest) > Self.maxJump { self = RecordCounter() }
        guard number >= first ?? 0 else { return }          // from before the last `take`, where it was counted as lost
        received += 1
        first = first ?? number
        highest = max(highest, number)
    }

    /// What was counted so far; the next count starts after the newest record.
    mutating func take() -> (received: Int, lost: Int)? {
        guard let first, received > 0 else { return nil }
        defer { (self.first, received) = (highest + 1, 0) }
        return (received, max(0, highest - first + 1 - received))
    }
}
