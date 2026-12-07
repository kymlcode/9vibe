import AppKit
import SwiftUI
import VibeTransport
import WorkbenchCore

struct TimelineEntryView: View, Equatable {
    let entry: TimelineEntry
    var activeHighlight: ActiveCitationHighlight? = nil
    /// T3 `revertTurnCount` is defined only when the provider supports conversation rollback: no button otherwise.
    var showEditUserMessage: Bool = false
    /// T3 `RevertUserMessageButton` is disabled while the thread is working or reverting a checkpoint.
    var canEditUserMessage: Bool = false
    var fallbackTurnStart: Date? = nil
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }
    var onEditUserMessage: ((_ entryID: String, _ text: String) -> Void)? = nil

    static func == (lhs: TimelineEntryView, rhs: TimelineEntryView) -> Bool {
        lhs.entry == rhs.entry
            && lhs.activeHighlight == rhs.activeHighlight
            && lhs.showEditUserMessage == rhs.showEditUserMessage
            && lhs.canEditUserMessage == rhs.canEditUserMessage
            && lhs.fallbackTurnStart == rhs.fallbackTurnStart
    }

    var body: some View {
        switch entry {
        case .message(let item):
            switch item.role {
            case .user:
                UserBubble(
                    entryID: entry.id,
                    text: item.text,
                    timestamp: item.timestamp,
                    activeHighlight: activeHighlight,
                    canEdit: canEditUserMessage,
                    onSelectionChanged: onSelectionChanged,
                    onEdit: showEditUserMessage
                        // Elements picked in the browser cannot be put back as chips; editing starts from the written text.
                        ? onEditUserMessage.map { handler in { handler(entry.id, ElementNote.displayParts(of: item.text).body) } }
                        : nil
                )
            case .assistant:
                AssistantMessage(
                    entryID: entry.id,
                    text: item.text,
                    timestamp: item.timestamp,
                    activeHighlight: activeHighlight,
                    onSelectionChanged: onSelectionChanged
                )
            case .thinking:
                ThinkingBlock(entryID: entry.id, text: item.text, timestamp: item.timestamp, onSelectionChanged: onSelectionChanged)
            case .terminal:
                TerminalTextBlock(
                    entryID: entry.id,
                    title: item.title,
                    text: item.text,
                    activeHighlight: activeHighlight,
                    onSelectionChanged: onSelectionChanged
                )
            case .tool:
                ToolGroup(items: [item])
            }
        case .tools(let items):
            ToolGroup(items: items)
        case .workLog(let group):
            WorkLogGroupView(group: group, fallbackTurnStart: fallbackTurnStart)
        case .plan(let plan):
            ProposedPlanCardView(plan: plan, onSelectionChanged: onSelectionChanged)
        }
    }
}

/// T3 Code `ACTIONS_REVEAL_CLASS_NAME`: `opacity-0 transition-opacity duration-200 group-hover:opacity-100`
/// (Tailwind's default `cubic-bezier(0.4, 0, 0.2, 1)` timing).
private let timelineActionsReveal = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.2)

/// T3 Code `MessageCopyButton` keeps its check icon for `ANCHORED_COPY_TOAST_TIMEOUT_MS` (1000 ms) and is
/// disabled meanwhile.
private let messageCopiedTimeout: TimeInterval = 1.0

/// T3 Code user message row (`TimelineUserMessageRow.tsx`): a full-width `group flex flex-col items-end gap-1`
/// holding the right-aligned `max-w-[80%]` bubble and, beneath it, the action row (timestamp, Edit from here, Copy)
/// that is always laid out and only fades with `group-hover:opacity-100`.
struct UserBubble: View {
    var entryID: String = ""
    let text: String
    var pending = false
    var timestamp: Double? = nil
    var activeHighlight: ActiveCitationHighlight? = nil
    var canEdit: Bool = false
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }
    var onEdit: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    @State private var copied = false
    @State private var copyResetWork: DispatchWorkItem?

    /// `group-hover:opacity-100` / `focus-within:opacity-100` (the copy button keeps the row while it shows ✓).
    private var actionsRevealed: Bool { hovered || copied }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 4) {
                bubble
                if pending {
                    Text("Sent, waiting for the agent…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.trailing, 4)
                } else {
                    actionRow
                }
            }
            .frame(maxWidth: 586, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Hover is tracked on the whole stable row (bubble + gap + action row + empty lane), never on the
        // fading action row itself, so revealing/hiding the actions can never flip the hover state.
        .t3GroupHover { inside in
            if hovered != inside { hovered = inside }
        }
    }

    /// The written text and the browser elements' notes; the elements' details went to the agent and are not shown.
    private var parts: (body: String, elements: [String]) { ElementNote.displayParts(of: text) }

    private var bubble: some View {
        let parts = parts
        return VStack(alignment: .trailing, spacing: 6) {
            if !parts.body.isEmpty || parts.elements.isEmpty {
                bubbleText(parts.body)
            }
            if !parts.elements.isEmpty {
                VStack(alignment: .trailing, spacing: 4) {
                    ForEach(Array(parts.elements.enumerated()), id: \.offset) { _, label in
                        Label {
                            Text(verbatim: label).lineLimit(2)
                        } icon: {
                            Image(systemName: "cursorarrow.rays")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .t3Tooltip("Element picked in the browser")
                    }
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(
            WorkbenchTheme.userBubble(for: colorScheme).opacity(pending ? 0.55 : 1.0),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .foregroundStyle(pending ? .secondary : .primary)
    }

    @ViewBuilder
    private func bubbleText(_ text: String) -> some View {
        Group {
            if entryID.isEmpty || pending {
                Text(text)
                    .font(.system(size: 13.5))
                    .lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SelectableMessageTextView(
                    entryID: entryID,
                    blockIndex: 0,
                    rawText: text,
                    isCode: false,
                    secondary: pending,
                    fitContentWidth: true,
                    activeHighlight: activeHighlight,
                    onSelectionChanged: onSelectionChanged
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// `flex items-center justify-end gap-x-2` → timestamp, then `flex items-center gap-0.5` → Edit, Copy.
    private var actionRow: some View {
        HStack(spacing: 8) {
            TimelineRowTimestampView(epochMs: timestamp, tooltipEnabled: actionsRevealed)
            HStack(spacing: 2) {
                if let onEdit {
                    TimelineGhostIconButton(
                        lucideIcon: .pencil,
                        tooltip: "Edit from here",
                        revealed: actionsRevealed,
                        action: onEdit
                    )
                    .disabled(!canEdit)
                }
                TimelineGhostIconButton(
                    lucideIcon: copied ? .check : .copy,
                    tooltip: "Copy message",
                    revealed: actionsRevealed,
                    tint: copied ? Color.accentColor : nil,
                    action: copyMessage
                )
                .disabled(copied)
            }
        }
        .padding(.trailing, 4)
        .opacity(actionsRevealed ? 1 : 0)
        .allowsHitTesting(actionsRevealed)
        .animation(timelineActionsReveal, value: actionsRevealed)
    }

    private func copyMessage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        copyResetWork?.cancel()
        let work = DispatchWorkItem { copied = false }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + messageCopiedTimeout, execute: work)
    }
}

/// T3 Code `Button size="xs" variant="ghost"` with a `size-3` (`12x12pt`) Lucide icon: transparent until the button
/// itself is hovered (accent fill), muted when disabled, with the shared tooltip + pointer cursor only while revealed.
struct TimelineGhostIconButton: View {
    var lucideIcon: T3LucideIcon? = nil
    var systemImage: String = ""
    let tooltip: LocalizedStringKey
    var revealed: Bool = true
    var tint: Color? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var buttonHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if let lucideIcon {
                    T3LucideIconView(icon: lucideIcon, size: 12, strokeWidth: 2.0)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .medium))
                }
            }
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(isEnabled ? (buttonHovered ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary) : HierarchicalShapeStyle.quaternary))
            .frame(width: 24, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(buttonHovered && isEnabled ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { buttonHovered = $0 }
        .onChange(of: revealed) { _, isRevealed in
            if !isRevealed { buttonHovered = false }
        }
        .t3PointerCursor(enabled: revealed && isEnabled)
        .t3Tooltip(tooltip, enabled: revealed)
    }
}

/// T3 Code assistant message: unified single-surface rich Markdown (headings, lists, blockquotes, inline code,
/// AND fenced code cards with Copy buttons) inside ONE `SelectableMessageTextView` so drag selection never breaks across blocks!
struct AssistantMessage: View {
    var entryID: String = ""
    let text: String
    var timestamp: Double? = nil
    var activeHighlight: ActiveCitationHighlight? = nil
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }
    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        let revealed = hovered || copied
        return VStack(alignment: .leading, spacing: 6) {
            SelectableMessageTextView(
                entryID: entryID,
                blockIndex: 0,
                rawText: text,
                isCode: false,
                unifiedRichMarkdown: true,
                activeHighlight: activeHighlight,
                onSelectionChanged: onSelectionChanged
            )
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        if copied {
                            Text("Copied").font(.caption2)
                        }
                    }
                    .foregroundStyle(copied ? .green : .secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                .t3Tooltip(copied ? "Copied" : "Copy response", enabled: revealed)

                TimelineRowTimestampView(epochMs: timestamp, tooltipEnabled: revealed)
            }
            .opacity(revealed ? 1 : 0)
            .allowsHitTesting(revealed)
            .animation(timelineActionsReveal, value: revealed)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .t3GroupHover { inside in
            if hovered != inside { hovered = inside }
        }
    }
}

/// Main-thread `NSCache` for parsed markdown blocks and styled `NSAttributedString`s so scrolling
/// never re-parses Markdown or reallocates attributed strings per frame.
@MainActor
final class MarkdownRenderCache {
    static let shared = MarkdownRenderCache()

    private final class BlocksBox {
        let blocks: [MarkdownBlocks.Block]
        init(_ blocks: [MarkdownBlocks.Block]) { self.blocks = blocks }
    }

    private final class RichMessageBox {
        let rendered: RichRenderedMessage
        init(_ rendered: RichRenderedMessage) { self.rendered = rendered }
    }

    private let blocksCache = NSCache<NSString, BlocksBox>()
    private let attrCache = NSCache<NSString, NSAttributedString>()
    private let richCache = NSCache<NSString, RichMessageBox>()

    private init() {
        blocksCache.countLimit = 400
        attrCache.countLimit = 800
        richCache.countLimit = 600
    }

    func blocks(for text: String) -> [MarkdownBlocks.Block] {
        let key = text as NSString
        if let hit = blocksCache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = MarkdownBlocks.split(text)
        blocksCache.setObject(BlocksBox(parsed), forKey: key)
        return parsed
    }

    func attributed(for text: String, isCode: Bool, secondary: Bool = false) -> NSAttributedString {
        let key = "\(isCode ? "1" : "0")|\(secondary ? "1" : "0")|\(text)" as NSString
        if let hit = attrCache.object(forKey: key) {
            return hit
        }
        let rendered = MarkdownBlocks.nsAttributed(text, isCode: isCode, secondary: secondary)
        attrCache.setObject(rendered, forKey: key)
        return rendered
    }

    func richMessage(for text: String, secondary: Bool = false) -> RichRenderedMessage {
        let key = "\(secondary ? "1" : "0")|\(text)" as NSString
        if let hit = richCache.object(forKey: key) {
            return hit.rendered
        }
        let rendered = MarkdownBlocks.richRendered(text, secondary: secondary)
        richCache.setObject(RichMessageBox(rendered), forKey: key)
        return rendered
    }
}

enum MarkdownBlocks {
    enum Block: Equatable {
        case text(String)
        case code(language: String?, code: String)
    }

    static func split(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var buffer: [String] = []
        var inCode = false
        var language: String?
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    blocks.append(.code(language: language, code: buffer.joined(separator: "\n")))
                    buffer = []
                    inCode = false
                } else {
                    let pending = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !pending.isEmpty { blocks.append(.text(pending)) }
                    buffer = []
                    let lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = lang.isEmpty ? nil : lang
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }
        let rest = buffer.joined(separator: "\n")
        if inCode {
            blocks.append(.code(language: language, code: rest))
        } else if !rest.trimmingCharacters(in: .newlines).isEmpty {
            blocks.append(.text(rest.trimmingCharacters(in: .newlines)))
        }
        return blocks
    }

    static func attributed(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
    }

    /// Produces a clean, AppKit-native `NSAttributedString` preserving bold/italic/inline-code/links
    /// with crisp line spacing for `SelectableMessageTextView`.
    static func nsAttributed(_ s: String, isCode: Bool, secondary: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isCode ? 2.5 : 3.5
        paragraph.minimumLineHeight = isCode ? 16.5 : 19.0
        paragraph.lineBreakMode = .byWordWrapping

        if isCode {
            return NSAttributedString(string: s, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .paragraphStyle: paragraph,
            ])
        }

        let baseFont = NSFont.systemFont(ofSize: 13.5)
        let baseColor = secondary ? NSColor.secondaryLabelColor : NSColor.labelColor
        let parsed = attributed(s)
        let mutable = NSMutableAttributedString(parsed)
        let full = NSRange(location: 0, length: mutable.length)

        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            var next: [NSAttributedString.Key: Any] = [
                .foregroundColor: baseColor,
                .paragraphStyle: paragraph,
            ]
            if let inlineIntent = attrs[NSAttributedString.Key("NSInlinePresentationIntent")] as? Int {
                let intent = InlinePresentationIntent(rawValue: UInt(inlineIntent))
                if intent.contains(.code) {
                    next[.font] = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
                    next[.t3InlineCode] = true
                } else if intent.contains(.stronglyEmphasized) && intent.contains(.emphasized) {
                    next[.font] = NSFontManager.shared.convert(NSFont.boldSystemFont(ofSize: 13.5), toHaveTrait: .italicFontMask)
                } else if intent.contains(.stronglyEmphasized) {
                    next[.font] = NSFont.boldSystemFont(ofSize: 13.5)
                } else if intent.contains(.emphasized) {
                    next[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                } else if intent.contains(.strikethrough) {
                    next[.font] = baseFont
                    next[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                } else {
                    next[.font] = baseFont
                }
            } else {
                next[.font] = baseFont
            }
            if let link = attrs[.link] {
                next[.link] = link
                next[.foregroundColor] = NSColor.linkColor
                next[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            mutable.setAttributes(next, range: range)
        }
        return mutable
    }

    /// Builds a single unified `RichRenderedMessage` containing headings, lists, blockquotes, inline code, links,
    /// AND fenced code blocks (drawn with rounded card chrome + header + Copy buttons by `RichMessageLayoutManager`)
    /// so dragging to select text NEVER breaks across differently formatted blocks!
    static func richRendered(_ raw: String, secondary: Bool = false) -> RichRenderedMessage {
        let blocks = split(raw)
        let result = NSMutableAttributedString()
        var codeMetas: [RichCodeBlockMeta] = []
        let baseColor = secondary ? NSColor.secondaryLabelColor : NSColor.labelColor

        func appendNewlineIfNeeded() {
            if result.length > 0 && !(result.string.hasSuffix("\n")) {
                let nlPara = NSMutableParagraphStyle()
                nlPara.minimumLineHeight = 18
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 13.5),
                    .foregroundColor: baseColor,
                    .paragraphStyle: nlPara,
                ]))
            }
        }

        for block in blocks {
            switch block {
            case .text(let prose):
                let lines = prose.components(separatedBy: "\n")
                for (lineIdx, line) in lines.enumerated() {
                    if result.length > 0 && lineIdx == 0 {
                        appendNewlineIfNeeded()
                    } else if lineIdx > 0 {
                        result.append(NSAttributedString(string: "\n"))
                    }
                    result.append(styledProseLine(line, baseColor: baseColor, isFirstInMessage: result.length == 0))
                }

            case .code(let language, let code):
                appendNewlineIfNeeded()
                let safeCode = code.isEmpty ? " " : code
                let codeLines = safeCode.components(separatedBy: "\n")
                let startLoc = result.length
                let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                let codeIdx = codeMetas.count

                for (idx, cLine) in codeLines.enumerated() {
                    let isFirst = (idx == 0)
                    let isLast = (idx == codeLines.count - 1)
                    let p = NSMutableParagraphStyle()
                    p.lineSpacing = 2.5
                    p.minimumLineHeight = 16.5
                    p.lineBreakMode = .byCharWrapping
                    p.firstLineHeadIndent = 12
                    p.headIndent = 12
                    p.tailIndent = -12
                    if isFirst {
                        // 8pt top margin + 26pt card header + 8pt top code padding = 42pt (34pt when at very top of message)
                        p.paragraphSpacingBefore = startLoc == 0 ? 34 : 42
                    }
                    if isLast {
                        // 10pt bottom code padding + 8pt spacing below card = 18pt
                        p.paragraphSpacing = 18
                    }
                    let textWithBreak = isLast ? cLine : (cLine + "\n")
                    let displayLine = textWithBreak.isEmpty ? " " : textWithBreak
                    result.append(NSAttributedString(string: displayLine, attributes: [
                        .font: codeFont,
                        .foregroundColor: baseColor,
                        .paragraphStyle: p,
                        .t3CodeBlockIndex: codeIdx,
                    ]))
                }
                let codeRange = NSRange(location: startLoc, length: max(1, result.length - startLoc))
                codeMetas.append(RichCodeBlockMeta(
                    index: codeIdx,
                    language: language,
                    rawCode: code,
                    characterRange: codeRange
                ))
            }
        }

        return RichRenderedMessage(attributedString: result, codeBlocks: codeMetas)
    }

    private static func styledProseLine(_ line: String, baseColor: NSColor, isFirstInMessage: Bool) -> NSAttributedString {
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        // Horizontal rule (`---`, `***`, `___`)
        if trimmed.count >= 3 && (trimmed.allSatisfy({ $0 == "-" }) || trimmed.allSatisfy({ $0 == "*" }) || trimmed.allSatisfy({ $0 == "_" })) {
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = 14
            p.maximumLineHeight = 14
            p.paragraphSpacingBefore = 4
            p.paragraphSpacing = 4
            return NSAttributedString(string: "\u{200B}", attributes: [
                .font: NSFont.systemFont(ofSize: 6),
                .foregroundColor: NSColor.clear,
                .paragraphStyle: p,
                .t3HorizontalRule: true,
            ])
        }

        // ATX Headings (`#` ... `######`)
        if trimmed.hasPrefix("#") {
            let hashes = trimmed.prefix { $0 == "#" }
            let rest = trimmed.dropFirst(hashes.count)
            if hashes.count <= 6, rest.first == " " {
                let headingBody = String(rest.dropFirst())
                let (fontSize, weight, spaceBefore, spaceAfter): (CGFloat, NSFont.Weight, CGFloat, CGFloat) = switch hashes.count {
                case 1: (17.5, .bold, isFirstInMessage ? 2 : 10, 4)
                case 2: (15.5, .bold, isFirstInMessage ? 2 : 8, 3)
                case 3: (14.5, .semibold, isFirstInMessage ? 1 : 6, 2)
                default: (13.5, .semibold, isFirstInMessage ? 1 : 5, 2)
                }
                let p = NSMutableParagraphStyle()
                p.lineSpacing = 3.0
                p.minimumLineHeight = fontSize + 5
                p.paragraphSpacingBefore = spaceBefore
                p.paragraphSpacing = spaceAfter
                p.lineBreakMode = .byWordWrapping
                return inlineMarkdownAttributed(headingBody, baseSize: fontSize, baseWeight: weight, baseColor: baseColor, paragraph: p)
            }
        }

        // Blockquotes (`> ...`)
        if trimmed.hasPrefix(">") {
            var content = String(trimmed.dropFirst())
            if content.hasPrefix(" ") { content.removeFirst() }
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3.0
            p.minimumLineHeight = 18.5
            p.firstLineHeadIndent = 14
            p.headIndent = 14
            p.lineBreakMode = .byWordWrapping
            let rendered = NSMutableAttributedString(attributedString: inlineMarkdownAttributed(
                content.isEmpty ? " " : content,
                baseSize: 13.5,
                baseWeight: .regular,
                baseColor: .secondaryLabelColor,
                paragraph: p
            ))
            rendered.addAttribute(.t3Blockquote, value: true, range: NSRange(location: 0, length: rendered.length))
            return rendered
        }

        // Unordered / Task / Ordered list items
        let leadingSpaces = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let indentLevel = CGFloat(min(6, leadingSpaces / 2))
        let baseIndent = indentLevel * 14

        if let listMatch = parseListPrefix(trimmed) {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3.0
            p.minimumLineHeight = 19.0
            p.firstLineHeadIndent = baseIndent
            p.headIndent = baseIndent + listMatch.hangingWidth
            p.paragraphSpacing = 2.0
            p.lineBreakMode = .byWordWrapping

            let out = NSMutableAttributedString()
            out.append(NSAttributedString(string: listMatch.displayPrefix, attributes: [
                .font: listMatch.prefixFont,
                .foregroundColor: listMatch.prefixColor,
                .paragraphStyle: p,
            ]))
            out.append(inlineMarkdownAttributed(
                listMatch.body,
                baseSize: 13.5,
                baseWeight: .regular,
                baseColor: listMatch.dimBody ? .secondaryLabelColor : baseColor,
                paragraph: p,
                strikethrough: listMatch.dimBody
            ))
            return out
        }

        // Markdown table row (`| ... |`) — render in clean monospaced font for column alignment
        if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count > 2 {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 2.0
            p.minimumLineHeight = 17.5
            p.lineBreakMode = .byWordWrapping
            return inlineMarkdownAttributed(line, baseSize: 12.0, baseWeight: .regular, baseColor: baseColor, paragraph: p, monospacedBase: true)
        }

        // Normal paragraph line
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3.5
        p.minimumLineHeight = 19.0
        p.lineBreakMode = .byWordWrapping
        if trimmed.isEmpty {
            p.minimumLineHeight = 9.0
            p.maximumLineHeight = 9.0
            return NSAttributedString(string: "", attributes: [
                .font: NSFont.systemFont(ofSize: 13.5),
                .foregroundColor: baseColor,
                .paragraphStyle: p,
            ])
        }
        return inlineMarkdownAttributed(line, baseSize: 13.5, baseWeight: .regular, baseColor: baseColor, paragraph: p)
    }

    private struct ListPrefixMatch {
        let displayPrefix: String
        let prefixFont: NSFont
        let prefixColor: NSColor
        let hangingWidth: CGFloat
        let body: String
        let dimBody: Bool
    }

    private static func parseListPrefix(_ trimmed: String) -> ListPrefixMatch? {
        for marker in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(marker) {
                let after = String(trimmed.dropFirst(2))
                if after.hasPrefix("[x] ") || after.hasPrefix("[X] ") {
                    return ListPrefixMatch(
                        displayPrefix: "☑ ",
                        prefixFont: NSFont.systemFont(ofSize: 13, weight: .semibold),
                        prefixColor: .systemGreen,
                        hangingWidth: 18,
                        body: String(after.dropFirst(4)),
                        dimBody: true
                    )
                }
                if after.hasPrefix("[ ] ") {
                    return ListPrefixMatch(
                        displayPrefix: "☐ ",
                        prefixFont: NSFont.systemFont(ofSize: 13, weight: .regular),
                        prefixColor: .secondaryLabelColor,
                        hangingWidth: 18,
                        body: String(after.dropFirst(4)),
                        dimBody: false
                    )
                }
                return ListPrefixMatch(
                    displayPrefix: "•  ",
                    prefixFont: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
                    prefixColor: .secondaryLabelColor,
                    hangingWidth: 15,
                    body: after,
                    dimBody: false
                )
            }
        }
        // Ordered list (`1. `, `2) `, etc.)
        let digits = trimmed.prefix { $0.isNumber }
        if !digits.isEmpty && digits.count <= 4 {
            let afterDigits = trimmed.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                let sep = afterDigits.first!
                return ListPrefixMatch(
                    displayPrefix: "\(digits)\(sep) ",
                    prefixFont: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .medium),
                    prefixColor: .secondaryLabelColor,
                    hangingWidth: CGFloat(digits.count * 8 + 12),
                    body: String(afterDigits.dropFirst(2)),
                    dimBody: false
                )
            }
        }
        return nil
    }

    private static func inlineMarkdownAttributed(
        _ s: String,
        baseSize: CGFloat,
        baseWeight: NSFont.Weight,
        baseColor: NSColor,
        paragraph: NSParagraphStyle,
        monospacedBase: Bool = false,
        strikethrough: Bool = false
    ) -> NSAttributedString {
        let baseFont = monospacedBase
            ? NSFont.monospacedSystemFont(ofSize: baseSize, weight: baseWeight)
            : NSFont.systemFont(ofSize: baseSize, weight: baseWeight)
        let boldFont = monospacedBase
            ? NSFont.monospacedSystemFont(ofSize: baseSize, weight: .bold)
            : NSFont.systemFont(ofSize: baseSize, weight: baseWeight == .bold ? .heavy : .semibold)

        let parsed = attributed(s)
        let mutable = NSMutableAttributedString(parsed)
        let full = NSRange(location: 0, length: mutable.length)

        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            var next: [NSAttributedString.Key: Any] = [
                .foregroundColor: baseColor,
                .paragraphStyle: paragraph,
            ]
            if strikethrough {
                next[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let inlineIntent = attrs[NSAttributedString.Key("NSInlinePresentationIntent")] as? Int {
                let intent = InlinePresentationIntent(rawValue: UInt(inlineIntent))
                if intent.contains(.code) {
                    next[.font] = NSFont.monospacedSystemFont(ofSize: max(11.5, baseSize - 1), weight: .regular)
                    next[.t3InlineCode] = true
                } else if intent.contains(.stronglyEmphasized) && intent.contains(.emphasized) {
                    next[.font] = NSFontManager.shared.convert(boldFont, toHaveTrait: .italicFontMask)
                } else if intent.contains(.stronglyEmphasized) {
                    next[.font] = boldFont
                } else if intent.contains(.emphasized) {
                    next[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                } else {
                    next[.font] = baseFont
                }
                if intent.contains(.strikethrough) {
                    next[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            } else {
                next[.font] = baseFont
            }
            if let link = attrs[.link] {
                next[.link] = link
                next[.foregroundColor] = NSColor.linkColor
                next[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            mutable.setAttributes(next, range: range)
        }
        return mutable
    }
}

struct CodeCard: View {
    var entryID: String = ""
    var blockIndex: Int = 0
    let language: String?
    let code: String
    var activeHighlight: ActiveCitationHighlight? = nil
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language ?? String(appLocalized: "code"))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(copied ? "Copied" : "Copy")
                            .font(.caption2)
                    }
                    .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
                .t3Tooltip(copied ? "Copied" : "Copy code")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)

            Divider().opacity(0.55)

            SelectableMessageTextView(
                entryID: entryID,
                blockIndex: blockIndex,
                rawText: code,
                isCode: true,
                activeHighlight: activeHighlight,
                onSelectionChanged: onSelectionChanged
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(11)
        }
        .background(
            (colorScheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.03)),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 0.9)
        )
    }
}

/// T3 Code minimal collapsible reasoning row.
struct ThinkingBlock: View {
    var entryID: String = ""
    let text: String
    var timestamp: Double? = nil
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    T3LucideIconView(icon: .brain, size: 14)
                        .foregroundStyle(.secondary.opacity(0.8))
                    Text("Thought")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    T3LucideIconView(icon: expanded ? .chevronDown : .chevronRight, size: 11)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 6)
                    TimelineRowTimestampView(epochMs: timestamp)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(expanded ? "Collapse thought process" : "Expand thought process")

            if expanded {
                SelectableMessageTextView(
                    entryID: entryID.isEmpty ? "thought" : entryID,
                    blockIndex: 0,
                    rawText: text,
                    isCode: false,
                    secondary: true,
                    unifiedRichMarkdown: true,
                    activeHighlight: nil,
                    onSelectionChanged: onSelectionChanged
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1.5)
                }
                .padding(.leading, 4)
                .padding(.top, 2)
            }
        }
    }
}

/// T3 Code minimal collapsible work-log row (clean inline toggle + left hairline indented list when expanded).
struct ToolGroup: View {
    let items: [TerminalSession.TranscriptItem]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    T3LucideIconView(icon: T3LucideIcon.forTool(items.first?.title), size: 14)
                        .foregroundStyle(.secondary.opacity(0.8))
                        .frame(width: 16)
                    Text(summary)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    T3LucideIconView(icon: expanded ? .chevronDown : .chevronRight, size: 11)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip(expanded ? "Collapse tool steps" : "Expand tool steps")

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in ToolStep(item: item) }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1.5)
                }
                .padding(.leading, 6)
                .padding(.top, 2)
            }
        }
    }

    private var groupSymbol: String {
        let lower = (items.first?.title ?? "").lowercased()
        if lower.contains("read") || lower.contains("view") { return "doc.text" }
        if lower.contains("edit") || lower.contains("write") { return "pencil" }
        if lower.contains("bash") || lower.contains("run") || lower.contains("shell") { return "terminal" }
        if lower.contains("search") || lower.contains("grep") || lower.contains("glob") { return "magnifyingglass" }
        return "wrench.and.screwdriver"
    }

    private var summary: String {
        let names = items.compactMap(\.title)
        let unique = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let label = unique.prefix(4).joined(separator: ", ")
        return items.count == 1
            ? "\(label.isEmpty ? "Tool" : label): \(items[0].text.prefix(80))"
            : String(appLocalized: "\(items.count) steps · \(label)")
    }
}

struct ToolStep: View {
    let item: TerminalSession.TranscriptItem
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: item.title ?? String(appLocalized: "tool"))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.85))
                Text(item.text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(showDetail ? nil : 2)
                    .textSelection(.enabled)
            }
            if let detail = item.detail, !detail.isEmpty {
                Button(showDetail ? "Hide output" : "Show output") { showDetail.toggle() }
                    .buttonStyle(.link)
                    .font(.caption2)
                    .t3Tooltip(showDetail ? "Hide tool output" : "Show full tool output")
                if showDetail {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}

struct TerminalTextBlock: View {
    var entryID: String = ""
    let title: String?
    let text: String
    var activeHighlight: ActiveCitationHighlight? = nil
    var onSelectionChanged: (ActiveTextSelection?) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            if entryID.isEmpty {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            } else {
                SelectableMessageTextView(
                    entryID: entryID,
                    blockIndex: 0,
                    rawText: text,
                    isCode: true,
                    activeHighlight: activeHighlight,
                    onSelectionChanged: onSelectionChanged
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
