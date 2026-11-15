import Foundation

/// What a person types, pastes or scans to pair with a host (shared/protocol.md section 3b).
///
/// The host's one-time code is `TEMPKEY + TAIL + FP2` = 6 + 2 + 2 characters:
/// - `tempKey` routes to the host at the backend (the only part the backend ever sees)
/// - `tail`   proves to the host that the person is holding the code; it never leaves the phone and the host's screen
/// - `fp2`    the code's check value: HMAC over the host's two public keys keyed with `tail` (`HostFingerprint.pairingCheck`),
///            so the app can refuse keys the backend swapped even though the backend knows the real public keys
///
/// Mirrors `web/features/hosts/lib/parsePairingInput.js` rule for rule (the golden vectors in
/// `shared/vectors/9vibe/pairing.json` are that parser's own answers): what the web accepts, this accepts.
/// An older host mints 8-character codes with no `fp2`; the parser still reads them, and it is the caller's
/// decision to refuse to pair without a fingerprint.
public struct PairingInput: Equatable, Sendable {
    public let tempKey: String
    public let tail: String?
    public let fp2: String?

    public init(tempKey: String, tail: String? = nil, fp2: String? = nil) {
        self.tempKey = tempKey
        self.tail = tail
        self.fp2 = fp2
    }

    /// `nil` when the text is not a pairing input at all.
    public static func parse(_ raw: String) -> PairingInput? {
        let s = Array(trimmed(raw).utf8)

        // A link or fragment: the code is whatever follows the last '#' (a code never contains one).
        if let hash = s.lastIndex(of: UInt8(ascii: "#")), let p = code(Array(s[(hash + 1)...])) { return p }
        if let p = code(s) { return p }

        // A bare `?k=` / `&k=` link carries the temp key only.
        var i = 0
        while i + 3 <= s.count {
            if (s[i] == UInt8(ascii: "?") || s[i] == UInt8(ascii: "&")), s[i + 1] | 0x20 == UInt8(ascii: "k"), s[i + 2] == UInt8(ascii: "=") {
                let from = i + 3
                if from + 6 <= s.count, s[from..<from + 6].allSatisfy(isTempKeyChar),
                   from + 6 == s.count || !isTempKeyChar(s[from + 6]) {
                    return PairingInput(tempKey: upper(s[from..<from + 6]))
                }
            }
            i += 1
        }
        if s.count == 6, s.allSatisfy(isTempKeyChar) { return PairingInput(tempKey: upper(s[...])) }
        return nil
    }

    // MARK: grammar

    /// 6 temp-key characters, an optional '-', 2 tail characters, then optionally ('-'?, 2 fingerprint characters);
    /// nothing before or after.
    private static func code(_ s: [UInt8]) -> PairingInput? {
        var i = 0
        func take(_ n: Int, _ ok: (UInt8) -> Bool) -> ArraySlice<UInt8>? {
            guard i + n <= s.count, s[i..<i + n].allSatisfy(ok) else { return nil }
            defer { i += n }
            return s[i..<i + n]
        }
        func dash() { if i < s.count, s[i] == UInt8(ascii: "-") { i += 1 } }

        guard let temp = take(6, isTempKeyChar) else { return nil }
        dash()
        guard let tail = take(2, isTempKeyChar) else { return nil }
        if i == s.count { return PairingInput(tempKey: upper(temp), tail: upper(tail)) }
        dash()
        guard let fp = take(2, isFp2Char), i == s.count else { return nil }
        return PairingInput(tempKey: upper(temp), tail: upper(tail), fp2: upper(fp))
    }

    private static func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }

    /// A-N, P-Z, 1-9 in either case: no O, no 0.
    private static func isTempKeyChar(_ c: UInt8) -> Bool {
        (c >= 0x31 && c <= 0x39) || (isLetter(c) && c | 0x20 != UInt8(ascii: "o"))
    }

    /// The fingerprint alphabet `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`: no I, O, 0, 1 (either case).
    private static func isFp2Char(_ c: UInt8) -> Bool {
        (c >= 0x32 && c <= 0x39) || (isLetter(c) && c | 0x20 != UInt8(ascii: "o") && c | 0x20 != UInt8(ascii: "i"))
    }

    private static func upper(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.map { $0 >= 0x61 && $0 <= 0x7A ? $0 - 0x20 : $0 }, as: UTF8.self)
    }

    /// JavaScript's `String.prototype.trim` (WhiteSpace + LineTerminator), not Foundation's set, which differs
    /// at U+0085 and U+FEFF.
    private static func trimmed(_ raw: String) -> String {
        func isSpace(_ u: Unicode.Scalar) -> Bool {
            switch u.value {
            case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
            default: return false
            }
        }
        var scalars = Substring(raw).unicodeScalars
        while let f = scalars.first, isSpace(f) { scalars.removeFirst() }
        while let l = scalars.last, isSpace(l) { scalars.removeLast() }
        return String(scalars)
    }
}
