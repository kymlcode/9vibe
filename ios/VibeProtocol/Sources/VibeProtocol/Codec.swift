import Foundation

/// `{event, args, ackId}`, the envelope carried by the non-Socket.IO carrier (RTC).
/// Port of `host/transport/codec.js`; see shared/protocol.md section 2.
public struct WireEnvelope: Equatable, Sendable {
    public var event: String
    public var args: [WireValue]
    public var ackId: Int64?

    public init(event: String, args: [WireValue] = [], ackId: Int64? = nil) {
        self.event = event
        self.args = args
        self.ackId = ackId
    }
}

public struct FragmentInfo: Equatable, Sendable {
    public var id: WireValue
    public var part: Int
    public var parts: Int

    public init(id: WireValue, part: Int, parts: Int) {
        self.id = id
        self.part = part
        self.parts = parts
    }
}

/// A parsed v2 frame. `frag`/`part`/`parts` are set when the frame is one slice of a larger message.
public struct DecodedFrame: Equatable, Sendable {
    public var event: String
    public var args: [WireValue]
    public var ackId: Int64?
    public var frag: WireValue?
    public var part: Int?
    public var parts: Int?

    public var envelope: WireEnvelope { WireEnvelope(event: event, args: args, ackId: ackId) }
}

public enum Codec {
    static let headerLenBytes = 4
    /// Room kept for the fragment header when slicing (matches upstream `FRAG_HEADER_RESERVE`).
    static let fragHeaderReserve = 192
    public static let maxFragParts = 4096

    // MARK: v1 (text): buffers inlined as {"__b": base64}

    public static func encodeText(_ env: WireEnvelope) throws -> String {
        let value = WireValue.obj(
            ("event", .string(env.event)),
            ("args", .array(env.args.map(inlineBinary))),
            ("ackId", env.ackId.map { .int($0) } ?? .null)
        )
        return try JSONWriter.string(value)
    }

    public static func decodeText(_ text: String) throws -> WireEnvelope {
        try decodeText(Data(text.utf8))
    }

    public static func decodeText(_ wire: Data) throws -> WireEnvelope {
        let root = try JSONParser.parse(wire)
        guard case .object = root, let event = root["event"]?.stringValue else {
            throw CodecError.badEnvelope("missing event")
        }
        return WireEnvelope(event: event, args: try argsOf(root["args"], revive), ackId: root["ackId"]?.intValue)
    }

    private static func argsOf(_ v: WireValue?, _ transform: (WireValue) -> WireValue) throws -> [WireValue] {
        switch v {
        case nil, .some(.null): return []
        case .some(.array(let items)): return items.map(transform)
        default: throw CodecError.badEnvelope("args is not an array")
        }
    }

    private static func inlineBinary(_ v: WireValue) -> WireValue {
        switch v {
        case .data(let d): return .obj(("__b", .string(B64.encode(d))))
        case .array(let a): return .array(a.map(inlineBinary))
        case .object(let m): return .object(m.map { WireMember($0.key, inlineBinary($0.value)) })
        default: return v
        }
    }

    private static func revive(_ v: WireValue) -> WireValue {
        switch v {
        case .array(let a): return .array(a.map(revive))
        case .object(let m):
            if let s = v["__b"]?.stringValue { return .data(B64.decode(s)) }
            return .object(m.map { WireMember($0.key, revive($0.value)) })
        default: return v
        }
    }

    // MARK: v2 (binary): [4B headerLen LE][header JSON][part0][part1]...

    public static func encodeFrame(_ env: WireEnvelope, fragment: FragmentInfo? = nil) throws -> Data {
        var parts = [Data]()
        let args = env.args.map { lift($0, &parts) }
        var members: [WireMember] = [
            WireMember("event", .string(env.event)),
            WireMember("args", .array(args)),
            WireMember("ackId", env.ackId.map { .int($0) } ?? .null),
            WireMember("lens", .array(parts.map { .int(Int64($0.count)) })),
        ]
        if let f = fragment {
            members.append(WireMember("frag", f.id))
            members.append(WireMember("part", .int(Int64(f.part))))
            members.append(WireMember("parts", .int(Int64(f.parts))))
        }
        let header = try JSONWriter.bytes(.object(members))
        var out = Data()
        var len = UInt32(header.count).littleEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(contentsOf: header)
        for p in parts { out.append(p) }
        return out
    }

    public static func decodeFrame(_ wire: Data) throws -> DecodedFrame {
        let buf = Data(wire) // re-base indices at zero
        guard buf.count >= headerLenBytes else { throw CodecError.frameTooShort }
        let headerLen = Int(buf[0]) | Int(buf[1]) << 8 | Int(buf[2]) << 16 | Int(buf[3]) << 24
        let headerEnd = headerLenBytes + headerLen
        guard headerEnd <= buf.count else { throw CodecError.headerTruncated }
        let header = try JSONParser.parse(buf.subdata(in: headerLenBytes..<headerEnd))
        guard case .object = header, let event = header["event"]?.stringValue else {
            throw CodecError.badEnvelope("missing event")
        }
        var parts = [Data]()
        var off = headerEnd
        if case .array(let lens)? = header["lens"] {
            for l in lens {
                guard let n = l.intValue, n >= 0 else { throw CodecError.badEnvelope("bad part length") }
                let size = Int(n)
                guard off + size <= buf.count else { throw CodecError.partTruncated }
                parts.append(buf.subdata(in: off..<off + size))
                off += size
            }
        }
        return DecodedFrame(
            event: event,
            args: try argsOf(header["args"]) { drop($0, parts) },
            ackId: header["ackId"]?.intValue,
            frag: { if let f = header["frag"], f != .null { return f }; return nil }(),
            part: header["part"]?.intValue.map(Int.init),
            parts: header["parts"]?.intValue.map(Int.init)
        )
    }

    /// Replace every byte value by `{"__B": index}` and collect the bytes in `parts`.
    private static func lift(_ v: WireValue, _ parts: inout [Data]) -> WireValue {
        switch v {
        case .data(let d):
            parts.append(d)
            return .obj(("__B", .int(Int64(parts.count - 1))))
        case .array(let a): return .array(a.map { lift($0, &parts) })
        case .object(let m): return .object(m.map { WireMember($0.key, lift($0.value, &parts)) })
        default: return v
        }
    }

    private static func drop(_ v: WireValue, _ parts: [Data]) -> WireValue {
        switch v {
        case .array(let a): return .array(a.map { drop($0, parts) })
        case .object(let m):
            if let marker = v["__B"], marker.isNumber {
                if let idx = marker.intValue, idx >= 0, Int(idx) < parts.count { return .data(parts[Int(idx)]) }
                return .null
            }
            return .object(m.map { WireMember($0.key, drop($0.value, parts)) })
        default: return v
        }
    }

    // MARK: fragmentation

    /// One frame when it fits, else slices that each leave room for the fragment header.
    /// `nil` when slicing cannot help (limit too small, or more than `maxFragParts` slices).
    public static func sliceFrame(_ frame: Data, maxBytes: Int) -> [Data]? {
        if frame.count <= maxBytes { return [frame] }
        let slice = maxBytes - fragHeaderReserve
        guard slice > 0 else { return nil }
        let count = (frame.count + slice - 1) / slice
        guard count <= maxFragParts else { return nil }
        return (0..<count).map { frame.subdata(in: $0 * slice..<min(($0 + 1) * slice, frame.count)) }
    }

    public static func encodeFragments(_ env: WireEnvelope, maxBytes: Int, fragId: WireValue) throws -> [Data]? {
        let wire = try encodeFrame(env)
        guard let slices = sliceFrame(wire, maxBytes: maxBytes) else { return nil }
        if slices.count == 1 { return [wire] }
        return try slices.enumerated().map { part, slice in
            try encodeFrame(
                WireEnvelope(event: env.event, args: [.data(slice)]),
                fragment: FragmentInfo(id: fragId, part: part, parts: slices.count)
            )
        }
    }
}

extension WireValue {
    fileprivate var isNumber: Bool {
        switch self {
        case .int, .double: return true
        default: return false
        }
    }
}

/// Collects sliced frames back into whole messages. One per receiving peer: slices of
/// different messages interleave, so parts are grouped by fragment id.
public struct Reassembler {
    /// At most this many partially received messages are held; the oldest is dropped.
    public static let maxInflight = 4

    private struct Entry {
        var slices: [Data?]
        var got: Int
    }

    private var order = [String]()
    private var pending = [String: Entry]()

    public init() {}

    /// Returns the finished message once its last slice arrives, `nil` while incomplete
    /// or for slices that violate the limits. Unfragmented frames pass straight through.
    public mutating func push(_ frame: DecodedFrame) throws -> DecodedFrame? {
        guard let frag = frame.frag else { return frame }
        guard let part = frame.part, let parts = frame.parts,
              part >= 0, parts >= 1, part < parts, parts <= Codec.maxFragParts else { return nil }
        let key = (try? JSONWriter.string(frag)) ?? ""
        if pending[key] == nil {
            if pending.count >= Self.maxInflight, let oldest = order.first {
                pending[oldest] = nil
                order.removeFirst()
            }
            pending[key] = Entry(slices: Array(repeating: nil, count: parts), got: 0)
            order.append(key)
        }
        guard case .data(let slice)? = frame.args.first, var entry = pending[key] else { return nil }
        // Stricter than upstream: a later slice announcing a different count than the first is refused.
        guard part < entry.slices.count else { return nil }
        if entry.slices[part] == nil {
            entry.slices[part] = slice
            entry.got += 1
        }
        guard entry.got >= parts else {
            pending[key] = entry
            return nil
        }
        pending[key] = nil
        order.removeAll { $0 == key }
        var whole = Data()
        for s in entry.slices {
            guard let s else { return nil }
            whole.append(s)
        }
        return try Codec.decodeFrame(whole)
    }
}
