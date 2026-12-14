import CoreGraphics
import CoreText
import Foundation

/// The text under the picture: two lines typed letter by letter and deleted again, with a block cursor.
final class HeroTypewriter {
    /// In the units all positions below are in.
    static let width = 740.0, height = 244.0
    static let density = 2
    static let pixelWidth = Int(width) * density, pixelHeight = Int(height) * density

    /// All that decides what the text looks like. Only a change is drawn.
    struct Moment: Equatable {
        var beat = 0
        var typed1 = 0, typed2 = 0
        var cursorLine = 1
        var cursorOn = true
        /// How visible the small text is, 0 to 4.
        var small = 0
    }

    /// The widest a headline, the small text and the box of the line above may be, so that the cursor still fits.
    static let headlineRoom = 700.0, captionRoom = 720.0, kickerRoom = 690.0

    private let palette: HeroPalette
    private let language: HeroLanguage
    private var beats: [HeroScore.Beat] { language.beats }
    private let context: CGContext

    init(palette: HeroPalette, language: HeroLanguage) {
        (self.palette, self.language) = (palette, language)
        context = CGContext(data: nil, width: Self.pixelWidth, height: Self.pixelHeight, bitsPerComponent: 8, bytesPerRow: Self.pixelWidth * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(Self.density), y: CGFloat(Self.density))
    }

    static func moment(beat: Int, seconds: Double, line1: Int, line2: Int) -> Moment {
        let total = line1 + line2
        let typedAt = 0.72, deleteFrom = HeroScore.beatSeconds - 0.74, deletedAt = HeroScore.beatSeconds - 0.06
        func unit(_ x: Double) -> Double { min(1, max(0, x)) }
        var moment = Moment(beat: beat, typed1: line1, typed2: line2, cursorLine: 2)
        var small = 1.0
        func show(_ count: Int) {
            (moment.typed1, moment.typed2) = (min(count, line1), max(0, count - line1))
            moment.cursorLine = count <= line1 ? 1 : 2
        }
        if seconds < typedAt {
            show(Int(unit(seconds / typedAt) * Double(total) + 0.001))
            small = unit((seconds - 0.12) / 0.28)
        } else if seconds >= deleteFrom {
            show(total - Int((unit((seconds - deleteFrom) / (deletedAt - deleteFrom)) * Double(total)).rounded(.up)))
            small = unit(1 - (seconds - deleteFrom) / 0.28)
        } else {
            moment.cursorOn = Int((seconds - typedAt) * 2.5) % 2 == 0
        }
        moment.small = Int((small * 4).rounded())
        return moment
    }

    func moment(beat: Int, seconds: Double) -> Moment {
        Self.moment(beat: beat, seconds: seconds, line1: beats[beat].line1.count, line2: beats[beat].line2.count)
    }

    /// Premultiplied RGBA, from the top.
    func draw(_ moment: Moment) -> UnsafeRawPointer {
        let beat = beats[moment.beat], cx = Self.width / 2
        context.clear(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        let smallAlpha = Double(moment.small) / 4

        if moment.small > 0 {
            let font = kickerFont(beat.kicker)
            let line = text(beat.kicker, font, palette.muted, alpha: smallAlpha)
            let w = (Self.length(line) + 40).rounded(), h = 36.0, x = (cx - w / 2).rounded(), y = 12.0
            fill(palette.ink, (palette.light ? 0.06 : 0.08) * smallAlpha, [(x + 4, y, w - 8, h)])
            fill(palette.ink, (palette.light ? 0.06 : 0.08) * smallAlpha, [(x, y + 4, w, h - 8)])
            fill(palette.ink, (palette.light ? 0.14 : 0.16) * smallAlpha, [(x + 4, y, w - 8, 2), (x + 4, y + h - 2, w - 8, 2), (x, y + 4, 2, h - 8), (x + w - 2, y + 4, 2, h - 8)])
            // The square stands before the text: at its right in a language written right to left.
            let rtl = language.isRightToLeft
            fill(palette.accent, smallAlpha, [(rtl ? x + w - 19 : x + 12, y + 14, 7, 7)])
            put(line, font, x: cx + (rtl ? -6 : 6) - Self.length(line) / 2, middle: y + h / 2 + 1)
        }

        // Each line is laid out whole and only its typed letters are drawn, so every letter stands where it does in the
        // complete line: a right-to-left line grows from its right end, and a Latin word or a number inside it in its own
        // direction, without the rest moving. The cursor follows the last typed letter, on the side its run is written to.
        var cursors: [Double] = []
        for (whole, typed, middle, color) in [(beat.line1, moment.typed1, 98.0, palette.ink), (beat.line2, moment.typed2, 162.0, palette.accent)] {
            let font = headlineFont(whole)
            let line = text(whole, font, color)
            let x = (cx - Self.length(line) / 2).rounded()
            let units = String(whole.prefix(typed)).utf16.count
            putTyped(line, units: units, font: font, x: x, middle: middle)
            if let last = Self.lastLetter(line, units: units) {
                cursors.append(x + (last.rightToLeft ? last.minX - 20 : last.maxX + 8))
            } else {
                cursors.append(cursors.isEmpty ? cx - 6 : x + (language.isRightToLeft ? Self.length(line) - 20 : 8))
            }
        }
        if moment.cursorOn {
            let first = moment.cursorLine == 1
            fill(palette.accent, 1, [(cursors[first ? 0 : 1].rounded(), (first ? 98 : 162) - 23, 12, 46)])
        }

        if moment.small > 0 {
            let font = captionFont(beat.sub)
            let line = text(beat.sub, font, palette.muted, alpha: smallAlpha)
            put(line, font, x: cx - Self.length(line) / 2, middle: 218)
        }
        return UnsafeRawPointer(context.data!)
    }

    // MARK: fonts and text

    private static func system(_ size: CGFloat, weight: CGFloat) -> CTFont {
        let plain = CTFontCreateUIFontForLanguage(.system, size, nil)!
        let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]] as CFDictionary
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(plain), traits), size, nil)
    }

    private enum Role { case kicker, headline, caption }
    private var fonts: [String: CTFont] = [:]

    private func font(_ role: Role, _ size: CGFloat) -> CTFont {
        let key = "\(role) \(size)"
        if let font = fonts[key] { return font }
        let font = switch role {
        case .kicker: language.monospacedKicker ? CTFontCreateWithName("Menlo-Bold" as CFString, size, nil) : Self.system(size, weight: 0.3)
        case .headline: Self.system(size, weight: 0.4)
        case .caption: Self.system(size, weight: 0.23)
        }
        fonts[key] = font
        return font
    }

    /// The role's size, or a smaller one (whole points) when `string` is wider than `room` at it.
    private func fitted(_ role: Role, _ size: CGFloat, _ string: String, room: Double) -> CTFont {
        let length = Self.length(text(string, font(role, size), palette.ink))
        guard length > room else { return font(role, size) }
        return font(role, (size * CGFloat(room / length)).rounded(.down))
    }

    private func kickerFont(_ string: String) -> CTFont { fitted(.kicker, 20, string, room: Self.kickerRoom) }
    private func captionFont(_ string: String) -> CTFont { fitted(.caption, language.isCJK ? 22 : 20, string, room: Self.captionRoom) }

    /// The size picked for the number of letters, made smaller when the line is still wider than its room.
    private func headlineFont(_ whole: String) -> CTFont {
        let letters = whole.count
        let size: CGFloat = language.isCJK ? (letters >= 10 ? 50 : 56) : (letters >= 21 ? 42 : 46)
        return fitted(.headline, size, whole, room: Self.headlineRoom)
    }

    /// The headline's size for a line: for the tests.
    func headlineSize(_ whole: String) -> Double { Double(CTFontGetSize(headlineFont(whole))) }

    /// How wide each text of a scene is drawn: for the tests.
    func widths(beat index: Int) -> (kicker: Double, line1: Double, line2: Double, sub: Double) {
        let beat = beats[index]
        func width(_ string: String, _ font: CTFont) -> Double { Self.length(text(string, font, palette.ink)) }
        return (width(beat.kicker, kickerFont(beat.kicker)), width(beat.line1, headlineFont(beat.line1)),
                width(beat.line2, headlineFont(beat.line2)), width(beat.sub, captionFont(beat.sub)))
    }

    private func cgColor(_ c: HeroColor, _ alpha: Double) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: alpha)
    }

    /// A right-to-left line keeps that direction when it starts with Latin letters or digits ("01 · TAO · …", "AI …").
    private lazy var paragraph: CTParagraphStyle = {
        var direction: CTWritingDirection = language.isRightToLeft ? .rightToLeft : .natural
        return withUnsafeBytes(of: &direction) { bytes in
            var setting = CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: bytes.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
    }()

    func text(_ string: String, _ font: CTFont, _ color: HeroColor, alpha: Double = 1) -> CTLine {
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: cgColor(color, alpha), kCTLanguageAttributeName: language.identifier,
                          kCTParagraphStyleAttributeName: paragraph] as CFDictionary
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes))
    }

    private static func length(_ line: CTLine) -> Double { CTLineGetTypographicBounds(line, nil, nil, nil) }

    private func origin(_ font: CTFont, x: Double, middle: Double) -> CGPoint {
        CGPoint(x: x, y: Self.height - (middle + Double(CTFontGetAscent(font) - CTFontGetDescent(font)) / 2))
    }

    private func put(_ line: CTLine, _ font: CTFont, x: Double, middle: Double) {
        context.textPosition = origin(font, x: x, middle: middle)
        CTLineDraw(line, context)
    }

    private static func runs(_ line: CTLine) -> [CTRun] { CTLineGetGlyphRuns(line) as? [CTRun] ?? [] }

    private static func stringIndices(_ run: CTRun) -> [CFIndex] {
        var indices = [CFIndex](repeating: 0, count: CTRunGetGlyphCount(run))
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
        return indices
    }

    /// Draws the glyphs of `line` that stand for its first `units` UTF-16 units, each where it is in the whole line.
    private func putTyped(_ line: CTLine, units: Int, font: CTFont, x: Double, middle: Double) {
        guard units > 0 else { return }
        for run in Self.runs(line) {
            let indices = Self.stringIndices(run)
            var start: Int?
            for i in 0...indices.count {
                let typed = i < indices.count && indices[i] < units
                if typed, start == nil { start = i }
                if !typed, let first = start {
                    context.textPosition = origin(font, x: x, middle: middle)
                    CTRunDraw(run, context, CFRange(location: first, length: i - first))
                    start = nil
                }
            }
        }
    }

    /// Where the glyphs of the last of the first `units` UTF-16 units of `line` stand, from the line's start, and whether
    /// their run is written right to left. Nil when nothing is typed.
    static func lastLetter(_ line: CTLine, units: Int) -> (minX: Double, maxX: Double, rightToLeft: Bool)? {
        var last: (index: CFIndex, minX: Double, maxX: Double, rightToLeft: Bool)?
        for run in runs(line) {
            let indices = stringIndices(run), count = indices.count
            var positions = [CGPoint](repeating: .zero, count: count), advances = [CGSize](repeating: .zero, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
            let rightToLeft = CTRunGetStatus(run).contains(.rightToLeft)
            for i in 0..<count where indices[i] < units {
                let minX = Double(positions[i].x), maxX = minX + Double(advances[i].width)
                if let l = last, l.index == indices[i] {
                    last = (l.index, min(l.minX, minX), max(l.maxX, maxX), l.rightToLeft)
                } else if last == nil || indices[i] > last!.index {
                    last = (indices[i], minX, maxX, rightToLeft)
                }
            }
        }
        return last.map { ($0.minX, $0.maxX, $0.rightToLeft) }
    }

    private func fill(_ color: HeroColor, _ alpha: Double, _ rects: [(Double, Double, Double, Double)]) {
        context.setFillColor(cgColor(color, alpha))
        for (x, y, w, h) in rects { context.fill(CGRect(x: x, y: Self.height - y - h, width: w, height: h)) }
    }
}
