import XCTest
@testable import VibeTransport

final class OutputSequencerTests: XCTestCase {
    private func d(_ s: String) -> Data { Data(s.utf8) }
    private func live(_ seq: Int, _ s: String? = nil) -> OutputChunk { OutputChunk(seq: seq, data: d(s ?? "c\(seq)")) }
    private func delivered(_ actions: [OutputSequencer.Action]) -> [String] {
        actions.compactMap { if case .deliver(let x) = $0 { return String(decoding: x, as: UTF8.self) } else { return nil } }
    }
    private func replayed(_ actions: [OutputSequencer.Action]) -> [String] {
        actions.compactMap { if case .deliverReplay(let x) = $0 { return String(decoding: x, as: UTF8.self) } else { return nil } }
    }

    func testInOrderChunksAreDeliveredOnce() {
        var s = OutputSequencer()
        XCTAssertEqual(delivered(s.accept(live(1))), ["c1"])
        XCTAssertEqual(delivered(s.accept(live(2))), ["c2"])
        XCTAssertEqual(s.lastSeq, 2)
    }

    func testFirstChunkOfAFreshStreamIsAcceptedWhateverItsNumber() {
        var s = OutputSequencer()
        XCTAssertEqual(delivered(s.accept(live(41))), ["c41"])
        XCTAssertEqual(delivered(s.accept(live(42))), ["c42"])
    }

    func testDuplicatesAndOldChunksAreDropped() {
        var s = OutputSequencer()
        _ = s.accept(live(1)); _ = s.accept(live(2))
        XCTAssertEqual(s.accept(live(2)), [])
        XCTAssertEqual(s.accept(live(1)), [])
        XCTAssertEqual(s.lastSeq, 2)
    }

    func testAHoleIsRequestedAndLaterChunksWaitForIt() {
        var s = OutputSequencer()
        _ = s.accept(live(1))
        XCTAssertEqual(s.accept(live(3)), [.requestGap(from: 2, to: 2)], "3 is held, 2 is asked for")
        XCTAssertEqual(s.stashedCount, 1)
        XCTAssertEqual(s.lastSeq, 1, "nothing after the hole is delivered yet")
        let filled = s.accept(OutputChunk(seq: 2, data: d("c2"), gap: true))
        XCTAssertEqual(delivered(filled), ["c2", "c3"], "the gap chunk releases the held one, in order")
        XCTAssertEqual(s.lastSeq, 3)
        XCTAssertEqual(s.stashedCount, 0)
    }

    func testAWiderHoleIsAskedForOnceEvenWhenMoreChunksKeepArriving() {
        var s = OutputSequencer()
        _ = s.accept(live(1))
        XCTAssertEqual(s.accept(live(5)), [.requestGap(from: 2, to: 4)])
        XCTAssertEqual(s.accept(live(6)), [], "6 extends nothing that was not already requested")
        XCTAssertEqual(s.accept(live(9)), [.requestGap(from: 7, to: 8)], "only the NEW hole is requested; 5 and 6 are held")
        var out: [String] = []
        for n in 2...4 { out += delivered(s.accept(OutputChunk(seq: n, data: d("c\(n)"), gap: true))) }
        XCTAssertEqual(out, ["c2", "c3", "c4", "c5", "c6"], "5 and 6 follow as soon as 4 lands")
        XCTAssertEqual(s.lastSeq, 6)
        for n in 7...8 { out += delivered(s.accept(OutputChunk(seq: n, data: d("c\(n)"), gap: true))) }
        XCTAssertEqual(out.suffix(3), ["c7", "c8", "c9"])
        XCTAssertEqual(s.lastSeq, 9)
    }

    func testAnotherHoleCanBeRequestedAfterTheFirstWasFilled() {
        var s = OutputSequencer()
        _ = s.accept(live(1))
        _ = s.accept(live(3))
        _ = s.accept(OutputChunk(seq: 2, data: d("c2"), gap: true))
        XCTAssertEqual(s.accept(live(6)), [.requestGap(from: 4, to: 5)])
    }

    func testReplayDeliversAsIsAndItsSeqIsTheNewBaseline() {
        var s = OutputSequencer()
        let actions = s.accept(OutputChunk(seq: 4, data: d("scrollback"), replay: true))
        XCTAssertEqual(replayed(actions), ["scrollback"], "replayed bytes are marked as replay")
        XCTAssertEqual(delivered(actions), [], "and never as live output")
        XCTAssertEqual(s.lastSeq, 4)
        XCTAssertEqual(s.accept(live(4)), [], "the snapshot already covers chunk 4")
        XCTAssertEqual(delivered(s.accept(live(5))), ["c5"])
        XCTAssertEqual(replayed(s.accept(live(6))), [], "live output after the replay is not marked as replay")
    }

    func testReplayDiscardsAnythingHeldFromBefore() {
        var s = OutputSequencer()
        _ = s.accept(live(1)); _ = s.accept(live(5))
        XCTAssertEqual(s.stashedCount, 1)
        _ = s.accept(OutputChunk(seq: 9, data: d("replay"), replay: true))
        XCTAssertEqual(s.stashedCount, 0)
        XCTAssertEqual(s.lastSeq, 9)
    }

    func testBaselineAfterJoinCoversWhatTheReplayAlreadyHas() {
        var s = OutputSequencer()
        s.baseline(10)
        XCTAssertEqual(s.accept(live(10)), [])
        XCTAssertEqual(delivered(s.accept(live(11))), ["c11"])
        s.baseline(5)
        XCTAssertEqual(s.lastSeq, 11, "a baseline never moves backwards")
    }

    func testUnsequencedChunksPassStraightThrough() {
        var s = OutputSequencer()
        XCTAssertEqual(delivered(s.accept(OutputChunk(seq: nil, data: d("error text")))), ["error text"])
        XCTAssertNil(s.lastSeq)
    }

    func testResetForgetsEverything() {
        var s = OutputSequencer()
        _ = s.accept(live(1)); _ = s.accept(live(4))
        s.reset()
        XCTAssertNil(s.lastSeq)
        XCTAssertEqual(s.stashedCount, 0)
        XCTAssertEqual(delivered(s.accept(live(1))), ["c1"])
    }

    func testTooManyHeldChunksMeansRejoin() {
        var s = OutputSequencer()
        _ = s.accept(live(1))
        var last: [OutputSequencer.Action] = []
        for n in 3..<(3 + OutputSequencer.maxStashed + 1) { last = s.accept(live(n)) }
        XCTAssertEqual(last, [.needRejoin])
        XCTAssertLessThanOrEqual(s.stashedCount, OutputSequencer.maxStashed)
    }

    func testBytesPassThroughUntouched() {
        var s = OutputSequencer()
        let raw = Data([0x1B, 0x5B, 0x32, 0x4A, 0xFF, 0x00, 0xC3])   // ESC [ 2 J, invalid UTF-8, NUL
        guard case .deliver(let out)? = s.accept(OutputChunk(seq: 1, data: raw)).first else { return XCTFail() }
        XCTAssertEqual(out, raw)
    }

    func testBytesOfDecodesBothEncodings() {
        XCTAssertEqual(TerminalSession.bytes(of: ["enc": "bin", "data": Data([1, 2, 3])]), Data([1, 2, 3]))
        XCTAssertEqual(TerminalSession.bytes(of: ["enc": "b64", "data": "AQID"]), Data([1, 2, 3]))
        XCTAssertNil(TerminalSession.bytes(of: ["enc": "bin"]))
    }

    func testCoalescedHostGapPacketsDeliverOnceAdvanceSeqAndDrainStash() {
        // Real host `seqStore.getGap(2, 4)` coalesces chunks 2..4 into one packet carrying `fromSeq: 2, seq: 4, gap: true`.
        var s = OutputSequencer()
        XCTAssertEqual(delivered(s.accept(live(1))), ["c1"])
        XCTAssertEqual(s.accept(live(5)), [.requestGap(from: 2, to: 4)])
        XCTAssertEqual(s.accept(live(6)), [])

        let actions = s.accept(OutputChunk(seq: 4, data: d("c2c3c4"), gap: true, fromSeq: 2))
        XCTAssertEqual(delivered(actions), ["c2c3c4", "c5", "c6"], "coalesced gap packet must advance seq and drain stashed live chunks")
        XCTAssertEqual(s.lastSeq, 6)
        XCTAssertEqual(s.stashedCount, 0)

        // Legacy host (no `fromSeq`) coalescing chunks 7..9 into one packet with `seq: 9, gap: true`.
        XCTAssertEqual(s.accept(live(10)), [.requestGap(from: 7, to: 9)])
        let legacyActions = s.accept(OutputChunk(seq: 9, data: d("c7c8c9"), gap: true))
        XCTAssertEqual(delivered(legacyActions), ["c7c8c9", "c10"])
        XCTAssertEqual(s.lastSeq, 10)
        XCTAssertEqual(s.stashedCount, 0)
    }

    func testPartiallyOverlappingGapPacketRequestsExactRemainingTailWithoutDuplication() {
        var s = OutputSequencer()
        _ = s.accept(live(10))
        _ = s.accept(live(11))
        // Coalesced packet covering 11..14 arrives after live 11 was already delivered: must NOT feed duplicate 11!
        let actions = s.accept(OutputChunk(seq: 14, data: d("c11c12c13c14"), gap: true, fromSeq: 11))
        XCTAssertEqual(actions, [.requestGap(from: 12, to: 14)])
        XCTAssertEqual(s.lastSeq, 11)
        let exact = s.accept(OutputChunk(seq: 14, data: d("c12c13c14"), gap: true, fromSeq: 12))
        XCTAssertEqual(delivered(exact), ["c12c13c14"])
        XCTAssertEqual(s.lastSeq, 14)
    }
}
