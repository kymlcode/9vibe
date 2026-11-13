import Foundation

public enum Hex {
    public static func encode(_ data: Data) -> String {
        let digits = Array("0123456789abcdef")
        var out = [Character]()
        out.reserveCapacity(data.count * 2)
        for b in data {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0f)])
        }
        return String(out)
    }

    public static func decode(_ s: String) -> Data? {
        let chars = Array(s.utf8)
        guard chars.count % 2 == 0 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        var out = Data()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }
}

/// Base64 the way Node's `Buffer.from(s, "base64")` reads it: padding optional,
/// URL-safe alphabet accepted, whitespace ignored. Anything undecodable yields empty data.
public enum B64 {
    public static func encode(_ data: Data) -> String { data.base64EncodedString() }

    public static func decode(_ s: String) -> Data {
        var t = s.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t.append("=") }
        return Data(base64Encoded: t) ?? Data()
    }
}

public enum CodecError: Error, Equatable {
    case badJSON(String)
    case badEnvelope(String)
    case frameTooShort
    case headerTruncated
    case partTruncated
    case unliftedBinary
}
