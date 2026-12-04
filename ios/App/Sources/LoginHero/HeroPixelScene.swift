import Foundation

/// The small pixel pictures, 56 by 26, in 18 steps per scene.
struct HeroPixelScene {
    static let width = 56, height = 26
    static let steps = 18

    /// RGBA, row by row from the top. Nothing, or opaque.
    private(set) var pixels = [UInt8](repeating: 0, count: width * height * 4)

    private let ink, muted, dim, pocketFill, accent, green, blue, amber, surface: HeroColor
    private var clipBottom = height

    static func step(progress: Double) -> Int { min(steps - 1, max(0, Int(progress * Double(steps)))) }

    init(beat: Int, step: Int, palette: HeroPalette) {
        let light = palette.light
        (ink, muted, accent, surface) = (palette.ink, palette.muted, palette.accent, palette.surface)
        dim = HeroColor(palette.ink.r, palette.ink.g, palette.ink.b, 0.22)
        pocketFill = HeroColor(light ? 0xEFECE4 : 0x282725)
        green = HeroColor(light ? 0x059669 : 0x34D399)
        blue = HeroColor(light ? 0x2563EB : 0x60A5FA)
        amber = HeroColor(light ? 0xD97706 : 0xFBBF24)
        switch beat {
        case 0: pocket(step)
        case 1: terminal(step)
        case 2: coffee(step)
        case 3: train(step)
        case 4: sofa(step)
        default: hub(step)
        }
    }

    private mutating func px(_ x: Int, _ y: Int, _ c: HeroColor, _ w: Int = 1, _ h: Int = 1) {
        for row in max(0, y)..<max(0, y, min(clipBottom, y + h)) {
            for column in max(0, x)..<max(0, x, min(Self.width, x + w)) {
                let i = (row * Self.width + column) * 4
                // A translucent colour shows on what is there, and is nothing on nothing.
                if c.a < 1, pixels[i + 3] == 0 { continue }
                for (k, value) in [c.r, c.g, c.b].enumerated() {
                    pixels[i + k] = UInt8((Double(value) * c.a + Double(pixels[i + k]) * (1 - c.a)).rounded())
                }
                pixels[i + 3] = 255
            }
        }
    }

    private mutating func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ border: HeroColor, _ fill: HeroColor) {
        px(x + 1, y + 1, fill, w - 2, h - 2)
        px(x + 1, y, border, w - 2, 1)
        px(x + 1, y + h - 1, border, w - 2, 1)
        px(x, y + 1, border, 1, h - 2)
        px(x + w - 1, y + 1, border, 1, h - 2)
    }

    private mutating func phone(_ x: Int, _ y: Int, glow: Bool) {
        box(x, y, 9, 13, glow ? accent : ink, surface)
        px(x + 3, y + 2, dim, 3, 1)
    }

    private mutating func check(_ x: Int, _ y: Int, _ c: HeroColor) {
        px(x, y + 2, c); px(x + 1, y + 3, c); px(x + 2, y + 2, c); px(x + 3, y + 1, c); px(x + 4, y, c)
    }

    /// The phone is pulled out of a stitched pocket and wakes the computer ("掏").
    private mutating func pocket(_ frame: Int) {
        let lip = 15
        let rise = [13, 13, 12, 10, 8, 6, 4, 3, 2, 2, 2, 2, 2, 2, 2, 3, 5, 8]
        let (x, y) = (10, rise[frame])
        let pulling = (3...8).contains(frame), out = (7...15).contains(frame)

        clipBottom = lip + 1        // the rest of the phone is in the pocket
        phone(x, y, glow: pulling || out)
        if frame >= 5 {
            px(x + 2, y + 4, accent, 4, 1)
            px(x + 2, y + 6, ink, 5, 1)
            px(x + 2, y + 8, green, 3, 1)
            if out { px(x + 6, y + 8, amber) }
        }
        clipBottom = Self.height

        px(7, lip + 1, pocketFill, 15, 6)
        px(8, lip + 7, pocketFill, 13, 1)
        px(6, lip, ink, 17, 1)
        px(6, lip + 1, ink, 1, 6)
        px(22, lip + 1, ink, 1, 6)
        px(7, lip + 7, ink)
        px(21, lip + 7, ink)
        px(8, lip + 8, ink, 13, 1)
        px(7, lip, amber)
        px(21, lip, amber)
        for stitch in stride(from: 9, through: 19, by: 2) { px(stitch, lip + 2, accent) }
        px(8, lip + 4, dim, 1, 2)
        px(20, lip + 4, dim, 1, 2)

        if frame <= 2 {
            if frame % 2 == 0 {
                px(14, 9, accent, 1, 2)
                px(14, 12, amber)
            }
        } else if pulling {
            px(7, y + 5, accent, 1, 3)
            px(21, y + 4, accent, 1, 3)
            px(6, y + 2, amber)
            px(22, y + 1, amber)
        }

        let lit = out && frame >= 10
        box(35, 6, 16, 12, lit ? ink : muted, surface)
        px(33, 19, muted, 20, 1)
        px(38, 9, accent, 2, 1)
        px(41, 9, lit ? ink : dim, lit ? 6 : 3, 1)
        px(38, 12, lit ? green : dim, lit ? 8 : 4, 1)
        px(38, 14, dim, 5, 1)
        px(48, 8, lit ? green : dim)
        for x in stride(from: 22, through: 33, by: 2) { px(x, 11, dim) }
        if out {
            let packet = 22 + ((frame - 7) * 3) % 12
            px(packet, 11, accent, 2, 1)
            if packet > 23 { px(packet - 2, 11, amber) }
        }
    }

    /// Code runs through a terminal, and a key approves it.
    private mutating func terminal(_ frame: Int) {
        box(5, 4, 26, 18, ink, surface)
        px(7, 6, accent)
        px(9, 6, amber)
        px(11, 6, green)
        px(6, 8, dim, 24, 1)
        px(8, 11, accent, 2, 1)
        px(11, 11, ink, 6 + (frame * 2) % 11, 1)
        px(8, 14, blue, 2, 1)
        px(11, 14, muted, 4 + ((frame + 3) * 2) % 13, 1)
        px(8, 17, green, 2, 1)
        px(11, 17, green, frame % 8 >= 4 ? 12 : 5, 1)

        let pressed = (6...9).contains(frame % 12), y = pressed ? 9 : 8
        if !pressed { px(36, 19, dim, 12, 1) }
        box(35, y, 14, 10, pressed ? green : accent, surface)
        check(39, y + 3, pressed ? green : ink)
        if pressed {
            px(34, 7, green)
            px(49, 7, green)
            px(49, 19, amber)
        }
    }

    /// A steaming cup, and a phone that only wants a yes.
    private mutating func coffee(_ frame: Int) {
        let shift = frame % 4
        for s in 0..<3 {
            let x = 10 + s * 4, wave = (frame + s) % 2
            px(x + wave, 3 + (3 - shift + s) % 3, muted)
            px(x + 1 - wave, 6 + (2 - shift + s) % 2, dim)
        }
        box(8, 10, 14, 9, ink, surface)
        px(9, 11, accent, 12, 2)
        px(22, 12, ink, 2, 1)
        px(24, 13, ink, 1, 3)
        px(22, 16, ink, 2, 1)
        px(6, 20, muted, 18, 1)

        let approved = frame >= 8
        phone(36, 6, glow: !approved)
        if !approved {
            px(40, 10, accent, 1, 3)
            px(40, 14, accent)
            if frame % 4 < 2 {
                px(46, 5, accent, 2, 2)
                px(33, 8, amber)
            }
        } else {
            check(38, 11, green)
            if frame < 13 {
                px(34, 6, green)
                px(46, 7, green)
                px(46, 17, amber)
            }
        }
    }

    /// A train, and an idea on its way to the computer.
    private mutating func train(_ frame: Int) {
        px(3, 21, dim, 50, 1)
        for x in stride(from: 4 - frame % 4, to: 52, by: 4) where x >= 3 { px(x, 22, muted, 2, 1) }
        let y = 13 + (frame % 6 == 0 ? -1 : 0)
        px(6, y, ink, 21, 1)
        px(5, y + 1, ink, 24, 1)
        px(5, y + 2, surface, 25, 4)
        px(5, y + 2, ink, 1, 5)
        px(30, y + 2, ink, 1, 2)
        px(31, y + 4, ink, 1, 2)
        px(5, y + 6, ink, 27, 1)
        px(7, y + 5, accent, 23, 1)
        for window in stride(from: 8, through: 20, by: 4) { px(window, y + 2, amber, 2, 2) }
        px(25, y + 2, blue, 3, 2)

        box(35, 3, 16, 8, accent, surface)
        px(37, 6, accent, 2, 1)
        px(40, 6, ink, 4 + frame % 4, 1)
        px(37, 8, muted, 7, 1)
        let spark = 15 - frame % 4
        px(42, spark, accent)
        px(44, spark - 1, amber)
    }

    /// A sofa under the stars, and the computer's screen deploying.
    private mutating func sofa(_ frame: Int) {
        px(8, 3, frame % 6 < 3 ? amber : dim)
        px(18, 2, frame % 8 < 4 ? ink : dim)
        px(27, 4, frame % 6 >= 3 ? accent : dim)
        box(7, 10, 18, 7, ink, surface)
        px(6, 14, ink, 3, 5)
        px(23, 14, ink, 3, 5)
        px(9, 16, accent, 14, 2)
        px(8, 19, muted, 16, 1)
        px(8, 20, dim, 2, 1)
        px(22, 20, dim, 2, 1)

        box(32, 6, 18, 12, ink, surface)
        px(38, 18, muted, 6, 1)
        px(36, 19, muted, 10, 1)
        let progress = min(12, 2 + frame)
        px(35, 10, dim, 12, 2)
        px(35, 10, green, progress, 2)
        if progress >= 12 { check(38, 13, green) } else { px(35, 14, muted, 7, 1) }
    }

    /// A hub that reaches all eight agents.
    private mutating func hub(_ frame: Int) {
        let (cx, cy) = (28, 13)
        box(cx - 5, cy - 5, 11, 11, accent, surface)
        px(cx, cy, accent)
        for (i, ray) in [(0, -3), (2, -2), (3, 0), (2, 2), (0, 3), (-2, 2), (-3, 0), (-2, -2)].enumerated() {
            let lit = i == frame % 8 ? amber : accent
            px(cx + ray.0.signum(), cy + ray.1.signum(), lit)
            px(cx + ray.0, cy + ray.1, lit)
        }
        let r = 8 + frame % 6
        for x in [cx - r, cx + r] where (4...51).contains(x) {
            px(x, cy - 2, muted)
            px(x, cy, accent)
            px(x, cy + 2, muted)
        }
        for (i, point) in [(10, 6, accent), (44, 6, blue), (10, 18, green), (44, 18, amber)].enumerated() {
            px(point.0, point.1, (frame + i * 2) % 8 < 3 ? point.2 : dim, 2, 2)
        }
    }
}
