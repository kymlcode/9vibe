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
        XCTAssertEqual([UInt8](HelperMessage.frame(kind: 2, body: Data([5, 6]))), [3, 0, 0, 0, 2, 5, 6])
    }

    func testCommands() {
        XCTAssertEqual(Command.parse(#"{"op":"credit","n":4}"#), .credit(4))
        XCTAssertEqual(Command.parse(#"{"op":"key"}"#), .key)
        XCTAssertEqual(Command.parse(#"{"op":"stop"}"#), .stop)
        XCTAssertEqual(Command.parse(#"{"op":"tune","bitrate":1,"scale":7,"fps":30}"#), .tune(bitrate: 200_000, scale: 1, fps: 30))
        XCTAssertEqual(Command.parse(#"{"op":"tune","scale":1}"#), .tune(bitrate: nil, scale: 1, fps: nil))
        for bad in ["", "x", "[]", #"{"op":"credit"}"#, #"{"op":"credit","n":0}"#, #"{"op":"credit","n":100000}"#, #"{"op":"rm"}"#] {
            XCTAssertNil(Command.parse(bad), bad)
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
