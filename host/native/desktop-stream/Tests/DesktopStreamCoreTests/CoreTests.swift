import XCTest
@testable import DesktopStreamCore

final class CoreTests: XCTestCase {
    func testPacketLayout() {
        let packet = VideoPacket(codec: .hevc, isKey: true, isRefinement: true, sequence: 0x01020304, timestamp: 1234.5, width: 2992, height: 1934,
                                 hostDelay: 151, parameterSets: [Data([9, 8]), Data([7])], payload: Data([1, 2, 3]))
        let b = [UInt8](packet.encoded())
        XCTAssertEqual(Array(b[0..<8]), [1, 2, 3, 2, 4, 3, 2, 1])
        XCTAssertEqual(Double(bitPattern: b[8..<16].reversed().reduce(0) { $0 << 8 | UInt64($1) }), 1234.5)
        XCTAssertEqual(Array(b[16..<24]), [0xB0, 0x0B, 0x8E, 0x07, 151, 0, 0, 0])
        XCTAssertEqual(Array(b[24...]), [2, 0, 9, 8, 1, 0, 7, 1, 2, 3])
        XCTAssertEqual([UInt8](HelperMessage.frame(kind: 2, viewer: 258, body: Data([5, 6]))), [7, 0, 0, 0, 2, 2, 1, 0, 0, 5, 6])
    }

    func testARegionPacketSaysWhichPart() {
        let packet = VideoPacket(codec: .h264, isKey: false, isRefinement: false, sequence: 9, timestamp: 0, width: 1000, height: 500,
                                 hostDelay: 0, parameterSets: [], payload: Data([1, 2]), region: Region(x: 0.25, y: 0.5, w: 0.5, h: 0.5))
        let b = [UInt8](packet.encoded())
        XCTAssertEqual(b[2], 4, "the region flag")
        XCTAssertEqual(Array(b[24..<32]), [0x00, 0x40, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80])
        XCTAssertEqual(Array(b[32...]), [1, 2])
        XCTAssertEqual(b.count, 34)
    }

    func testRegionCommand() {
        func command(_ fields: String) -> Command? { Command.parse(#"{"viewer":7,"# + fields + "}")?.command }
        XCTAssertEqual(command(#""op":"region","rect":"0.25,0.25,0.5,0.5""#), .region(Region(x: 0.25, y: 0.25, w: 0.5, h: 0.5)))
        XCTAssertEqual(command(#""op":"region""#), .region(nil))
        XCTAssertEqual(command(#""op":"region","rect":"0,0,1,1""#), .region(nil))
        XCTAssertEqual(command(#""op":"region","rect":7"#), .region(nil))
    }

    func testCommands() {
        func command(_ fields: String) -> Command? { Command.parse(#"{"viewer":7,"# + fields + "}").map { XCTAssertEqual($0.viewer, 7); return $0.command } }
        XCTAssertEqual(command(#""op":"credit","n":4"#), .credit(4))
        XCTAssertEqual(command(#""op":"key""#), .key)
        XCTAssertEqual(command(#""op":"close""#), .close)
        XCTAssertEqual(command(#""op":"ping""#), .ping)
        XCTAssertEqual(command(#""op":"tune","bitrate":1,"scale":7,"fps":30"#), .tune(bitrate: 200_000, scale: 1, fps: 30))
        XCTAssertEqual(command(#""op":"tune","scale":1"#), .tune(bitrate: nil, scale: 1, fps: nil))
        let open = #""op":"open","bounds":"-1920,0,1920,1080.5","codec":"hevc","bitrate":8000000,"scale":0.5,"fps":60,"credits":3"#
        XCTAssertEqual(command(open), .open(Request(bounds: CGRect(x: -1920, y: 0, width: 1920, height: 1080.5), codec: .hevc,
                                                    bitrate: 8_000_000, scale: 0.5, fps: 60, credits: 3)))
        for (part, broken) in [("1920,1080.5", "0,1080"), ("1920,1080.5", "1920"), ("hevc", "av1"), (#""scale":0.5,"#, ""), (#""credits":3"#, #""credits":0"#)] {
            XCTAssertNil(command(open.replacingOccurrences(of: part, with: broken)), broken)
        }
        for bad in [#""op":"credit""#, #""op":"credit","n":0"#, #""op":"credit","n":100000"#, #""op":"rm""#] { XCTAssertNil(command(bad), bad) }
        for bad in ["", "x", "[]", #"{"op":"key"}"#, #"{"op":"key","viewer":0}"#, #"{"op":"key","viewer":-1}"#, #"{"op":"key","viewer":"1"}"#] {
            XCTAssertNil(Command.parse(bad)?.viewer, bad)
        }
    }

    func testLines() {
        var lines = LineBuffer()
        XCTAssertEqual(lines.append(Data("one\ntw".utf8)), ["one"])
        XCTAssertEqual(lines.append(Data("o\n\nthree\n".utf8)), ["two", "", "three"])
        XCTAssertEqual(lines.append(Data(count: LineBuffer.maxLine + 1)), [])
        XCTAssertEqual(lines.append(Data("four\n".utf8)), ["four"])
    }

    func testGateEncodesWhileThereIsCreditAndKeepsOnlyTheNewest() {
        var gate = FrameGate(credits: 2)
        XCTAssertEqual(gate.captured(), .encode)
        XCTAssertEqual(gate.captured(), .encode)
        XCTAssertEqual(gate.captured(), .hold)
        XCTAssertEqual(gate.captured(), .hold)
        XCTAssertTrue(gate.credited(2), "the newest capture goes out")
        XCTAssertEqual(gate.credits, 1)
        XCTAssertFalse(gate.credited(1), "nothing waits any more")
        XCTAssertEqual(gate.captured(), .encode)
    }

    func testRefinementsStopAndNeverTakeTheLastCredit() {
        var gate = FrameGate(credits: 10, refinements: 3)
        XCTAssertFalse(gate.idle(), "nothing was captured yet")
        XCTAssertEqual(gate.captured(), .encode)
        XCTAssertEqual([gate.idle(), gate.idle(), gate.idle(), gate.idle()], [true, true, true, false])
        var last = FrameGate(credits: 2)
        XCTAssertEqual(last.captured(), .encode)
        XCTAssertFalse(last.idle(), "a change must not wait behind a refinement")
        XCTAssertEqual(last.captured(), .encode)
    }

    func testAStillPictureIsSharpenedAgainWhenMoreIsAllowed() {
        var gate = FrameGate(credits: 10, refinements: 1)
        XCTAssertEqual(gate.captured(), .encode)
        XCTAssertEqual([gate.idle(), gate.idle()], [true, false])
        gate.sharpen()
        XCTAssertEqual([gate.idle(), gate.idle()], [true, false])
    }

    /// A display captured at 60 pictures/s for 2 s and then still. Returns the captures that were taken, by number.
    private func taken(fps: Int, jitter: Double = 0) -> [Int] {
        var pacer = FramePacer()
        var taken: [Int] = [], timer: (at: Double, number: Int)?
        func fire(until now: Double, newest: Int) {
            guard let t = timer, t.at <= now else { return }
            timer = nil
            if pacer.isDue(t.number, fps: fps) { taken.append(newest) }
        }
        for i in 0..<120 {
            let now = 1_000_000 + Double(i) * 1000 / 60 + (i % 3 == 1 ? -jitter : jitter)
            fire(until: now, newest: i - 1)
            switch pacer.captured(at: now, fps: fps) {
            case .now: taken.append(i)
            case .wait(let ms, let number): timer = (now + ms, number)
            case .covered: break
            }
        }
        fire(until: .infinity, newest: 119)
        return taken
    }

    func testAViewerGetsItsOwnRateAndTheLastState() {
        for jitter in [0, 1.5] {
            XCTAssertEqual(taken(fps: 60, jitter: jitter), Array(0..<120), "every one, jitter \(jitter)")
            for (fps, count) in [(30, 60...62), (20, 40...42)] {
                let got = taken(fps: fps, jitter: jitter)
                XCTAssertTrue(count.contains(got.count), "\(fps): \(got.count) with jitter \(jitter)")
                XCTAssertEqual(Set(got).count, got.count, "none twice")
                XCTAssertEqual(got.last, 119, "the last state arrives")
            }
        }
        var pacer = FramePacer()
        XCTAssertEqual(pacer.captured(at: 5_000_000, fps: 30), .now)
        XCTAssertEqual(pacer.captured(at: 1_000_000, fps: 30), .now, "the clock was set back")
    }

    func testAPictureTheEncoderLeftOutIsTriedAgain() {
        var gate = FrameGate(credits: 1)
        XCTAssertEqual(gate.captured(), .encode)
        gate.encodeSkipped()
        XCTAssertEqual(gate.credits, 1)
        XCTAssertTrue(gate.credited(0))
        XCTAssertEqual(gate.credits, 0)
        XCTAssertFalse(gate.credited(0))
    }

    func testKeyRequestWaitsForCredit() {
        var gate = FrameGate(credits: 1)
        XCTAssertTrue(gate.keyRequested())
        XCTAssertFalse(gate.keyRequested())
        XCTAssertTrue(gate.credited(1))
    }
}
