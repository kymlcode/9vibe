import Foundation

/// Detects active `@` (file mention), `#` (skill, replacing T3 Code's `$`), and `/` (slash command) triggers at the caret.
public enum ComposerTriggerDetector {
    public enum Kind: String, Equatable, Sendable {
        case file      // @
        case skill     // #
        case command   // /
    }

    public struct Match: Equatable, Sendable {
        public let kind: Kind
        public let query: String
        /// UTF-16 offset range in the text (including the leading `@`, `#`, or `/`).
        public let utf16Range: NSRange

        public init(kind: Kind, query: String, utf16Range: NSRange) {
            self.kind = kind
            self.query = query
            self.utf16Range = utf16Range
        }
    }

    /// Inspects the token immediately before `cursorUTF16` in `text`.
    public static func detect(in text: String, cursorUTF16: Int) -> Match? {
        let ns = text as NSString
        let clamped = max(0, min(ns.length, cursorUTF16))
        guard clamped > 0 else { return nil }

        // Walk backward to the start of the current whitespace-delimited token.
        var tokenStart = clamped
        while tokenStart > 0 {
            let ch = ns.character(at: tokenStart - 1)
            if isWhitespaceUTF16(ch) { break }
            tokenStart -= 1
        }
        let tokenLen = clamped - tokenStart
        guard tokenLen >= 1 else { return nil }

        let token = ns.substring(with: NSRange(location: tokenStart, length: tokenLen))
        guard let first = token.first else { return nil }
        let query = String(token.dropFirst())
        let range = NSRange(location: tokenStart, length: tokenLen)

        switch first {
        case "@":
            return Match(kind: .file, query: query, utf16Range: range)
        case "#":
            return Match(kind: .skill, query: query, utf16Range: range)
        case "/":
            // Slash command only triggers at the beginning of the prompt or at the start of a line (no extra `/` in path).
            if tokenStart == 0 || ns.character(at: tokenStart - 1) == 0x0A {
                if !query.contains("/") {
                    return Match(kind: .command, query: query, utf16Range: range)
                }
            }
            return nil
        default:
            return nil
        }
    }

    private static func isWhitespaceUTF16(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x3000
    }
}
