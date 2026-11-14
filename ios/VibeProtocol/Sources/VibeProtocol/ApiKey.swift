import Foundation

/// A session key as the host mints it: `sk-<machine8>-<rand8>-<rand8>` (shared/protocol.md section 3a).
/// The first two segments are the HEAD (routing, not secret); the third is the TAIL (the device secret).
/// Same rules as `host/cli/utils/apiKey.js`: machine id `[a-z0-9]{8}`, the random parts use letters a-z without
/// `o` and digits 1-9 without `0`.
public struct ApiKey: Equatable, Sendable {
    public let head: String
    public let tail: String?

    public var hasTail: Bool { tail != nil }

    /// Parses a full key or a bare HEAD. Surrounding whitespace is ignored and case is folded (keys are always
    /// lower case). Anything else, including a legacy v1 key, is `nil`.
    public static func parse(_ text: String) -> ApiKey? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 || parts.count == 4, parts[0] == "sk" else { return nil }
        guard parts[1].count == 8, parts[1].utf8.allSatisfy(Self.isMachineChar) else { return nil }
        guard parts[2].count == 8, parts[2].utf8.allSatisfy(Self.isRandomChar) else { return nil }
        if parts.count == 4 {
            guard parts[3].count == 8, parts[3].utf8.allSatisfy(Self.isRandomChar) else { return nil }
        }
        return ApiKey(head: "sk-\(parts[1])-\(parts[2])", tail: parts.count == 4 ? parts[3] : nil)
    }

    /// `sk-abcd1234-••••••••` for display: the HEAD is not secret but there is no reason to show the rest.
    public static func masked(head: String) -> String {
        guard let key = parse(head), !key.hasTail else { return "sk-••••••••" }
        return key.head
    }

    private static func isMachineChar(_ c: UInt8) -> Bool { (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) }
    private static func isRandomChar(_ c: UInt8) -> Bool {
        (c >= 0x61 && c <= 0x7A && c != 0x6F) || (c >= 0x31 && c <= 0x39)   // a-z except o, 1-9
    }
}
