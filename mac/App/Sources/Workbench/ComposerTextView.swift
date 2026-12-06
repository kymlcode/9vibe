import AppKit
import SwiftUI
import WorkbenchCore

/// Inline clickable reference detected inside `ComposerTextView` (`@file` or `#skill`).
struct ComposerInlineMention: Equatable, Identifiable {
    enum Kind: String, Equatable {
        case file
        case skill
    }
    let kind: Kind
    let value: String
    let range: NSRange
    var id: String { "\(kind.rawValue):\(range.location):\(value)" }

    /// Extracts all completed `@file` and `#skill` tokens from `text`.
    static func extract(from text: String) -> [ComposerInlineMention] {
        let ns = text as NSString
        let len = ns.length
        guard len >= 2 else { return [] }
        var out: [ComposerInlineMention] = []
        var i = 0
        while i < len {
            let ch = ns.character(at: i)
            let isAtStart = (i == 0) || isBoundary(ns.character(at: i - 1))
            if isAtStart && (ch == 0x40 || ch == 0x23) { // '@' or '#'
                let kind: Kind = (ch == 0x40) ? .file : .skill
                var end = i + 1
                while end < len && !isWhitespace(ns.character(at: end)) {
                    end += 1
                }
                let tokenLen = end - i
                if tokenLen >= 2 {
                    let rawValue = ns.substring(with: NSRange(location: i + 1, length: tokenLen - 1))
                    let trimmed = trimTrailingPunctuation(rawValue)
                    if !trimmed.isEmpty {
                        let range = NSRange(location: i, length: 1 + (trimmed as NSString).length)
                        out.append(ComposerInlineMention(kind: kind, value: trimmed, range: range))
                    }
                }
                i = end
            } else {
                i += 1
            }
        }
        return out
    }

    private static func isWhitespace(_ u: unichar) -> Bool {
        u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0x3000
    }

    private static func isBoundary(_ u: unichar) -> Bool {
        isWhitespace(u) || u == 0x28 || u == 0x5B || u == 0x2C || u == 0x3A || u == 0xFF0C || u == 0x3002
    }

    private static func trimTrailingPunctuation(_ s: String) -> String {
        var result = s
        let trailing: Set<Character> = [",", ";", ":", ")", "]", "}", "，", "。", "；", "：", "）", "】"]
        while let last = result.last, trailing.contains(last) {
            result.removeLast()
        }
        return result
    }
}

/// Imperative handle allowing SwiftUI views to replace a trigger range (`@`, `#`, `/`) or focus the native `NSTextView`.
@MainActor
final class ComposerEditorController {
    fileprivate weak var textView: ComposerNSTextView?

    func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }

    /// Whether the editor is where typing goes now.
    var hasFocus: Bool {
        guard let tv = textView else { return false }
        return tv.window?.isKeyWindow == true && tv.window?.firstResponder === tv
    }

    /// True while an input method (Chinese, Japanese) is composing: its Esc belongs to the input method.
    var isComposingText: Bool { textView?.hasMarkedText() ?? false }

    /// Focuses the composer and places the caret at the very end of the draft (1:1 T3 Code `focusAtEnd()`).
    func focusAtEnd() {
        guard let tv = textView else { return }
        if tv.hasMarkedText() {
            tv.unmarkText()
        }
        let end = (tv.string as NSString).length
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: end, length: 0))
        tv.scrollRangeToVisible(NSRange(location: end, length: 0))
    }

    func replace(utf16Range: NSRange, with replacement: String) {
        guard let tv = textView else { return }
        // Commit/clear any marked IME range safely before applying programmatic replacement.
        if tv.hasMarkedText() {
            tv.unmarkText()
        }
        let storage = tv.string as NSString
        let safeLoc = max(0, min(storage.length, utf16Range.location))
        let safeLen = max(0, min(storage.length - safeLoc, utf16Range.length))
        let clamped = NSRange(location: safeLoc, length: safeLen)
        if tv.shouldChangeText(in: clamped, replacementString: replacement) {
            tv.replaceCharacters(in: clamped, with: replacement)
            tv.didChangeText()
            let newPos = safeLoc + (replacement as NSString).length
            tv.setSelectedRange(NSRange(location: newPos, length: 0))
            tv.window?.makeFirstResponder(tv)
        }
    }

    func removeMention(range: NSRange) {
        guard let tv = textView else { return }
        let storage = tv.string as NSString
        let safeLoc = max(0, min(storage.length, range.location))
        var safeLen = max(0, min(storage.length - safeLoc, range.length))
        // Also eat one trailing space if present so removal feels crisp.
        if safeLoc + safeLen < storage.length && storage.character(at: safeLoc + safeLen) == 0x20 {
            safeLen += 1
        }
        replace(utf16Range: NSRange(location: safeLoc, length: safeLen), with: "")
    }
}

/// Native AppKit `NSTextView` composer editor that guarantees:
/// - Full IME support (Chinese Pinyin/Wubi/Zhuyin, Japanese, Korean, dead-key accents): NEVER overwrites `textView.string`
///   while `hasMarkedText()` is true, and routes Return/Esc/Tab/Arrow keys to the IME candidate window during composition.
/// - Working `⌘C`/`⌘V`/`⌘X`/`⌘A`/`⌘Z`/`⇧⌘Z` and clipboard image paste on `⌘V`.
/// - Live caret UTF-16 offset tracking for `@` / `#` / `/` menus and arrow/tab/enter menu navigation.
/// - T3 Code inline hyperlink styling and click-to-open for `@file` and `#skill` mentions using layout temporary attributes
///   (so IME and undo stack stay completely intact).
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var cursorUTF16: Int
    @Binding var measuredHeight: CGFloat
    @Binding var isComposing: Bool
    let controller: ComposerEditorController
    let isCommandMenuOpen: Bool
    let onSubmit: () -> Void
    let onMenuMove: (Int) -> Void
    let onMenuSelect: () -> Void
    let onMenuDismiss: () -> Void
    let onPasteImage: () -> Bool
    let onTapMention: (ComposerInlineMention) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> ComposerScrollView {
        let scrollView = ComposerScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        let slimScroller = SlimTimelineScroller()
        slimScroller.scrollerStyle = .overlay
        scrollView.verticalScroller = slimScroller
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        // Explicit TextKit 1 stack with infinite vertical container so text NEVER wraps at width 0 or stacks lines.
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        textContainer.lineFragmentPadding = 2
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let paragraph = Self.defaultParagraphStyle()
        let textView = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 36), textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true
        let baseFont = NSFont.systemFont(ofSize: 13.5)
        textView.font = baseFont
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.labelColor
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 34)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        Self.applyParagraphStyle(to: textView)
        context.coordinator.lastSyncedText = text

        scrollView.documentView = textView
        scrollView.onWidthChanged = { [weak coord = context.coordinator] in
            coord?.recalculateHeight()
        }
        controller.textView = textView
        context.coordinator.textView = textView

        DispatchQueue.main.async {
            scrollView.syncTextViewWidth()
            context.coordinator.refreshMentionStyling()
            context.coordinator.recalculateHeight()
        }
        return scrollView
    }

    func updateNSView(_ scrollView: ComposerScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        controller.textView = textView
        textView.coordinator = context.coordinator
        scrollView.onWidthChanged = { [weak coord = context.coordinator] in
            coord?.recalculateHeight()
        }
        scrollView.syncTextViewWidth()

        // CRITICAL IME GUARD: while Chinese/Japanese/Korean/accent IME has active marked (preedit) text,
        // NEVER touch `textView.string` or selection — doing so deletes the user's composing characters!
        if textView.hasMarkedText() || context.coordinator.isEditingFromTextView {
            return
        }

        if textView.string != text {
            context.coordinator.lastSyncedText = text
            let sel = textView.selectedRange()
            textView.string = text
            Self.applyParagraphStyle(to: textView)
            let newLoc = min((text as NSString).length, sel.location)
            textView.setSelectedRange(NSRange(location: newLoc, length: 0))
            context.coordinator.refreshMentionStyling()
            context.coordinator.recalculateHeight()
        }
    }

    static func defaultParagraphStyle() -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3.0
        p.minimumLineHeight = 18.5
        p.lineBreakMode = .byWordWrapping
        return p
    }

    static func applyParagraphStyle(to textView: NSTextView) {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        let para = defaultParagraphStyle()
        let font = NSFont.systemFont(ofSize: 13.5)
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttributes([
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: para,
        ], range: full)
        storage.endEditing()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: ComposerNSTextView?
        var isEditingFromTextView = false
        var lastSyncedText = ""
        var cachedMentions: [ComposerInlineMention] = []

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func updateComposingFlag(_ composing: Bool) {
            if parent.isComposing != composing {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.isComposing = composing
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            let composing = tv.hasMarkedText()
            updateComposingFlag(composing)
            recalculateHeight()

            // Wait until IME composition commits before syncing SwiftUI binding so SwiftUI never re-enters
            // updateNSView mid-composition and clears marked text.
            if composing {
                return
            }

            isEditingFromTextView = true
            defer { isEditingFromTextView = false }

            let next = tv.string
            lastSyncedText = next
            if tv.typingAttributes[.paragraphStyle] == nil {
                tv.typingAttributes = [
                    .font: NSFont.systemFont(ofSize: 13.5),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: ComposerTextView.defaultParagraphStyle(),
                ]
            }
            if parent.text != next {
                parent.text = next
            }
            let pos = tv.selectedRange().location
            if parent.cursorUTF16 != pos {
                parent.cursorUTF16 = pos
            }
            refreshMentionStyling()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView else { return }
            if tv.hasMarkedText() {
                updateComposingFlag(true)
                return
            }
            updateComposingFlag(false)
            let pos = tv.selectedRange().location
            if parent.cursorUTF16 != pos {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let tv = self.textView, !tv.hasMarkedText() else { return }
                    self.parent.cursorUTF16 = pos
                }
            }
        }

        /// Applies live 1:1 T3 Code Markdown visual highlighting + clickable `@file` / `#skill` hyperlinks
        /// using `NSLayoutManager` temporary attributes so the raw Markdown string, undo stack, and IME stay untouched.
        func refreshMentionStyling() {
            guard let tv = textView, let lm = tv.layoutManager else { return }
            let str = tv.string
            let fullRange = NSRange(location: 0, length: (str as NSString).length)
            if fullRange.length > 0 {
                lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fullRange)
                lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)
                lm.removeTemporaryAttribute(.font, forCharacterRange: fullRange)
                lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: fullRange)
                lm.removeTemporaryAttribute(.underlineColor, forCharacterRange: fullRange)
                lm.removeTemporaryAttribute(.strikethroughStyle, forCharacterRange: fullRange)
                lm.removeTemporaryAttribute(.strikethroughColor, forCharacterRange: fullRange)
            }
            guard !tv.hasMarkedText() else {
                cachedMentions = []
                return
            }

            let isDark = tv.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let baseSize: CGFloat = 13.5
            let boldFont = NSFont.systemFont(ofSize: baseSize, weight: .semibold)
            let italicFont = NSFontManager.shared.convert(NSFont.systemFont(ofSize: baseSize), toHaveTrait: .italicFontMask)
            let monoFont = NSFont.monospacedSystemFont(ofSize: baseSize - 1, weight: .regular)
            let dimColor = NSColor.tertiaryLabelColor
            let codeBg = isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.055)
            let blockCodeBg = isDark ? NSColor.white.withAlphaComponent(0.055) : NSColor.black.withAlphaComponent(0.04)
            let markerAccent = isDark
                ? NSColor(srgbRed: 0.56, green: 0.78, blue: 1.0, alpha: 0.9)
                : NSColor(srgbRed: 0.14, green: 0.44, blue: 0.85, alpha: 0.9)
            let checkGreen = NSColor.systemGreen

            // 1. Live Markdown syntax spans
            let mdSpans = ComposerMarkdown.styleSpans(in: str)
            for span in mdSpans {
                guard span.range.location >= 0,
                      span.range.location + span.range.length <= fullRange.length else { continue }
                switch span.kind {
                case .syntaxDim:
                    lm.addTemporaryAttribute(.foregroundColor, value: dimColor, forCharacterRange: span.range)
                case .heading(let level):
                    let hSize: CGFloat = switch level {
                    case 1: 17.0
                    case 2: 15.5
                    case 3: 14.5
                    default: 13.5
                    }
                    lm.addTemporaryAttribute(.font, value: NSFont.systemFont(ofSize: hSize, weight: .bold), forCharacterRange: span.range)
                case .bold:
                    lm.addTemporaryAttribute(.font, value: boldFont, forCharacterRange: span.range)
                case .italic:
                    lm.addTemporaryAttribute(.font, value: italicFont, forCharacterRange: span.range)
                case .strikethrough:
                    lm.addTemporaryAttributes([
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: NSColor.secondaryLabelColor,
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ], forCharacterRange: span.range)
                case .inlineCode:
                    lm.addTemporaryAttributes([
                        .font: monoFont,
                        .backgroundColor: codeBg,
                    ], forCharacterRange: span.range)
                case .codeBlock:
                    lm.addTemporaryAttributes([
                        .font: monoFont,
                        .backgroundColor: blockCodeBg,
                    ], forCharacterRange: span.range)
                case .codeFence:
                    lm.addTemporaryAttributes([
                        .font: monoFont,
                        .foregroundColor: dimColor,
                        .backgroundColor: blockCodeBg,
                    ], forCharacterRange: span.range)
                case .blockquote:
                    lm.addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: span.range)
                case .blockquoteMarker:
                    lm.addTemporaryAttributes([
                        .foregroundColor: markerAccent,
                        .font: boldFont,
                    ], forCharacterRange: span.range)
                case .listMarker:
                    lm.addTemporaryAttributes([
                        .foregroundColor: markerAccent,
                        .font: NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .semibold),
                    ], forCharacterRange: span.range)
                case .taskChecked:
                    lm.addTemporaryAttributes([
                        .foregroundColor: checkGreen,
                        .font: monoFont,
                    ], forCharacterRange: span.range)
                case .taskUnchecked:
                    lm.addTemporaryAttributes([
                        .foregroundColor: markerAccent,
                        .font: monoFont,
                    ], forCharacterRange: span.range)
                case .horizontalRule:
                    lm.addTemporaryAttribute(.foregroundColor, value: dimColor, forCharacterRange: span.range)
                }
            }

            // 2. Inline clickable `@file` & `#skill` mentions (always layered on top of Markdown styling)
            let mentions = ComposerInlineMention.extract(from: str)
            cachedMentions = mentions
            let fileColor = isDark
                ? NSColor(srgbRed: 0.44, green: 0.72, blue: 1.0, alpha: 1.0)
                : NSColor(srgbRed: 0.08, green: 0.42, blue: 0.85, alpha: 1.0)
            let skillColor = isDark
                ? NSColor(srgbRed: 0.72, green: 0.58, blue: 1.0, alpha: 1.0)
                : NSColor(srgbRed: 0.44, green: 0.25, blue: 0.82, alpha: 1.0)

            for m in mentions {
                guard m.range.location + m.range.length <= fullRange.length else { continue }
                let color = (m.kind == .file) ? fileColor : skillColor
                lm.addTemporaryAttributes([
                    .foregroundColor: color,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: color.withAlphaComponent(0.45),
                ], forCharacterRange: m.range)
            }
        }

        func mention(at point: NSPoint) -> ComposerInlineMention? {
            guard let tv = textView, !tv.hasMarkedText(), !cachedMentions.isEmpty,
                  let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
            let containerPoint = NSPoint(
                x: point.x - tv.textContainerOrigin.x,
                y: point.y - tv.textContainerOrigin.y
            )
            var fraction: CGFloat = 0
            let idx = lm.characterIndex(for: containerPoint, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
            let nsLen = (tv.string as NSString).length
            guard idx < nsLen else { return nil }
            // Verify pointer actually lands inside the glyph's bounding rect (not trailing empty line area).
            let glyphIndex = lm.glyphIndexForCharacter(at: idx)
            let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: tc)
            guard glyphRect.insetBy(dx: -3, dy: -2).contains(containerPoint) else { return nil }
            return cachedMentions.first { NSLocationInRange(idx, $0.range) }
        }

        func recalculateHeight() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            guard tc.containerSize.width >= 40 else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            let desired = min(180, max(36, ceil(used.height + tv.textContainerInset.height * 2 + 6)))
            if abs(parent.measuredHeight - desired) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.measuredHeight = desired
                }
            }
        }
    }
}

/// Dedicated scroll view for `ComposerTextView` that always keeps the inner `NSTextView` and `NSTextContainer`
/// width synchronized to `contentSize.width`, preventing narrow/zero-width wrapping and overlapping lines.
final class ComposerScrollView: NSScrollView {
    var onWidthChanged: (() -> Void)?
    private var lastSyncedWidth: CGFloat = 0

    override func layout() {
        super.layout()
        syncTextViewWidth()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncTextViewWidth()
    }

    func syncTextViewWidth() {
        guard let tv = documentView as? NSTextView else { return }
        let width = contentSize.width
        guard width >= 40 else { return }
        let height = max(34, contentSize.height)
        let containerWidth = max(40, width - tv.textContainerInset.width * 2)

        var widthChanged = false
        if abs(tv.frame.width - width) > 0.5 {
            var frame = tv.frame
            frame.size.width = width
            if frame.size.height < height { frame.size.height = height }
            tv.frame = frame
            widthChanged = true
        }
        if abs(tv.minSize.height - height) > 0.5 {
            tv.minSize = NSSize(width: 0, height: height)
        }
        if let tc = tv.textContainer {
            if abs(tc.containerSize.width - containerWidth) > 0.5 || tc.containerSize.height < 1_000_000 {
                tc.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
                widthChanged = true
            }
        }
        if widthChanged || abs(lastSyncedWidth - width) > 0.5 {
            lastSyncedWidth = width
            if let lm = tv.layoutManager, let tc = tv.textContainer {
                lm.invalidateLayout(forCharacterRange: NSRange(location: 0, length: (tv.string as NSString).length), actualCharacterRange: nil)
                lm.ensureLayout(for: tc)
            }
            tv.needsDisplay = true
            onWidthChanged?()
        }
    }
}

final class ComposerNSTextView: NSTextView {
    weak var coordinator: ComposerTextView.Coordinator?
    private var mouseDownPoint: NSPoint?
    private var mouseDownMention: ComposerInlineMention?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func applyComposerCursor(for event: NSEvent) {
        if T3TooltipController.shared.shouldSuppressTextCursor {
            T3TooltipController.shared.restoreExpectedCursor()
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if coordinator?.mention(at: pt) != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    override func resetCursorRects() {
        guard !T3TooltipController.shared.shouldSuppressTextCursor else { return }
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .iBeam)
    }

    override func cursorUpdate(with event: NSEvent) {
        applyComposerCursor(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        applyComposerCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        applyComposerCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        if !T3TooltipController.shared.shouldSuppressTextCursor {
            NSCursor.arrow.set()
        } else {
            T3TooltipController.shared.restoreExpectedCursor()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mouseDownPoint = pt
        mouseDownMention = coordinator?.mention(at: pt)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        defer {
            mouseDownPoint = nil
            mouseDownMention = nil
        }
        guard let downPt = mouseDownPoint, let mention = mouseDownMention else { return }
        let upPt = convert(event.locationInWindow, from: nil)
        let moved = hypot(upPt.x - downPt.x, upPt.y - downPt.y)
        // Fire hyperlink click only on a clean tap (no drag selection and no active IME composition).
        if moved < 4, selectedRange().length == 0, !hasMarkedText(),
           coordinator?.mention(at: upPt) == mention {
            coordinator?.parent.onTapMention(mention)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        coordinator?.updateComposingFlag(hasMarkedText())
        coordinator?.recalculateHeight()
    }

    override func unmarkText() {
        super.unmarkText()
        coordinator?.updateComposingFlag(false)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        if !hasMarkedText() {
            coordinator?.updateComposingFlag(false)
            // Ensure committed IME text immediately syncs to SwiftUI even if delegate fired before unmark.
            if let coord = coordinator {
                coord.isEditingFromTextView = true
                let next = self.string
                coord.lastSyncedText = next
                if coord.parent.text != next {
                    coord.parent.text = next
                }
                let pos = selectedRange().location
                if coord.parent.cursorUTF16 != pos {
                    coord.parent.cursorUTF16 = pos
                }
                coord.isEditingFromTextView = false
                coord.refreshMentionStyling()
                coord.recalculateHeight()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        coordinator?.refreshMentionStyling()
    }

    /// Applies a `ComposerMarkdown.Edit` through `shouldChangeText`/`didChangeText` so macOS Undo/Redo works natively.
    @discardableResult
    private func applyMarkdownEdit(_ edit: ComposerMarkdown.Edit) -> Bool {
        let storage = self.string as NSString
        let loc = max(0, min(storage.length, edit.range.location))
        let len = max(0, min(storage.length - loc, edit.range.length))
        let safeRange = NSRange(location: loc, length: len)
        guard shouldChangeText(in: safeRange, replacementString: edit.replacement) else { return false }
        replaceCharacters(in: safeRange, with: edit.replacement)
        didChangeText()
        let newTotal = (self.string as NSString).length
        let selLoc = max(0, min(newTotal, edit.selectedRange.location))
        let selLen = max(0, min(newTotal - selLoc, edit.selectedRange.length))
        setSelectedRange(NSRange(location: selLoc, length: selLen))
        scrollRangeToVisible(NSRange(location: selLoc, length: selLen))
        return true
    }

    /// Explicitly handles standard macOS edit shortcuts (`⌘C`, `⌘V`, `⌘X`, `⌘A`, `⌘Z`, `⇧⌘Z`)
    /// plus T3 Code Markdown inline formatting shortcuts (`⌘B` bold, `⌘I` italic, `⌘E` code, `⇧⌘X` strike).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Key equivalents go to every view of the window, not just the focused one: without this the composer would take
        // ⌘V/⌘C/⌘A from any other field (the browser's address bar).
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        if hasMarkedText() {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }

        if flags == .command {
            switch chars {
            case "c":
                copy(nil)
                return true
            case "x":
                cut(nil)
                return true
            case "a":
                selectAll(nil)
                return true
            case "z":
                undoManager?.undo()
                return true
            case "v":
                return handlePasteAction()
            case "b":
                return applyMarkdownEdit(ComposerMarkdown.toggleInlineWrap(in: string, selection: selectedRange(), marker: "**"))
            case "i":
                return applyMarkdownEdit(ComposerMarkdown.toggleInlineWrap(in: string, selection: selectedRange(), marker: "*"))
            case "e":
                return applyMarkdownEdit(ComposerMarkdown.toggleInlineWrap(in: string, selection: selectedRange(), marker: "`"))
            default:
                break
            }
        } else if flags == [.command, .shift], chars == "z" {
            undoManager?.redo()
            return true
        } else if flags == [.command, .shift], chars == "v" {
            pasteAsPlainText(nil)
            return true
        } else if flags == [.command, .shift], chars == "x" {
            return applyMarkdownEdit(ComposerMarkdown.toggleInlineWrap(in: string, selection: selectedRange(), marker: "~~"))
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        _ = handlePasteAction()
    }

    private func handlePasteAction() -> Bool {
        let pb = NSPasteboard.general
        let hasPlainString = (pb.string(forType: .string)?.isEmpty == false)
        let hasImage = pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
        if hasImage && !hasPlainString, let coord = coordinator, coord.parent.onPasteImage() {
            return true
        }
        pasteAsPlainText(nil)
        return true
    }

    override func keyDown(with event: NSEvent) {
        // Never intercept while an IME (Chinese / Japanese / Korean / dead keys) is composing marked text.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        guard let coord = coordinator else {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if coord.parent.isCommandMenuOpen {
            switch event.keyCode {
            case 126: // Up arrow
                coord.parent.onMenuMove(-1)
                return
            case 125: // Down arrow
                coord.parent.onMenuMove(1)
                return
            case 48, 36, 76: // Tab, Return, Keypad Enter
                if !flags.contains(.shift) {
                    coord.parent.onMenuSelect()
                    return
                }
            case 53: // Escape
                coord.parent.onMenuDismiss()
                return
            default:
                break
            }
        }

        // Tab / Shift+Tab inside Markdown lists or fenced code blocks (1:1 T3 Code `listIndentForTab` / `listOutdentForTab`).
        if event.keyCode == 48 {
            if flags.isEmpty, let edit = ComposerMarkdown.indentForTab(in: string, selection: selectedRange()) {
                applyMarkdownEdit(edit)
                return
            }
            if flags == .shift, let edit = ComposerMarkdown.outdentForShiftTab(in: string, selection: selectedRange()) {
                applyMarkdownEdit(edit)
                return
            }
        }

        // Return / Keypad Enter:
        // - ⌘Return: always submits (even inside a code block).
        // - Shift+Return / Option+Return: smart Markdown list/blockquote/code-block continuation + sibling renumbering.
        // - Plain Return: continues inside an open fenced code block or exits an empty list marker; otherwise submits.
        if event.keyCode == 36 || event.keyCode == 76 {
            if flags == .command {
                coord.parent.onSubmit()
                return
            }
            if flags.contains(.shift) || flags.contains(.option) {
                if let edit = ComposerMarkdown.listContinuationForNewline(in: string, selection: selectedRange(), plainEnter: false) {
                    applyMarkdownEdit(edit)
                } else {
                    insertNewline(nil)
                }
                return
            }
            if flags.isEmpty {
                if let edit = ComposerMarkdown.listContinuationForNewline(in: string, selection: selectedRange(), plainEnter: true) {
                    applyMarkdownEdit(edit)
                    return
                }
                coord.parent.onSubmit()
                return
            }
        }

        // Typing a surround opener (`(`, `[`, `{`, `*`, `_`, `` ` ``, `~`, `"`, `'`) with non-empty selection wraps it (1:1 T3 Code).
        if selectedRange().length > 0,
           !flags.contains(.command),
           !flags.contains(.control),
           !flags.contains(.option),
           let typed = event.characters,
           typed.count == 1,
           let edit = ComposerMarkdown.surroundSelection(in: string, selection: selectedRange(), typedCharacter: typed) {
            applyMarkdownEdit(edit)
            return
        }

        super.keyDown(with: event)
    }
}
