import Foundation

public struct WireMember: Equatable, Sendable {
    public var key: String
    public var value: WireValue
    public init(_ key: String, _ value: WireValue) {
        self.key = key
        self.value = value
    }
}

/// A JSON-shaped value that can also carry raw bytes. Objects keep their key order,
/// because the wire format is compared byte for byte against the Node host.
public enum WireValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case data(Data)
    case array([WireValue])
    case object([WireMember])

    public subscript(key: String) -> WireValue? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    /// Integer view of any JSON number that is a whole number (mirrors `Number.isInteger`).
    public var intValue: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d) where d == d.rounded() && abs(d) < 9.0e15: return Int64(d)
        default: return nil
        }
    }

    public static func obj(_ pairs: (String, WireValue)...) -> WireValue {
        .object(pairs.map { WireMember($0.0, $0.1) })
    }
}
