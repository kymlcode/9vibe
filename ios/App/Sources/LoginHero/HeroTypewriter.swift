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

    private let palette: HeroPalette
    private let beats: [HeroScore.Beat]
    private let isChinese: Bool
    private let context: CGContext

    init(palette: HeroPalette, isChinese: Bool) {
        (self.palette, self.isChinese) = (palette, isChinese)
        beats = isChinese ? HeroScore.zh : HeroScore.en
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
            let line = text(beat.kicker, kickerFont, palette.muted, alpha: smallAlpha)
            let w = (Self.length(line) + 40).rounded(), h = 36.0, x = (cx - w / 2).rounded(), y = 12.0
            fill(palette.ink, (palette.light ? 0.06 : 0.08) * smallAlpha, [(x + 4, y, w - 8, h)])
            fill(palette.ink, (palette.light ? 0.06 : 0.08) * smallAlpha, [(x, y + 4, w, h - 8)])
            fill(palette.ink, (palette.light ? 0.14 : 0.16) * smallAlpha, [(x + 4, y, w - 8, 2), (x + 4, y + h - 2, w - 8, 2), (x, y + 4, 2, h - 8), (x + w - 2, y + 4, 2, h - 8)])
            fill(palette.accent, smallAlpha, [(x + 12, y + 14, 7, 7)])
            put(line, kickerFont, x: cx + 6 - Self.length(line) / 2, middle: y + h / 2 + 1)
        }

        // Each line starts where it does when it is complete, so that the letters stay where they are.
        var ends: [Double] = []
        for (whole, typed, middle, color) in [(beat.line1, moment.typed1, 98.0, palette.ink), (beat.line2, moment.typed2, 162.0, palette.accent)] {
            let font = headlineFont(letters: whole.count)
            let x = (cx - Self.length(text(whole, font, color)) / 2).rounded()
            let line = text(String(whole.prefix(typed)), font, color)
            if typed > 0 { put(line, font, x: x, middle: middle) }
            ends.append(typed == 0 && ends.isEmpty ? cx - 14 : x + (typed > 0 ? Self.length(line) : 0))
        }
        if moment.cursorOn {
            let first = moment.cursorLine == 1
            fill(palette.accent, 1, [((ends[first ? 0 : 1] + 8).rounded(), (first ? 98 : 162) - 23, 12, 46)])
        }

        if moment.small > 0 {
            let line = text(beat.sub, captionFont, palette.muted, alpha: smallAlpha)
            put(line, captionFont, x: cx - Self.length(line) / 2, middle: 218)
        }
        return UnsafeRawPointer(context.data!)
    }

    // MARK: fonts and text

    private static func system(_ size: CGFloat, weight: CGFloat) -> CTFont {
        let plain = CTFontCreateUIFontForLanguage(.system, size, nil)!
        let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]] as CFDictionary
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(plain), traits), size, nil)
    }

    private lazy var kickerFont = CTFontCreateWithName("Menlo-Bold" as CFString, 20, nil)
    private lazy var captionFont = Self.system(isChinese ? 22 : 20, weight: 0.23)
    private lazy var headlineFonts: [CGFloat: CTFont] = [:]

    private func headlineFont(letters: Int) -> CTFont {
        let size: CGFloat = isChinese ? (letters >= 10 ? 50 : 56) : (letters >= 21 ? 42 : 46)
        if let font = headlineFonts[size] { return font }
        let font = Self.system(size, weight: 0.4)
        headlineFonts[size] = font
        return font
    }

    private func cgColor(_ c: HeroColor, _ alpha: Double) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: alpha)
    }

    private func text(_ string: String, _ font: CTFont, _ color: HeroColor, alpha: Double = 1) -> CTLine {
        let language = isChinese ? "zh-Hans" : "en"
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: cgColor(color, alpha), kCTLanguageAttributeName: language] as CFDictionary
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
