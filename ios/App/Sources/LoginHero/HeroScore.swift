import Foundation
import simd

/// What the login animation shows: six scenes of 3.6 s, then from the start again without a seam.
enum HeroScore {
    struct Beat {
        let kicker, line1, line2, sub: String
        let agents: [Int]
    }

    static let beatSeconds = 3.6
    static let beatCount = 6
    static let loop = Double(beatCount) * beatSeconds
    /// Fully typed, the phone just out of the pocket: for people who asked for less motion.
    static let still = 1.65

    static func wrap(_ t: Double) -> Double { let r = t.truncatingRemainder(dividingBy: loop); return r < 0 ? r + loop : r }

    /// The English text, which is also the key of each line in the app's table. The Chinese lines there are their own
    /// copy, not a translation of these.
    static let en: [Beat] = [
        .init(kicker: "01 · TAO · PULL OUT & SHIP", line1: "Pull out, let's TAO!", line2: "Power on host, freedom in hand", sub: "TAO · command your computer's AI agents from your pocket", agents: [0, 4]),
        .init(kicker: "02 · BUILT FOR AI AGENTS", line1: "Let AI write code", line2: "You enjoy life", sub: "Review logs, approve commands & prompt one-handed", agents: [2, 6]),
        .init(kicker: "03 · COFFEE & HOTPOT", line1: "10 seconds to approve", line2: "Back to a green build", sub: "Tap continue on a ping · never break the moment", agents: [0, 1]),
        .init(kicker: "04 · COMMUTE & TRAVEL", line1: "Send ideas in transit", line2: "Code ready on arrival", sub: "Pull out your phone anytime to dispatch new tasks", agents: [3, 7]),
        .init(kicker: "05 · COUCH & CHILL", line1: "Instant remote desktop", line2: "Debug & deploy relaxed", sub: "Touch-tuned low-latency Mac & Windows control", agents: [5, 2]),
        .init(kicker: "06 · POCKET COMPUTE", line1: "Full power on host", line2: "Feather-light remote", sub: "8 AI agents on standby · zero local battery drain", agents: [0, 1, 2, 3, 4, 5, 6, 7]),
    ]

    /// The scenes in a language, each line from the app's table (English where it has none).
    static func beats(in locale: Locale) -> [Beat] {
        func line(_ key: String) -> String { String(localized: LocalizedStringResource(String.LocalizationValue(key), locale: locale)) }
        return en.map { .init(kicker: line($0.kicker), line1: line($0.line1), line2: line($0.line2), sub: line($0.sub), agents: $0.agents) }
    }
}

/// The language the animation is in: its lines, which way they are typed, and the language CoreText shapes them for.
struct HeroLanguage {
    let beats: [HeroScore.Beat]
    /// Chinese, Japanese and Korean: fewer, wider letters, so a bigger headline fits.
    let isCJK: Bool
    let isRightToLeft: Bool
    /// The line above the headline is in a typewriter font, which has no joined or stacked letters: Arabic, Hebrew,
    /// Devanagari and Thai take the system font there.
    let monospacedKicker: Bool
    let identifier: String

    init(locale: Locale) {
        beats = HeroScore.beats(in: locale)
        isCJK = ["zh", "ja", "ko"].contains(locale.language.languageCode?.identifier ?? "")
        isRightToLeft = locale.language.characterDirection == .rightToLeft
        let script = Locale.Language(identifier: locale.language.maximalIdentifier).script?.identifier ?? "Latn"
        monospacedKicker = !["Arab", "Hebr", "Deva", "Thai"].contains(script)
        identifier = locale.language.minimalIdentifier
    }
}

/// A colour in sRGB, 0 to 255, not premultiplied.
struct HeroColor: Equatable {
    var r: UInt8, g: UInt8, b: UInt8, a: Double = 1
    init(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: Double = 1) { (self.r, self.g, self.b, self.a) = (r, g, b, a) }
    init(_ hex: UInt32) { self.init(UInt8(hex >> 16 & 255), UInt8(hex >> 8 & 255), UInt8(hex & 255)) }
    var vector: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), 255) / 255 }
}

/// The welcome screen's colours (`WelcomeAuthPalette`).
struct HeroPalette: Equatable {
    let light: Bool
    var bg: HeroColor { light ? .init(250, 249, 245) : .init(20, 20, 19) }
    var ink: HeroColor { light ? .init(24, 24, 23) : .init(245, 244, 240) }
    var muted: HeroColor { light ? .init(115, 114, 108) : .init(142, 141, 137) }
    var surface: HeroColor { light ? .init(255, 255, 255) : .init(31, 31, 29) }
    var accent: HeroColor { .init(0xD97757) }
    /// Claude, Kimi, OpenAI, Z.ai, Claude Code, Grok, Antigravity, opencode: the order of the logo strip.
    static let agents: [HeroColor] = [0xD97757, 0x1783FF, 0x19C37D, 0x5B7CFF, 0xE39A6F, 0xC9D1DE, 0x8E7CFF, 0xF0C27A].map { HeroColor($0) }
}
