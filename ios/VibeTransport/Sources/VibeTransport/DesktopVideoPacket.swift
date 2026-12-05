import Foundation

/// One encoded picture of the computer's screen (event `video-bin-v1`, shared/protocol.md 11a-2). Everything is checked
/// here: the decoder only sees lengths that add up.
public struct DesktopVideoPacket: Equatable, Sendable {
    public enum Codec: UInt8, Sendable, CaseIterable {
        case h264 = 1
        case hevc = 2
        /// How `start-streaming` and `stream-quality` name it.
        public var name: String { self == .h264 ? "h264" : "hevc" }
        public init?(name: String) {
            guard let found = Self.allCases.first(where: { $0.name == name }) else { return nil }
            self = found
        }
    }

    public var codec: Codec
    /// Can be decoded without the pictures before it.
    public var isKey: Bool
    /// Nothing moved on the screen: the same picture again, sharper.
    public var isRefinement: Bool
    /// Counts up by one per picture over the whole connection.
    public var sequence: UInt32
    /// When the picture was on the computer's display (milliseconds since 1970, the computer's clock).
    public var timestamp: Double
    public var width: Int
    public var height: Int
    /// From the computer's display to the finished packet.
    public var hostDelayMs: Double
    /// Codec parameter sets, on key frames only.
    public var parameterSets: [Data]
    /// NAL units, each behind a 4-byte big-endian length.
    public var payload: Data
    /// The part of the display the picture shows, nil for all of it (`video-region`, roadmap 1.7).
    public var region: Region? = nil

    /// A part of the display, as fractions of its width and height from its top left corner.
    public struct Region: Equatable, Sendable {
        public var x: Double, y: Double, w: Double, h: Double
        public init(x: Double, y: Double, w: Double, h: Double) { (self.x, self.y, self.w, self.h) = (x, y, w, h) }
    }

    static let regionFlag: UInt8 = 4

    public static let headerSize = 24
    public static let maxEdge = 16_384
    static let maxParameterSets = 16

    /// The sequence number alone, also of a packet that is otherwise unusable (it still has to be acknowledged).
    static func sequence(in data: Data) -> UInt32? {
        guard data.count >= headerSize, data.first == 1 else { return nil }
        return Reader(data).u32(4)
    }

    public static func parse(_ data: Data) -> DesktopVideoPacket? {
        let r = Reader(data)
        guard data.count > headerSize, r.u8(0) == 1, let codec = Codec(rawValue: r.u8(1)) else { return nil }
        let flags = r.u8(2), setCount = Int(r.u8(3))
        let timestamp = Double(bitPattern: r.u64(8))
        let width = Int(r.u16(16)), height = Int(r.u16(18))
        let isKey = flags & 1 != 0
        guard timestamp.isFinite, (1...maxEdge).contains(width), (1...maxEdge).contains(height),
              setCount <= maxParameterSets, isKey == (setCount > 0) else { return nil }
        var at = headerSize
        var region: Region?
        if flags & regionFlag != 0 {
            guard data.count > headerSize + 8 else { return nil }
            let v = (0..<4).map { Double(r.u16(headerSize + $0 * 2)) / 65535 }
            // A part of the display, and not nothing of it; a little rounding is allowed.
            guard v[2] > 0, v[3] > 0, v[0] + v[2] <= 1.0001, v[1] + v[3] <= 1.0001 else { return nil }
            region = Region(x: v[0], y: v[1], w: v[2], h: v[3])
            at += 8
        }
        var sets: [Data] = []
        for _ in 0..<setCount {
            guard at + 2 <= data.count else { return nil }
            let size = Int(r.u16(at))
            at += 2
            guard size > 0, at + size <= data.count else { return nil }
            sets.append(r.slice(at, size))
            at += size
        }
        let payload = r.slice(at, data.count - at)
        guard hasWholeUnits(payload) else { return nil }
        return DesktopVideoPacket(codec: codec, isKey: isKey, isRefinement: flags & 2 != 0, sequence: r.u32(4), timestamp: timestamp,
                                  width: width, height: height, hostDelayMs: Double(r.u16(20)) / 10, parameterSets: sets, payload: payload,
                                  region: region)
    }

    private static func hasWholeUnits(_ payload: Data) -> Bool {
        let r = Reader(payload)
        var at = 0
        while at < payload.count {
            guard at + 4 <= payload.count else { return false }
            let size = Int(r.u32(at).byteSwapped)
            guard size > 0, size <= payload.count - at - 4 else { return false }
            at += 4 + size
        }
        return at > 0
    }

    /// Little-endian reads at offsets the caller has checked.
    private struct Reader {
        let data: Data
        init(_ data: Data) { self.data = data }
        func u8(_ i: Int) -> UInt8 { data[data.startIndex + i] }
        func u16(_ i: Int) -> UInt16 { UInt16(u8(i)) | UInt16(u8(i + 1)) << 8 }
        func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
        func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
        func slice(_ i: Int, _ count: Int) -> Data { data.subdata(in: (data.startIndex + i)..<(data.startIndex + i + count)) }
    }
}
