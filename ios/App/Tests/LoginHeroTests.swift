import CoreText
import Metal
import XCTest
@testable import VibeApp

/// The animation of the welcome screen.
final class LoginHeroTests: XCTestCase {
    private let seconds = HeroScore.beatSeconds

    func testTheTextIsTypedHeldAndDeleted() {
        func moment(_ t: Double) -> HeroTypewriter.Moment { HeroTypewriter.moment(beat: 0, seconds: t, line1: 8, line2: 11) }
        XCTAssertEqual(moment(0).typed1 + moment(0).typed2, 0)
        XCTAssertEqual(moment(0.16).typed1, 4, "something is there in the first picture")
        XCTAssertEqual([moment(0.36).typed1, moment(0.36).typed2, moment(0.36).cursorLine], [8, 1, 2])
        for t in [0.72, 1.65, 2.85] { XCTAssertEqual([moment(t).typed1, moment(t).typed2, moment(t).small], [8, 11, 4]) }
        XCTAssertNotEqual(moment(0.8).cursorOn, moment(1.2).cursorOn)
        XCTAssertEqual([moment(3.54).typed1, moment(3.54).typed2, moment(3.54).cursorLine, moment(3.54).small], [0, 0, 1, 0])
        var last = 19
        for t in stride(from: 2.86, through: 3.6, by: 0.01) {
            let count = moment(t).typed1 + moment(t).typed2
            XCTAssertLessThanOrEqual(count, last)
            last = count
        }
    }

    func testEveryScreenHoldsTheWholeStage() {
        for (width, height, stage) in [(320.0, 568.0, 80.0...290.0), (375, 667, 90...330), (402, 874, 110...520), (466, 678, 60...330), (744, 1133, 90...620), (1032, 1376, 90...800), (1376, 1032, 80...470)] {
            var hero = HeroStage()
            hero.lay(width: width, height: height, stage: stage)
            let l = hero.layout, name = "\(width) x \(height)"
            XCTAssertGreaterThanOrEqual(l.vignette.y - l.vignetteSize.y / 2, stage.lowerBound, name)
            XCTAssertLessThan(l.vignette.y + l.vignetteSize.y / 2, l.text.y, name)
            XCTAssertLessThan(l.text.y, l.busY, name)
            XCTAssertLessThan(l.busY, l.dockY - l.tileSize / 2, name)
            XCTAssertLessThan(l.dockY + l.tileSize / 2, l.pipsY, name)
            XCTAssertGreaterThanOrEqual(l.tileX[0] - l.tileSize / 2, 0, name)
            XCTAssertLessThanOrEqual(l.tileX[7] + l.tileSize / 2, width, name)
            XCTAssertTrue(zip(l.tileX, l.tileX.dropFirst()).allSatisfy { $1 - $0 >= l.tileSize }, name)
        }
    }

    func testTheFingerChangesScenesAndWakesAgents() {
        var hero = HeroStage()
        hero.lay(width: 402, height: 874, stage: 110...520)
        var haptics = 0
        hero.onHaptic = { _ in haptics += 1 }
        func beat(_ t: Double) -> Int { hero.advance(to: t, dt: 0.016, beats: HeroScore.en).beat }
        XCTAssertEqual(beat(1), 0)
        hero.pointer(.down, x: 200, y: 200)
        hero.pointer(.up, x: 202, y: 201)
        XCTAssertEqual(beat(1.1), 1, "a tap: the next scene")
        hero.pointer(.down, x: 200, y: 200)
        hero.pointer(.move, x: 260, y: 205)
        hero.pointer(.up, x: 260, y: 205)
        XCTAssertEqual(beat(1.2), 0, "swiped back")
        hero.pointer(.down, x: 200, y: 200)
        hero.pointer(.move, x: 260, y: 205)
        hero.pointer(.up, x: 260, y: 205)
        XCTAssertEqual(beat(1.3), 5, "and over the start")
        XCTAssertEqual(haptics, 3)
        hero.pointer(.down, x: hero.layout.tileX[3], y: hero.layout.dockY)
        let frame = hero.advance(to: 1.4, dt: 0.016, beats: HeroScore.en)
        XCTAssertTrue(frame.pressed[3])
        XCTAssertGreaterThan(frame.act[3], 0.9)
        XCTAssertEqual(frame.beat, 5, "a key is not a tap on the stage")
        XCTAssertEqual(haptics, 4)
    }

    /// With the shaders and the logos of this app; the start and the end of the loop are the same picture.
    func testItDrawsAndTheLoopHasNoSeam() throws {
        let renderer = try XCTUnwrap(HeroRenderer(palette: HeroPalette(light: false), language: HeroLanguage(locale: Locale(identifier: "zh-Hans"))))
        func picture(_ time: Double) throws -> [UInt8] {
            var hero = HeroStage()
            hero.lay(width: 402, height: 874, stage: 110...520)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: HeroRenderer.pixelFormat, width: 402, height: 874, mipmapped: false)
            (d.usage, d.storageMode) = (.renderTarget, .shared)
            let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: d))
            let buffer = try XCTUnwrap(renderer.draw(hero, hero.advance(to: time, dt: 0, beats: renderer.beats), into: target, scale: 1))
            buffer.commit()
            buffer.waitUntilCompleted()
            XCTAssertNil(buffer.error)
            var bytes = [UInt8](repeating: 0, count: 402 * 874 * 4)
            target.getBytes(&bytes, bytesPerRow: 402 * 4, from: MTLRegionMake2D(0, 0, 402, 874), mipmapLevel: 0)
            return bytes
        }
        let start = try picture(0.16)
        XCTAssertGreaterThan(Set(stride(from: 0, to: start.count, by: 4).map { Array(start[$0..<$0 + 3]) }).count, 20, "not an empty screen")
        XCTAssertEqual(try picture(0), try picture(HeroScore.loop))
        XCTAssertNotEqual(start, try picture(1.65))
    }

    // MARK: languages

    /// Every language the app has: its own lines (the Chinese ones are their own copy), English only in English.
    func testEveryLanguageHasItsOwnLines() {
        XCTAssertEqual(HeroScore.beats(in: Locale(identifier: "zh-Hans"))[0].line1, "掏出手机，开掏！")
        XCTAssertEqual(HeroScore.beats(in: Locale(identifier: "en")).map(\.line1), HeroScore.en.map(\.line1))
        for option in AppLanguage.all where AppLanguage.available.contains(option.id) && option.id != "en" {
            let beats = HeroScore.beats(in: AppLanguage.locale(for: option.id))
            XCTAssertEqual(beats.count, HeroScore.beatCount, option.id)
            for (beat, english) in zip(beats, HeroScore.en) {
                XCTAssertNotEqual(beat.line1, english.line1, "\(option.id): not translated")
                XCTAssertNotEqual(beat.sub, english.sub, "\(option.id): not translated")
                XCTAssertTrue(beat.kicker.hasPrefix(String(english.kicker.prefix(5))), "\(option.id): \(beat.kicker)")
                XCTAssertEqual(beat.agents, english.agents)
            }
        }
    }

    /// A long German or Russian line is drawn smaller rather than past the edge or under the cursor.
    func testEveryLineFitsItsRoom() {
        for option in AppLanguage.all where AppLanguage.available.contains(option.id) {
            let typewriter = HeroTypewriter(palette: HeroPalette(light: true), language: HeroLanguage(locale: AppLanguage.locale(for: option.id)))
            for beat in 0..<HeroScore.beatCount {
                let w = typewriter.widths(beat: beat), name = "\(option.id) scene \(beat + 1)"
                XCTAssertLessThanOrEqual(w.kicker, HeroTypewriter.kickerRoom + 1, name)
                XCTAssertLessThanOrEqual(w.line1, HeroTypewriter.headlineRoom + 1, name)
                XCTAssertLessThanOrEqual(w.line2, HeroTypewriter.headlineRoom + 1, name)
                XCTAssertLessThanOrEqual(w.sub, HeroTypewriter.captionRoom + 1, name)
                XCTAssertGreaterThan(w.line1, 100, name)
            }
        }
    }

    /// The first letters of a line written right to left stand at its right end, as in English at its left end.
    func testARightToLeftLineIsTypedFromTheRight() {
        func inkCentre(_ code: String) -> Double {
            let typewriter = HeroTypewriter(palette: HeroPalette(light: true), language: HeroLanguage(locale: AppLanguage.locale(for: code)))
            var moment = HeroTypewriter.Moment()
            (moment.typed1, moment.typed2, moment.cursorOn, moment.small) = (3, 0, false, 0)
            let pixels = typewriter.draw(moment).assumingMemoryBound(to: UInt8.self)
            var sum = 0.0, count = 0.0
            let d = HeroTypewriter.density
            for y in (75 * d)..<(121 * d) {
                for x in 0..<HeroTypewriter.pixelWidth where pixels[(y * HeroTypewriter.pixelWidth + x) * 4 + 3] > 0 {
                    sum += Double(x)
                    count += 1
                }
            }
            return count > 0 ? sum / count / Double(HeroTypewriter.pixelWidth) : 0.5
        }
        XCTAssertTrue(HeroLanguage(locale: AppLanguage.locale(for: "ar")).isRightToLeft)
        XCTAssertEqual(["en", "ru", "zh-Hans", "ja", "ar", "he", "hi", "th"].map { HeroLanguage(locale: AppLanguage.locale(for: $0)).monospacedKicker },
                       [true, true, true, true, false, false, false, false])
        XCTAssertLessThan(inkCentre("en"), 0.4)
        for code in ["ar", "he", "fa"] { XCTAssertGreaterThan(inkCentre(code), 0.6, code) }
    }

    /// A right-to-left line that begins with digits or Latin letters ("01 · TAO · …", "AI …") still reads from the right:
    /// those first letters stand at its right end, not its left.
    func testARightToLeftLineStartingInLatinStaysRightToLeft() {
        func firstLetterAt(_ code: String, _ string: String) -> Double {
            let typewriter = HeroTypewriter(palette: HeroPalette(light: true), language: HeroLanguage(locale: AppLanguage.locale(for: code)))
            let line = typewriter.text(string, CTFontCreateWithName("Helvetica" as CFString, 20, nil), HeroColor(0, 0, 0))
            return Double(CTLineGetOffsetForStringIndex(line, 0, nil)) / CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        XCTAssertEqual(firstLetterAt("en", "01 · TAO · PULL OUT & SHIP"), 0, accuracy: 0.01)
        for code in ["ar", "he", "fa"] {
            let beats = HeroScore.beats(in: AppLanguage.locale(for: code))
            XCTAssertGreaterThan(firstLetterAt(code, beats[0].kicker), 0.7, code)
            XCTAssertGreaterThan(firstLetterAt(code, beats[0].sub), 0.7, code)
        }
    }

    // MARK: typing in place

    private func typewriter(_ code: String) -> HeroTypewriter {
        HeroTypewriter(palette: HeroPalette(light: true), language: HeroLanguage(locale: AppLanguage.locale(for: code)))
    }

    /// The alpha of every pixel of rows `top..<bottom` (in units).
    private func alphas(_ typewriter: HeroTypewriter, _ moment: HeroTypewriter.Moment, rows: Range<Int>) -> [[UInt8]] {
        let pixels = typewriter.draw(moment).assumingMemoryBound(to: UInt8.self), w = HeroTypewriter.pixelWidth, d = HeroTypewriter.density
        return ((rows.lowerBound * d)..<(rows.upperBound * d)).map { y in (0..<w).map { pixels[(y * w + $0) * 4 + 3] } }
    }

    /// Every letter already typed is where it is in the whole line: in a right-to-left line, at a space, and in a Latin
    /// word or a number inside it.
    func testTypedLettersDoNotMove() {
        for code in ["en", "ar", "he", "fa"] {
            let t = typewriter(code)
            for beat in [0, 2] {
                let lines = HeroScore.beats(in: AppLanguage.locale(for: code))[beat]
                for (second, whole) in [(false, lines.line1), (true, lines.line2)] {
                    let rows = second ? 139..<185 : 75..<121
                    func moment(_ typed: Int) -> HeroTypewriter.Moment {
                        var m = HeroTypewriter.Moment(beat: beat, cursorOn: false, small: 0)
                        (m.typed1, m.typed2) = second ? (lines.line1.count, typed) : (typed, 0)
                        return m
                    }
                    let complete = alphas(t, moment(whole.count), rows: rows)
                    for typed in 1..<whole.count {
                        let part = alphas(t, moment(typed), rows: rows)
                        let stray = zip(part, complete).reduce(0) { sum, rows in sum + zip(rows.0, rows.1).filter { $0 > 40 && $1 == 0 }.count }
                        XCTAssertEqual(stray, 0, "\(code) scene \(beat + 1) \(second ? "line 2" : "line 1"), \(typed) letters")
                    }
                }
            }
        }
    }

    /// The cursor stands after the last letter: to its right in English, to its left in a right-to-left language.
    func testTheCursorFollowsTheWritingDirection() {
        for code in ["en", "ar", "he", "fa"] {
            let t = typewriter(code), beats = HeroScore.beats(in: AppLanguage.locale(for: code))
            // A scene whose first line starts with three letters of the language itself (not "AI" or a number).
            guard let beat = beats.firstIndex(where: { $0.line1.prefix(3).allSatisfy { $0.isLetter && ($0.isASCII == (code == "en")) } }) else {
                XCTFail("\(code): no line starts with three letters of its own"); continue
            }
            var m = HeroTypewriter.Moment(beat: beat, cursorOn: false, small: 0)
            (m.typed1, m.typed2, m.cursorLine) = (3, 0, 1)
            let letters = alphas(t, m, rows: 75..<121)
            m.cursorOn = true
            let withCursor = alphas(t, m, rows: 75..<121)
            func columns(_ rows: [[UInt8]], where keep: (Int, Int) -> Bool) -> [Int] {
                rows.indices.flatMap { y in rows[y].indices.filter { keep(y, $0) } }
            }
            let ink = columns(letters) { letters[$0][$1] > 0 }
            let cursor = columns(withCursor) { withCursor[$0][$1] > 0 && letters[$0][$1] == 0 }
            guard let inkMin = ink.min(), let inkMax = ink.max(), let cursorMin = cursor.min(), let cursorMax = cursor.max() else {
                XCTFail("\(code): nothing drawn"); continue
            }
            if code == "en" {
                XCTAssertGreaterThan(cursorMin, inkMax, code)
            } else {
                XCTAssertLessThan(cursorMax, inkMin, code)
            }
        }
    }

    /// The square of the small line stands before its text: left in English, right in a right-to-left language.
    func testTheKickerSquareStandsBeforeTheText() {
        for (code, right) in [("en", false), ("ar", true), ("he", true), ("ja", false)] {
            let t = typewriter(code)
            let pixels = t.draw(HeroTypewriter.Moment(beat: 0, cursorOn: false, small: 4)).assumingMemoryBound(to: UInt8.self)
            let w = HeroTypewriter.pixelWidth, d = HeroTypewriter.density
            var xs: [Int] = []
            for y in (26 * d)..<(33 * d) {
                for x in 0..<w where pixels[(y * w + x) * 4] > 150 && pixels[(y * w + x) * 4 + 1] < 140 && pixels[(y * w + x) * 4 + 3] > 200 { xs.append(x) }
            }
            guard let mid = xs.isEmpty ? nil : Double(xs.reduce(0, +)) / Double(xs.count) else { XCTFail("\(code): no square"); continue }
            XCTAssertEqual(mid > Double(w) / 2, right, code)
        }
    }

    /// The English and Chinese headlines keep the sizes they always had (none of them is made smaller).
    func testEnglishAndChineseKeepTheirSizes() {
        let en = typewriter("en"), zh = typewriter("zh-Hans")
        for beat in HeroScore.en {
            for line in [beat.line1, beat.line2] { XCTAssertEqual(en.headlineSize(line), line.count >= 21 ? 42 : 46, line) }
        }
        for beat in HeroScore.beats(in: AppLanguage.locale(for: "zh-Hans")) {
            for line in [beat.line1, beat.line2] { XCTAssertEqual(zh.headlineSize(line), line.count >= 10 ? 50 : 56, line) }
        }
    }
}
