import Foundation

/// Pure, IME-safe Markdown editing and live syntax-highlighting engine for the desktop composer.
/// 1:1 Swift port of T3 Code's `composer-list-continuation.ts`, `composer-code-block.ts`, and
/// `ComposerPromptEditorTiptap.tsx` (`SURROUND_CLOSE` + inline Markdown shortcuts + rich styling).
public enum ComposerMarkdown {
    public struct Edit: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String
        public let selectedRange: NSRange

        public init(range: NSRange, replacement: String, selectedRange: NSRange) {
            self.range = range
            self.replacement = replacement
            self.selectedRange = selectedRange
        }

        /// Applies this edit to `text` and returns the resulting string.
        public func applying(to text: String) -> String {
            let ns = text as NSString
            let loc = max(0, min(ns.length, range.location))
            let len = max(0, min(ns.length - loc, range.length))
            return ns.replacingCharacters(in: NSRange(location: loc, length: len), with: replacement)
        }
    }

    public enum SpanKind: Equatable, Sendable {
        case syntaxDim
        case heading(level: Int)
        case bold
        case italic
        case strikethrough
        case inlineCode
        case codeBlock
        case codeFence
        case blockquote
        case blockquoteMarker
        case listMarker
        case taskChecked
        case taskUnchecked
        case horizontalRule
    }

    public struct StyleSpan: Equatable, Sendable {
        public let kind: SpanKind
        public let range: NSRange

        public init(kind: SpanKind, range: NSRange) {
            self.kind = kind
            self.range = range
        }
    }

    // MARK: - List Marker Parsing (1:1 `composer-list-continuation.ts`)

    private enum ListMarker: Equatable {
        case ordered(indent: String, numberText: String, delimiter: Character, space: String)
        case task(indent: String, checked: Bool, space: String)
        case bullet(indent: String, bullet: Character, space: String)
        case blockquote(indent: String, space: String)

        var indent: String {
            switch self {
            case .ordered(let indent, _, _, _),
                 .task(let indent, _, _),
                 .bullet(let indent, _, _),
                 .blockquote(let indent, _):
                return indent
            }
        }

        var space: String {
            switch self {
            case .ordered(_, _, _, let s),
                 .task(_, _, let s),
                 .bullet(_, _, let s),
                 .blockquote(_, let s):
                return s
            }
        }
    }

    private struct ParsedLineMarker {
        let marker: ListMarker
        /// UTF-16 length of the marker prefix on the line.
        let markerEndUTF16: Int
        /// CommonMark content column (used when nesting with Tab).
        let contentColumn: Int
    }

    private static func indentWidth(_ str: String, fromColumn: Int = 0) -> Int {
        var col = fromColumn
        for ch in str {
            if ch == " " { col += 1 }
            else if ch == "\t" { col += 4 - (col % 4) }
            else { break }
        }
        return col - fromColumn
    }

    private static func contentColumn(indent: String, markerWidth: Int, padding: String) -> Int {
        let markerEnd = indentWidth(indent) + markerWidth
        let space = indentWidth(padding, fromColumn: markerEnd)
        return markerEnd + (space >= 1 && space <= 4 ? space : 1)
    }

    private static func parseLineMarker(_ line: String) -> ParsedLineMarker? {
        let indent = leadingWhitespace(of: line)
        let rest = String(line.dropFirst(indent.count))

        // Ordered list: `1. ` or `1) `
        if let m = firstMatch(#"^(\d+)([.)])((?:[ \t]+)|\s*$)"#, in: rest),
           let numRange = Range(m.range(at: 1), in: rest),
           let delimRange = Range(m.range(at: 2), in: rest),
           let spaceRange = Range(m.range(at: 3), in: rest),
           let fullRange = Range(m.range(at: 0), in: rest) {
            let numText = String(rest[numRange])
            let delim = rest[delimRange].first ?? "."
            let space = String(rest[spaceRange])
            let matchedLen = (String(rest[fullRange]) as NSString).length
            return ParsedLineMarker(
                marker: .ordered(indent: indent, numberText: numText, delimiter: delim, space: space),
                markerEndUTF16: (indent as NSString).length + matchedLen,
                contentColumn: contentColumn(indent: indent, markerWidth: numText.count + 1, padding: space)
            )
        }

        // Task list: `- [ ] ` or `- [x] `
        if let m = firstMatch(#"^-([ \t])\[([ xX])\]((?:[ \t]+)|\s*$)"#, in: rest),
           let afterDash = Range(m.range(at: 1), in: rest),
           let checkRange = Range(m.range(at: 2), in: rest),
           let spaceRange = Range(m.range(at: 3), in: rest),
           let fullRange = Range(m.range(at: 0), in: rest) {
            let checked = rest[checkRange].lowercased() == "x"
            let space = String(rest[spaceRange])
            let matchedLen = (String(rest[fullRange]) as NSString).length
            return ParsedLineMarker(
                marker: .task(indent: indent, checked: checked, space: space),
                markerEndUTF16: (indent as NSString).length + matchedLen,
                contentColumn: contentColumn(indent: indent, markerWidth: 1, padding: String(rest[afterDash]))
            )
        }

        // Bullet list: `- `, `* `, `+ `
        if let m = firstMatch(#"^([-*+])((?:[ \t]+)|\s*$)"#, in: rest),
           let bulletRange = Range(m.range(at: 1), in: rest),
           let spaceRange = Range(m.range(at: 2), in: rest),
           let fullRange = Range(m.range(at: 0), in: rest) {
            let bullet = rest[bulletRange].first ?? "-"
            let space = String(rest[spaceRange])
            let matchedLen = (String(rest[fullRange]) as NSString).length
            return ParsedLineMarker(
                marker: .bullet(indent: indent, bullet: bullet, space: space),
                markerEndUTF16: (indent as NSString).length + matchedLen,
                contentColumn: contentColumn(indent: indent, markerWidth: 1, padding: space)
            )
        }

        // Blockquote: `> `
        if let m = firstMatch(#"^>((?:[ \t]+)|\s*$)"#, in: rest),
           let spaceRange = Range(m.range(at: 1), in: rest),
           let fullRange = Range(m.range(at: 0), in: rest) {
            let space = String(rest[spaceRange])
            let matchedLen = (String(rest[fullRange]) as NSString).length
            return ParsedLineMarker(
                marker: .blockquote(indent: indent, space: space),
                markerEndUTF16: (indent as NSString).length + matchedLen,
                contentColumn: contentColumn(indent: indent, markerWidth: 1, padding: space)
            )
        }

        return nil
    }

    public static func nextOrderedNumberText(_ numberText: String) -> String {
        guard let value = Int(numberText), value < Int.max - 1 else { return numberText }
        let next = String(value + 1)
        if numberText.hasPrefix("0") && next.count < numberText.count {
            return String(repeating: "0", count: numberText.count - next.count) + next
        }
        return next
    }

    private static func nextMarkerText(_ marker: ListMarker) -> String {
        switch marker {
        case .ordered(let indent, let num, let delim, _):
            return "\(indent)\(nextOrderedNumberText(num))\(delim) "
        case .task(let indent, _, _):
            return "\(indent)- [ ] "
        case .bullet(let indent, let bullet, _):
            return "\(indent)\(bullet) "
        case .blockquote(let indent, _):
            return "\(indent)> "
        }
    }

    private static func lineBounds(in ns: NSString, at utf16Pos: Int) -> (start: Int, end: Int, text: String) {
        let clamped = max(0, min(ns.length, utf16Pos))
        var start = clamped
        while start > 0 && ns.character(at: start - 1) != 0x0A {
            start -= 1
        }
        var end = clamped
        while end < ns.length && ns.character(at: end) != 0x0A {
            end += 1
        }
        let text = ns.substring(with: NSRange(location: start, length: end - start))
        return (start, end, text)
    }

    private static func listMarkersAbove(in ns: NSString, lineStart: Int) -> [ParsedLineMarker] {
        var out: [ParsedLineMarker] = []
        var pos = lineStart
        while pos > 0 {
            let prevEnd = pos - 1
            var prevStart = prevEnd
            while prevStart > 0 && ns.character(at: prevStart - 1) != 0x0A {
                prevStart -= 1
            }
            let prevLine = ns.substring(with: NSRange(location: prevStart, length: prevEnd - prevStart))
            guard let parsed = parseLineMarker(prevLine) else { break }
            out.append(parsed)
            pos = prevStart
        }
        return out
    }

    private static func parentMarker(in ns: NSString, lineStart: Int, marker: ListMarker) -> ListMarker? {
        let width = indentWidth(marker.indent)
        for above in listMarkersAbove(in: ns, lineStart: lineStart) {
            if indentWidth(above.marker.indent) < width {
                return above.marker
            }
        }
        return nil
    }

    private static func renumberFollowingOrderedItems(
        in ns: NSString,
        afterLineEnd: Int,
        indent: String,
        startNumber: Int,
        delimiter: Character
    ) -> (endUTF16: Int, replacementText: String)? {
        let baseWidth = indentWidth(indent)
        var parts: [String] = []
        var expected = startNumber
        var position = afterLineEnd
        var copiedUntil = afterLineEnd

        while position < ns.length {
            let lineStart = position + 1
            var lineEnd = lineStart
            while lineEnd < ns.length && ns.character(at: lineEnd) != 0x0A {
                lineEnd += 1
            }
            position = lineEnd
            let line = ns.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
            let width = indentWidth(line)
            if line.trimmingCharacters(in: .whitespaces).isEmpty || width < baseWidth {
                break
            }
            if width > baseWidth {
                continue
            }
            guard let parsed = parseLineMarker(line),
                  case .ordered(let curIndent, let curNum, let curDelim, _) = parsed.marker,
                  curDelim == delimiter else {
                break
            }
            let numStart = lineStart + (curIndent as NSString).length
            let numLen = (curNum as NSString).length
            let numEnd = numStart + numLen
            let nextStr: String
            if curNum.hasPrefix("0") && String(expected).count < curNum.count {
                nextStr = String(repeating: "0", count: curNum.count - String(expected).count) + String(expected)
            } else {
                nextStr = String(expected)
            }
            if nextStr != curNum {
                parts.append(ns.substring(with: NSRange(location: copiedUntil, length: numStart - copiedUntil)))
                parts.append(nextStr)
                copiedUntil = numEnd
            }
            expected += 1
        }
        if parts.isEmpty { return nil }
        return (copiedUntil, parts.joined())
    }

    // MARK: - Fenced Code Block Helpers (1:1 `composer-code-block.ts`)

    private struct CodeFenceLine {
        let markerChar: Character // ` or ~
        let markerLength: Int
        let infoString: String
        let range: NSRange
    }

    private static func parseFenceLine(_ line: String, lineRange: NSRange) -> CodeFenceLine? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        // Per CommonMark, backtick fence info strings cannot contain backticks.
        if first == "`" && rest.contains("`") { return nil }
        return CodeFenceLine(markerChar: first, markerLength: count, infoString: rest, range: lineRange)
    }

    /// Returns true if `cursorUTF16` lies inside an open fenced code block (including right at the end of the opening fence line).
    public static func isInsideFencedCodeBlock(in text: String, cursorUTF16: Int) -> Bool {
        let ns = text as NSString
        let clamped = max(0, min(ns.length, cursorUTF16))
        var openFence: (char: Character, len: Int)? = nil
        var lineStart = 0

        while lineStart <= ns.length {
            var lineEnd = lineStart
            while lineEnd < ns.length && ns.character(at: lineEnd) != 0x0A {
                lineEnd += 1
            }
            let lineRange = NSRange(location: lineStart, length: lineEnd - lineStart)
            let line = ns.substring(with: lineRange)
            let cursorOnThisLine = clamped >= lineStart && clamped <= lineEnd

            if let fence = parseFenceLine(line, lineRange: lineRange) {
                if let open = openFence {
                    // Closing fence has same char, >= length, and empty info string
                    if fence.markerChar == open.char && fence.markerLength >= open.len && fence.infoString.isEmpty {
                        if cursorOnThisLine {
                            return false
                        }
                        openFence = nil
                    }
                } else {
                    openFence = (fence.markerChar, fence.markerLength)
                    if cursorOnThisLine {
                        return clamped >= lineStart + fence.markerLength
                    }
                }
            } else if cursorOnThisLine {
                return openFence != nil
            }

            if lineEnd >= ns.length { break }
            lineStart = lineEnd + 1
        }
        return openFence != nil
    }

    /// Computes a newline edit preserving leading indentation inside a fenced code block.
    public static func codeBlockNewline(in text: String, selection: NSRange) -> Edit? {
        let ns = text as NSString
        let loc = max(0, min(ns.length, selection.location))
        let len = max(0, min(ns.length - loc, selection.length))
        guard isInsideFencedCodeBlock(in: text, cursorUTF16: loc) else { return nil }
        let line = lineBounds(in: ns, at: loc)
        let isOpeningFence = parseFenceLine(line.text, lineRange: NSRange(location: line.start, length: line.end - line.start)) != nil
        let indent = isOpeningFence ? "" : leadingWhitespace(of: line.text)
        let insertion = "\n" + indent
        let newCursor = loc + (insertion as NSString).length
        return Edit(
            range: NSRange(location: loc, length: len),
            replacement: insertion,
            selectedRange: NSRange(location: newCursor, length: 0)
        )
    }

    // MARK: - Enter / Tab / Outdent Commands

    /// Computes a list or blockquote continuation (or exit-on-empty-item) edit for Enter/Shift+Enter.
    /// When `plainEnter` is true, only intercepts empty list items (exiting cleanly instead of sending `"2. "`)
    /// or code blocks; when `plainEnter` is false (Shift+Enter / Option+Enter), also auto-continues lists.
    public static func listContinuationForNewline(
        in text: String,
        selection: NSRange,
        plainEnter: Bool
    ) -> Edit? {
        guard selection.length == 0 else { return nil }
        let ns = text as NSString
        let cursor = selection.location
        guard cursor >= 0, cursor <= ns.length else { return nil }

        if isInsideFencedCodeBlock(in: text, cursorUTF16: cursor) {
            return codeBlockNewline(in: text, selection: selection)
        }

        let line = lineBounds(in: ns, at: cursor)
        guard let parsed = parseLineMarker(line.text), !parsed.marker.space.isEmpty else { return nil }
        let markerEnd = line.start + parsed.markerEndUTF16
        guard cursor >= markerEnd else { return nil }

        let remainder = ns.substring(with: NSRange(location: markerEnd, length: line.end - markerEnd))
        let isEmptyItem = remainder.trimmingCharacters(in: .whitespaces).isEmpty

        if isEmptyItem {
            // Exit nested list one level up to parent marker, or strip marker completely.
            let parent = parentMarker(in: ns, lineStart: line.start, marker: parsed.marker)
            let replacement = parent.map(nextMarkerText) ?? ""
            let cursorAfter = line.start + (replacement as NSString).length
            let endPos = max(cursor, markerEnd)

            if case .ordered(let pIndent, let pNum, let pDelim, _) = parent,
               let startNum = Int(pNum),
               let renumbered = renumberFollowingOrderedItems(
                in: ns,
                afterLineEnd: line.end,
                indent: pIndent,
                startNumber: startNum + 2,
                delimiter: pDelim
               ) {
                let tail = ns.substring(with: NSRange(location: endPos, length: line.end - endPos))
                return Edit(
                    range: NSRange(location: line.start, length: renumbered.endUTF16 - line.start),
                    replacement: replacement + tail + renumbered.replacementText,
                    selectedRange: NSRange(location: cursorAfter, length: 0)
                )
            }

            return Edit(
                range: NSRange(location: line.start, length: endPos - line.start),
                replacement: replacement,
                selectedRange: NSRange(location: cursorAfter, length: 0)
            )
        }

        // Plain Enter on a non-empty list item submits the prompt (matching T3 Code);
        // Shift+Enter / Option+Enter continues the list automatically.
        if plainEnter {
            return nil
        }

        let insertion = "\n" + nextMarkerText(parsed.marker)
        let cursorAfter = cursor + (insertion as NSString).length

        if case .ordered(let indent, let numText, let delim, _) = parsed.marker,
           let num = Int(numText),
           let renumbered = renumberFollowingOrderedItems(
            in: ns,
            afterLineEnd: line.end,
            indent: indent,
            startNumber: num + 2,
            delimiter: delim
           ) {
            let tail = ns.substring(with: NSRange(location: cursor, length: line.end - cursor))
            return Edit(
                range: NSRange(location: cursor, length: renumbered.endUTF16 - cursor),
                replacement: insertion + tail + renumbered.replacementText,
                selectedRange: NSRange(location: cursorAfter, length: 0)
            )
        }

        return Edit(
            range: NSRange(location: cursor, length: 0),
            replacement: insertion,
            selectedRange: NSRange(location: cursorAfter, length: 0)
        )
    }

    /// Indents the current list item on `Tab` (1:1 `listIndentForTab`), or inserts 2 spaces inside a fenced code block.
    public static func indentForTab(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let ns = text as NSString
        let cursor = selection.location
        guard cursor >= 0, cursor <= ns.length else { return nil }

        if isInsideFencedCodeBlock(in: text, cursorUTF16: cursor) {
            return Edit(
                range: NSRange(location: cursor, length: 0),
                replacement: "  ",
                selectedRange: NSRange(location: cursor + 2, length: 0)
            )
        }

        let line = lineBounds(in: ns, at: cursor)
        guard let parsed = parseLineMarker(line.text) else { return nil }
        if case .blockquote = parsed.marker { return nil }

        let marker = parsed.marker
        let width = indentWidth(marker.indent)
        var previousChild: ListMarker?

        for above in listMarkersAbove(in: ns, lineStart: line.start) {
            let aboveWidth = indentWidth(above.marker.indent)
            if aboveWidth < width { break }
            if aboveWidth > width {
                if previousChild == nil || aboveWidth < indentWidth(previousChild!.indent) {
                    previousChild = above.marker
                }
                continue
            }
            let targetIndent = previousChild?.indent
                ?? (above.marker.indent + String(repeating: " ", count: max(2, above.contentColumn - aboveWidth)))
            let (replacedNumLen, newNumText): (Int, String)
            if case .ordered(_, let numText, let delim, _) = marker {
                if case .ordered(_, let prevNum, let prevDelim, _) = previousChild, prevDelim == delim {
                    replacedNumLen = (numText as NSString).length
                    newNumText = nextOrderedNumberText(prevNum)
                } else {
                    replacedNumLen = (numText as NSString).length
                    newNumText = "1"
                }
            } else {
                replacedNumLen = 0
                newNumText = ""
            }
            let replacedEnd = line.start + (marker.indent as NSString).length + replacedNumLen
            let replacement = targetIndent + newNumText
            let replacementLen = (replacement as NSString).length
            let cursorAfter = cursor < replacedEnd
                ? line.start + (targetIndent as NSString).length
                : cursor - replacedEnd + line.start + replacementLen
            return Edit(
                range: NSRange(location: line.start, length: replacedEnd - line.start),
                replacement: replacement,
                selectedRange: NSRange(location: cursorAfter, length: 0)
            )
        }

        return Edit(
            range: NSRange(location: line.start, length: 0),
            replacement: "  ",
            selectedRange: NSRange(location: cursor + 2, length: 0)
        )
    }

    /// Outdents the current list item on `Shift+Tab` (1:1 `listOutdentForTab`).
    public static func outdentForShiftTab(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let ns = text as NSString
        let cursor = selection.location
        guard cursor >= 0, cursor <= ns.length else { return nil }

        let line = lineBounds(in: ns, at: cursor)
        guard let parsed = parseLineMarker(line.text), !parsed.marker.indent.isEmpty else { return nil }
        let marker = parsed.marker
        let parent = parentMarker(in: ns, lineStart: line.start, marker: marker)

        let targetIndent: String
        if let p = parent {
            targetIndent = p.indent
        } else if marker.indent.hasPrefix("\t") {
            targetIndent = String(marker.indent.dropFirst(1))
        } else if marker.indent.hasPrefix("  ") {
            targetIndent = String(marker.indent.dropFirst(2))
        } else if marker.indent.hasPrefix(" ") {
            targetIndent = String(marker.indent.dropFirst(1))
        } else {
            return nil
        }

        var replacedNumLen = 0
        var newNumText = ""
        var parentOrderedInfo: (indent: String, nextStart: Int, delim: Character)? = nil

        if case .ordered(_, let numText, let delim, _) = marker,
           case .ordered(let pIndent, let pNum, let pDelim, _) = parent,
           pDelim == delim, let pInt = Int(pNum) {
            replacedNumLen = (numText as NSString).length
            newNumText = nextOrderedNumberText(pNum)
            parentOrderedInfo = (pIndent, pInt + 2, pDelim)
        }

        let replacedEnd = line.start + (marker.indent as NSString).length + replacedNumLen
        let replacement = targetIndent + newNumText
        let replacementLen = (replacement as NSString).length
        let cursorAfter = cursor < replacedEnd
            ? line.start + (targetIndent as NSString).length
            : cursor - replacedEnd + line.start + replacementLen

        if let info = parentOrderedInfo,
           let renumbered = renumberFollowingOrderedItems(
            in: ns,
            afterLineEnd: line.end,
            indent: info.indent,
            startNumber: info.nextStart,
            delimiter: info.delim
           ) {
            let tail = ns.substring(with: NSRange(location: replacedEnd, length: line.end - replacedEnd))
            return Edit(
                range: NSRange(location: line.start, length: renumbered.endUTF16 - line.start),
                replacement: replacement + tail + renumbered.replacementText,
                selectedRange: NSRange(location: cursorAfter, length: 0)
            )
        }

        return Edit(
            range: NSRange(location: line.start, length: replacedEnd - line.start),
            replacement: replacement,
            selectedRange: NSRange(location: cursorAfter, length: 0)
        )
    }

    // MARK: - Inline Markdown Shortcuts & Delimiter Auto-Surround

    /// Exact surround delimiter pairs matching T3 Code `ComposerPromptEditorTiptap.tsx:252-264`.
    public static let surroundPairs: [String: String] = [
        "(": ")",
        "[": "]",
        "{": "}",
        "'": "'",
        "\"": "\"",
        "“": "”",
        "`": "`",
        "<": ">",
        "«": "»",
        "*": "*",
        "_": "_",
        "~": "~",
    ]

    /// Toggles inline Markdown delimiters around `selection` (`⌘B` -> `**`, `⌘I` -> `*`, `⌘E` -> `` ` ``, `⇧⌘X` -> `~~`).
    public static func toggleInlineWrap(
        in text: String,
        selection: NSRange,
        marker: String
    ) -> Edit {
        let ns = text as NSString
        let loc = max(0, min(ns.length, selection.location))
        let len = max(0, min(ns.length - loc, selection.length))
        let mLen = (marker as NSString).length

        if len == 0 {
            let replacement = marker + marker
            return Edit(
                range: NSRange(location: loc, length: 0),
                replacement: replacement,
                selectedRange: NSRange(location: loc + mLen, length: 0)
            )
        }

        let selected = ns.substring(with: NSRange(location: loc, length: len))
        // Unwrap if selection itself includes the surrounding markers
        if selected.hasPrefix(marker) && selected.hasSuffix(marker) && len >= mLen * 2 {
            let inner = ns.substring(with: NSRange(location: loc + mLen, length: len - mLen * 2))
            return Edit(
                range: NSRange(location: loc, length: len),
                replacement: inner,
                selectedRange: NSRange(location: loc, length: (inner as NSString).length)
            )
        }
        // Unwrap if markers immediately wrap outside the selection
        if loc >= mLen && loc + len + mLen <= ns.length {
            let before = ns.substring(with: NSRange(location: loc - mLen, length: mLen))
            let after = ns.substring(with: NSRange(location: loc + len, length: mLen))
            if before == marker && after == marker {
                return Edit(
                    range: NSRange(location: loc - mLen, length: len + mLen * 2),
                    replacement: selected,
                    selectedRange: NSRange(location: loc - mLen, length: len)
                )
            }
        }

        let wrapped = marker + selected + marker
        return Edit(
            range: NSRange(location: loc, length: len),
            replacement: wrapped,
            selectedRange: NSRange(location: loc + mLen, length: len)
        )
    }

    /// Wraps a non-empty selection when typing a surround delimiter (`(`, `[`, `{`, `` ` ``, `*`, `_`, `~`, `"`, `'`).
    public static func surroundSelection(
        in text: String,
        selection: NSRange,
        typedCharacter: String
    ) -> Edit? {
        guard selection.length > 0, let closing = surroundPairs[typedCharacter] else { return nil }
        let ns = text as NSString
        let loc = max(0, min(ns.length, selection.location))
        let len = max(0, min(ns.length - loc, selection.length))
        let selected = ns.substring(with: NSRange(location: loc, length: len))
        let openLen = (typedCharacter as NSString).length
        return Edit(
            range: NSRange(location: loc, length: len),
            replacement: typedCharacter + selected + closing,
            selectedRange: NSRange(location: loc + openLen, length: len)
        )
    }

    // MARK: - Live Visual Markdown Highlight Scanner

    /// Produces non-destructive UTF-16 visual highlight spans for `ComposerTextView`'s `NSLayoutManager`.
    public static func styleSpans(in text: String) -> [StyleSpan] {
        let ns = text as NSString
        let totalLen = ns.length
        guard totalLen > 0 else { return [] }

        var spans: [StyleSpan] = []
        var openFence: (char: Character, len: Int)? = nil
        var lineStart = 0

        while lineStart <= totalLen {
            var lineEnd = lineStart
            while lineEnd < totalLen && ns.character(at: lineEnd) != 0x0A {
                lineEnd += 1
            }
            let lineLen = lineEnd - lineStart
            let lineRange = NSRange(location: lineStart, length: lineLen)
            let line = ns.substring(with: lineRange)

            if let fence = parseFenceLine(line, lineRange: lineRange) {
                if let open = openFence {
                    if fence.markerChar == open.char && fence.markerLength >= open.len && fence.infoString.isEmpty {
                        spans.append(StyleSpan(kind: .codeFence, range: lineRange))
                        openFence = nil
                    } else if lineLen > 0 {
                        spans.append(StyleSpan(kind: .codeBlock, range: lineRange))
                    }
                } else {
                    spans.append(StyleSpan(kind: .codeFence, range: lineRange))
                    openFence = (fence.markerChar, fence.markerLength)
                }
            } else if openFence != nil {
                if lineLen > 0 {
                    spans.append(StyleSpan(kind: .codeBlock, range: lineRange))
                }
            } else if lineLen > 0 {
                scanNormalLine(line, lineStartUTF16: lineStart, into: &spans)
            }

            if lineEnd >= totalLen { break }
            lineStart = lineEnd + 1
        }

        return spans
    }

    private static func scanNormalLine(_ line: String, lineStartUTF16: Int, into spans: inout [StyleSpan]) {
        let lineNS = line as NSString
        let lineLen = lineNS.length

        // Horizontal rule: --- / *** / ___
        if firstMatch(#"^[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*$"#, in: line) != nil {
            spans.append(StyleSpan(kind: .horizontalRule, range: NSRange(location: lineStartUTF16, length: lineLen)))
            return
        }

        // Heading: `# ` through `###### `
        if let m = firstMatch(#"^[ \t]*(#{1,6})([ \t]+)(.+)$"#, in: line) {
            let hashesRange = m.range(at: 1)
            let contentRange = m.range(at: 3)
            let markerLen = hashesRange.location + hashesRange.length + m.range(at: 2).length
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16, length: markerLen)))
            spans.append(StyleSpan(
                kind: .heading(level: hashesRange.length),
                range: NSRange(location: lineStartUTF16 + contentRange.location, length: contentRange.length)
            ))
            scanInline(line, lineStartUTF16: lineStartUTF16, startOffset: contentRange.location, into: &spans)
            return
        }

        // Blockquote: `> ...`
        if let m = firstMatch(#"^([ \t]*>[ \t]?)(.*)$"#, in: line) {
            let markerRange = m.range(at: 1)
            let bodyRange = m.range(at: 2)
            spans.append(StyleSpan(kind: .blockquoteMarker, range: NSRange(location: lineStartUTF16 + markerRange.location, length: markerRange.length)))
            if bodyRange.length > 0 {
                spans.append(StyleSpan(kind: .blockquote, range: NSRange(location: lineStartUTF16 + bodyRange.location, length: bodyRange.length)))
                scanInline(line, lineStartUTF16: lineStartUTF16, startOffset: bodyRange.location, into: &spans)
            }
            return
        }

        // Task list: `- [x] ` / `- [ ] `
        if let m = firstMatch(#"^([ \t]*-[ \t]+\[([ xX])\][ \t]+)"#, in: line) {
            let fullMarker = m.range(at: 1)
            let stateRange = m.range(at: 2)
            let checked = lineNS.substring(with: stateRange).lowercased() == "x"
            spans.append(StyleSpan(
                kind: checked ? .taskChecked : .taskUnchecked,
                range: NSRange(location: lineStartUTF16 + fullMarker.location, length: fullMarker.length)
            ))
            scanInline(line, lineStartUTF16: lineStartUTF16, startOffset: fullMarker.location + fullMarker.length, into: &spans)
            return
        }

        // Bullet or ordered list marker
        if let m = firstMatch(#"^([ \t]*(?:\d+[.)]|[-*+])[ \t]+)"#, in: line) {
            let markerRange = m.range(at: 1)
            spans.append(StyleSpan(kind: .listMarker, range: NSRange(location: lineStartUTF16 + markerRange.location, length: markerRange.length)))
            scanInline(line, lineStartUTF16: lineStartUTF16, startOffset: markerRange.location + markerRange.length, into: &spans)
            return
        }

        scanInline(line, lineStartUTF16: lineStartUTF16, startOffset: 0, into: &spans)
    }

    private static func scanInline(_ line: String, lineStartUTF16: Int, startOffset: Int, into spans: inout [StyleSpan]) {
        let ns = line as NSString
        let len = ns.length
        guard startOffset < len else { return }
        let searchRange = NSRange(location: startOffset, length: len - startOffset)

        // Track inline code ranges so bold/italic markers inside `code` stay literal.
        var codeRanges: [NSRange] = []
        for m in allMatches(#"(`+)([^`\n]+?)\1"#, in: line, range: searchRange) {
            let full = m.range(at: 0)
            let tickLen = m.range(at: 1).length
            let inner = m.range(at: 2)
            codeRanges.append(full)
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location, length: tickLen)))
            spans.append(StyleSpan(kind: .inlineCode, range: NSRange(location: lineStartUTF16 + inner.location, length: inner.length)))
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location + full.length - tickLen, length: tickLen)))
        }

        func overlapsCode(_ r: NSRange) -> Bool {
            codeRanges.contains { NSIntersectionRange($0, r).length > 0 }
        }

        // Bold: `**text**` or `__text__`
        for m in allMatches(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#, in: line, range: searchRange) {
            let full = m.range(at: 0)
            guard !overlapsCode(full) else { continue }
            let dLen = m.range(at: 1).length
            let inner = m.range(at: 2)
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location, length: dLen)))
            spans.append(StyleSpan(kind: .bold, range: NSRange(location: lineStartUTF16 + inner.location, length: inner.length)))
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location + full.length - dLen, length: dLen)))
        }

        // Strikethrough: `~~text~~`
        for m in allMatches(#"(~~)(?=\S)(.+?)(?<=\S)\1"#, in: line, range: searchRange) {
            let full = m.range(at: 0)
            guard !overlapsCode(full) else { continue }
            let dLen = m.range(at: 1).length
            let inner = m.range(at: 2)
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location, length: dLen)))
            spans.append(StyleSpan(kind: .strikethrough, range: NSRange(location: lineStartUTF16 + inner.location, length: inner.length)))
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location + full.length - dLen, length: dLen)))
        }

        // Italic: `*text*` (single asterisk not adjacent to another asterisk)
        for m in allMatches(#"(?<!\*)\*(?!\*|\s)(.+?)(?<!\s|\*)\*(?!\*)"#, in: line, range: searchRange) {
            let full = m.range(at: 0)
            guard !overlapsCode(full) else { continue }
            let inner = m.range(at: 1)
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location, length: 1)))
            spans.append(StyleSpan(kind: .italic, range: NSRange(location: lineStartUTF16 + inner.location, length: inner.length)))
            spans.append(StyleSpan(kind: .syntaxDim, range: NSRange(location: lineStartUTF16 + full.location + full.length - 1, length: 1)))
        }
    }

    // MARK: - Regex & String Utilities

    private static func leadingWhitespace(of line: String) -> String {
        var out = ""
        for ch in line {
            if ch == " " || ch == "\t" { out.append(ch) }
            else { break }
        }
        return out
    }

    private static let regexCache = NSCache<NSString, NSRegularExpression>()

    private static func cachedRegex(_ pattern: String) -> NSRegularExpression? {
        if let hit = regexCache.object(forKey: pattern as NSString) {
            return hit
        }
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        regexCache.setObject(re, forKey: pattern as NSString)
        return re
    }

    private static func firstMatch(_ pattern: String, in str: String) -> NSTextCheckingResult? {
        guard let re = cachedRegex(pattern) else { return nil }
        let ns = str as NSString
        return re.firstMatch(in: str, options: [], range: NSRange(location: 0, length: ns.length))
    }

    private static func allMatches(_ pattern: String, in str: String, range: NSRange) -> [NSTextCheckingResult] {
        guard let re = cachedRegex(pattern) else { return [] }
        return re.matches(in: str, options: [], range: range)
    }
}
