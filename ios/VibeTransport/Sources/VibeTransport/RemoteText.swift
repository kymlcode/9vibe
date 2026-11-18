import Foundation

extension RemoteFiles {
    /// How much of a big text file is shown: more than this makes a plain `Text` slow and a phone screen is no place for it.
    public nonisolated static let textPreviewLimit = 512 * 1024

    public struct TextPreview: Equatable, Sendable {
        public var text: String
        /// Bytes of the file the text was made from.
        public var shownBytes: Int
        public var totalBytes: Int
        public var isTruncated: Bool { shownBytes < totalBytes }

        public init(text: String, shownBytes: Int, totalBytes: Int) {
            self.text = text; self.shownBytes = shownBytes; self.totalBytes = totalBytes
        }
    }

    /// The start of a downloaded file as text. Bytes that are not valid UTF-8 become U+FFFD instead of failing; a cut
    /// through the middle of a character is moved back so the last character is not mangled. A file that is not text
    /// (a NUL byte, or many replacement characters) is refused with `FileError.binary`, as `readText` does.
    public nonisolated static func textPreview(_ data: Data, limit: Int = textPreviewLimit) throws -> TextPreview {
        var end = min(data.count, max(limit, 0))
        if end < data.count { end = completeCharacterEnd(data, end) }
        let text = String(decoding: data.prefix(end), as: UTF8.self)
        if looksBinary(text) { throw FileError.binary }
        return TextPreview(text: text, shownBytes: end, totalBytes: data.count)
    }

    /// `end`, or earlier when `data[..<end]` stops inside a multi-byte character.
    nonisolated static func completeCharacterEnd(_ data: Data, _ end: Int) -> Int {
        var i = end - 1
        let floor = max(end - 4, 0)
        while i >= floor {
            let b = data[data.startIndex + i]
            if b & 0xC0 == 0x80 { i -= 1; continue }          // a continuation byte: look further back for its lead
            let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            return end - i >= need ? end : i
        }
        return end                                             // four continuation bytes in a row: invalid anyway, nothing to keep whole
    }
}
