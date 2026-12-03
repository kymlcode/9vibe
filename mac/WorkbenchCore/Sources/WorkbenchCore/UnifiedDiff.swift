import Foundation

/// A parsed `git diff` (unified format): files, hunks and numbered lines, for the review panel.
public struct DiffFile: Identifiable, Equatable, Sendable {
    public struct Hunk: Identifiable, Equatable, Sendable {
        public let id: Int
        public let header: String
        public var lines: [Line]
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case context, addition, deletion, note }
        public let id: Int
        public let kind: Kind
        public let text: String
        public let oldNumber: Int?
        public let newNumber: Int?
    }

    public let id: Int
    public var oldPath: String?
    public var newPath: String?
    public var hunks: [Hunk]
    public var isBinary: Bool

    public var path: String { newPath ?? oldPath ?? "" }
    public var isNew: Bool { oldPath == nil || oldPath == "/dev/null" }
    public var additions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .addition }.count } }
    public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .deletion }.count } }
}

public enum UnifiedDiff {
    public static func parse(_ text: String) -> [DiffFile] {
        var files: [DiffFile] = []
        var current: DiffFile?
        var oldLine = 0, newLine = 0
        var lineID = 0

        func flush() { if let c = current { files.append(c) }; current = nil }
        func startFile() {
            flush()
            current = DiffFile(id: files.count, oldPath: nil, newPath: nil, hunks: [], isBinary: false)
        }

        let rawLines = text.components(separatedBy: "\n")
        for (index, raw) in rawLines.enumerated() {
            // The empty string after a final newline is not a line.
            if index == rawLines.count - 1, raw.isEmpty { break }
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.hasPrefix("diff --git ") {
                startFile()
                // `diff --git a/x b/y`: paths are refined by the ---/+++ lines when present.
                let parts = line.dropFirst("diff --git ".count).components(separatedBy: " b/")
                if parts.count == 2 {
                    current?.oldPath = String(parts[0].hasPrefix("a/") ? parts[0].dropFirst(2) : Substring(parts[0]))
                    current?.newPath = parts[1]
                }
                continue
            }
            if line.hasPrefix("--- ") && (current == nil || current?.hunks.isEmpty == true) {
                if current == nil { startFile() }
                let previous = current?.oldPath
                current?.oldPath = line.hasSuffix("/dev/null") ? nil : (path(from: line.dropFirst(4)) ?? previous)
                continue
            }
            if line.hasPrefix("+++ ") && current?.hunks.isEmpty == true {
                let previous = current?.newPath
                current?.newPath = line.hasSuffix("/dev/null") ? nil : (path(from: line.dropFirst(4)) ?? previous)
                continue
            }
            if line.hasPrefix("Binary files ") {
                if current == nil { startFile() }
                current?.isBinary = true
                continue
            }
            if line.hasPrefix("@@") {
                if current == nil { startFile() }
                let (o, n) = hunkStarts(line)
                oldLine = o
                newLine = n
                let hunkID = current?.hunks.count ?? 0
                current?.hunks.append(DiffFile.Hunk(id: hunkID, header: line, lines: []))
                continue
            }
            guard current != nil, let lastIndex = current?.hunks.indices.last else { continue }
            lineID += 1
            let entry: DiffFile.Line
            if line.hasPrefix("+") {
                entry = .init(id: lineID, kind: .addition, text: String(line.dropFirst()), oldNumber: nil, newNumber: newLine)
                newLine += 1
            } else if line.hasPrefix("-") {
                entry = .init(id: lineID, kind: .deletion, text: String(line.dropFirst()), oldNumber: oldLine, newNumber: nil)
                oldLine += 1
            } else if line.hasPrefix("\\") {
                entry = .init(id: lineID, kind: .note, text: line, oldNumber: nil, newNumber: nil)
            } else if line.hasPrefix(" ") || line.isEmpty {
                entry = .init(id: lineID, kind: .context, text: line.isEmpty ? "" : String(line.dropFirst()), oldNumber: oldLine, newNumber: newLine)
                oldLine += 1
                newLine += 1
            } else {
                continue                                          // index/mode/similarity headers
            }
            current?.hunks[lastIndex].lines.append(entry)
        }
        flush()
        return files
    }

    private static func path(from text: Substring) -> String? {
        let s = String(text).trimmingCharacters(in: .whitespaces)
        if s == "/dev/null" { return nil }
        if s.hasPrefix("a/") || s.hasPrefix("b/") { return String(s.dropFirst(2)) }
        return s
    }

    /// `@@ -12,5 +14,7 @@ context` -> (12, 14). A missing count means 1; a bad header starts at 1.
    static func hunkStarts(_ header: String) -> (Int, Int) {
        let scanner = header.components(separatedBy: " ")
        var old = 1, new = 1
        for token in scanner {
            if token.hasPrefix("-"), let n = Int(token.dropFirst().split(separator: ",").first ?? "") { old = n }
            if token.hasPrefix("+"), let n = Int(token.dropFirst().split(separator: ",").first ?? "") { new = n }
        }
        return (old, new)
    }
}

/// A review note on selected diff lines, turned into a message the agent can act on (T3's "comment becomes a composer chip").
public struct ReviewComment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let path: String
    public let lineRange: ClosedRange<Int>?
    public let snippet: String
    public var note: String

    public init(id: UUID = UUID(), path: String, lineRange: ClosedRange<Int>?, snippet: String, note: String = "") {
        self.id = id
        self.path = path
        self.lineRange = lineRange
        self.snippet = snippet
        self.note = note
    }

    public var location: String {
        guard let r = lineRange else { return path }
        return r.lowerBound == r.upperBound ? "\(path):\(r.lowerBound)" : "\(path):\(r.lowerBound)-\(r.upperBound)"
    }

    /// Markdown block appended to the composer.
    public var promptText: String {
        var out = "`\(location)`\n```\n\(snippet.trimmingCharacters(in: .newlines))\n```"
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { out += "\n\(trimmed)" }
        return out
    }

    /// Several comments as one message (a review round).
    public static func prompt(for comments: [ReviewComment], preface: String) -> String {
        ([preface] + comments.map(\.promptText)).joined(separator: "\n\n")
    }
}
