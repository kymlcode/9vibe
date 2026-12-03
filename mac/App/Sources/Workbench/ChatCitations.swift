import AppKit
import SwiftUI
import WorkbenchCore

// MARK: - Citation Data Models (1:1 T3 Code AssistantCitation)

/// One quoted passage from a timeline message, with optional user annotation comment.
struct ChatCitation: Identifiable, Equatable, Hashable {
    let id: UUID
    let entryID: String
    let blockIndex: Int
    let quotedText: String
    let prefixContext: String
    let suffixContext: String
    let rangeLocation: Int
    let rangeLength: Int
    var comment: String

    init(
        id: UUID = UUID(),
        entryID: String,
        blockIndex: Int,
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

    /// Short label shown inside the composer citation chip (`AssistantCitationChip`).
    var chipLabel: String {
        let flatQuote = quotedText.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortQuote = flatQuote.count > 44 ? String(flatQuote.prefix(44)) + "…" : flatQuote
        let trimmedComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedComment.isEmpty {
            return "“\(shortQuote)”"
        }
        let flatComment = trimmedComment.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let shortComment = flatComment.count > 40 ? String(flatComment.prefix(40)) + "…" : flatComment
        return "\(shortComment) · “\(shortQuote)”"
    }

    /// Serializes multiple citations + composer text into a clean structured prompt for any AI CLI.
    static func composePrompt(citations: [ChatCitation], body: String) -> String {
        guard !citations.isEmpty else { return body }
        var sections: [String] = []
        for (idx, c) in citations.enumerated() {
            let quotedLines = c.quotedText
                .components(separatedBy: .newlines)
                .map { "> \($0)" }
                .joined(separator: "\n")
            let header = citations.count > 1 ? "[Citation \(idx + 1)]" : "[Citation]"
            let trimmedComment = c.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedComment.isEmpty {
                sections.append("\(header)\n\(quotedLines)")
            } else {
                sections.append("\(header)\n\(quotedLines)\nNote: \(trimmedComment)")
            }
        }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            sections.append(trimmedBody)
        }
        return sections.joined(separator: "\n\n")
    }
}

/// Active selection detected in a chat message, used to float the "Cite / 引用" button near the selected text.
struct ActiveTextSelection: Equatable {
    let entryID: String
    let blockIndex: Int
    let quotedText: String
    let prefixContext: String
    let suffixContext: String
    let rangeLocation: Int
    let rangeLength: Int
    /// Window coordinates (AppKit bottom-left origin) of the end of the selection.
    let selectionWindowRect: CGRect
    /// Window coordinates (AppKit bottom-left origin) of the pointer on mouseUp, when triggered by mouse drag.
    let pointerWindowPoint: CGPoint?
}

/// Triggers the 1:1 T3 Code citation reveal flash (`AssistantCitationSource`: pulse ×2, hold 1.575s, fade 0.45s).
struct ActiveCitationHighlight: Equatable {
    let nonce: UUID
    let entryID: String
    let blockIndex: Int
    let quotedText: String
    let rangeLocation: Int
    let rangeLength: Int

    init(citation: ChatCitation) {
        self.nonce = UUID()
        self.entryID = citation.entryID
        self.blockIndex = citation.blockIndex
        self.quotedText = citation.quotedText
        self.rangeLocation = citation.rangeLocation
        self.rangeLength = citation.rangeLength
    }
}

// MARK: - Rich Message Custom Attributes & Continuous Cross-Block / Cross-Row Selection

extension NSAttributedString.Key {
    static let t3CodeBlockIndex = NSAttributedString.Key("t3.codeBlockIndex")
    static let t3InlineCode = NSAttributedString.Key("t3.inlineCode")
    static let t3Blockquote = NSAttributedString.Key("t3.blockquote")
    static let t3HorizontalRule = NSAttributedString.Key("t3.horizontalRule")
}

/// Metadata for a fenced code block rendered inline inside a single `AutoSizingMessageNSTextView`
/// so mouse drag selection stays 100% continuous across prose, headings, lists, inline code, AND fenced code cards.
struct RichCodeBlockMeta: Equatable {
    let index: Int
    let language: String?
    let rawCode: String
    let characterRange: NSRange
}

struct RichRenderedMessage {
    let attributedString: NSAttributedString
    let codeBlocks: [RichCodeBlockMeta]
}

/// Coordinates continuous mouse drag text selection & `⌘C` copy across multiple `AutoSizingMessageNSTextView` rows
/// in the conversation timeline so dragging vertically across user/assistant/plan/terminal rows never breaks.
@MainActor
final class TimelineSelectionCoordinator {
    private var views = NSHashTable<AutoSizingMessageNSTextView>.weakObjects()
    private(set) var isMultiSelecting = false
    private weak var anchorView: AutoSizingMessageNSTextView?
    private var anchorWindowPoint: NSPoint = .zero

    func register(_ tv: AutoSizingMessageNSTextView) {
        views.add(tv)
    }

    func unregister(_ tv: AutoSizingMessageNSTextView) {
        views.remove(tv)
    }

    var hasMultiViewSelection: Bool {
        let selectedCount = orderedViews().filter { $0.selectedRange().length > 0 }.count
        return selectedCount > 1
    }

    func beginMouseDown(in tv: AutoSizingMessageNSTextView, windowPoint: NSPoint) {
        isMultiSelecting = false
        anchorView = tv
        anchorWindowPoint = windowPoint
        for other in views.allObjects where other !== tv {
            if other.selectedRange().length > 0 {
                other.setSelectedRange(NSRange(location: 0, length: 0))
            }
        }
    }

    func clearAllSelections(except keep: AutoSizingMessageNSTextView? = nil) {
        isMultiSelecting = false
        for v in views.allObjects where v !== keep {
            if v.selectedRange().length > 0 {
                v.setSelectedRange(NSRange(location: 0, length: 0))
            }
        }
    }

    /// Returns true if the drag spans outside `anchor` into other timeline rows (so `anchor` delegates selection here).
    func handleMouseDragged(from anchor: AutoSizingMessageNSTextView, currentWindowPoint: NSPoint) -> Bool {
        guard anchor.window != nil else { return false }
        let localInAnchor = anchor.convert(currentWindowPoint, from: nil)
        let insideAnchorVertically = localInAnchor.y >= -2 && localInAnchor.y <= anchor.bounds.height + 2
        if insideAnchorVertically && !isMultiSelecting {
            return false
        }

        let sorted = orderedViews()
        guard sorted.count > 1 else { return false }

        // Check whether currentWindowPoint actually crosses beyond anchor's vertical band into another row's band
        let anchorDocY = visualSpanInWindow(of: anchor)
        let curY = currentWindowPoint.y // AppKit window coords: larger Y = higher on screen!
        if !isMultiSelecting {
            let crossedOther = sorted.contains { other in
                guard other !== anchor else { return false }
                let span = visualSpanInWindow(of: other)
                // In AppKit bottom-left window coords, dragging DOWN means curY < anchorDocY.minY (curY <= span.maxY)
                // Dragging UP means curY > anchorDocY.maxY (curY >= span.minY)
                if curY < anchorDocY.minY && curY <= span.maxY { return true }
                if curY > anchorDocY.maxY && curY >= span.minY { return true }
                return false
            }
            guard crossedOther else { return false }
            isMultiSelecting = true
        }

        let startY = anchorWindowPoint.y
        let lowWinY = min(startY, curY)
        let highWinY = max(startY, curY)
        let draggingDownScreen = curY < startY // AppKit window Y decreases downward

        for v in sorted {
            let len = (v.string as NSString).length
            guard len > 0 else { continue }
            let span = visualSpanInWindow(of: v)

            if span.maxY < lowWinY || span.minY > highWinY {
                if v.selectedRange().length > 0 {
                    v.setSelectedRange(NSRange(location: 0, length: 0))
                }
                continue
            }

            if v === anchor {
                let idx = v.characterIndexForWindowPoint(anchorWindowPoint)
                let curIdx = v.characterIndexForWindowPoint(currentWindowPoint)
                if span.minY <= curY && curY <= span.maxY {
                    let lo = min(idx, curIdx), hi = max(idx, curIdx)
                    v.setSelectedRange(NSRange(location: lo, length: hi - lo))
                } else if draggingDownScreen {
                    v.setSelectedRange(NSRange(location: idx, length: max(0, len - idx)))
                } else {
                    v.setSelectedRange(NSRange(location: 0, length: idx))
                }
            } else if span.minY <= curY && curY <= span.maxY {
                let targetIdx = v.characterIndexForWindowPoint(currentWindowPoint)
                if draggingDownScreen {
                    v.setSelectedRange(NSRange(location: 0, length: targetIdx))
                } else {
                    v.setSelectedRange(NSRange(location: targetIdx, length: max(0, len - targetIdx)))
                }
            } else {
                // Entire view lies strictly between anchorWindowPoint and currentWindowPoint
                v.setSelectedRange(NSRange(location: 0, length: len))
            }
        }
        return true
    }

    func combinedSelectedText() -> String? {
        let sorted = orderedViews()
        var parts: [String] = []
        for v in sorted {
            let r = v.selectedRange()
            let ns = v.string as NSString
            if r.length > 0, r.location + r.length <= ns.length {
                let sub = ns.substring(with: r)
                if !sub.isEmpty {
                    parts.append(sub)
                }
            }
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n\n")
    }

    func finishMouseUp(from anchor: AutoSizingMessageNSTextView, pointerWindowPoint: NSPoint) -> ActiveTextSelection? {
        guard isMultiSelecting else { return nil }
        let sorted = orderedViews().filter { $0.selectedRange().length > 0 }
        guard sorted.count > 1, let combined = combinedSelectedText() else {
            isMultiSelecting = false
            return nil
        }
        let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let lastView = sorted.last else { return nil }
        var unionWinRect = CGRect.null
        for v in sorted {
            let r = v.selectedRange()
            if r.length > 0 {
                var actual = NSRange(location: NSNotFound, length: 0)
                let startR = v.firstRect(forCharacterRange: NSRange(location: r.location, length: 1), actualRange: &actual)
                let endR = v.firstRect(forCharacterRange: NSRange(location: max(r.location, r.location + r.length - 1), length: 1), actualRange: &actual)
                if let win = v.window {
                    if startR != .zero { unionWinRect = unionWinRect.union(win.convertFromScreen(startR)) }
                    if endR != .zero { unionWinRect = unionWinRect.union(win.convertFromScreen(endR)) }
                }
            }
        }
        let lastCoord = lastView.coordinator
        return ActiveTextSelection(
            entryID: lastCoord?.parent.entryID ?? anchor.coordinator?.parent.entryID ?? "",
            blockIndex: 0,
            quotedText: trimmed,
            prefixContext: "",
            suffixContext: "",
            rangeLocation: 0,
            rangeLength: (trimmed as NSString).length,
            selectionWindowRect: unionWinRect.isNull ? .zero : unionWinRect,
            pointerWindowPoint: pointerWindowPoint
        )
    }

    /// Top-to-bottom visual order on screen (descending AppKit window `maxY`).
    private func orderedViews() -> [AutoSizingMessageNSTextView] {
        views.allObjects
            .filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height > 1 }
            .sorted { a, b in
                visualSpanInWindow(of: a).maxY > visualSpanInWindow(of: b).maxY
            }
    }

    private func visualSpanInWindow(of tv: AutoSizingMessageNSTextView) -> CGRect {
        tv.convert(tv.bounds, to: nil)
    }
}

private struct TimelineSelectionCoordinatorKey: EnvironmentKey {
    static let defaultValue: TimelineSelectionCoordinator? = nil
}

extension EnvironmentValues {
    var timelineSelectionCoordinator: TimelineSelectionCoordinator? {
        get { self[TimelineSelectionCoordinatorKey.self] }
        set { self[TimelineSelectionCoordinatorKey.self] = newValue }
    }
}

/// Custom TextKit 1 `NSLayoutManager` that draws fenced code-card rounded chrome + headers, inline-code pills,
/// blockquote bars, and horizontal rules UNDERNEATH native selection & citation highlights inside ONE `NSTextView`.
final class RichMessageLayoutManager: NSLayoutManager {
    var codeBlocks: [RichCodeBlockMeta] = []
    var isDark: Bool = false

    func codeCardRect(for meta: RichCodeBlockMeta, in tc: NSTextContainer) -> NSRect? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let safeLoc = max(0, min(storage.length - 1, meta.characterRange.location))
        let safeLen = max(1, min(storage.length - safeLoc, meta.characterRange.length))
        let gr = glyphRange(forCharacterRange: NSRange(location: safeLoc, length: safeLen), actualCharacterRange: nil)
        guard gr.length > 0 else { return nil }

        var firstMinY: CGFloat = .greatestFiniteMagnitude
        var lastMaxY: CGFloat = 0
        enumerateLineFragments(forGlyphRange: gr) { _, usedRect, _, _, _ in
            firstMinY = min(firstMinY, usedRect.minY)
            lastMaxY = max(lastMaxY, usedRect.maxY)
        }
        guard firstMinY < .greatestFiniteMagnitude else { return nil }
        let cardTop = max(0, firstMinY - 34)
        let cardBottom = lastMaxY + 10
        let width = max(120, tc.containerSize.width)
        return NSRect(x: 0, y: cardTop, width: width, height: max(44, cardBottom - cardTop))
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let tc = textContainers.first else {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

        // 1. Draw Fenced Code Cards FIRST so `super.drawBackground` paints selection highlights ON TOP!
        for meta in codeBlocks {
            guard NSIntersectionRange(meta.characterRange, charRange).length > 0
                    || meta.characterRange.location <= NSMaxRange(charRange),
                  let rawRect = codeCardRect(for: meta, in: tc) else { continue }
            let cardRect = rawRect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.5, dy: 0)
            let path = NSBezierPath(roundedRect: cardRect, xRadius: 10, yRadius: 10)
            let fill = isDark ? NSColor.white.withAlphaComponent(0.045) : NSColor.black.withAlphaComponent(0.032)
            let border = isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.10)
            fill.setFill()
            path.fill()
            border.setStroke()
            path.lineWidth = 0.9
            path.stroke()

            // Header bar separator (`26pt` from cardTop)
            let headerBottomY = cardRect.minY + 26
            let sep = NSBezierPath()
            sep.move(to: NSPoint(x: cardRect.minX + 1, y: headerBottomY))
            sep.line(to: NSPoint(x: cardRect.maxX - 1, y: headerBottomY))
            (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.07)).setStroke()
            sep.lineWidth = 0.75
            sep.stroke()

            // Language label on top-left of code card header (not part of NSTextStorage so ⌘C never copies chrome!)
            let langLabel = (meta.language?.isEmpty == false ? meta.language! : "code") as NSString
            let langAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            langLabel.draw(at: NSPoint(x: cardRect.minX + 11, y: cardRect.minY + 6), withAttributes: langAttrs)
        }

        // 2. Draw Inline Code rounded pills, Blockquote accent bars, and Horizontal Rules
        storage.enumerateAttribute(.t3InlineCode, in: charRange, options: []) { val, r, _ in
            guard (val as? Bool) == true else { return }
            let gr = glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            enumerateEnclosingRects(forGlyphRange: gr, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { rect, _ in
                let pill = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2.5, dy: 0.5)
                let p = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
                (self.isDark ? NSColor.white.withAlphaComponent(0.085) : NSColor.black.withAlphaComponent(0.06)).setFill()
                p.fill()
            }
        }

        storage.enumerateAttribute(.t3Blockquote, in: charRange, options: []) { val, r, _ in
            guard (val as? Bool) == true else { return }
            let gr = glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            var minY: CGFloat = .greatestFiniteMagnitude
            var maxY: CGFloat = 0
            enumerateLineFragments(forGlyphRange: gr) { _, used, _, _, _ in
                minY = min(minY, used.minY)
                maxY = max(maxY, used.maxY)
            }
            if minY < .greatestFiniteMagnitude {
                let bar = NSRect(x: origin.x + 2, y: origin.y + minY + 1, width: 2.5, height: max(12, maxY - minY - 2))
                let p = NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25)
                NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
                p.fill()
            }
        }

        storage.enumerateAttribute(.t3HorizontalRule, in: charRange, options: []) { val, r, _ in
            guard (val as? Bool) == true else { return }
            let gr = glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: gr) { lineRect, _, _, _, _ in
                let y = origin.y + lineRect.midY
                let p = NSBezierPath()
                p.move(to: NSPoint(x: origin.x, y: y))
                p.line(to: NSPoint(x: origin.x + tc.containerSize.width, y: y))
                (self.isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).setStroke()
                p.lineWidth = 1
                p.stroke()
            }
        }

        // 3. Native selection highlight + Citation yellow pulse highlight paint cleanly on top
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

/// Interactive Copy button overlaid inside the top-right header strip of each inline fenced code card.
final class CodeBlockCopyButtonView: NSView {
    var codeToCopy: String = ""
    private var hovered = false
    private var copied = false
    private var trackingAreaRef: NSTrackingArea?
    private var resetWork: DispatchWorkItem?

    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        T3TooltipController.shared.registerPointerEnter(self)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        if NSCursor.current != .pointingHand {
            NSCursor.pointingHand.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        T3TooltipController.shared.registerPointerExit(self)
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && hovered {
            hovered = false
            T3TooltipController.shared.registerPointerExit(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(codeToCopy, forType: .string)
        copied = true
        needsDisplay = true
        resetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copied = false
            self?.needsDisplay = true
        }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if hovered {
            let bg = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
            (isDark ? NSColor.white.withAlphaComponent(0.09) : NSColor.black.withAlphaComponent(0.06)).setFill()
            bg.fill()
        }
        let text = (copied ? String(localized: "✓ Copied") : String(localized: "Copy")) as NSString
        let color: NSColor = copied ? .systemGreen : (hovered ? .labelColor : .secondaryLabelColor)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: color,
        ]
        let sz = text.size(withAttributes: attrs)
        let pt = NSPoint(x: max(4, (bounds.width - sz.width) / 2), y: max(1, (bounds.height - sz.height) / 2))
        text.draw(at: pt, withAttributes: attrs)
    }
}

// MARK: - Selectable & Highlightable Native Text View for Timeline Messages

/// Auto-sizing, read-only AppKit `NSTextView` for timeline messages that provides:
/// 1. Unified single-surface rich Markdown + fenced code cards for uninterrupted drag text selection across any formatting.
/// 2. Cross-row selection bridging via `TimelineSelectionCoordinator`.
/// 3. Crisp `.iBeam` text cursor (and `.pointingHand` over links & code copy buttons).
/// 4. Real selection range + window rect capture for T3 Code's floating "Cite / 引用" button & yellow pulse highlight.
struct SelectableMessageTextView: NSViewRepresentable {
    let entryID: String
    let blockIndex: Int
    let rawText: String
    let isCode: Bool
    var secondary: Bool = false
    /// When true (default for prose messages), renders headings, lists, blockquotes, inline code, AND fenced code blocks
    /// inside ONE single `NSTextView` so drag selection never breaks across formatting boundaries.
    var unifiedRichMarkdown: Bool = true
    /// When true (e.g. right-aligned `UserBubble`), shrinks width to fit short messages up to proposed width.
    var fitContentWidth: Bool = false
    let activeHighlight: ActiveCitationHighlight?
    let onSelectionChanged: (ActiveTextSelection?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.timelineSelectionCoordinator) private var selectionCoordinator

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> AutoSizingMessageNSTextView {
        // Construct a pure TextKit 1 stack with `RichMessageLayoutManager` up front so macOS 14+/26 NEVER starts in
        // TextKit 2 and downgrades mid-layout, and draws inline code cards underneath selection highlights.
        let textStorage = NSTextStorage()
        let layoutManager = RichMessageLayoutManager()
        layoutManager.isDark = (colorScheme == .dark)
        let textContainer = NSTextContainer(size: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = false
        textContainer.heightTracksTextView = false
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let tv = AutoSizingMessageNSTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 24), textContainer: textContainer)
        tv.delegate = context.coordinator
        tv.coordinator = context.coordinator
        tv.selectionCoordinator = selectionCoordinator
        selectionCoordinator?.register(tv)
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = true
        tv.importsGraphics = false
        tv.selectedTextAttributes = [
            .backgroundColor: NSColor.selectedTextBackgroundColor,
            .foregroundColor: NSColor.selectedTextColor,
        ]
        tv.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        // CRITICAL: Never let NSTextView self-resize past SwiftUI's LazyVStack row frame, and clip strictly to bounds!
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.clipsToBounds = true
        tv.textContainerInset = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)

        applyContent(to: tv, coordinator: context.coordinator)
        context.coordinator.textView = tv
        return tv
    }

    func updateNSView(_ tv: AutoSizingMessageNSTextView, context: Context) {
        context.coordinator.parent = self
        tv.coordinator = context.coordinator
        tv.selectionCoordinator = selectionCoordinator
        selectionCoordinator?.register(tv)
        let isDark = (colorScheme == .dark)
        if let rlm = tv.layoutManager as? RichMessageLayoutManager, rlm.isDark != isDark {
            rlm.isDark = isDark
            tv.needsDisplay = true
        }
        let entryChanged = context.coordinator.lastEntryID != entryID
        if entryChanged
            || context.coordinator.lastRawText != rawText
            || context.coordinator.lastIsCode != isCode
            || context.coordinator.lastSecondary != secondary
            || context.coordinator.lastUnifiedRich != unifiedRichMarkdown {
            let sel = entryChanged ? NSRange(location: 0, length: 0) : tv.selectedRange()
            applyContent(to: tv, coordinator: context.coordinator)
            if entryChanged {
                tv.setSelectedRange(NSRange(location: 0, length: 0))
            } else if sel.location + sel.length <= (tv.string as NSString).length, sel.length > 0 {
                tv.setSelectedRange(sel)
            }
            tv.invalidateIntrinsicContentSize()
        }
        context.coordinator.syncHighlight(activeHighlight)
    }

    static func dismantleNSView(_ nsView: AutoSizingMessageNSTextView, coordinator: Coordinator) {
        nsView.selectionCoordinator?.unregister(nsView)
    }

    private func applyContent(to tv: AutoSizingMessageNSTextView, coordinator: Coordinator) {
        let rlm = tv.layoutManager as? RichMessageLayoutManager
        if !isCode && unifiedRichMarkdown {
            let rendered = MarkdownRenderCache.shared.richMessage(for: rawText, secondary: secondary)
            rlm?.codeBlocks = rendered.codeBlocks
            tv.textStorage?.setAttributedString(rendered.attributedString)
            tv.syncCodeCopyButtons(rendered.codeBlocks)
        } else {
            let attr = MarkdownRenderCache.shared.attributed(for: rawText, isCode: isCode, secondary: secondary)
            rlm?.codeBlocks = []
            tv.textStorage?.setAttributedString(attr)
            tv.syncCodeCopyButtons([])
        }
        tv.resetMeasurementCache()
        coordinator.lastEntryID = entryID
        coordinator.lastRawText = rawText
        coordinator.lastIsCode = isCode
        coordinator.lastSecondary = secondary
        coordinator.lastUnifiedRich = unifiedRichMarkdown
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AutoSizingMessageNSTextView, context: Context) -> CGSize? {
        let rawWidth = proposal.width ?? 640
        let width: CGFloat = (rawWidth.isFinite && rawWidth > 12) ? min(rawWidth, 1200) : 640
        return nsView.measuredSize(forWidth: width, fitContentWidth: fitContentWidth)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SelectableMessageTextView
        weak var textView: AutoSizingMessageNSTextView?
        var lastEntryID: String = ""
        var lastRawText: String = ""
        var lastIsCode: Bool = false
        var lastSecondary: Bool = false
        var lastUnifiedRich: Bool = true
        private var lastHighlightNonce: UUID?
        private var highlightTimer: Timer?
        private var activeHighlightRange: NSRange?

        init(_ parent: SelectableMessageTextView) {
            self.parent = parent
        }

        deinit {
            highlightTimer?.invalidate()
        }

        func reportSelection(clearIfEmpty: Bool, pointerWindowPoint: CGPoint? = nil) {
            guard let tv = textView else { return }
            let range = tv.selectedRange()
            let ns = tv.string as NSString
            guard range.length > 0, range.location + range.length <= ns.length else {
                if clearIfEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.parent.onSelectionChanged(nil)
                    }
                }
                return
            }
            let raw = ns.substring(with: range)
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                if clearIfEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.parent.onSelectionChanged(nil)
                    }
                }
                return
            }

            let prefixStart = max(0, range.location - 28)
            let prefix = ns.substring(with: NSRange(location: prefixStart, length: range.location - prefixStart))
            let suffixStart = range.location + range.length
            let suffixLen = min(28, ns.length - suffixStart)
            let suffix = ns.substring(with: NSRange(location: suffixStart, length: suffixLen))

            var actual = NSRange(location: NSNotFound, length: 0)
            let startCharRange = NSRange(location: range.location, length: 1)
            let endCharRange = NSRange(location: max(range.location, range.location + range.length - 1), length: 1)
            let startScreenRect = tv.firstRect(forCharacterRange: startCharRange, actualRange: &actual)
            let endScreenRect = tv.firstRect(forCharacterRange: endCharRange, actualRange: &actual)
            // Always union start & end rects so the anchor box spans the ENTIRE selected passage (single- or multi-line),
            // guaranteeing the citation popover placed below it NEVER overlaps any selected line.
            let targetScreenRect: CGRect
            if startScreenRect != .zero && endScreenRect != .zero {
                targetScreenRect = startScreenRect.union(endScreenRect)
            } else if endScreenRect != .zero {
                targetScreenRect = endScreenRect
            } else {
                targetScreenRect = tv.firstRect(forCharacterRange: range, actualRange: &actual)
            }
            let winRect = tv.window?.convertFromScreen(targetScreenRect) ?? .zero

            let sel = ActiveTextSelection(
                entryID: parent.entryID,
                blockIndex: parent.blockIndex,
                quotedText: trimmed,
                prefixContext: prefix,
                suffixContext: suffix,
                rangeLocation: range.location,
                rangeLength: range.length,
                selectionWindowRect: winRect,
                pointerWindowPoint: pointerWindowPoint
            )
            DispatchQueue.main.async { [weak self] in
                self?.parent.onSelectionChanged(sel)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView else { return }
            // Only report on empty selection (user dismissed selection) or keyboard selection; mouse drag reports on mouseUp.
            if tv.selectedRange().length == 0 {
                reportSelection(clearIfEmpty: true)
            } else if NSApp.currentEvent?.type != .leftMouseDragged && NSApp.currentEvent?.type != .leftMouseDown {
                reportSelection(clearIfEmpty: true, pointerWindowPoint: NSApp.currentEvent?.locationInWindow)
            }
        }

        func syncHighlight(_ highlight: ActiveCitationHighlight?) {
            guard let highlight,
                  highlight.entryID == parent.entryID,
                  (parent.unifiedRichMarkdown || highlight.blockIndex == parent.blockIndex) else {
                return
            }
            guard highlight.nonce != lastHighlightNonce else { return }
            lastHighlightNonce = highlight.nonce
            startPulseAnimation(for: highlight)
        }

        /// Exact T3 Code `AssistantCitationSource.tsx` pulse animation:
        /// 2 pulses (650ms each, peak alpha 0.45) → hold 1575ms → fade out 450ms.
        private func startPulseAnimation(for highlight: ActiveCitationHighlight) {
            guard let tv = textView, tv.layoutManager != nil else { return }
            clearHighlightVisual()

            let ns = tv.string as NSString
            let resolvedRange: NSRange
            if highlight.rangeLength > 0,
               highlight.rangeLocation >= 0,
               highlight.rangeLocation + highlight.rangeLength <= ns.length,
               ns.substring(with: NSRange(location: highlight.rangeLocation, length: highlight.rangeLength))
                .trimmingCharacters(in: .whitespacesAndNewlines) == highlight.quotedText {
                resolvedRange = NSRange(location: highlight.rangeLocation, length: highlight.rangeLength)
            } else {
                let found = ns.range(of: highlight.quotedText, options: [.caseInsensitive])
                if found.location != NSNotFound {
                    resolvedRange = found
                } else {
                    resolvedRange = NSRange(location: 0, length: ns.length)
                }
            }
            guard resolvedRange.length > 0 else { return }
            activeHighlightRange = resolvedRange

            let pulseMs: Double = 650
            let holdMs: Double = 1575
            let fadeMs: Double = 450
            let totalMs = 1.5 * pulseMs + holdMs + fadeMs
            let peak: CGFloat = 0.48
            let start = CACurrentMediaTime()

            let baseColor = NSColor.systemYellow

            highlightTimer?.invalidate()
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
                guard let self, let tv = self.textView, let lm = tv.layoutManager, let range = self.activeHighlightRange else {
                    t.invalidate()
                    return
                }
                let elapsedMs = (CACurrentMediaTime() - start) * 1000.0
                if elapsedMs >= totalMs {
                    self.clearHighlightVisual()
                    t.invalidate()
                    return
                }
                let alpha: CGFloat
                if elapsedMs < pulseMs * 0.5 {
                    alpha = peak * CGFloat(elapsedMs / (pulseMs * 0.5))
                } else if elapsedMs < pulseMs {
                    alpha = peak * CGFloat(1.0 - (elapsedMs - pulseMs * 0.5) / (pulseMs * 0.5))
                } else if elapsedMs < pulseMs * 1.5 {
                    alpha = peak * CGFloat((elapsedMs - pulseMs) / (pulseMs * 0.5))
                } else if elapsedMs < totalMs - fadeMs {
                    alpha = peak
                } else {
                    alpha = peak * CGFloat(1.0 - (elapsedMs - (totalMs - fadeMs)) / fadeMs)
                }
                let clampedLen = min(range.length, max(0, (tv.string as NSString).length - range.location))
                if clampedLen > 0 {
                    let safeRange = NSRange(location: range.location, length: clampedLen)
                    lm.addTemporaryAttribute(.backgroundColor, value: baseColor.withAlphaComponent(max(0, alpha)), forCharacterRange: safeRange)
                    tv.setNeedsDisplay(tv.bounds)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            highlightTimer = timer
        }

        private func clearHighlightVisual() {
            highlightTimer?.invalidate()
            highlightTimer = nil
            if let tv = textView, let lm = tv.layoutManager, let range = activeHighlightRange {
                let len = (tv.string as NSString).length
                if range.location < len {
                    let safe = NSRange(location: range.location, length: min(range.length, len - range.location))
                    lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: safe)
                    tv.setNeedsDisplay(tv.bounds)
                }
            }
            activeHighlightRange = nil
        }
    }
}

final class AutoSizingMessageNSTextView: NSTextView {
    weak var coordinator: SelectableMessageTextView.Coordinator?
    weak var selectionCoordinator: TimelineSelectionCoordinator?
    private var lastLayoutWidth: CGFloat = 640
    private var cachedWidth: CGFloat = -1
    private var cachedFitContent: Bool = false
    private var cachedSize: CGSize = .zero
    private var cacheValid = false
    private var trackingAreaRef: NSTrackingArea?
    private var copyButtons: [CodeBlockCopyButtonView] = []

    func resetMeasurementCache() {
        cacheValid = false
    }

    func syncCodeCopyButtons(_ blocks: [RichCodeBlockMeta]) {
        while copyButtons.count > blocks.count {
            copyButtons.removeLast().removeFromSuperview()
        }
        while copyButtons.count < blocks.count {
            let btn = CodeBlockCopyButtonView(frame: NSRect(x: 0, y: 0, width: 62, height: 20))
            addSubview(btn)
            copyButtons.append(btn)
        }
        for (idx, meta) in blocks.enumerated() {
            copyButtons[idx].codeToCopy = meta.rawCode
        }
        positionCodeCopyButtons()
    }

    private func positionCodeCopyButtons() {
        guard !copyButtons.isEmpty,
              let rlm = layoutManager as? RichMessageLayoutManager,
              let tc = textContainer else { return }
        for (idx, meta) in rlm.codeBlocks.enumerated() where idx < copyButtons.count {
            if let cardRect = rlm.codeCardRect(for: meta, in: tc) {
                let ox = textContainerOrigin.x
                let oy = textContainerOrigin.y
                copyButtons[idx].frame = NSRect(
                    x: ox + cardRect.maxX - 68,
                    y: oy + cardRect.minY + 3,
                    width: 62,
                    height: 20
                )
                copyButtons[idx].isHidden = false
            } else {
                copyButtons[idx].isHidden = true
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width >= 12, let tc = textContainer else { return }
        if abs(tc.containerSize.width - newSize.width) > 0.5 || tc.containerSize.height < 1_000_000 {
            tc.containerSize = NSSize(width: newSize.width, height: CGFloat.greatestFiniteMagnitude)
            lastLayoutWidth = newSize.width
            layoutManager?.ensureLayout(for: tc)
        }
        positionCodeCopyButtons()
    }

    override func layout() {
        super.layout()
        guard bounds.width >= 12, let tc = textContainer else { return }
        if abs(tc.containerSize.width - bounds.width) > 0.5 || tc.containerSize.height < 1_000_000 {
            tc.containerSize = NSSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude)
            lastLayoutWidth = bounds.width
            layoutManager?.ensureLayout(for: tc)
        }
        positionCodeCopyButtons()
    }

    func measuredSize(forWidth width: CGFloat, fitContentWidth: Bool = false) -> CGSize {
        let normalizedWidth = floor(max(12, width) * 2) / 2
        if cacheValid && cachedFitContent == fitContentWidth && abs(cachedWidth - normalizedWidth) < 0.5 {
            return cachedSize
        }
        guard let lm = layoutManager, let tc = textContainer else {
            return CGSize(width: normalizedWidth, height: 22)
        }
        if abs(tc.containerSize.width - normalizedWidth) > 0.5 || tc.containerSize.height < 1_000_000 {
            tc.containerSize = NSSize(width: normalizedWidth, height: CGFloat.greatestFiniteMagnitude)
            lastLayoutWidth = normalizedWidth
        }
        lm.ensureLayout(for: tc)
        let glyphRange = lm.glyphRange(for: tc)
        let used = lm.usedRect(for: tc)
        let hasCodeBlocks = ((lm as? RichMessageLayoutManager)?.codeBlocks.isEmpty == false)

        // Enumerate line fragments to measure tight ink width (`usedRect.maxX`) AND full paragraph bottom (`lineRect.maxY`)
        // so trailing `paragraphSpacing` on inline code cards is never clipped.
        var maxLineUsedWidth: CGFloat = 0
        var maxLineBottomY: CGFloat = 0
        if glyphRange.length > 0 {
            lm.enumerateLineFragments(forGlyphRange: glyphRange) { lineRect, usedRect, _, _, _ in
                maxLineUsedWidth = max(maxLineUsedWidth, usedRect.maxX)
                maxLineBottomY = max(maxLineBottomY, usedRect.maxY, lineRect.maxY)
            }
        }

        let resolvedWidth: CGFloat
        var exactHeight = max(20, ceil(max(maxLineBottomY, used.maxY, used.height) + 4))
        if fitContentWidth {
            let tightWidth = maxLineUsedWidth > 0 ? maxLineUsedWidth : used.width
            let minNatural: CGFloat = hasCodeBlocks ? 280 : 16
            let natural = ceil(tightWidth + (hasCodeBlocks ? 28 : 4))
            resolvedWidth = min(normalizedWidth, max(minNatural, natural))
            if resolvedWidth < normalizedWidth - 1 {
                tc.containerSize = NSSize(width: resolvedWidth, height: CGFloat.greatestFiniteMagnitude)
                lm.ensureLayout(for: tc)
                let fittedRange = lm.glyphRange(for: tc)
                var fittedBottomY: CGFloat = 0
                if fittedRange.length > 0 {
                    lm.enumerateLineFragments(forGlyphRange: fittedRange) { lineRect, usedRect, _, _, _ in
                        fittedBottomY = max(fittedBottomY, usedRect.maxY, lineRect.maxY)
                    }
                }
                let fittedUsed = lm.usedRect(for: tc)
                exactHeight = max(exactHeight, ceil(max(fittedBottomY, fittedUsed.maxY, fittedUsed.height) + 4))
            }
        } else {
            resolvedWidth = normalizedWidth
        }
        let size = CGSize(width: resolvedWidth, height: exactHeight)
        cachedWidth = normalizedWidth
        cachedFitContent = fitContentWidth
        cachedSize = size
        cacheValid = true
        return size
    }

    override var intrinsicContentSize: NSSize {
        let w = lastLayoutWidth >= 12 ? lastLayoutWidth : max(bounds.width, 200)
        let size = measuredSize(forWidth: w, fitContentWidth: cachedFitContent)
        return NSSize(width: NSView.noIntrinsicMetric, height: size.height)
    }

    func characterIndexForWindowPoint(_ windowPoint: NSPoint) -> Int {
        guard let lm = layoutManager, let tc = textContainer else { return 0 }
        let local = convert(windowPoint, from: nil)
        let clampedPoint = NSPoint(
            x: min(max(0, local.x - textContainerOrigin.x), tc.containerSize.width),
            y: min(max(0, local.y - textContainerOrigin.y), max(1, bounds.height))
        )
        var fraction: CGFloat = 0
        let idx = lm.characterIndex(for: clampedPoint, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
        let len = (string as NSString).length
        if fraction > 0.5 && idx < len {
            return idx + 1
        }
        return min(len, max(0, idx))
    }

    private func isOverClickableLink(at localPoint: NSPoint) -> Bool {
        for btn in copyButtons where !btn.isHidden && btn.frame.contains(localPoint) {
            return true
        }
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else {
            return false
        }
        let containerPoint = NSPoint(x: localPoint.x - textContainerOrigin.x, y: localPoint.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let idx = lm.characterIndex(for: containerPoint, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard idx < storage.length else { return false }
        let glyphIdx = lm.glyphIndexForCharacter(at: idx)
        let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: tc)
        guard glyphRect.insetBy(dx: -2, dy: -2).contains(containerPoint) else { return false }
        return storage.attribute(.link, at: idx, effectiveRange: nil) != nil
    }

    private func applyAppropriateCursor(for event: NSEvent) {
        if T3TooltipController.shared.shouldSuppressTextCursor {
            T3TooltipController.shared.restoreExpectedCursor()
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if isOverClickableLink(at: pt) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        selectionCoordinator?.beginMouseDown(in: self, windowPoint: event.locationInWindow)
        // Use loop-free drag handling when selectionCoordinator is present so dragging across rows never traps inside super.mouseDown's modal loop!
        guard let selCoord = selectionCoordinator, let win = window else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount >= 2 {
            super.mouseDown(with: event)
            coordinator?.reportSelection(clearIfEmpty: true, pointerWindowPoint: event.locationInWindow)
            return
        }
        let localDown = convert(event.locationInWindow, from: nil)
        if isOverClickableLink(at: localDown) {
            super.mouseDown(with: event)
            return
        }
        win.makeFirstResponder(self)
        let anchorIdx = characterIndexForWindowPoint(event.locationInWindow)
        setSelectedRange(NSRange(location: anchorIdx, length: 0))

        var keepTracking = true
        var lastWinPoint = event.locationInWindow
        while keepTracking,
              let nextEvent = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            switch nextEvent.type {
            case .leftMouseDragged:
                lastWinPoint = nextEvent.locationInWindow
                autoscroll(with: nextEvent)
                if !selCoord.handleMouseDragged(from: self, currentWindowPoint: lastWinPoint) {
                    let curIdx = characterIndexForWindowPoint(lastWinPoint)
                    let lo = min(anchorIdx, curIdx)
                    let hi = max(anchorIdx, curIdx)
                    setSelectedRange(NSRange(location: lo, length: hi - lo))
                }
            case .leftMouseUp:
                lastWinPoint = nextEvent.locationInWindow
                keepTracking = false
            default:
                break
            }
        }

        if let multiSel = selCoord.finishMouseUp(from: self, pointerWindowPoint: lastWinPoint) {
            DispatchQueue.main.async { [weak self] in
                self?.coordinator?.parent.onSelectionChanged(multiSel)
            }
        } else {
            coordinator?.reportSelection(clearIfEmpty: true, pointerWindowPoint: lastWinPoint)
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        coordinator?.reportSelection(clearIfEmpty: true, pointerWindowPoint: event.locationInWindow)
    }

    override func copy(_ sender: Any?) {
        if let selCoord = selectionCoordinator, selCoord.hasMultiViewSelection,
           let combined = selCoord.combinedSelectedText() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(combined, forType: .string)
            return
        }
        super.copy(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let selCoord = selectionCoordinator, selCoord.hasMultiViewSelection,
               let combined = selCoord.combinedSelectedText() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(combined, forType: .string)
                return true
            }
            if selectedRange().length > 0 {
                super.copy(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func resetCursorRects() {
        guard !T3TooltipController.shared.shouldSuppressTextCursor else { return }
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .iBeam)
        for btn in copyButtons where !btn.isHidden {
            addCursorRect(btn.frame, cursor: .pointingHand)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        applyAppropriateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        applyAppropriateCursor(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        applyAppropriateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        if !T3TooltipController.shared.shouldSuppressTextCursor {
            NSCursor.arrow.set()
        } else {
            T3TooltipController.shared.restoreExpectedCursor()
        }
    }
}

// MARK: - 1:1 T3 Code ScrollToEndButton (`TimelineOverlays.tsx`)

/// Imperative controller bridged to the timeline's `NSScrollView`, mirroring T3 Code's
/// `scrollToEnd` + `settleListScroll` (`useTimelineFollow.ts:305`, `useTimelinePositionRestore.ts:16-46`).
@MainActor
final class TimelineScrollController {
    fileprivate weak var coordinator: TimelineScrollObserver.Coordinator?

    func scrollToEnd() {
        coordinator?.scrollToEnd()
    }

    /// Clamps an out-of-bounds `NSScrollView` clip origin back into `[0, max(0, docH - clipH)]`
    /// so replacing/shrinking `LazyVStack` rows (e.g. provider switch or rewind) can never leave a blank viewport.
    func clampScrollBoundsIfNeeded() {
        coordinator?.clampScrollBoundsIfNeeded()
    }
}

struct ScrollToEndButton: View {
    let summary: String?
    let onScrollToEnd: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        Button(action: onScrollToEnd) {
            HStack(spacing: 5) {
                T3LucideIconView(icon: .chevronDown, size: 13)
                    .foregroundStyle(.secondary)
                Text("Scroll to end")
                    .font(.system(size: 12, weight: .medium))
                if let summary, !summary.isEmpty {
                    Text("· \(summary)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(WorkbenchTheme.popoverSurface(for: colorScheme).opacity(hovered ? 0.98 : 0.92))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 10, y: 3)
            )
            .overlay(
                Capsule()
                    .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .t3PointerCursor()
        .t3Tooltip("Scroll to latest message", side: .top)
    }
}

/// Sleek, ultra-narrow overlay scrollbar matching T3 Code's minimal thin timeline scrollbar.
final class SlimTimelineScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        6
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Keep the track completely transparent for a clean T3 Code aesthetic.
    }

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.height > 2, knob.width > 0 else { return }
        let slimWidth: CGFloat = 3.5
        let insetY: CGFloat = min(3, knob.height * 0.1)
        let slimRect = NSRect(
            x: knob.maxX - slimWidth - 1.25,
            y: knob.minY + insetY,
            width: slimWidth,
            height: max(14, knob.height - insetY * 2)
        )
        let path = NSBezierPath(roundedRect: slimRect, xRadius: slimWidth / 2, yRadius: slimWidth / 2)
        NSColor.labelColor.withAlphaComponent(0.24).setFill()
        path.fill()
    }
}

/// Observes the enclosing `NSScrollView` of a SwiftUI `ScrollView` with zero per-frame SwiftUI invalidations:
/// ONLY invokes `onNearBottomChanged` when crossing the bottom threshold (with hysteresis) and NEVER observes
/// `documentView`'s `frameDidChangeNotification` (which causes recursive layout CPU spin).
/// Also installs `SlimTimelineScroller` for a narrow, unobtrusive center-pane scrollbar.
struct TimelineScrollObserver: NSViewRepresentable {
    var controller: TimelineScrollController? = nil
    let onNearBottomChanged: (Bool) -> Void
    let onUserScrolled: () -> Void

    func makeCoordinator() -> Coordinator {
        let c = Coordinator(onNearBottomChanged: onNearBottomChanged, onUserScrolled: onUserScrolled)
        controller?.coordinator = c
        return c
    }

    func makeNSView(context: Context) -> NSView {
        controller?.coordinator = context.coordinator
        let view = PassthroughAnchorNSView(frame: .zero)
        DispatchQueue.main.async {
            context.coordinator.attach(from: view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        controller?.coordinator = context.coordinator
        context.coordinator.onNearBottomChanged = onNearBottomChanged
        context.coordinator.onUserScrolled = onUserScrolled
        if context.coordinator.scrollView == nil {
            DispatchQueue.main.async {
                context.coordinator.attach(from: nsView)
            }
        }
    }

    final class Coordinator: NSObject {
        var onNearBottomChanged: (Bool) -> Void
        var onUserScrolled: () -> Void
        weak var scrollView: NSScrollView?
        private var lastIsNearBottom: Bool?
        private var lastOriginY: CGFloat = -1
        private var showScrollDebouncer: DispatchWorkItem?
        private var programmaticScrollUntil: TimeInterval = 0

        init(onNearBottomChanged: @escaping (Bool) -> Void, onUserScrolled: @escaping () -> Void) {
            self.onNearBottomChanged = onNearBottomChanged
            self.onUserScrolled = onUserScrolled
        }

        deinit {
            showScrollDebouncer?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        func attach(from view: NSView) {
            var cur: NSView? = view.superview
            while let v = cur {
                if let sv = v as? NSScrollView {
                    guard sv !== scrollView else { return }
                    NotificationCenter.default.removeObserver(self)
                    scrollView = sv
                    sv.scrollerStyle = .overlay
                    sv.autohidesScrollers = true
                    if !(sv.verticalScroller is SlimTimelineScroller) {
                        let slim = SlimTimelineScroller()
                        slim.scrollerStyle = .overlay
                        sv.verticalScroller = slim
                    }
                    sv.contentView.postsBoundsChangedNotifications = true
                    NotificationCenter.default.addObserver(
                        self,
                        selector: #selector(boundsChanged),
                        name: NSView.boundsDidChangeNotification,
                        object: sv.contentView
                    )
                    evaluatePosition(userInitiated: false)
                    return
                }
                cur = v.superview
            }
        }

        /// Mirrors T3 Code `scrollToEnd` + `settleListScroll`: hides the button on the click frame and
        /// settles the clipView to the true bottom even as `LazyVStack` realizes bottom rows.
        func scrollToEnd() {
            showScrollDebouncer?.cancel()
            showScrollDebouncer = nil
            programmaticScrollUntil = ProcessInfo.processInfo.systemUptime + 0.55
            lastIsNearBottom = true
            onNearBottomChanged(true)
            snapClipViewToEnd(animated: true)
            for delay in [0.14, 0.28, 0.42] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    self.snapClipViewToEnd(animated: false)
                    self.lastIsNearBottom = true
                    self.onNearBottomChanged(true)
                }
            }
        }

        func clampScrollBoundsIfNeeded() {
            guard let sv = scrollView, let doc = sv.documentView else { return }
            doc.layoutSubtreeIfNeeded()
            let clipH = sv.contentView.bounds.height
            let docH = doc.bounds.height
            let maxY = max(0, docH - clipH)
            let currentY = sv.contentView.bounds.origin.y
            if currentY > maxY + 1 || currentY < -1 {
                let targetY = max(0, min(currentY, maxY))
                let targetPoint = NSPoint(x: sv.contentView.bounds.origin.x, y: targetY)
                sv.contentView.scroll(to: targetPoint)
                sv.reflectScrolledClipView(sv.contentView)
                evaluatePosition(userInitiated: false)
            }
        }

        private func snapClipViewToEnd(animated: Bool) {
            guard let sv = scrollView, let doc = sv.documentView else { return }
            doc.layoutSubtreeIfNeeded()
            let clipH = sv.contentView.bounds.height
            let docH = doc.bounds.height
            let targetY: CGFloat
            if docH <= clipH {
                // If content now fits in the viewport, reset any stale high scroll offset back to 0 so
                // the user never stares at blank whitespace below a shrunken LazyVStack.
                targetY = 0
            } else {
                targetY = doc.isFlipped ? max(0, docH - clipH) : 0
            }
            let targetPoint = NSPoint(x: sv.contentView.bounds.origin.x, y: targetY)
            if abs(sv.contentView.bounds.origin.y - targetY) <= 1.5 { return }
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    sv.contentView.animator().setBoundsOrigin(targetPoint)
                } completionHandler: { [weak sv] in
                    guard let sv else { return }
                    sv.reflectScrolledClipView(sv.contentView)
                }
            } else {
                sv.contentView.scroll(to: targetPoint)
                sv.reflectScrolledClipView(sv.contentView)
            }
        }

        @objc private func boundsChanged() {
            evaluatePosition(userInitiated: true)
        }

        private func evaluatePosition(userInitiated: Bool) {
            guard let sv = scrollView, let doc = sv.documentView else { return }
            let visible = sv.documentVisibleRect
            let docHeight = doc.bounds.height
            let dist: CGFloat
            if doc.isFlipped {
                dist = max(0, docHeight - visible.maxY)
            } else {
                dist = max(0, visible.minY)
            }
            // Account for the 165pt bottom breathing spacer (`Color.clear.frame(height: 165).id("bottom")`) plus
            // T3 Code's 40px re-arm threshold (`165 + 40 = 205pt`) so reaching the last message hides the pill immediately.
            let prevNear = lastIsNearBottom ?? true
            let inProgrammaticHold = ProcessInfo.processInfo.systemUptime < programmaticScrollUntil
            let nextNear = inProgrammaticHold ? true : (prevNear ? (dist <= 220) : (dist <= 200))

            if nextNear {
                // 0ms synchronous hide when reaching bottom (T3 Code `useTimelineFollow.ts:481`)
                showScrollDebouncer?.cancel()
                showScrollDebouncer = nil
                if lastIsNearBottom != true {
                    lastIsNearBottom = true
                    DispatchQueue.main.async { [weak self] in
                        self?.onNearBottomChanged(true)
                    }
                }
            } else if lastIsNearBottom != false {
                // 150ms debounce before showing pill (T3 Code `showScrollDebouncer`, `useTimelineFollow.ts:68`)
                if showScrollDebouncer == nil {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.showScrollDebouncer = nil
                        guard let sv = self.scrollView, let doc = sv.documentView else { return }
                        let v = sv.documentVisibleRect
                        let d = doc.isFlipped ? max(0, doc.bounds.height - v.maxY) : max(0, v.minY)
                        if d > 205 && ProcessInfo.processInfo.systemUptime >= self.programmaticScrollUntil {
                            self.lastIsNearBottom = false
                            self.onNearBottomChanged(false)
                        }
                    }
                    showScrollDebouncer = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
                }
            }

            if userInitiated && lastOriginY >= 0 && abs(visible.origin.y - lastOriginY) > 6 {
                DispatchQueue.main.async { [weak self] in
                    self?.onUserScrolled()
                }
            }
            lastOriginY = visible.origin.y
        }
    }
}

// MARK: - Window Coordinate Anchor & Outside-Click Dismiss Monitor

final class AnchorViewBox {
    weak var view: NSView?
}

final class PassthroughAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Captures a non-interactive `NSView` reference for accurate window-to-overlay coordinate mapping
/// (floating "Cite" toolbar) and hit-test exclusion (click-outside dismissal).
struct ViewAnchorCapture: NSViewRepresentable {
    let box: AnchorViewBox

    func makeNSView(context: Context) -> PassthroughAnchorNSView {
        let v = PassthroughAnchorNSView(frame: .zero)
        box.view = v
        return v
    }

    func updateNSView(_ nsView: PassthroughAnchorNSView, context: Context) {
        box.view = nsView
    }
}

/// Installs a local mouse-down monitor ONLY while `isActive == true`, firing `onOutsideClick`
/// when the user clicks anywhere outside `protectedBoxes` (without swallowing the click).
struct OutsideClickDismissMonitor: NSViewRepresentable {
    let isActive: Bool
    let protectedBoxes: [AnchorViewBox]
    let onOutsideClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(protectedBoxes: protectedBoxes, onOutsideClick: onOutsideClick)
    }

    func makeNSView(context: Context) -> PassthroughAnchorNSView {
        context.coordinator.setActive(isActive)
        return PassthroughAnchorNSView(frame: .zero)
    }

    func updateNSView(_ nsView: PassthroughAnchorNSView, context: Context) {
        context.coordinator.protectedBoxes = protectedBoxes
        context.coordinator.onOutsideClick = onOutsideClick
        context.coordinator.setActive(isActive)
    }

    final class Coordinator {
        var protectedBoxes: [AnchorViewBox]
        var onOutsideClick: () -> Void
        private var monitor: Any?

        init(protectedBoxes: [AnchorViewBox], onOutsideClick: @escaping () -> Void) {
            self.protectedBoxes = protectedBoxes
            self.onOutsideClick = onOutsideClick
        }

        deinit {
            removeMonitor()
        }

        func setActive(_ active: Bool) {
            if active {
                installMonitorIfNeeded()
            } else {
                removeMonitor()
            }
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return event }
                let insideProtected = self.protectedBoxes.contains { box in
                    guard let view = box.view, let win = view.window, event.window === win else { return false }
                    let local = view.convert(event.locationInWindow, from: nil)
                    return view.bounds.contains(local)
                }
                if !insideProtected {
                    DispatchQueue.main.async { [weak self] in
                        self?.onOutsideClick()
                    }
                }
                return event
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

// MARK: - 1:1 T3 Code Floating "Cite" Selection Toolbar (`AssistantSelectionToolbar.tsx`)

struct FloatingCiteButton: View {
    let onCite: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        Button(action: onCite) {
            HStack(spacing: 5) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 11, weight: .semibold))
                Text("Cite")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(WorkbenchTheme.popoverSurface(for: colorScheme).opacity(hovered ? 1.0 : 0.95))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.18), radius: 10, y: 3)
            )
            .overlay(
                Capsule()
                    .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .t3Tooltip("Cite selection in composer", side: .top)
    }
}

// MARK: - 1:1 T3 Code Citation Comment Editor Popup (`AssistantCitationCommentEditor.tsx`)

struct CitationCommentEditorView: View {
    let quotedText: String
    let isEditing: Bool
    @State private var commentText: String
    @State private var cursorUTF16 = 0
    @State private var editorHeight: CGFloat = 64
    @State private var isComposing = false
    @State private var editorController = ComposerEditorController()
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(quotedText: String, initialComment: String, isEditing: Bool, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.quotedText = quotedText
        self.isEditing = isEditing
        _commentText = State(initialValue: initialComment)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Quoted excerpt header
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                Text(quotedText.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            // IME-safe multiline annotation input (Enter saves, Shift+Enter newline, Esc cancels)
            ZStack(alignment: .topLeading) {
                if commentText.isEmpty && !isComposing {
                    Text("Add an optional annotation…")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 5)
                        .allowsHitTesting(false)
                }
                ComposerTextView(
                    text: $commentText,
                    cursorUTF16: $cursorUTF16,
                    measuredHeight: $editorHeight,
                    isComposing: $isComposing,
                    controller: editorController,
                    isCommandMenuOpen: false,
                    onSubmit: { onSave(commentText) },
                    onMenuMove: { _ in },
                    onMenuSelect: {},
                    onMenuDismiss: { onCancel() },
                    onPasteImage: { false },
                    onTapMention: { _ in }
                )
                .frame(minHeight: 58, maxHeight: 140)
            }
            .padding(6)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
            )

            HStack(spacing: 8) {
                Text("⏎ Save · ⇧⏎ New line")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .controlSize(.small)
                .keyboardShortcut(.escape, modifiers: [])
                .t3Tooltip("Cancel annotation", shortcut: "Esc")

                Button(isEditing ? "Save" : "Add Citation") {
                    onSave(commentText)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .t3Tooltip(isEditing ? "Save annotation" : "Add citation to composer", shortcut: "⏎")
            }
        }
        .padding(12)
        .frame(width: 340)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                editorController.focus()
            }
        }
    }
}

// MARK: - 1:1 T3 Code Composer Citation Chip (`AssistantCitationChip.tsx`)

struct ComposerCitationChip: View {
    let citation: ChatCitation
    let onJumpToSource: () -> Void
    let onUpdateComment: (String) -> Void
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var linkHovered = false
    @State private var showingEditor = false

    private var accentColor: Color {
        colorScheme == .dark
            ? Color(hex: 0xF5B971)
            : Color(hex: 0xB45309)
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onJumpToSource) {
                HStack(spacing: 4) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: 10, weight: .semibold))
                    Text(citation.chipLabel)
                        .font(.system(size: 12, weight: .medium))
                        .underline(linkHovered, color: accentColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(accentColor)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { linkHovered = $0 }
            .t3Tooltip("Jump to cited message and highlight text")

            // Right-side pencil Edit button (exact T3 `AssistantCitationChip` PopoverTrigger)
            Button {
                showingEditor = true
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accentColor.opacity(0.85))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Edit annotation")
            .popover(isPresented: $showingEditor, arrowEdge: .top) {
                CitationCommentEditorView(
                    quotedText: citation.quotedText,
                    initialComment: citation.comment,
                    isEditing: true,
                    onSave: { updated in
                        onUpdateComment(updated)
                        showingEditor = false
                    },
                    onCancel: {
                        showingEditor = false
                    }
                )
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Remove citation")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(accentColor.opacity(colorScheme == .dark ? 0.13 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(accentColor.opacity(0.25), lineWidth: 0.7)
        )
    }
}

// MARK: - 1:1 T3 Code Interactive Composer File & Skill Context Chips (`FileTagChip` + `SkillChipPopover`)

struct ComposerFileMentionChip: View {
    let path: String
    let isImage: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    private var accent: Color {
        if isImage {
            return colorScheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x059669)
        }
        return colorScheme == .dark ? Color(hex: 0x70B8FF) : Color(hex: 0x1565C0)
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 4) {
                    PierreFileIconView(path: path, size: 12.5)
                    Text((path as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .medium))
                        .underline(hovered, color: accent)
                        .lineLimit(1)
                }
                .foregroundStyle(accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .t3Tooltip(verbatim: isImage
                ? String(localized: "Click to preview image: \(path)")
                : String(localized: "Click to inspect file in right sidebar: \(path)"))

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 15, height: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Remove reference")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(accent.opacity(colorScheme == .dark ? 0.13 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(accent.opacity(0.24), lineWidth: 0.7)
        )
    }
}

struct ComposerSkillMentionChip: View {
    let name: String
    let skill: SkillScanner.Skill?
    let onViewInstructions: (String) -> Void
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    @State private var showingPopover = false

    private var accent: Color {
        colorScheme == .dark ? Color(hex: 0xB894FF) : Color(hex: 0x6D28D9)
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                showingPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("#\(skill?.name ?? name)")
                        .font(.system(size: 12, weight: .medium))
                        .underline(hovered, color: accent)
                        .lineLimit(1)
                }
                .foregroundStyle(accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .t3Tooltip("Preview skill summary and instructions")
            .popover(isPresented: $showingPopover, arrowEdge: .top) {
                SkillQuickPreviewPopover(
                    name: skill?.name ?? name,
                    description: skill?.description,
                    sourceLabel: skill?.source.label,
                    instructionsPath: skill?.path,
                    onViewInstructions: { path in
                        showingPopover = false
                        onViewInstructions(path)
                    }
                )
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 15, height: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Remove skill")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(accent.opacity(0.26), lineWidth: 0.7)
        )
    }
}

/// Exact 1:1 T3 Code `SkillChipPopover` (`SkillInlineText.tsx:122-151`):
/// displays skill title, description/summary, and "View instructions" button opening `SKILL.md` in right sidebar.
struct SkillQuickPreviewPopover: View {
    let name: String
    let description: String?
    let sourceLabel: String?
    let instructionsPath: String?
    let onViewInstructions: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let sourceLabel, !sourceLabel.isEmpty {
                    Text(sourceLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }

            Text((description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                 ? description!
                 : String(localized: "No description is available for this skill."))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let path = instructionsPath, !path.isEmpty {
                Button {
                    onViewInstructions(path)
                } label: {
                    Label("View instructions", systemImage: "doc.text")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .t3Tooltip("Open SKILL.md in right sidebar")
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

// MARK: - 1:1 T3 Code Expanded Image Lightbox (`ExpandedImageDialog.tsx`)

struct ExpandedImagePreviewItem: Identifiable, Equatable {
    let id: String
    let name: String
    let image: NSImage
}

struct ExpandedImageLightboxOverlay: View {
    let items: [ExpandedImagePreviewItem]
    @State var currentIndex: Int
    let onClose: () -> Void

    @State private var zoomScale: CGFloat = 1.0

    private var currentItem: ExpandedImagePreviewItem? {
        guard !items.isEmpty else { return nil }
        let idx = ((currentIndex % items.count) + items.count) % items.count
        return items[idx]
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.82)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            if let item = currentItem {
                VStack(spacing: 12) {
                    ZStack {
                        ScrollView([.horizontal, .vertical], showsIndicators: zoomScale > 1.01) {
                            Image(nsImage: item.image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .scaleEffect(zoomScale)
                                .frame(
                                    maxWidth: zoomScale > 1.01 ? nil : 920,
                                    maxHeight: zoomScale > 1.01 ? nil : 620
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
                                .onTapGesture(count: 2) {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        zoomScale = zoomScale > 1.05 ? 1.0 : 2.0
                                    }
                                }
                        }
                        .frame(maxWidth: 940, maxHeight: 640)
                    }

                    HStack(spacing: 12) {
                        Text(items.count > 1 ? "\(item.name) (\(currentIndex + 1)/\(items.count))" : item.name)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.14)) { zoomScale = max(0.5, zoomScale - 0.25) }
                            } label: {
                                Image(systemName: "minus.magnifyingglass")
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .t3Tooltip("Zoom out")

                            Text("\(Int((zoomScale * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 40)

                            Button {
                                withAnimation(.easeInOut(duration: 0.14)) { zoomScale = min(4.0, zoomScale + 0.25) }
                            } label: {
                                Image(systemName: "plus.magnifyingglass")
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .t3Tooltip("Zoom in")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.12), in: Capsule())
                    }
                }
                .padding(36)
            }

            // Close button (top-right)
            VStack {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])
                    .t3Tooltip("Close preview", shortcut: "Esc", side: .bottom)
                    .padding(18)
                }
                Spacer()
            }

            // Prev / Next navigation arrows when multiple images exist
            if items.count > 1 {
                HStack {
                    Button {
                        zoomScale = 1.0
                        currentIndex = (currentIndex - 1 + items.count) % items.count
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip("Previous image", side: .right)
                    .padding(.leading, 18)

                    Spacer()

                    Button {
                        zoomScale = 1.0
                        currentIndex = (currentIndex + 1) % items.count
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip("Next image", side: .left)
                    .padding(.trailing, 18)
                }
            }
        }
    }
}
