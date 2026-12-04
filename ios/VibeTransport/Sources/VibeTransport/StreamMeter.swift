import Foundation

/// What the remote desktop stream does right now, for the readout on the picture.
public struct StreamStats: Equatable, Sendable {
    /// Pictures that showed something new, per second.
    public var picturesPerSecond: Double
    public var kbps: Int
    /// From the computer's display to the packet leaving it; nil for image tiles.
    public var hostDelayMs: Double?
    /// From the computer sending a picture to its hearing that it was drawn: the way there, decoding, and the way back. nil for
    /// image tiles, whose only measurement includes the capture.
    public var roundTripMs: Int?
    public var decodeMs: Double?
    /// `HEVC`, `H264` or nil for image tiles.
    public var codec: String?
    public var width: Int
    public var height: Int
    /// What the computer currently allows itself, in kbps.
    public var limitKbps: Int?
    /// How the pictures come when not through the relay. The owner of the connection fills it in.
    public var direct: DirectPath?

    /// `HEVC 2992×1934` (nothing about the codec for image tiles).
    public var pictureText: String { [codec, "\(width)×\(height)"].compactMap { $0 }.joined(separator: " ") }
    /// `57 fps · 3.9 Mbps`
    public var rateText: String {
        let mbps = Double(kbps) / 1000
        return "\(Int(picturesPerSecond.rounded())) fps · " + String(format: mbps < 10 ? "%.1f Mbps" : "%.0f Mbps", mbps)
    }
    /// Computer, network there and back, and decoding, in milliseconds: never less than what the person sees.
    public var delayMs: Int? { roundTripMs.map { $0 + Int((hostDelayMs ?? 0).rounded()) } }
}

/// Adds up the last two seconds.
struct StreamMeter {
    static let window: TimeInterval = 2
    private struct Entry { var at: TimeInterval, bytes: Int, isNew: Bool, hostDelay: Double? }
    private var entries: [Entry] = []
    private var decodes: [(at: TimeInterval, ms: Double)] = []

    mutating func received(at now: TimeInterval, bytes: Int, isNew: Bool, hostDelay: Double? = nil) {
        entries.append(Entry(at: now, bytes: bytes, isNew: isNew, hostDelay: hostDelay))
        trim(now)
    }

    mutating func decoded(at now: TimeInterval, ms: Double) {
        decodes.append((now, ms))
        trim(now)
    }

    mutating func clear() { entries = []; decodes = [] }

    private mutating func trim(_ now: TimeInterval) {
        if let keep = entries.firstIndex(where: { $0.at > now - Self.window }) { entries.removeFirst(keep) } else { entries = [] }
        if let keep = decodes.firstIndex(where: { $0.at > now - Self.window }) { decodes.removeFirst(keep) } else { decodes = [] }
    }

    mutating func summary(at now: TimeInterval) -> (picturesPerSecond: Double, kbps: Int, hostDelay: Double?, decodeMs: Double?) {
        trim(now)
        let fresh = entries.filter(\.isNew)
        let delays = fresh.compactMap(\.hostDelay)
        return (Double(fresh.count) / Self.window,
                Int(Double(entries.reduce(0) { $0 + $1.bytes }) * 8 / 1000 / Self.window),
                delays.isEmpty ? nil : delays.reduce(0, +) / Double(delays.count),
                decodes.isEmpty ? nil : decodes.reduce(0) { $0 + $1.ms } / Double(decodes.count))
    }
}
