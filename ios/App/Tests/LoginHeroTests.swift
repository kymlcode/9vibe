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
        let renderer = try XCTUnwrap(HeroRenderer(palette: HeroPalette(light: false), isChinese: true))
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
}
