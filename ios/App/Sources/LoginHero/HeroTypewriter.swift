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

        // Each line takes the place it has when it is complete, so that the letters stay where they are: typed from its
        // left end, or from its right end in a language written right to left, with the cursor after the last letter.
        var cursors: [Double] = []
        for (whole, typed, middle, color) in [(beat.line1, moment.typed1, 98.0, palette.ink), (beat.line2, moment.typed2, 162.0, palette.accent)] {
            let font = headlineFont(whole)
            let wholeLength = Self.length(text(whole, font, color))
            let x = (cx - wholeLength / 2).rounded()
            let line = text(String(whole.prefix(typed)), font, color)
            let typedLength = typed > 0 ? Self.length(line) : 0
            if language.isRightToLeft {
                if typed > 0 { put(line, font, x: x + wholeLength - typedLength, middle: middle) }
                cursors.append(typed == 0 && cursors.isEmpty ? cx - 6 : x + wholeLength - typedLength - 20)
            } else {
                if typed > 0 { put(line, font, x: x, middle: middle) }
                cursors.append(typed == 0 && cursors.isEmpty ? cx - 6 : x + typedLength + 8)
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

    private func put(_ line: CTLine, _ font: CTFont, x: Double, middle: Double) {
        context.textPosition = CGPoint(x: x, y: Self.height - (middle + Double(CTFontGetAscent(font) - CTFontGetDescent(font)) / 2))
        CTLineDraw(line, context)
    }

    private func fill(_ color: HeroColor, _ alpha: Double, _ rects: [(Double, Double, Double, Double)]) {
        context.setFillColor(cgColor(color, alpha))
        for (x, y, w, h) in rects { context.fill(CGRect(x: x, y: Self.height - y - h, width: w, height: h)) }
    }
}
