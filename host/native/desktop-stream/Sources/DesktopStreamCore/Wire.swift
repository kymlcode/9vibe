import Foundation

public enum VideoCodec: UInt8, Sendable {
    case h264 = 1
    case hevc = 2

    public init?(name: String) {
        switch name {
        case "h264": self = .h264
        case "hevc": self = .hevc
        default: return nil
        }
    }

    public var name: String { self == .h264 ? "h264" : "hevc" }
}

/// One encoded picture exactly as the viewer receives it (event `video-bin-v1`, shared/protocol.md 11a-2). Little-endian.
public struct VideoPacket: Equatable, Sendable {
    public static let version: UInt8 = 1
    public static let headerSize = 24
    public static let keyFlag: UInt8 = 1
    public static let refineFlag: UInt8 = 2
    /// Only a region of the display: 4 × u16 (x, y, w, h in 1/65535 of the display) follow the header.
    public static let regionFlag: UInt8 = 4

    public var codec: VideoCodec
    public var isKey: Bool
    /// The same picture again, sharper: nothing on the screen moved.
    public var isRefinement: Bool
    public var sequence: UInt32
    /// When the picture was on the computer's display: milliseconds since 1970, the computer's clock.
    public var timestamp: Double
    public var width: UInt16
    public var height: UInt16
    /// From the display to this packet, in tenths of a millisecond.
    public var hostDelay: UInt16
    /// SPS and PPS (H.264) or VPS, SPS and PPS (HEVC); only on key frames.
    public var parameterSets: [Data]
    /// NAL units, each behind a 4-byte big-endian length, as VideoToolbox writes and reads them.
    public var payload: Data
    /// The part of the display the picture shows, nil for all of it.
    public var region: Region?

    public init(codec: VideoCodec, isKey: Bool, isRefinement: Bool, sequence: UInt32, timestamp: Double, width: UInt16,
                height: UInt16, hostDelay: UInt16, parameterSets: [Data], payload: Data, region: Region? = nil) {
        self.region = region
        self.codec = codec
        self.isKey = isKey
        self.isRefinement = isRefinement
        self.sequence = sequence
        self.timestamp = timestamp
        self.width = width
        self.height = height
        self.hostDelay = hostDelay
        self.parameterSets = parameterSets
        self.payload = payload
    }

    public func encoded() -> Data {
        var out = Data(capacity: Self.headerSize + 8 + parameterSets.reduce(0) { $0 + 2 + $1.count } + payload.count)
        out.append(Self.version)
        out.append(codec.rawValue)
        out.append((isKey ? Self.keyFlag : 0) | (isRefinement ? Self.refineFlag : 0) | (region != nil ? Self.regionFlag : 0))
        out.append(UInt8(parameterSets.count))
        out.appendLE(sequence)
        out.appendLE(timestamp.bitPattern)
        out.appendLE(width)
        out.appendLE(height)
        out.appendLE(hostDelay)
        out.appendLE(UInt16(0))
        for value in region?.wire ?? [] { out.appendLE(value) }
        for set in parameterSets {
            out.appendLE(UInt16(set.count))
            out.append(set)
        }
        out.append(payload)
        return out
    }
}

/// What this process writes to stdout: `[u32 LE size of the rest][u8 kind][u32 LE viewer][body]`.
public enum HelperMessage {
    public static let eventKind: UInt8 = 1
    public static let videoKind: UInt8 = 2

    public static func frame(kind: UInt8, viewer: UInt32, body: Data) -> Data {
        var out = Data(capacity: 9 + body.count)
        out.appendLE(UInt32(body.count + 5))
        out.append(kind)
        out.appendLE(viewer)
        out.append(body)
        return out
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
