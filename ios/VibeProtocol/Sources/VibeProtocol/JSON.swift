import Foundation

/// Serialises like `JSON.stringify` (same escapes, no spaces, insertion order).
/// Binary values must be lifted out before writing; see `Codec`.
enum JSONWriter {
    static func bytes(_ v: WireValue) throws -> [UInt8] {
        var out = [UInt8]()
        try write(v, &out)
        return out
    }

    static func string(_ v: WireValue) throws -> String {
        String(decoding: try bytes(v), as: UTF8.self)
    }

    static func write(_ v: WireValue, _ out: inout [UInt8]) throws {
        switch v {
        case .null: out += Array("null".utf8)
        case .bool(let b): out += Array((b ? "true" : "false").utf8)
        case .int(let i): out += Array(String(i).utf8)
        case .double(let d): out += Array(number(d).utf8)
        case .string(let s): writeString(s, &out)
        case .data: throw CodecError.unliftedBinary
        case .array(let items):
            out.append(0x5B)
            for (i, item) in items.enumerated() {
                if i > 0 { out.append(0x2C) }
                try write(item, &out)
            }
            out.append(0x5D)
        case .object(let members):
            out.append(0x7B)
            for (i, m) in members.enumerated() {
                if i > 0 { out.append(0x2C) }
                writeString(m.key, &out)
                out.append(0x3A)
                try write(m.value, &out)
            }
            out.append(0x7D)
        }
    }

    /// Whole numbers print without a fraction like JS does. Fractions use Swift's shortest
    /// representation, which matches JS except for exponent spelling (e.g. 1e-7); the
    /// protocol only puts integers on the wire.
    static func number(_ d: Double) -> String {
        if !d.isFinite { return "null" }
        if d == d.rounded(), abs(d) < 1e21 {
            if abs(d) < 9.2e18 { return String(Int64(d)) }
            return String(format: "%.0f", d)
        }
        return "\(d)"
    }

    static func writeString(_ s: String, _ out: inout [UInt8]) {
        out.append(0x22)
        for u in s.utf8 {
            switch u {
            case 0x22: out += [0x5C, 0x22]
            case 0x5C: out += [0x5C, 0x5C]
            case 0x08: out += [0x5C, 0x62]
            case 0x0C: out += [0x5C, 0x66]
            case 0x0A: out += [0x5C, 0x6E]
            case 0x0D: out += [0x5C, 0x72]
            case 0x09: out += [0x5C, 0x74]
            case 0x00..<0x20: out += Array(String(format: "\\u%04x", UInt32(u)).utf8)
            default: out.append(u)
            }
        }
        out.append(0x22)
    }
}

extension JSONParser {
    /// Public entry for tools in other modules; the parser itself stays internal.
    public static func parseForCLI(_ data: Data) throws -> WireValue { try parse(data) }
}

/// Order-preserving JSON parser. Input comes off the network, so nesting depth is bounded.
public struct JSONParser {
    static let maxDepth = 128
    private let b: [UInt8]
    private var i = 0

    private init(_ bytes: [UInt8]) { b = bytes }

    static func parse(_ data: Data) throws -> WireValue {
        var p = JSONParser(Array(data))
        p.skipWS()
        let v = try p.value(depth: 0)
        p.skipWS()
        guard p.i == p.b.count else { throw CodecError.badJSON("trailing data") }
        return v
    }

    private mutating func skipWS() {
        while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D { i += 1 }
    }

    private mutating func value(depth: Int) throws -> WireValue {
        guard depth <= Self.maxDepth else { throw CodecError.badJSON("too deep") }
        guard i < b.count else { throw CodecError.badJSON("unexpected end") }
        switch b[i] {
        case 0x7B: return try object(depth: depth)
        case 0x5B: return try array(depth: depth)
        case 0x22: return .string(try string())
        case 0x74: try literal("true"); return .bool(true)
        case 0x66: try literal("false"); return .bool(false)
        case 0x6E: try literal("null"); return .null
        default: return try number()
        }
    }

    private mutating func literal(_ word: String) throws {
        let w = Array(word.utf8)
        guard i + w.count <= b.count, Array(b[i..<i + w.count]) == w else { throw CodecError.badJSON("bad literal") }
        i += w.count
    }

    private mutating func object(depth: Int) throws -> WireValue {
        i += 1
        var members = [WireMember]()
        skipWS()
        if i < b.count, b[i] == 0x7D { i += 1; return .object(members) }
        while true {
            skipWS()
            guard i < b.count, b[i] == 0x22 else { throw CodecError.badJSON("expected key") }
            let key = try string()
            skipWS()
            guard i < b.count, b[i] == 0x3A else { throw CodecError.badJSON("expected colon") }
            i += 1
            skipWS()
            let v = try value(depth: depth + 1)
            // Duplicate keys: last value wins, first position stays (same as JS objects).
            if let idx = members.firstIndex(where: { $0.key == key }) {
                members[idx].value = v
            } else {
                members.append(WireMember(key, v))
            }
            skipWS()
            guard i < b.count else { throw CodecError.badJSON("unterminated object") }
            if b[i] == 0x2C { i += 1; continue }
            if b[i] == 0x7D { i += 1; return .object(members) }
            throw CodecError.badJSON("expected , or }")
        }
    }

    private mutating func array(depth: Int) throws -> WireValue {
        i += 1
        var items = [WireValue]()
        skipWS()
        if i < b.count, b[i] == 0x5D { i += 1; return .array(items) }
        while true {
            skipWS()
            items.append(try value(depth: depth + 1))
            skipWS()
            guard i < b.count else { throw CodecError.badJSON("unterminated array") }
            if b[i] == 0x2C { i += 1; continue }
            if b[i] == 0x5D { i += 1; return .array(items) }
            throw CodecError.badJSON("expected , or ]")
        }
    }

    private mutating func hex4() throws -> UInt32 {
        guard i + 4 <= b.count else { throw CodecError.badJSON("short \\u escape") }
        var v: UInt32 = 0
        for _ in 0..<4 {
            let c = b[i]
            i += 1
            let d: UInt32
            switch c {
            case 48...57: d = UInt32(c) - 48
            case 97...102: d = UInt32(c) - 87
            case 65...70: d = UInt32(c) - 55
            default: throw CodecError.badJSON("bad \\u escape")
            }
            v = v << 4 | d
        }
        return v
    }

    private mutating func string() throws -> String {
        i += 1
        var buf = [UInt8]()
        while true {
            guard i < b.count else { throw CodecError.badJSON("unterminated string") }
            let c = b[i]
            i += 1
            switch c {
            case 0x22:
                return String(decoding: buf, as: UTF8.self)
            case 0x5C:
                guard i < b.count else { throw CodecError.badJSON("unterminated escape") }
                let e = b[i]
                i += 1
                switch e {
                case 0x22, 0x5C, 0x2F: buf.append(e)
                case 0x62: buf.append(0x08)
                case 0x66: buf.append(0x0C)
                case 0x6E: buf.append(0x0A)
                case 0x72: buf.append(0x0D)
                case 0x74: buf.append(0x09)
                case 0x75:
                    var u = try hex4()
                    // A high surrogate only makes sense paired with a following low one.
                    if (0xD800...0xDBFF).contains(u), i + 1 < b.count, b[i] == 0x5C, b[i + 1] == 0x75 {
                        let save = i
                        i += 2
                        let lo = try hex4()
                        if (0xDC00...0xDFFF).contains(lo) {
                            u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00)
                        } else {
                            i = save
                        }
                    }
                    // A lone surrogate cannot live in a Swift String; U+FFFD stands in.
                    let scalar = Unicode.Scalar(u) ?? "\u{FFFD}"
                    UTF8.encode(scalar) { buf.append($0) }
                default: throw CodecError.badJSON("bad escape")
                }
            case 0x00..<0x20:
                throw CodecError.badJSON("control character in string")
            default:
                buf.append(c)
            }
        }
    }

    private func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    private mutating func number() throws -> WireValue {
        let start = i
        if b[i] == 0x2D { i += 1 }
        guard i < b.count else { throw CodecError.badJSON("bad number") }
        if b[i] == 0x30 {
            i += 1
        } else if b[i] >= 0x31, b[i] <= 0x39 {
            while i < b.count, isDigit(b[i]) { i += 1 }
        } else {
            throw CodecError.badJSON("bad number")
        }
        var isInt = true
        if i < b.count, b[i] == 0x2E {
            isInt = false
            i += 1
            guard i < b.count, isDigit(b[i]) else { throw CodecError.badJSON("bad fraction") }
            while i < b.count, isDigit(b[i]) { i += 1 }
        }
        if i < b.count, b[i] == 0x65 || b[i] == 0x45 {
            isInt = false
            i += 1
            if i < b.count, b[i] == 0x2B || b[i] == 0x2D { i += 1 }
            guard i < b.count, isDigit(b[i]) else { throw CodecError.badJSON("bad exponent") }
            while i < b.count, isDigit(b[i]) { i += 1 }
        }
        let text = String(decoding: b[start..<i], as: UTF8.self)
        if isInt, let n = Int64(text) { return .int(n) }
        guard let d = Double(text) else { throw CodecError.badJSON("bad number") }
        return .double(d)
    }
}
