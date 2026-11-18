import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// Frame parsing is checked against bytes built by hand from the layout in shared/protocol.md section 11a (not by an
/// encoder in this module), and the session against a scripted host: what it emits must match what the host's handlers read.
@MainActor
final class RemoteDesktopTests: XCTestCase {
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)

    // MARK: bytes

    func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }
    func be64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> UInt64(56 - 8 * $0)) & 0xFF) } }

    func tile(index: UInt32 = 0, x: UInt32 = 0, y: UInt32 = 0, w: UInt32 = 128, h: UInt32 = 128, hash: UInt32 = 0,
              image: [UInt8] = [1, 2, 3], declaredSize: UInt32? = nil) -> [UInt8] {
        le32(index) + le32(x) + le32(y) + le32(w) + le32(h) + le32(declaredSize ?? UInt32(image.count)) + le32(hash) + image
    }

    func frame(_ timestamp: Double, count: UInt32? = nil, tiles: [[UInt8]]) -> Data {
        Data(le32(count ?? UInt32(tiles.count)) + be64(timestamp.bitPattern) + tiles.flatMap { $0 })
    }

    // MARK: parser

    func testGoldenFrameWithBigEndianTimestampAndLittleEndianTiles() throws {
        // 1.0 as an IEEE double is 3FF0000000000000; on the wire that is big-endian, the rest is little-endian.
        let bytes: [UInt8] = [
            2, 0, 0, 0,                                  // tileCount = 2 (LE)
            0x3F, 0xF0, 0, 0, 0, 0, 0, 0,                // timestamp = 1.0 (BE)
            7, 0, 0, 0,  128, 0, 0, 0,  0, 1, 0, 0,  128, 0, 0, 0,  64, 0, 0, 0,  3, 0, 0, 0,  0xEF, 0xBE, 0xAD, 0xDE,   // tile 7 at (128,256) 128x64, hash DEADBEEF
            0xAA, 0xBB, 0xCC,
            8, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0,  1, 0, 0, 0,  1, 0, 0, 0,  1, 0, 0, 0,  0, 0, 0, 0,
            0x11,
        ]
        let batch = try TileBatch.parse(Data(bytes))
        XCTAssertEqual(batch.timestamp, 1.0)
        XCTAssertEqual(batch.skipped, 0)
        XCTAssertEqual(batch.tiles.count, 2)
        XCTAssertEqual(batch.tiles[0], TileBatch.Tile(index: 7, x: 128, y: 256, width: 128, height: 64, hash: 0xDEADBEEF,
                                                      image: Data([0xAA, 0xBB, 0xCC])))
        XCTAssertEqual(batch.tiles[1].image, Data([0x11]))
        XCTAssertEqual(batch.tiles[1].index, 8)
    }

    func testTimestampKeepsEveryBitOfARealMillisecondValue() throws {
        let ts = 1_763_459_000_123.456
        let batch = try TileBatch.parse(frame(ts, tiles: [tile()]))
        XCTAssertEqual(batch.timestamp.bitPattern, ts.bitPattern, "the ack must echo the exact double")
    }

    func testParsesDataThatIsASliceOfALargerBuffer() throws {
        let inner = frame(5, tiles: [tile(index: 3, image: [9, 8, 7, 6])])
        let padded = Data([0xFF, 0xFF, 0xFF]) + inner
        let slice = padded.dropFirst(3)
        XCTAssertNotEqual(slice.startIndex, 0, "the point of the test: a Data that does not start at index 0")
        let batch = try TileBatch.parse(slice)
        XCTAssertEqual(batch.tiles.first?.image, Data([9, 8, 7, 6]))
        XCTAssertEqual(batch.tiles.first?.image.startIndex, 0, "the image is copied out, safe to hand to a decoder")
    }

    func testZeroCountFrameIsEmptyNotAnError() throws {
        let batch = try TileBatch.parse(frame(2, tiles: []))
        XCTAssertEqual(batch.tiles, [])
        XCTAssertEqual(batch.skipped, 0)
    }

    func testTooShortForTheHeaderIsRefused() {
        for n in [0, 1, 11] {
            XCTAssertThrowsError(try TileBatch.parse(Data(repeating: 0, count: n))) { XCTAssertEqual($0 as? TileBatch.ParseError, .tooShort) }
        }
    }

    func testOversizedTileCountIsRefusedWithoutAllocating() {
        let data = Data(le32(0xFFFF_FFFF) + be64(Double(1).bitPattern))
        XCTAssertThrowsError(try TileBatch.parse(data)) { XCTAssertEqual($0 as? TileBatch.ParseError, .tooManyTiles(Int(UInt32.max))) }
        let justOver = frame(1, count: UInt32(TileBatch.maxTiles + 1), tiles: [])
        XCTAssertThrowsError(try TileBatch.parse(justOver))
        XCTAssertNoThrow(try TileBatch.parse(frame(1, count: UInt32(TileBatch.maxTiles), tiles: [])), "the cap itself is allowed")
    }

    func testNonFiniteTimestampIsRefused() {
        for bits in [Double.nan.bitPattern, Double.infinity.bitPattern] {
            let data = Data(le32(0) + be64(bits))
            XCTAssertThrowsError(try TileBatch.parse(data)) { XCTAssertEqual($0 as? TileBatch.ParseError, .badTimestamp) }
        }
    }

    func testFrameCutOffInsideAnImageKeepsTheTilesBeforeIt() throws {
        var bytes = frame(3, count: 3, tiles: [tile(index: 1, image: [1, 1]), tile(index: 2, image: [2, 2, 2, 2])])
        bytes.removeLast(2)                       // the second image is now cut short
        let batch = try TileBatch.parse(bytes)
        XCTAssertEqual(batch.tiles.map(\.index), [1])
        XCTAssertEqual(batch.skipped, 2, "the cut-off tile and the one never sent")
    }

    func testFrameCutOffInsideATileHeader() throws {
        let whole = frame(3, count: 2, tiles: [tile(index: 1), tile(index: 2)])
        let cut = whole.prefix(12 + 28 + 3 + 27)  // one full tile, then 27 of the next 28 header bytes
        let batch = try TileBatch.parse(Data(cut))
        XCTAssertEqual(batch.tiles.map(\.index), [1])
        XCTAssertEqual(batch.skipped, 1)
    }

    func testImageSizeLargerThanTheDataDoesNotCrash() throws {
        let batch = try TileBatch.parse(frame(1, tiles: [tile(image: [1, 2, 3], declaredSize: 0xFFFF_FFFF)]))
        XCTAssertEqual(batch.tiles, [])
        XCTAssertEqual(batch.skipped, 1)
    }

    func testImageOverTheCapIsSkippedAndTheNextTileStillParses() throws {
        let big = [UInt8](repeating: 0, count: TileBatch.maxImageBytes + 1)
        let batch = try TileBatch.parse(frame(1, tiles: [tile(index: 1, image: big), tile(index: 2, image: [5])]))
        XCTAssertEqual(batch.tiles.map(\.index), [2])
        XCTAssertEqual(batch.skipped, 1)
    }

    func testEmptyZeroSizedAndHugeTilesAreSkippedInStep() throws {
        let batch = try TileBatch.parse(frame(1, tiles: [
            tile(index: 1, image: []),                    // no image
            tile(index: 2, w: 0),                         // no width
            tile(index: 3, h: 0),                         // no height
            tile(index: 4, w: UInt32(TileBatch.maxTileEdge + 1)),
            tile(index: 5, x: UInt32.max),                // far outside any screen
            tile(index: 6, image: [4]),                   // the only good one
        ]))
        XCTAssertEqual(batch.tiles.map(\.index), [6])
        XCTAssertEqual(batch.skipped, 5)
    }

    func testRandomGarbageNeverCrashes() {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt8 { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return UInt8(truncatingIfNeeded: state >> 33) }
        for round in 0..<3000 {
            var bytes = (0..<Int(next()) % 400).map { _ in next() }
            if round % 3 == 0, bytes.count >= 12 {          // a plausible header with a random body
                bytes.replaceSubrange(0..<4, with: le32(UInt32(next() % 6)))
                bytes.replaceSubrange(4..<12, with: be64(Double(1_700_000_000_000).bitPattern))
            }
            _ = try? TileBatch.parse(Data(bytes))
        }
    }

    // MARK: session helpers

    /// Pacing short enough to wait for in a test.
    func fast() -> RemoteDesktopSession.Timing {
        var t = RemoteDesktopSession.Timing()
        t.moveInterval = 0.05; t.typeTextInterval = 0.06; t.keyInterval = 0.02; t.ackCoalesce = 0
        t.noFrameRetry = 0.05; t.noFrameTimeout = 0.12
        return t
    }

    func admitted(timing: RemoteDesktopSession.Timing? = nil) async throws -> (RemoteDesktopSession, HostConnection, FakeWire) {
        let wire = FakeWire.admitting()
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        let session = RemoteDesktopSession(connection: { conn }, timing: timing ?? fast())
        return (session, conn, wire)
    }

    func started(timing: RemoteDesktopSession.Timing? = nil) async throws -> (RemoteDesktopSession, HostConnection, FakeWire) {
        let r = try await admitted(timing: timing)
        try r.0.start(viewerWidth: 390, dpr: 3)
        return r
    }

    /// What the client sent after admission, by name.
    func sent(_ wire: FakeWire) -> [String] {
        wire.emitted.map(\.event).filter { !["caps", "device:clientReady"].contains($0) }
    }

    func payload(_ wire: FakeWire, _ event: String, _ n: Int = 0, file: StaticString = #filePath, line: UInt = #line) -> NSDictionary {
        let all = wire.emitted(event)
        guard all.indices.contains(n), let d = all[n].first as? [String: Any] else {
            XCTFail("no \(event) #\(n); sent: \(sent(wire))", file: file, line: line)
            return [:]
        }
        return d as NSDictionary
    }

    func assertPayload(_ wire: FakeWire, _ event: String, _ expected: [String: Any], _ n: Int = 0,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(payload(wire, event, n, file: file, line: line), expected as NSDictionary, file: file, line: line)
    }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    // MARK: start / stop

    func testStartSendsDimensionsThenFocusThenStreaming() async throws {
        let (session, _, wire) = try await admitted()
        XCTAssertEqual(session.state, .idle)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire), ["get-screen-dimensions", "set-focus", "start-streaming"])
        assertPayload(wire, "set-focus", ["rect": NSNull(), "zoom": 1, "viewerWidth": 390, "dpr": 3])
        XCTAssertEqual(session.state, .waitingForHost)
    }

    func testStartWithoutAnAdmittedConnectionThrowsAndSendsNothing() async throws {
        let session = RemoteDesktopSession(connection: { nil }, timing: fast())
        XCTAssertThrowsError(try session.start(viewerWidth: 390, dpr: 3)) { XCTAssertEqual($0 as? HostError, .notAdmitted) }
        XCTAssertEqual(session.state, .idle)
        XCTAssertThrowsError(try session.click(x: 1, y: 1))
        XCTAssertThrowsError(try session.typeText("x"))
    }

    func testStopSendsStopStreamingAndIgnoresLaterFrames() async throws {
        let (session, _, wire) = try await started()
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
        session.stop()
        XCTAssertEqual(sent(wire).last, "stop-streaming")
        XCTAssertEqual(session.state, .idle)
        wire.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1, "a frame that arrives after stop is dropped")
        session.acknowledge(timestamp: 2)
        XCTAssertTrue(wire.emitted("tile-ack").isEmpty, "and not acknowledged")
    }

    func testStopReleasesAHeldButtonFirst() async throws {
        let (session, _, wire) = try await started()
        try session.press(x: 20, y: 30, button: .left)
        session.stop()
        let order = sent(wire)
        XCTAssertEqual(Array(order.suffix(3)), ["mouse-press", "mouse-release", "stop-streaming"])
        assertPayload(wire, "mouse-release", ["x": 20.0, "y": 30.0, "button": "left"])
    }

    func testStopWithoutAHeldButtonSendsNoRelease() async throws {
        let (session, _, wire) = try await started()
        try session.press(x: 1, y: 1); try session.release(x: 1, y: 1)
        session.stop()
        XCTAssertEqual(wire.emitted("mouse-release").count, 1, "only the one the caller sent")
    }

    func testStopWhenTheLinkIsGoneDoesNotThrow() async throws {
        let (session, _, wire) = try await started()
        wire.drop()
        session.stop()
        XCTAssertEqual(session.state, .idle)
    }

    func testConnectionLostGoesIdleAndSendsNothing() async throws {
        let (session, _, wire) = try await started()
        let before = wire.emitted.count
        session.connectionLost()
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(wire.emitted.count, before)
    }

    // MARK: frames and acks

    func testFirstFrameMakesItStreamingAndDeliversTheBatch() async throws {
        let (session, _, wire) = try await started()
        var states: [RemoteDesktopSession.State] = []
        session.onStateChange = { states.append($0) }
        var got: [TileBatch] = []
        session.onBatch = { got.append($0) }
        wire.deliver("tiles-bin-v2", [frame(42, tiles: [tile(index: 9, x: 128, y: 0, image: [1, 2])])])
        XCTAssertEqual(states, [.streaming])
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first?.timestamp, 42)
        XCTAssertEqual(got.first?.tiles.first?.x, 128)
        wire.deliver("tiles-bin-v2", [frame(43, tiles: [tile()])])
        XCTAssertEqual(states, [.streaming], "no second state change")
        XCTAssertEqual(got.count, 2)
    }

    func testAcknowledgeEmitsTheBatchTimestampExactly() async throws {
        let (session, _, wire) = try await started()
        let ts = 1_763_459_000_123.456
        session.onBatch = { session.acknowledge(timestamp: $0.timestamp) }
        wire.deliver("tiles-bin-v2", [frame(ts, tiles: [tile()])])
        XCTAssertEqual(wire.emitted("tile-ack").count, 1)
        let ack = payload(wire, "tile-ack")
        XCTAssertEqual((ack["ts"] as? Double)?.bitPattern, ts.bitPattern)
        XCTAssertEqual(ack.allKeys.count, 1)
    }

    func testAcksCloseTogetherAreMergedIntoTheNewestTimestamp() async throws {
        var t = fast(); t.ackCoalesce = 0.05
        let (session, _, wire) = try await started(timing: t)
        session.acknowledge(timestamp: 100)
        session.acknowledge(timestamp: 300)
        session.acknowledge(timestamp: 200)
        XCTAssertTrue(wire.emitted("tile-ack").isEmpty, "held until the coalescing window ends")
        await pause(0.15)
        XCTAssertEqual(wire.emitted("tile-ack").count, 1)
        assertPayload(wire, "tile-ack", ["ts": 300.0])
        session.acknowledge(timestamp: 400)
        await pause(0.15)
        assertPayload(wire, "tile-ack", ["ts": 400.0], 1)
    }

    func testAFrameWithOnlyUnusableTilesIsStillAcknowledged() async throws {
        let (session, _, wire) = try await started()
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        wire.deliver("tiles-bin-v2", [frame(77, tiles: [tile(w: 0)])])
        XCTAssertEqual(batches, 0)
        assertPayload(wire, "tile-ack", ["ts": 77.0])
        XCTAssertEqual(session.state, .waitingForHost, "nothing was drawn, so nothing is streaming yet")
    }

    func testAnEmptyFrameIsNotAcknowledged() async throws {
        let (_, _, wire) = try await started()
        wire.deliver("tiles-bin-v2", [frame(5, tiles: [])])
        XCTAssertTrue(wire.emitted("tile-ack").isEmpty)
    }

    func testHostileFramesAreCountedAndIgnored() async throws {
        let (session, _, wire) = try await started()
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        wire.deliver("tiles-bin-v2", [Data([1, 2, 3])])                      // too short
        wire.deliver("tiles-bin-v2", [Data(le32(0xFFFF_FFFF) + be64(1))])    // absurd tile count
        wire.deliver("tiles-bin-v2", ["not binary"])                          // wrong type
        wire.deliver("tiles-bin-v2", [])                                      // nothing at all
        XCTAssertEqual(batches, 0)
        XCTAssertEqual(session.malformedFrames, 2)
        XCTAssertEqual(session.state, .waitingForHost)
    }

    func testFrameAsByteArrayIsAcceptedToo() async throws {
        let (session, _, wire) = try await started()
        var got = 0
        session.onBatch = { _ in got += 1 }
        wire.deliver("tiles-bin-v2", [[UInt8](frame(1, tiles: [tile()]))])
        XCTAssertEqual(got, 1)
    }

    // MARK: screen, monitors

    func testScreenDimensionsAreParsedAndBadOnesIgnored() async throws {
        let (session, _, wire) = try await started()
        var seen: [RemoteDesktopSession.ScreenInfo] = []
        session.onScreen = { seen.append($0) }
        wire.deliver("screen-dimensions", [["width": 2880, "height": 1800.0, "tileWidth": 128, "tileHeight": 128, "tileCount": 345,
                                            "scaleFactor": 0.5, "originalWidth": 1440, "originalHeight": 900] as [String: Any]])
        XCTAssertEqual(seen, [.init(width: 2880, height: 1800, tileWidth: 128, tileHeight: 128, tileCount: 345, scaleFactor: 0.5,
                                    originalWidth: 1440, originalHeight: 900)])
        XCTAssertEqual(session.screen, seen.first)
        wire.deliver("screen-dimensions", [["width": 0, "height": 100] as [String: Any]])
        wire.deliver("screen-dimensions", [["width": 99_999_999, "height": 100] as [String: Any]])
        wire.deliver("screen-dimensions", [["width": "wide", "height": 100] as [String: Any]])
        wire.deliver("screen-dimensions", [])
        XCTAssertEqual(seen.count, 1)
    }

    func testMonitorListAndSelection() async throws {
        let (session, _, wire) = try await started()
        var changes = 0
        session.onMonitors = { changes += 1 }
        wire.deliver("monitors", [["list": [
            ["index": 0, "name": "Built-in", "width": 1440, "height": 900, "x": 0, "y": 0, "scale": 2, "primary": true],
            ["index": 1, "name": "DELL", "width": 2560, "height": 1440, "x": 1440, "y": 0, "scale": 1, "primary": false],
            ["name": "no index"],
        ], "activeIndex": 0] as [String: Any]])
        XCTAssertEqual(session.monitors.map(\.index), [0, 1])
        XCTAssertEqual(session.monitors[1], .init(index: 1, name: "DELL", width: 2560, height: 1440, x: 1440, y: 0, scale: 1, primary: false))
        XCTAssertEqual(session.activeMonitorIndex, 0)
        XCTAssertEqual(changes, 1)

        try session.selectMonitor(1)
        assertPayload(wire, "select_monitor", ["index": 1])
        XCTAssertEqual(session.state, .waitingForHost)
        var resets = 0
        session.onReset = { resets += 1 }
        wire.deliver("frame_meta", [["monitorIndex": 1, "captureW": 2560, "captureH": 1440] as [String: Any]])
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(session.activeMonitorIndex, 1)
    }

    // MARK: availability

    func testNoFrameInTimeAsksOnceForAFullFrameThenReportsUnavailable() async throws {
        let (session, _, wire) = try await started()
        await pause(0.3)
        XCTAssertEqual(session.state, .unavailable(.noFrames))
        XCTAssertEqual(wire.emitted("request-screen-with-hashes").count, 1)
        assertPayload(wire, "request-screen-with-hashes", ["tileHashes": [Any]()])
    }

    private func dims(_ width: Int = 3456) -> [Any] {
        [["width": width, "height": 2234, "tileWidth": 278, "tileHeight": 278, "tileCount": 117, "scaleFactor": 0.34,
          "originalWidth": 1728, "originalHeight": 1117] as [String: Any]]
    }

    /// Seen live: on macOS 26 the host's capture takes 30 s, so the screen size arrives after 30 s and the first tile after 60 s.
    func testASlowHostThatAnnouncedItsScreenIsNotReportedAsUnavailableTooEarly() async throws {
        var t = fast(); t.slowHostGrace = 0.4
        let (session, _, wire) = try await started(timing: t)
        wire.deliver("screen-dimensions", dims())
        await pause(0.25)                                   // past noFrameTimeout (0.12 s), inside the grace
        XCTAssertEqual(session.state, .waitingForHost, "a host that sent a screen size is capturing, only slowly")
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(session.state, .streaming)
    }

    func testAHostThatAnnouncedItsScreenButNeverSendsATileIsEventuallyUnavailable() async throws {
        var t = fast(); t.slowHostGrace = 0.2
        let (session, _, wire) = try await started(timing: t)
        wire.deliver("screen-dimensions", dims())
        await pause(0.5)
        XCTAssertEqual(session.state, .unavailable(.noFrames))
    }

    func testTheScreenSizeArrivingAfterTheTimeoutTakesItBackToWaiting() async throws {
        var t = fast(); t.slowHostGrace = 0.4
        let (session, _, wire) = try await started(timing: t)
        await pause(0.3)
        XCTAssertEqual(session.state, .unavailable(.noFrames))
        wire.deliver("screen-dimensions", dims())
        XCTAssertEqual(session.state, .waitingForHost)
    }

    func testAScreenSizeOfZeroDoesNotCountAsTheHostCapturing() async throws {
        var t = fast(); t.slowHostGrace = 5
        let (session, _, wire) = try await started(timing: t)
        wire.deliver("screen-dimensions", dims(0))          // what a host whose capture failed would report
        await pause(0.3)
        XCTAssertEqual(session.state, .unavailable(.noFrames))
    }

    func testAFrameThatArrivesLateRecoversFromUnavailable() async throws {
        let (session, _, wire) = try await started()
        await pause(0.3)
        XCTAssertEqual(session.state, .unavailable(.noFrames))
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(session.state, .streaming)
    }

    func testAFrameInTimeCancelsTheTimeout() async throws {
        let (session, _, wire) = try await started()
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        await pause(0.3)
        XCTAssertEqual(session.state, .streaming)
        XCTAssertTrue(wire.emitted("request-screen-with-hashes").isEmpty)
    }

    func testRemoteUnavailableAndCaptureErrorsBeforeAnyFrame() async throws {
        var (session, _, wire) = try await started()
        wire.deliver("remote:unavailable")
        XCTAssertEqual(session.state, .unavailable(.hostUnavailable))
        (session, _, wire) = try await started()
        wire.deliver("screen-error", [["error": "no permission"] as [String: Any]])
        XCTAssertEqual(session.state, .unavailable(.captureFailed("no permission")))
        (session, _, wire) = try await started()
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        wire.deliver("screen-error", [["error": "transient"] as [String: Any]])
        wire.deliver("remote:unavailable")
        XCTAssertEqual(session.state, .streaming, "once frames flow, a stray error does not blank the screen")
    }

    func testRemoteReadyAfterStartRestartsTheStreamUntilFramesFlow() async throws {
        let (session, _, wire) = try await started()
        wire.deliver("remote:ready")
        XCTAssertEqual(sent(wire), ["get-screen-dimensions", "set-focus", "start-streaming", "get-screen-dimensions", "start-streaming"])
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        wire.deliver("remote:ready")
        XCTAssertEqual(sent(wire).count, 5, "not once frames are arriving")
        XCTAssertEqual(session.state, .streaming)
    }

    func testViewportAndFullFrameRequests() async throws {
        let (session, _, wire) = try await started()
        try session.setViewport(zoom: 2.5, viewerWidth: 844, dpr: 3)
        assertPayload(wire, "set-focus", ["rect": NSNull(), "zoom": 2.5, "viewerWidth": 844, "dpr": 3], 1)
        try session.requestFullFrame()
        assertPayload(wire, "request-screen-with-hashes", ["tileHashes": [Any]()])
    }

    func testBoostStreamSendsTheBareEvent() async throws {
        let (session, _, wire) = try await started()
        try session.boostStream()
        XCTAssertEqual(wire.emitted("boost-stream").count, 1)
        XCTAssertTrue(wire.emitted("boost-stream")[0].isEmpty, "no payload")
    }

    // MARK: connection replaced

    func testStartingAgainOnANewConnectionIgnoresTheOldOne() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        func make(_ wire: FakeWire) async throws -> HostConnection {
            let c = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                   credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
            try await c.open(timeout: 2)
            return c
        }
        var current = try await make(wire1)
        let session = RemoteDesktopSession(connection: { current }, timing: fast())
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 1)

        session.connectionLost()
        current = try await make(wire2)             // what the app does after a reconnect
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2), ["get-screen-dimensions", "set-focus", "start-streaming"])
        wire1.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1, "the old connection no longer feeds the session")
        wire2.deliver("tiles-bin-v2", [frame(3, tiles: [tile()])])
        XCTAssertEqual(batches, 2)

        try session.click(x: 5, y: 6)
        XCTAssertEqual(wire2.emitted("mouse-click").count, 1, "input follows the current connection")
        XCTAssertTrue(wire1.emitted("mouse-click").isEmpty)
    }

    func testStartingOnANewConnectionWithoutBeingToldTheOldOneDiedStillDropsTheOld() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        func make(_ wire: FakeWire) async throws -> HostConnection {
            let c = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                   credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
            try await c.open(timeout: 2)
            return c
        }
        let first = try await make(wire1)             // kept alive: an app that still holds the old connection must not feed the session
        var current = first
        let session = RemoteDesktopSession(connection: { current }, timing: fast())
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        try session.start(viewerWidth: 390, dpr: 3)
        current = try await make(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 0, "the connection that was replaced is no longer listened to")
        wire2.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
        withExtendedLifetime(first) {}
    }

    func testStartingTwiceOnTheSameConnectionDoesNotDoubleDeliver() async throws {
        let (session, _, wire) = try await started()
        try session.start(viewerWidth: 390, dpr: 3)
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
    }

    // MARK: mouse

    func testClickPayloads() async throws {
        let (session, _, wire) = try await started()
        try session.click(x: 12.5, y: 80)
        assertPayload(wire, "mouse-click", ["x": 12.5, "y": 80.0, "button": "left"])
        try session.click(x: 1, y: 2, button: .right)
        assertPayload(wire, "mouse-click", ["x": 1.0, "y": 2.0, "button": "right"], 1)
        try session.click(x: 50, y: 50, button: .left, double: true)
        assertPayload(wire, "mouse-click", ["x": 50.0, "y": 50.0, "button": "left", "double": true], 2)
        try session.click(x: 3, y: 4, button: .middle)
        assertPayload(wire, "mouse-click", ["x": 3.0, "y": 4.0, "button": "middle"], 3)
    }

    func testPressReleaseAndDragSelectPayloads() async throws {
        let (session, _, wire) = try await started()
        try session.press(x: 10, y: 20)
        assertPayload(wire, "mouse-press", ["x": 10.0, "y": 20.0, "button": "left"])
        try session.release(x: 30, y: 40)
        assertPayload(wire, "mouse-release", ["x": 30.0, "y": 40.0, "button": "left"])
        try session.press(x: 1, y: 1, button: .right)
        assertPayload(wire, "mouse-press", ["x": 1.0, "y": 1.0, "button": "right"], 1)
        try session.dragSelect(startX: 5, startY: 6, endX: 70, endY: 80)
        assertPayload(wire, "mouse-drag-select", ["startX": 5.0, "startY": 6.0, "endX": 70.0, "endY": 80.0])
    }

    func testScrollPayloads() async throws {
        let (session, _, wire) = try await started()
        try session.scroll(.down)
        assertPayload(wire, "scroll", ["direction": "down"])
        try session.scroll(.up, amount: 120)
        assertPayload(wire, "scroll", ["direction": "up", "amount": 120], 1)
        try session.scroll(.left, amount: 30)
        assertPayload(wire, "scroll", ["direction": "left", "amount": 30], 2)
        try session.scroll(.right)
        assertPayload(wire, "scroll", ["direction": "right"], 3)
    }

    func testCoordinatesAreClampedToPercentAndNonFiniteOnesDropped() async throws {
        let (session, _, wire) = try await started()
        try session.click(x: -5, y: 140)
        assertPayload(wire, "mouse-click", ["x": 0.0, "y": 100.0, "button": "left"])
        try session.click(x: .nan, y: 5)
        try session.press(x: 5, y: .infinity)
        try session.dragSelect(startX: 0, startY: 0, endX: .nan, endY: 0)
        try session.moveMouse(x: .nan, y: 0)
        XCTAssertEqual(wire.emitted("mouse-click").count, 1)
        XCTAssertTrue(wire.emitted("mouse-press").isEmpty)
        XCTAssertTrue(wire.emitted("mouse-drag-select").isEmpty)
        XCTAssertTrue(wire.emitted("mouse-move").isEmpty)
    }

    func testMouseMovesAreThrottledAndTheLastPositionStillArrives() async throws {
        let (session, _, wire) = try await started()
        for i in 1...6 { try session.moveMouse(x: Double(i) * 10, y: 5) }
        XCTAssertEqual(wire.emitted("mouse-move").count, 1, "the first goes out at once, the burst waits")
        assertPayload(wire, "mouse-move", ["x": 10.0, "y": 5.0])
        await pause(0.2)
        XCTAssertEqual(wire.emitted("mouse-move").count, 2, "one trailing move, not five")
        assertPayload(wire, "mouse-move", ["x": 60.0, "y": 5.0], 1)
        await pause(0.1)
        try session.moveMouse(x: 70, y: 5)
        XCTAssertEqual(wire.emitted("mouse-move").count, 3, "after a quiet moment a move goes out at once again")
    }

    func testAClickReplacesAMoveThatWasStillWaiting() async throws {
        let (session, _, wire) = try await started()
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])     // frames flow: no "nothing arrived" retry in the way
        try session.moveMouse(x: 1, y: 1)
        try session.moveMouse(x: 2, y: 2)              // waiting
        try session.click(x: 3, y: 3)
        await pause(0.2)
        XCTAssertEqual(wire.emitted("mouse-move").count, 1, "the waiting move was superseded by the click's own position")
        XCTAssertEqual(Array(sent(wire).suffix(2)), ["mouse-move", "mouse-click"])
    }

    // MARK: keyboard

    func testKeyPressPayloads() async throws {
        let (session, _, wire) = try await started()
        try session.press(key: "enter")
        assertPayload(wire, "key-press", ["key": "enter", "modifier": [String]()])
        await pause(0.05)
        try session.press(key: "c", modifiers: [.command])
        assertPayload(wire, "key-press", ["key": "c", "modifier": ["command"]], 1)
        await pause(0.05)
        try session.press(key: "tab", modifiers: [.control, .alt, .shift])
        assertPayload(wire, "key-press", ["key": "tab", "modifier": ["control", "alt", "shift"]], 2)
        try session.press(key: "")
        XCTAssertEqual(wire.emitted("key-press").count, 3, "an empty key is not sent")
    }

    func testTypeTextPayloadAndEmptyText() async throws {
        let (session, _, wire) = try await started()
        try session.typeText("héllo 世界 😀")
        assertPayload(wire, "type-text", ["text": "héllo 世界 😀"])
        try session.typeText("")
        XCTAssertEqual(wire.emitted("type-text").count, 1)
    }

    func testTextTypedInQuickSuccessionIsMergedBecauseTheHostDropsCallsWithin100ms() async throws {
        let (session, _, wire) = try await started()
        try session.typeText("a")
        try session.typeText("b")
        try session.typeText("c")
        XCTAssertEqual(wire.emitted("type-text").count, 1)
        await pause(0.2)
        XCTAssertEqual(wire.emitted("type-text").count, 2)
        assertPayload(wire, "type-text", ["text": "a"])
        assertPayload(wire, "type-text", ["text": "bc"], 1)
    }

    func testLongTextIsCutIntoChunksUnderTheHostLimitAndPaced() async throws {
        var t = fast(); t.typeTextInterval = 0.05
        let (session, _, wire) = try await started(timing: t)
        let text = String(repeating: "x", count: 1200) + "世"
        try session.typeText(text)
        XCTAssertEqual(wire.emitted("type-text").count, 1, "only the first chunk goes out at once")
        await pause(0.4)
        let chunks = (0..<wire.emitted("type-text").count).map { payload(wire, "type-text", $0)["text"] as? String ?? "" }
        XCTAssertEqual(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= RemoteDesktopSession.textChunkLimit })
        XCTAssertEqual(chunks.joined(), text, "nothing lost or reordered")
    }

    func testTextIsNotSplitInsideACharacter() async throws {
        var t = fast(); t.typeTextInterval = 0.02
        let (session, _, wire) = try await started(timing: t)
        let emoji = String(repeating: "👨‍👩‍👧", count: 100)           // 8 UTF-16 units each
        try session.typeText(emoji)
        await pause(0.4)
        let chunks = (0..<wire.emitted("type-text").count).map { payload(wire, "type-text", $0)["text"] as? String ?? "" }
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.unicodeScalars.count % 5 == 0 }, "whole family emoji only")
        XCTAssertEqual(chunks.joined(), emoji)
    }

    func testKeysAndTextKeepTheirOrder() async throws {
        let (session, _, wire) = try await started()
        wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.typeText("ls")
        try session.press(key: "enter")
        try session.typeText("pwd")
        try session.press(key: "enter")
        await pause(0.4)
        XCTAssertEqual(sent(wire), ["get-screen-dimensions", "set-focus", "start-streaming", "type-text", "key-press", "type-text", "key-press"])
        assertPayload(wire, "type-text", ["text": "ls"])
        assertPayload(wire, "type-text", ["text": "pwd"], 1)
    }

    func testStopDropsKeysStillWaitingForTheirTurn() async throws {
        let (session, _, wire) = try await started()
        try session.typeText("a")
        try session.typeText("b")
        session.stop()
        await pause(0.2)
        XCTAssertEqual(wire.emitted("type-text").count, 1, "what was queued is not typed into the computer after the user left")
    }
}
