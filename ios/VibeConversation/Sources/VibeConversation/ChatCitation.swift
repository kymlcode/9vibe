import Foundation

/// One quoted passage from a message, with an optional note of the person who quotes it.
public struct ChatCitation: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let entryID: String
    /// Where the passage is in its message, for an app that marks it there.
    public let blockIndex: Int
    public let quotedText: String
    public let prefixContext: String
    public let suffixContext: String
    public let rangeLocation: Int
    public let rangeLength: Int
    public var comment: String

    public init(
        id: UUID = UUID(),
        entryID: String,
        blockIndex: Int = 0,
        quotedText: String,
        prefixContext: String = "",
        suffixContext: String = "",
        rangeLocation: Int = 0,
        rangeLength: Int = 0,
        comment: String = ""
    ) {
        self.id = id
        self.entryID = entryID
        self.blockIndex = blockIndex
        self.quotedText = quotedText
        self.prefixContext = prefixContext
        self.suffixContext = suffixContext
        self.rangeLocation = rangeLocation
        self.rangeLength = rangeLength
        self.comment = comment
    }

    /// Short label for the chip in the composer.
    public func chipLabel(quoteLimit: Int = 44, commentLimit: Int = 40) -> String {
        let quote = "“\(Self.short(quotedText, quoteLimit))”"
        let note = Self.short(comment, commentLimit)
        return note.isEmpty ? quote : "\(note) · \(quote)"
    }

    private static func short(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > limit ? flat.prefix(limit) + "…" : flat
    }

    /// The citations and the text of the composer as one prompt any agent understands.
    public static func composePrompt(citations: [ChatCitation], body: String) -> String {
        guard !citations.isEmpty else { return body }
        var sections = citations.enumerated().map { index, citation in
            let header = citations.count > 1 ? "[Citation \(index + 1)]" : "[Citation]"
            let quote = citation.quotedText.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
            let note = citation.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            return note.isEmpty ? "\(header)\n\(quote)" : "\(header)\n\(quote)\nNote: \(note)"
        }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty { sections.append(trimmedBody) }
        return sections.joined(separator: "\n\n")
    }
}
