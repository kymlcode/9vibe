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

    /// Everything a session test needs: the session, its connection, the scripted host and time that moves only when told.
    struct Rig {
        let session: RemoteDesktopSession
        let conn: HostConnection
        let wire: FakeWire
        let clock: ManualClock
    }

    func newConnection(_ wire: FakeWire) async throws -> HostConnection {
        let c = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                               credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await c.open(timeout: 2)
        return c
    }

    func admitted(timing: RemoteDesktopSession.Timing = RemoteDesktopSession.Timing()) async throws -> Rig {
        let wire = FakeWire.admitting()
        let conn = try await newConnection(wire)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { conn }, timing: timing, clock: { clock.now },
                                           sleep: { seconds in try await clock.sleep(seconds) })
        return Rig(session: session, conn: conn, wire: wire, clock: clock)
    }

    /// Asked to stream; the host has said nothing yet.
    func started(timing: RemoteDesktopSession.Timing = RemoteDesktopSession.Timing()) async throws -> Rig {
        let rig = try await admitted(timing: timing)
        try rig.session.start(viewerWidth: 390, dpr: 3)
        return rig
    }

    func dims(_ width: Int = 3456, _ height: Int = 2234) -> [Any] {
        [["width": width, "height": height, "tileWidth": 278, "tileHeight": 278, "tileCount": 117, "scaleFactor": 0.34,
          "originalWidth": 1728, "originalHeight": 1117] as [String: Any]]
    }

    /// The screen is showing: size announced, first tile arrived. Input is allowed from here on.
    func streaming(timing: RemoteDesktopSession.Timing = RemoteDesktopSession.Timing()) async throws -> Rig {
        let rig = try await started(timing: timing)
        rig.wire.deliver("screen-dimensions", dims())
        rig.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(rig.session.state, .streaming)
        return rig
    }

    /// What the client sent after admission, by name.
    func sent(_ wire: FakeWire) -> [String] {
        wire.emitted.map(\.event).filter { !["caps", "device:clientReady"].contains($0) }
    }

    /// Everything the client sent that is not part of starting the stream.
    func afterStart(_ wire: FakeWire) -> [String] {
        sent(wire).filter { !["get-screen-dimensions", "set-focus", "start-streaming"].contains($0) }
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

    // MARK: start / stop

    func testStartSendsDimensionsThenFocusThenStreaming() async throws {
        let r = try await admitted()
        XCTAssertEqual(r.session.state, .idle)
        try r.session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(r.wire), ["get-screen-dimensions", "set-focus", "start-streaming"])
        assertPayload(r.wire, "set-focus", ["rect": NSNull(), "zoom": 1, "viewerWidth": 390, "dpr": 3])
        XCTAssertEqual(r.session.state, .waitingForHost)
    }

    func testStartWithoutAnAdmittedConnectionThrowsAndTheWireSeesNothing() async throws {
        // A real connection that is not admitted: the wire exists, so "nothing was sent" is something that can be observed.
        let wire = FakeWire.requiringApproval().wire
        let conn = HostConnection(endpoint: endpoint, identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        let session = RemoteDesktopSession(connection: { conn }, sleep: { _ in })
        XCTAssertThrowsError(try session.start(viewerWidth: 390, dpr: 3)) { XCTAssertEqual($0 as? HostError, .notAdmitted) }
        XCTAssertEqual(session.state, .idle)
        XCTAssertTrue(wire.emitted.isEmpty, "nothing reached the wire: \(wire.emitted.map(\.event))")
        XCTAssertTrue(wire.droppedEmits.isEmpty)
        let none = RemoteDesktopSession(connection: { nil }, sleep: { _ in })
        XCTAssertThrowsError(try none.start(viewerWidth: 390, dpr: 3))
    }

    /// The direct connection appears while the pictures come through the relay.
    func testABetterConnectionIsTakenOnlyByStartingOnItAndTheOldStreamIsStopped() async throws {
        let (relayWire, directWire) = (FakeWire.admitting(), FakeWire.admitting())
        let relay = try await newConnection(relayWire)
        let direct = try await newConnection(directWire)
        var current = relay
        let session = RemoteDesktopSession(connection: { current }, sleep: { _ in })
        try session.start(viewerWidth: 390, dpr: 3)
        relayWire.deliver("screen-dimensions", dims())
        relayWire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 20, y: 30)
        current = direct
        XCTAssertFalse(session.isBoundToCurrentConnection)
        XCTAssertTrue(session.isBusy)
        try session.release(x: 21, y: 31)
        XCTAssertFalse(session.isBusy)
        XCTAssertEqual(relayWire.emitted("mouse-release").count, 1, "on the way the press took, or it could arrive before it")
        XCTAssertEqual(sent(directWire), [])
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(relayWire).last, "stop-streaming")
        XCTAssertTrue(sent(directWire).contains("start-streaming"))
        XCTAssertTrue(session.isBoundToCurrentConnection)
        relayWire.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(session.state, .waitingForHost, "what still comes the old way is not shown")
    }

    func testStopSendsStopStreamingAndIgnoresLaterFrames() async throws {
        let r = try await streaming()
        var batches = 0
        r.session.onBatch = { _ in batches += 1 }
        r.wire.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
        r.session.stop()
        XCTAssertEqual(sent(r.wire).last, "stop-streaming")
        XCTAssertEqual(r.session.state, .idle)
        r.wire.deliver("tiles-bin-v2", [frame(3, tiles: [tile()])])
        XCTAssertEqual(batches, 1, "a frame that arrives after stop is dropped")
        r.session.acknowledge(timestamp: 3)
        await r.clock.advance(1)
        XCTAssertTrue(r.wire.emitted("tile-ack").isEmpty, "and not acknowledged")
    }

    func testStopReleasesAHeldButtonFirst() async throws {
        let r = try await streaming()
        try r.session.press(x: 20, y: 30, button: .left)
        r.session.stop()
        XCTAssertEqual(Array(sent(r.wire).suffix(3)), ["mouse-press", "mouse-release", "stop-streaming"])
        assertPayload(r.wire, "mouse-release", ["x": 20.0, "y": 30.0, "button": "left"])
    }

    func testStopWithoutAHeldButtonSendsNoRelease() async throws {
        let r = try await streaming()
        try r.session.press(x: 1, y: 1); try r.session.release(x: 1, y: 1)
        r.session.stop()
        XCTAssertEqual(r.wire.emitted("mouse-release").count, 1, "only the one the caller sent")
    }

    func testStopWhenTheLinkIsGoneSendsNothingAndDoesNotThrow() async throws {
        let r = try await streaming()
        r.wire.drop()
        XCTAssertEqual(r.conn.state, .closed("transport close"))
        let before = r.wire.emitted.count
        r.session.stop()
        XCTAssertEqual(r.session.state, .idle)
        XCTAssertEqual(r.wire.emitted.count, before, "nothing was emitted into the dead link")
        XCTAssertTrue(r.wire.droppedEmits.isEmpty, "and nothing was even attempted: \(r.wire.droppedEmits)")
    }

    func testConnectionLostGoesIdleAndSendsNothing() async throws {
        let r = try await streaming()
        let before = r.wire.emitted.count
        r.session.connectionLost()
        XCTAssertEqual(r.session.state, .idle)
        XCTAssertEqual(r.wire.emitted.count, before)
    }

    // MARK: input is refused unless the screen is showing

    /// Every way of acting on the computer, tried at once; the wire must see none of them.
    func tryEverything(_ s: RemoteDesktopSession) throws {
        try s.click(x: 50, y: 50)
        try s.click(x: 50, y: 50, button: .left, double: true)
        try s.click(x: 50, y: 50, button: .right)
        try s.press(x: 50, y: 50)
        try s.release(x: 50, y: 50)
        try s.dragSelect(startX: 1, startY: 1, endX: 9, endY: 9)
        try s.moveMouse(x: 50, y: 50)
        try s.scroll(.down, amount: 60)
        try s.typeText("hello")
        try s.press(key: "enter")
        try s.press(key: "c", modifiers: [.command])
    }

    func inputEvents(_ wire: FakeWire) -> [String] {
        sent(wire).filter { ["mouse-click", "mouse-press", "mouse-release", "mouse-drag-select", "mouse-move", "scroll", "type-text", "key-press"].contains($0) }
    }

    func testNoInputBeforeStart() async throws {
        let r = try await admitted()
        try tryEverything(r.session)
        await r.clock.advance(1)
        XCTAssertEqual(sent(r.wire), [], "nothing at all reached the wire")
    }

    func testNoInputWhileWaitingForTheHost() async throws {
        let r = try await started()
        try tryEverything(r.session)
        await r.clock.advance(0.5)
        XCTAssertEqual(inputEvents(r.wire), [])
    }

    func testNoInputWhenOnlyTheScreenSizeArrived() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        try tryEverything(r.session)
        await r.clock.advance(0.5)
        XCTAssertEqual(inputEvents(r.wire), [], "a size is not a picture")
    }

    func testNoInputWhileStillWaitingOrUnavailable() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        await r.clock.advance(11)
        XCTAssertEqual(r.session.state, .stillWaiting)
        try tryEverything(r.session)
        await r.clock.advance(60)
        XCTAssertEqual(r.session.state, .unavailable(.noFrames))
        try tryEverything(r.session)
        await r.clock.advance(1)
        XCTAssertEqual(inputEvents(r.wire), [])
    }

    func testInputWorksOnceTheFirstTileHasArrived() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try r.session.click(x: 50, y: 50)
        XCTAssertEqual(r.wire.emitted("mouse-click").count, 1)
    }

    func testNoInputAfterStop() async throws {
        let r = try await streaming()
        r.session.stop()
        try r.session.click(x: 50, y: 50)
        try r.session.typeText("text")
        try r.session.press(key: "enter")
        try r.session.scroll(.up)
        await r.clock.advance(1)
        XCTAssertEqual(inputEvents(r.wire), [])
    }

    func testNoInputAfterTheConnectionIsLost() async throws {
        let r = try await streaming()
        r.session.connectionLost()
        try tryEverything(r.session)
        XCTAssertEqual(inputEvents(r.wire), [])
    }

    func testNoInputUntilTheNewMonitorShowsItsFirstTile() async throws {
        let r = try await streaming()
        try r.session.selectMonitor(1)
        try r.session.click(x: 50, y: 50)
        try r.session.typeText("x")
        XCTAssertEqual(inputEvents(r.wire), [])
        r.wire.deliver("screen-dimensions", dims(2560, 1440))
        try r.session.click(x: 50, y: 50)
        XCTAssertEqual(inputEvents(r.wire), [], "still no picture of the new monitor")
        r.wire.deliver("tiles-bin-v2", [frame(5, tiles: [tile()])])
        try r.session.click(x: 50, y: 50)
        XCTAssertEqual(inputEvents(r.wire), ["mouse-click"])
    }

    func testAnUnreadableFrameDoesNotCountAsAPicture() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [Data([1, 2, 3])])
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile(w: 0)])])
        try r.session.click(x: 50, y: 50)
        XCTAssertEqual(inputEvents(r.wire), [])
    }

    func testStrayInputQueuedBehindPacingIsNotSentAfterTheScreenLeaves() async throws {
        let r = try await streaming()
        try r.session.press(key: "a", modifiers: [.command])
        try r.session.press(key: "b", modifiers: [.command])          // waits for the pacing gap
        XCTAssertEqual(r.wire.emitted("key-press").count, 1)
        try r.session.selectMonitor(1)                                // the picture is gone
        await r.clock.advance(1)
        XCTAssertEqual(r.wire.emitted("key-press").count, 1, "the waiting key is not typed into a screen nobody sees")
    }

    // MARK: a button down when the link breaks

    func testAButtonHeldWhenTheLinkBreaksIsReleasedFirstOnTheNewConnection() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 20, y: 30, button: .right)
        wire1.drop()
        session.connectionLost()
        XCTAssertEqual(wire1.emitted("mouse-release").count, 0, "the old link is dead: nothing could be sent")

        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2), ["mouse-release", "get-screen-dimensions", "set-focus", "start-streaming"], "the release comes first")
        assertPayload(wire2, "mouse-release", ["x": 20.0, "y": 30.0, "button": "right"])
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(wire2.emitted("mouse-release").count, 1, "owed once")
    }

    func testAGestureThatEndsWhileTheLinkIsDownOwesTheReleaseToo() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 5, y: 6)
        wire1.drop()                                             // the finger is still down when the connection dies...
        try session.release(x: 7, y: 8)                          // ...and lifts: no link, nothing thrown, nothing sent
        XCTAssertEqual(wire1.emitted("mouse-release").count, 0)
        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2).first, "mouse-release")
        assertPayload(wire2, "mouse-release", ["x": 7.0, "y": 8.0, "button": "left"])
    }

    func testStopWithTheLinkGoneKeepsTheReleaseOwed() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 5, y: 6)
        wire1.drop()
        session.stop()
        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2).first, "mouse-release")
    }

    func testReleaseWithNothingHeldSendsNothingAndASecondPressWhileHeldIsIgnored() async throws {
        let r = try await streaming()
        try r.session.release(x: 1, y: 1)
        XCTAssertEqual(r.wire.emitted("mouse-release").count, 0)
        try r.session.press(x: 1, y: 1)
        try r.session.press(x: 2, y: 2, button: .right)
        XCTAssertEqual(r.wire.emitted("mouse-press").count, 1)
    }

    func testChangingMonitorWhileDraggingReleasesTheButtonFirst() async throws {
        let r = try await streaming()
        try r.session.press(x: 5, y: 6)
        try r.session.selectMonitor(1)
        XCTAssertEqual(Array(sent(r.wire).suffix(3)), ["mouse-press", "mouse-release", "select_monitor"])
    }

    // MARK: frames and acks

    func testFirstFrameMakesItStreamingAndDeliversTheBatch() async throws {
        let r = try await started()
        var states: [RemoteDesktopSession.State] = []
        r.session.onStateChange = { states.append($0) }
        var got: [TileBatch] = []
        r.session.onBatch = { got.append($0) }
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(42, tiles: [tile(index: 9, x: 128, y: 0, image: [1, 2])])])
        XCTAssertEqual(states, [.streaming])
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first?.timestamp, 42)
        XCTAssertEqual(got.first?.tiles.first?.x, 128)
        r.wire.deliver("tiles-bin-v2", [frame(43, tiles: [tile()])])
        XCTAssertEqual(states, [.streaming], "no second state change")
        XCTAssertEqual(got.count, 2)
    }

    func testTilesBeforeTheScreenIsAnnouncedAreDroppedButAcknowledged() async throws {
        let r = try await started()
        var batches = 0
        r.session.onBatch = { _ in batches += 1 }
        r.wire.deliver("tiles-bin-v2", [frame(77, tiles: [tile()])])      // the stream before the restart, still in flight
        XCTAssertEqual(batches, 0)
        XCTAssertEqual(r.session.state, .waitingForHost)
        await r.clock.advance(0.1)
        assertPayload(r.wire, "tile-ack", ["ts": 77.0])
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(78, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
    }

    func testAfterAMonitorSwitchOldTilesAreNotPaintedOntoTheNewCanvas() async throws {
        let r = try await streaming()
        var batches = 0
        r.session.onBatch = { _ in batches += 1 }
        try r.session.selectMonitor(1)
        r.wire.deliver("tiles-bin-v2", [frame(10, tiles: [tile()])])      // sent before the host switched
        XCTAssertEqual(batches, 0)
        r.wire.deliver("screen-dimensions", dims(2560, 1440))
        r.wire.deliver("frame_meta", [["monitorIndex": 1, "captureW": 2560, "captureH": 1440] as [String: Any]])
        r.wire.deliver("tiles-bin-v2", [frame(11, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
    }

    func testAcknowledgeEmitsTheBatchTimestampExactly() async throws {
        var t = RemoteDesktopSession.Timing(); t.ackCoalesce = 0
        let r = try await started(timing: t)
        let ts = 1_763_459_000_123.456
        r.session.onBatch = { r.session.acknowledge(timestamp: $0.timestamp) }
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(ts, tiles: [tile()])])
        XCTAssertEqual(r.wire.emitted("tile-ack").count, 1)
        let ack = payload(r.wire, "tile-ack")
        XCTAssertEqual((ack["ts"] as? Double)?.bitPattern, ts.bitPattern)
        XCTAssertEqual(ack.allKeys.count, 1)
    }

    func testAcksCloseTogetherAreMergedIntoTheNewestTimestamp() async throws {
        let r = try await streaming()
        r.session.acknowledge(timestamp: 100)
        r.session.acknowledge(timestamp: 300)
        r.session.acknowledge(timestamp: 200)
        XCTAssertTrue(r.wire.emitted("tile-ack").isEmpty, "held until the coalescing window ends")
        await r.clock.advance(0.02)
        XCTAssertEqual(r.wire.emitted("tile-ack").count, 1)
        assertPayload(r.wire, "tile-ack", ["ts": 300.0])
        r.session.acknowledge(timestamp: 400)
        await r.clock.advance(0.02)
        assertPayload(r.wire, "tile-ack", ["ts": 400.0], 1)
    }

    func testAFrameWithOnlyUnusableTilesIsStillAcknowledged() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        var batches = 0
        r.session.onBatch = { _ in batches += 1 }
        r.wire.deliver("tiles-bin-v2", [frame(77, tiles: [tile(w: 0)])])
        XCTAssertEqual(batches, 0)
        await r.clock.advance(0.02)
        assertPayload(r.wire, "tile-ack", ["ts": 77.0])
        XCTAssertEqual(r.session.state, .waitingForHost, "nothing was drawn, so nothing is streaming yet")
    }

    func testAnEmptyFrameIsNotAcknowledged() async throws {
        let r = try await streaming()
        r.wire.deliver("tiles-bin-v2", [frame(5, tiles: [])])
        await r.clock.advance(0.1)
        XCTAssertTrue(r.wire.emitted("tile-ack").isEmpty)
    }

    func testHostileFramesAreCountedAndIgnored() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        var batches = 0
        r.session.onBatch = { _ in batches += 1 }
        r.wire.deliver("tiles-bin-v2", [Data([1, 2, 3])])                      // too short
        r.wire.deliver("tiles-bin-v2", [Data(le32(0xFFFF_FFFF) + be64(1))])    // absurd tile count
        r.wire.deliver("tiles-bin-v2", ["not binary"])                          // wrong type
        r.wire.deliver("tiles-bin-v2", [])                                      // nothing at all
        XCTAssertEqual(batches, 0)
        XCTAssertEqual(r.session.malformedFrames, 2)
        XCTAssertEqual(r.session.state, .waitingForHost)
    }

    func testFrameAsByteArrayIsAcceptedToo() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        var got = 0
        r.session.onBatch = { _ in got += 1 }
        r.wire.deliver("tiles-bin-v2", [[UInt8](frame(1, tiles: [tile()]))])
        XCTAssertEqual(got, 1)
    }

    // MARK: screen, monitors, and numbers the host should never send

    func testScreenDimensionsAreParsedAndBadOnesIgnored() async throws {
        let r = try await started()
        var seen: [RemoteDesktopSession.ScreenInfo] = []
        r.session.onScreen = { seen.append($0) }
        r.wire.deliver("screen-dimensions", [["width": 2880, "height": 1800.0, "tileWidth": 128, "tileHeight": 128, "tileCount": 345,
                                              "scaleFactor": 0.5, "originalWidth": 1440, "originalHeight": 900] as [String: Any]])
        XCTAssertEqual(seen, [.init(width: 2880, height: 1800, tileWidth: 128, tileHeight: 128, tileCount: 345, scaleFactor: 0.5,
                                    originalWidth: 1440, originalHeight: 900)])
        XCTAssertEqual(r.session.screen, seen.first)
        for bad: [String: Any] in [["width": 0, "height": 100], ["width": 99_999_999, "height": 100], ["width": "wide", "height": 100]] {
            r.wire.deliver("screen-dimensions", [bad])
        }
        r.wire.deliver("screen-dimensions", [])
        XCTAssertEqual(seen.count, 1)
    }

    /// 9.3e18 and -1e19 do not fit an Int (converting them traps), NaN and infinity are not numbers, 1e300 is a number from nowhere.
    var hostileNumbers: [Any] { [1e300, 9.3e18, -1e19, Double.nan, Double.infinity, -Double.infinity, Int.max, Int.min] }

    func testHostileNumbersInScreenDimensionsNeverTrapAndNeverMakeAScreen() async throws {
        let r = try await started()
        var seen = 0
        r.session.onScreen = { _ in seen += 1 }
        for bad in hostileNumbers {
            r.wire.deliver("screen-dimensions", [["width": bad, "height": 100] as [String: Any]])
            r.wire.deliver("screen-dimensions", [["width": 100, "height": bad] as [String: Any]])
        }
        XCTAssertEqual(seen, 0)
        XCTAssertNil(r.session.screen)
        // The other fields fall back to harmless values instead of trapping.
        for bad in hostileNumbers {
            r.wire.deliver("screen-dimensions", [["width": 640, "height": 480, "tileWidth": bad, "tileHeight": bad, "tileCount": bad,
                                                  "scaleFactor": bad, "originalWidth": bad, "originalHeight": bad] as [String: Any]])
            XCTAssertEqual(r.session.screen, .init(width: 640, height: 480, tileWidth: 0, tileHeight: 0, tileCount: 0, scaleFactor: 1,
                                                   originalWidth: 640, originalHeight: 480), "\(bad)")
        }
        XCTAssertEqual(seen, hostileNumbers.count)
    }

    func testHostileNumbersInMonitorsAndFrameMetaNeverTrap() async throws {
        let r = try await started()
        for bad in hostileNumbers {
            r.wire.deliver("monitors", [["list": [["index": bad, "name": "x", "width": bad, "height": bad, "x": bad, "y": bad, "scale": bad,
                                                   "primary": true] as [String: Any],
                                                  ["index": 2, "name": "ok", "width": bad, "height": bad, "x": bad, "y": bad, "scale": bad] as [String: Any]],
                                         "activeIndex": bad] as [String: Any]])
            XCTAssertEqual(r.session.monitors.map(\.index), [2], "a row with an impossible index is dropped: \(bad)")
            XCTAssertEqual(r.session.monitors.first, .init(index: 2, name: "ok", width: 0, height: 0, x: 0, y: 0, scale: 1, primary: false))
            XCTAssertNil(r.session.activeMonitorIndex)
            r.wire.deliver("frame_meta", [["monitorIndex": bad] as [String: Any]])
            XCTAssertNil(r.session.activeMonitorIndex)
        }
        // The one value the view does arithmetic on: the biggest index it will ever see is small.
        XCTAssertLessThan(RemoteDesktopSession.maxMonitorIndex + 1, Int.max)
    }

    func testMonitorListAndSelection() async throws {
        let r = try await streaming()
        var changes = 0
        r.session.onMonitors = { changes += 1 }
        r.wire.deliver("monitors", [["list": [
            ["index": 0, "name": "Built-in", "width": 1440, "height": 900, "x": 0, "y": 0, "scale": 2, "primary": true],
            ["index": 1, "name": "DELL", "width": 2560, "height": 1440, "x": 1440, "y": 0, "scale": 1, "primary": false],
            ["name": "no index"],
        ], "activeIndex": 0] as [String: Any]])
        XCTAssertEqual(r.session.monitors.map(\.index), [0, 1])
        XCTAssertEqual(r.session.monitors[1], .init(index: 1, name: "DELL", width: 2560, height: 1440, x: 1440, y: 0, scale: 1, primary: false))
        XCTAssertEqual(r.session.activeMonitorIndex, 0)
        XCTAssertEqual(changes, 1)

        try r.session.selectMonitor(1)
        assertPayload(r.wire, "select_monitor", ["index": 1])
        XCTAssertEqual(r.session.state, .waitingForHost)
        var resets = 0
        r.session.onReset = { resets += 1 }
        r.wire.deliver("frame_meta", [["monitorIndex": 1, "captureW": 2560, "captureH": 1440] as [String: Any]])
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(r.session.activeMonitorIndex, 1)
        try r.session.selectMonitor(Int.max)
        try r.session.selectMonitor(-1)
        XCTAssertEqual(r.wire.emitted("select_monitor").count, 1, "an impossible index is not sent")
    }

    // MARK: waiting for the first tile

    func testWaitingForTheFirstTileTimeline() async throws {
        let r = try await started()
        await r.clock.advance(2)
        XCTAssertEqual(r.wire.emitted("request-screen-with-hashes").count, 0)
        await r.clock.advance(0.6)                                    // 2.6 s: the one retry
        XCTAssertEqual(r.wire.emitted("request-screen-with-hashes").count, 1)
        assertPayload(r.wire, "request-screen-with-hashes", ["tileHashes": [Any]()])
        XCTAssertEqual(r.session.state, .waitingForHost)
        await r.clock.advance(7.5)                                    // 10.1 s: a hint, not a failure
        XCTAssertEqual(r.session.state, .stillWaiting)
        await r.clock.advance(40)                                     // 50 s
        XCTAssertEqual(r.session.state, .stillWaiting)
        await r.clock.advance(10)                                     // 60 s
        XCTAssertEqual(r.session.state, .unavailable(.noFrames))
        XCTAssertEqual(r.wire.emitted("request-screen-with-hashes").count, 1, "asked once, not in a loop")
    }

    func testAScreenSizeDoesNotShortenOrExtendTheWait() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        XCTAssertEqual(r.session.state, .waitingForHost, "a size is not a tile")
        await r.clock.advance(10.1)
        XCTAssertEqual(r.session.state, .stillWaiting)
        await r.clock.advance(50)
        XCTAssertEqual(r.session.state, .unavailable(.noFrames), "the 60 s count did not start over when the size arrived")
    }

    func testAFrameThatArrivesLateRecoversFromWaitingAndFromUnavailable() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        await r.clock.advance(11)
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(r.session.state, .streaming)
        let r2 = try await started()
        r2.wire.deliver("screen-dimensions", dims())
        await r2.clock.advance(61)
        XCTAssertEqual(r2.session.state, .unavailable(.noFrames))
        r2.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(r2.session.state, .streaming)
    }

    func testAFrameInTimeCancelsTheTimeout() async throws {
        let r = try await started()
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        await r.clock.advance(100)
        XCTAssertEqual(r.session.state, .streaming)
        XCTAssertTrue(r.wire.emitted("request-screen-with-hashes").isEmpty)
    }

    func testRemoteUnavailableAndCaptureErrorsBeforeAnyFrame() async throws {
        var r = try await started()
        r.wire.deliver("remote:unavailable")
        XCTAssertEqual(r.session.state, .unavailable(.hostUnavailable))
        r = try await started()
        r.wire.deliver("screen-error", [["error": "no permission"] as [String: Any]])
        XCTAssertEqual(r.session.state, .unavailable(.captureFailed("no permission")))
        r = try await streaming()
        r.wire.deliver("screen-error", [["error": "transient"] as [String: Any]])
        r.wire.deliver("remote:unavailable")
        XCTAssertEqual(r.session.state, .streaming, "once frames flow, a stray error does not blank the screen")
    }

    func testRemoteReadyAfterStartRestartsTheStreamWithTheCurrentViewport() async throws {
        let r = try await started()
        try r.session.setViewport(zoom: 2, viewerWidth: 844, dpr: 3)
        r.wire.deliver("remote:ready")
        XCTAssertEqual(sent(r.wire), ["get-screen-dimensions", "set-focus", "start-streaming", "set-focus",
                                      "get-screen-dimensions", "set-focus", "start-streaming"])
        assertPayload(r.wire, "set-focus", ["rect": NSNull(), "zoom": 2, "viewerWidth": 844, "dpr": 3], 2)
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        r.wire.deliver("remote:ready")
        XCTAssertEqual(sent(r.wire).count, 7, "not once frames are arriving")
        XCTAssertEqual(r.session.state, .streaming)
    }

    func testViewportAndFullFrameRequests() async throws {
        let r = try await streaming()
        try r.session.setViewport(zoom: 2.5, viewerWidth: 844, dpr: 3)
        assertPayload(r.wire, "set-focus", ["rect": NSNull(), "zoom": 2.5, "viewerWidth": 844, "dpr": 3], 1)
        try r.session.requestFullFrame()
        assertPayload(r.wire, "request-screen-with-hashes", ["tileHashes": [Any]()])
    }

    func testBoostStreamSendsTheBareEvent() async throws {
        let r = try await streaming()
        try r.session.boostStream()
        XCTAssertEqual(r.wire.emitted("boost-stream").count, 1)
        XCTAssertTrue(r.wire.emitted("boost-stream")[0].isEmpty, "no payload")
    }

    // MARK: one ordered queue for text, keys and pointer actions

    func pointerAndTextEvents(_ wire: FakeWire) -> [String] {
        sent(wire).filter { ["type-text", "key-press", "mouse-click", "mouse-press", "mouse-release", "mouse-drag-select", "mouse-move", "scroll"].contains($0) }
    }

    func testAClickAfterAPasteWaitsForTheRestOfThePaste() async throws {
        let r = try await streaming()
        try r.session.typeText("cd /tmp\nrm -rf build\n")
        try r.session.click(x: 50, y: 50)
        XCTAssertEqual(pointerAndTextEvents(r.wire), ["type-text"], "only the first piece is out; the click is waiting behind the rest")
        await r.clock.advance(2)
        XCTAssertEqual(pointerAndTextEvents(r.wire), ["type-text", "key-press", "type-text", "key-press", "mouse-click"], "the click comes last")
    }

    func testPressReleaseScrollAndDragSelectAreOrderedBehindText() async throws {
        let r = try await streaming()
        try r.session.typeText("abc")
        try r.session.typeText("def")
        try r.session.press(x: 1, y: 2)
        try r.session.scroll(.down, amount: 10)
        try r.session.release(x: 3, y: 4)
        try r.session.dragSelect(startX: 1, startY: 1, endX: 2, endY: 2)
        await r.clock.advance(2)
        XCTAssertEqual(pointerAndTextEvents(r.wire), ["type-text", "type-text", "mouse-press", "scroll", "mouse-release", "mouse-drag-select"])
        assertPayload(r.wire, "mouse-release", ["x": 3.0, "y": 4.0, "button": "left"])
    }

    func testAMoveSentWhileSomethingWaitsGoesBehindItAndTheNewestReplacesTheOlder() async throws {
        let r = try await streaming()
        try r.session.typeText("one")
        try r.session.typeText("two")
        try r.session.click(x: 10, y: 10)
        try r.session.moveMouse(x: 20, y: 20)
        try r.session.moveMouse(x: 30, y: 30)
        XCTAssertTrue(r.wire.emitted("mouse-move").isEmpty, "not ahead of the click")
        await r.clock.advance(2)
        XCTAssertEqual(pointerAndTextEvents(r.wire), ["type-text", "type-text", "mouse-click", "mouse-move"])
        assertPayload(r.wire, "mouse-move", ["x": 30.0, "y": 30.0])
    }

    func testAMoveWithNothingWaitingStillGoesOutAtOnce() async throws {
        let r = try await streaming()
        try r.session.moveMouse(x: 20, y: 20)
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 1)
    }

    func testAPressThatNeverLeftThePhoneLeavesNothingToRelease() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.typeText("a")
        try session.typeText("b")                              // waits
        try session.press(x: 5, y: 6)                          // waits behind the text: never sent
        try session.release(x: 5, y: 6)                        // waits behind the press
        wire1.drop(); session.connectionLost()                 // the link breaks before any of it was sent
        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2), ["get-screen-dimensions", "set-focus", "start-streaming"], "the host never saw a press: no release is owed")
    }

    func testAReleaseWaitingBehindTextAfterASentPressStaysOwedWhenTheLinkBreaks() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 5, y: 6)                          // sent
        try session.typeText("a")
        try session.typeText("b")                              // waits
        try session.release(x: 5, y: 6)                        // waits behind the text
        wire1.drop(); session.connectionLost()
        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2).first, "mouse-release", "the press was sent, so the release is still owed")
    }

    func testReleaseOwedSendsTheReleaseAsSoonAsAConnectionIsAdmittedWithoutAStream() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 20, y: 30, button: .right)
        wire1.drop(); session.connectionLost()
        current = try await newConnection(wire2)
        session.releaseOwed()                                  // what the app does when the new connection is admitted
        XCTAssertEqual(sent(wire2), ["mouse-release"], "no stream started, nothing else sent")
        assertPayload(wire2, "mouse-release", ["x": 20.0, "y": 30.0, "button": "right"])
        session.releaseOwed()
        XCTAssertEqual(wire2.emitted("mouse-release").count, 1, "owed once")
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(wire2.emitted("mouse-release").count, 1, "and not again at start")
    }

    func testReleaseOwedWithNothingOwedOrNoConnectionDoesNothing() async throws {
        let r = try await admitted()
        r.session.releaseOwed()
        XCTAssertEqual(sent(r.wire), [])
        let none = RemoteDesktopSession(connection: { nil }, sleep: { _ in })
        none.releaseOwed()
    }

    func testTheHostRefusingInputDropsWhatIsStillQueuedAndTellsTheOwner() async throws {
        let r = try await streaming()
        var told = 0
        r.session.onInputRejected = { told += 1 }
        try r.session.typeText("first")
        try r.session.typeText("second")
        try r.session.press(key: "enter")
        r.wire.deliver("input:rejected", [["reason": "queue-full"] as [String: Any]])
        XCTAssertEqual(told, 1)
        await r.clock.advance(2)
        XCTAssertEqual(pointerAndTextEvents(r.wire), ["type-text"], "the rest of the queue was dropped, not sent into the refusal")
    }

    func testARejectionWhenNotStreamingIsIgnored() async throws {
        let r = try await admitted()
        var told = 0
        r.session.onInputRejected = { told += 1 }
        r.wire.deliver("input:rejected", [])
        XCTAssertEqual(told, 0)
    }

    // MARK: the host refused input (input:rejected / input:resume)

    func rejected(_ epoch: Any = 7) -> [Any] { [["reason": "queue-full", "epoch": epoch] as [String: Any]] }

    func testARejectionIsAnsweredWithTheEpochTheHostSent() async throws {
        let r = try await streaming()
        r.wire.deliver("input:rejected", rejected(7))
        XCTAssertEqual(r.wire.emitted("input:resume").count, 1)
        assertPayload(r.wire, "input:resume", ["epoch": 7])
    }

    func testTheEpochIsEchoedWhetherItArrivesAsAnIntOrADouble() async throws {
        let r = try await streaming()
        r.wire.deliver("input:rejected", rejected(12.0))
        assertPayload(r.wire, "input:resume", ["epoch": 12])
        r.wire.deliver("input:rejected", rejected(9_007_199_254_740_991))
        assertPayload(r.wire, "input:resume", ["epoch": 9_007_199_254_740_991], 1)
    }

    func testNoResumeForAMissingOrImpossibleEpoch() async throws {
        let r = try await streaming()
        r.wire.deliver("input:rejected", [["reason": "queue-full"] as [String: Any]])        // an older host: no epoch
        r.wire.deliver("input:rejected", [])
        for bad in [1e300, -1.0, Double.nan, Double.infinity, 9.3e18, "7", Int.max, Int.min] as [Any] {
            r.wire.deliver("input:rejected", rejected(bad))
        }
        XCTAssertEqual(r.wire.emitted("input:resume").count, 0, "an epoch the host could not have sent is not echoed")
    }

    /// The exact payload the host reads (host/features/remote/handlers/KeyboardHandler.js): `{epoch}` where
    /// Number.isSafeInteger(epoch). The host tests send the same shape.
    func testTheResumePayloadHasExactlyTheOneKeyTheHostReads() async throws {
        let r = try await streaming()
        r.wire.deliver("input:rejected", rejected(3))
        let p = payload(r.wire, "input:resume")
        XCTAssertEqual(Set(p.allKeys.compactMap { $0 as? String }), ["epoch"])
        XCTAssertTrue(p["epoch"] is Int)
    }

    func testARejectionDropsQueuedTextButKeepsAQueuedRelease() async throws {
        let r = try await streaming()
        try r.session.press(x: 5, y: 6)                        // sent
        try r.session.typeText("first")                        // sent
        try r.session.typeText("second")                       // waits for the pacing gap
        try r.session.press(key: "enter")                      // waits
        try r.session.release(x: 5, y: 6)                      // waits
        r.wire.deliver("input:rejected", rejected(4))
        await r.clock.advance(2)
        XCTAssertEqual(pointerAndTextEvents(r.wire).filter { $0 != "mouse-move" }, ["mouse-press", "type-text", "mouse-release"],
                       "the text and the Enter were dropped, the release was not")
        XCTAssertEqual(r.wire.emitted("type-text").count, 1)
        XCTAssertEqual(r.wire.emitted("key-press").count, 0)
        XCTAssertEqual(sent(r.wire).filter { $0 == "input:resume" }.count, 1)
        // And the phone no longer thinks a button is down: nothing is owed to a later connection.
        r.session.releaseOwed()
        XCTAssertEqual(r.wire.emitted("mouse-release").count, 1)
    }

    func testARejectionThatDropsTheQueuedPressLeavesNothingHeld() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.typeText("a")
        try session.typeText("b")
        try session.press(x: 5, y: 6)                          // queued behind the text
        try session.release(x: 5, y: 6)
        wire1.deliver("input:rejected", [["reason": "queue-full", "epoch": 2] as [String: Any]])
        await clock.advance(2)
        XCTAssertEqual(wire1.emitted("mouse-press").count, 0, "dropped before it was sent")
        XCTAssertEqual(wire1.emitted("mouse-release").count, 0, "so there is nothing to release")
        wire1.drop(); session.connectionLost()
        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(wire2.emitted("mouse-release").count, 0, "and nothing is owed on the next connection")
    }

    // MARK: a release that went into a dead link

    func releasedThenLinkDied() async throws -> (RemoteDesktopSession, FakeWire, FakeWire, ManualClock, () -> HostConnection) {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        let first = try await newConnection(wire1)
        let second = try await newConnection(wire2)
        var useSecond = false
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { useSecond ? second : first }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 20, y: 30, button: .right)
        try session.release(x: 21, y: 31, button: .right)      // "succeeds": the connection still says admitted
        XCTAssertEqual(wire1.emitted("mouse-release").count, 1)
        session.connectionLost()                               // the link was dead all along
        return (session, wire1, wire2, clock, { useSecond = true; return second })
    }

    func testAReleaseSentJustBeforeTheLinkChangedIsRepeatedOnceOnTheNewConnection() async throws {
        let (session, _, wire2, clock, switchOver) = try await releasedThenLinkDied()
        await clock.advance(5)
        _ = switchOver()
        session.releaseOwed()
        XCTAssertEqual(sent(wire2), ["mouse-release"])
        assertPayload(wire2, "mouse-release", ["x": 21.0, "y": 31.0, "button": "right"])
        session.releaseOwed()
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(wire2.emitted("mouse-release").count, 1, "once, never twice")
    }

    func testTheRepeatAlsoHappensAtStartWhenTheOwnerDidNotCallReleaseOwed() async throws {
        let (session, _, wire2, _, switchOver) = try await releasedThenLinkDied()
        _ = switchOver()
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2).first, "mouse-release")
        XCTAssertEqual(wire2.emitted("mouse-release").count, 1)
    }

    func testNoRepeatForAReleaseOlderThanTheHostsReapTime() async throws {
        let (session, _, wire2, clock, switchOver) = try await releasedThenLinkDied()
        await clock.advance(RemoteDesktopSession.releaseRecheckWindow + 1)
        _ = switchOver()
        session.releaseOwed()
        XCTAssertEqual(wire2.emitted("mouse-release").count, 0, "the host reaped the old connection long ago")
        XCTAssertGreaterThanOrEqual(RemoteDesktopSession.releaseRecheckWindow, 42, "at least the host's 12 s + 30 s ping timeout")
    }

    func testAReleaseSentByStopIsRepeatedToo() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        let first = try await newConnection(wire1), second = try await newConnection(wire2)
        var useSecond = false
        let session = RemoteDesktopSession(connection: { useSecond ? second : first }, sleep: { _ in })
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        try session.press(x: 8, y: 9)
        session.stop()                                         // the release goes out through the stop path
        XCTAssertEqual(wire1.emitted("mouse-release").count, 1)
        useSecond = true
        session.releaseOwed()
        XCTAssertEqual(wire2.emitted("mouse-release").count, 1, "repeated once on the new connection")
    }

    func testNoRepeatOnTheSameConnectionAndNoRepeatWithoutAGesture() async throws {
        let r = try await streaming()
        try r.session.press(x: 1, y: 1)
        try r.session.release(x: 1, y: 1)
        r.session.releaseOwed()
        XCTAssertEqual(r.wire.emitted("mouse-release").count, 1, "same connection: the release already got there")
        let fresh = try await admitted()
        fresh.session.releaseOwed()
        XCTAssertEqual(sent(fresh.wire), [], "no gesture: nothing")
    }

    // MARK: ownership

    func testOnlyTheOwnerCanEndTheSession() async throws {
        let r = try await streaming()
        let first = NSObject(), second = NSObject()
        var batches = 0
        r.session.begin(owner: first)
        r.session.begin(owner: second)                       // a newer screen takes over
        r.session.onBatch = { _ in batches += 1 }
        r.session.end(owner: first)                          // the older screen closes late
        XCTAssertEqual(r.session.state, .streaming, "the newer screen's stream is not stopped")
        XCTAssertFalse(sent(r.wire).contains("stop-streaming"))
        r.wire.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1, "and its callbacks are still there")
        r.session.end(owner: second)
        XCTAssertEqual(r.session.state, .idle)
        XCTAssertEqual(sent(r.wire).last, "stop-streaming")
        XCTAssertNil(r.session.onBatch, "the owner's end clears the callbacks")
    }

    func testEndingWithoutEverOwningDoesNothing() async throws {
        let r = try await streaming()
        r.session.end(owner: NSObject())
        XCTAssertEqual(r.session.state, .streaming)
    }

    // MARK: connection replaced

    func testStartingAgainOnANewConnectionIgnoresTheOldOne() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        var current = try await newConnection(wire1)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { current }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        try session.start(viewerWidth: 390, dpr: 3)
        wire1.deliver("screen-dimensions", dims()); wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 1)

        session.connectionLost()
        current = try await newConnection(wire2)             // what the app does after a reconnect
        try session.start(viewerWidth: 390, dpr: 3)
        XCTAssertEqual(sent(wire2), ["get-screen-dimensions", "set-focus", "start-streaming"])
        wire1.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1, "the old connection no longer feeds the session")
        wire2.deliver("screen-dimensions", dims()); wire2.deliver("tiles-bin-v2", [frame(3, tiles: [tile()])])
        XCTAssertEqual(batches, 2)

        try session.click(x: 5, y: 6)
        XCTAssertEqual(wire2.emitted("mouse-click").count, 1, "input follows the current connection")
        XCTAssertTrue(wire1.emitted("mouse-click").isEmpty)
    }

    func testStartingOnANewConnectionWithoutBeingToldTheOldOneDiedStillDropsTheOld() async throws {
        let wire1 = FakeWire.admitting(), wire2 = FakeWire.admitting()
        let first = try await newConnection(wire1)             // kept alive: an app that still holds the old connection must not feed the session
        var current = first
        let session = RemoteDesktopSession(connection: { current }, sleep: { _ in })
        var batches = 0
        session.onBatch = { _ in batches += 1 }
        try session.start(viewerWidth: 390, dpr: 3)
        current = try await newConnection(wire2)
        try session.start(viewerWidth: 390, dpr: 3)
        wire2.deliver("screen-dimensions", dims())
        wire1.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 0, "the connection that was replaced is no longer listened to")
        wire2.deliver("tiles-bin-v2", [frame(2, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
        withExtendedLifetime(first) {}
    }

    func testStartingTwiceOnTheSameConnectionDoesNotDoubleDeliver() async throws {
        let r = try await started()
        try r.session.start(viewerWidth: 390, dpr: 3)
        var batches = 0
        r.session.onBatch = { _ in batches += 1 }
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])
        XCTAssertEqual(batches, 1)
    }

    // MARK: mouse

    func testClickPayloads() async throws {
        let r = try await streaming()
        try r.session.click(x: 12.5, y: 80)
        assertPayload(r.wire, "mouse-click", ["x": 12.5, "y": 80.0, "button": "left"])
        try r.session.click(x: 1, y: 2, button: .right)
        assertPayload(r.wire, "mouse-click", ["x": 1.0, "y": 2.0, "button": "right"], 1)
        try r.session.click(x: 50, y: 50, button: .left, double: true)
        assertPayload(r.wire, "mouse-click", ["x": 50.0, "y": 50.0, "button": "left", "double": true], 2)
        try r.session.click(x: 3, y: 4, button: .middle)
        assertPayload(r.wire, "mouse-click", ["x": 3.0, "y": 4.0, "button": "middle"], 3)
    }

    // MARK: what is on the desktop (shared/protocol.md 11a-3)

    private func assisting() -> [Any] {
        var d = dims()[0] as! [String: Any]
        d["clickAtOnce"] = true
        d["assist"] = ["width": 1728, "height": 1117]
        return [d]
    }

    func testAClickWithASmallestSizeAndItsAnswer() async throws {
        let r = try await streaming()
        let smallest = DesktopZoom.Size(width: 2, height: 3)
        try r.session.click(x: 5, y: 6, smallest: smallest)
        assertPayload(r.wire, "mouse-click", ["x": 5.0, "y": 6.0, "button": "left"])
        XCTAssertEqual(r.session.screen?.clickAtOnce, false, "a host that does not say so")
        r.wire.deliver("screen-dimensions", assisting())
        XCTAssertEqual(r.session.screen?.clickAtOnce, true)
        XCTAssertEqual(r.session.screen?.assist, .init(width: 1728, height: 1117))
        try r.session.click(x: 5, y: 6, smallest: smallest)
        assertPayload(r.wire, "mouse-click", ["x": 5.0, "y": 6.0, "button": "left", "smallest": ["w": 2.0, "h": 3.0]], 1)
        var withheld: [RemoteDesktopSession.WithheldClick] = []
        r.session.onClickWithheld = { withheld.append($0) }
        r.wire.deliver("click-withheld", [["x": 5.0, "y": 6.0, "rect": ["x": 4, "y": 5, "w": 1, "h": 1]] as [String: Any]])
        r.wire.deliver("click-withheld", [["x": 5.0, "y": 6.0] as [String: Any]])
        for bad: Any in ["x", ["x": 101, "y": 1], [:] as [String: Any]] { r.wire.deliver("click-withheld", [bad]) }
        XCTAssertEqual(withheld, [.init(x: 5, y: 6, target: DesktopRect(x: 4, y: 5, width: 1, height: 1)), .init(x: 5, y: 6, target: nil)])
    }

    func testTheTypingPlaceIsWatchedOverEveryStartOfTheStream() async throws {
        let r = try await started()
        var places: [RemoteDesktopSession.TypingPlace?] = []
        r.session.onTypingPlace = { places.append($0) }
        r.session.watchesTyping = true
        r.wire.deliver("screen-dimensions", dims())
        XCTAssertEqual(r.wire.emitted("typing-watch").count, 0, "the host cannot say yet")
        r.wire.deliver("screen-dimensions", assisting())
        r.wire.deliver("screen-dimensions", assisting())
        assertPayload(r.wire, "typing-watch", ["on": true])
        XCTAssertEqual(r.wire.emitted("typing-watch").count, 1, "once")
        r.wire.deliver("typing-place", [["field": 2, "rect": ["x": 1, "y": 2, "w": 0, "h": 1.5], "caret": true] as [String: Any]])
        r.wire.deliver("typing-place", [[:] as [String: Any]])
        XCTAssertEqual(places, [.init(field: 2, rect: DesktopRect(x: 1, y: 2, width: 0, height: 1.5), isCaret: true), nil])
        r.session.stop()
        try r.session.start(viewerWidth: 390, dpr: 3)
        r.wire.deliver("screen-dimensions", assisting())
        XCTAssertEqual(r.wire.emitted("typing-watch").count, 2, "a new stream has forgotten it")
        r.session.watchesTyping = false
        assertPayload(r.wire, "typing-watch", ["on": false], 2)
        r.wire.deliver("typing-place", [["field": 3, "rect": ["x": 1, "y": 2, "w": 0, "h": 1.5]] as [String: Any]])
        XCTAssertEqual(places.count, 2, "one that was still on its way")
        // The computer stops offering it (the permission was taken away) while the phone watches: off is still said.
        r.session.watchesTyping = true
        XCTAssertEqual(r.wire.emitted("typing-watch").count, 4)
        r.wire.deliver("screen-dimensions", dims())
        r.session.watchesTyping = false
        assertPayload(r.wire, "typing-watch", ["on": false], 4)
    }

    func testWindows() async throws {
        let r = try await streaming()
        r.wire.ackReply = { event, _ in
            switch event {
            case "desktop-windows": [["windows": [["id": 5, "app": "Xcode", "title": "9vibe"]]] as [String: Any]]
            case "desktop-show": [["shown": ["monitorIndex": 1, "rect": ["x": -5, "y": 0, "w": 50, "h": 50]]] as [String: Any]]
            default: nil
            }
        }
        let none = try await r.session.windows()
        XCTAssertNil(none, "an older host is not asked")
        XCTAssertEqual(r.wire.emitted("desktop-windows").count, 0)
        r.wire.deliver("screen-dimensions", assisting())
        let windows = try await r.session.windows()
        XCTAssertEqual(windows, [DesktopWindow(id: 5, app: "Xcode", title: "9vibe")])
        let shown = try await r.session.show(windows![0])
        XCTAssertEqual(shown?.monitor, 1)
        XCTAssertEqual(shown?.rect, DesktopRect(x: -5, y: 0, width: 50, height: 50))
        assertPayload(r.wire, "desktop-show", ["id": 5])
        r.wire.ackReply = { _, _ in [["shown": NSNull()] as [String: Any]] }
        let gone = try await r.session.show(windows![0])
        XCTAssertNil(gone)
    }

    func testPressReleaseAndDragSelectPayloads() async throws {
        let r = try await streaming()
        try r.session.press(x: 10, y: 20)
        assertPayload(r.wire, "mouse-press", ["x": 10.0, "y": 20.0, "button": "left"])
        try r.session.release(x: 30, y: 40)
        assertPayload(r.wire, "mouse-release", ["x": 30.0, "y": 40.0, "button": "left"])
        try r.session.press(x: 1, y: 1, button: .right)
        assertPayload(r.wire, "mouse-press", ["x": 1.0, "y": 1.0, "button": "right"], 1)
        try r.session.release(x: 1, y: 1, button: .right)
        try r.session.dragSelect(startX: 5, startY: 6, endX: 70, endY: 80)
        assertPayload(r.wire, "mouse-drag-select", ["startX": 5.0, "startY": 6.0, "endX": 70.0, "endY": 80.0])
    }

    func testScrollPayloads() async throws {
        let r = try await streaming()
        try r.session.scroll(.down)
        assertPayload(r.wire, "scroll", ["direction": "down"])
        try r.session.scroll(.up, amount: 120)
        assertPayload(r.wire, "scroll", ["direction": "up", "amount": 120], 1)
        try r.session.scroll(.left, amount: 30)
        assertPayload(r.wire, "scroll", ["direction": "left", "amount": 30], 2)
        try r.session.scroll(.right)
        assertPayload(r.wire, "scroll", ["direction": "right"], 3)
    }

    func testCoordinatesAreClampedToPercentAndNonFiniteOnesDropped() async throws {
        let r = try await streaming()
        try r.session.click(x: -5, y: 140)
        assertPayload(r.wire, "mouse-click", ["x": 0.0, "y": 100.0, "button": "left"])
        try r.session.click(x: .nan, y: 5)
        try r.session.press(x: 5, y: .infinity)
        try r.session.dragSelect(startX: 0, startY: 0, endX: .nan, endY: 0)
        try r.session.moveMouse(x: .nan, y: 0)
        XCTAssertEqual(r.wire.emitted("mouse-click").count, 1)
        XCTAssertTrue(r.wire.emitted("mouse-press").isEmpty)
        XCTAssertTrue(r.wire.emitted("mouse-drag-select").isEmpty)
        XCTAssertTrue(r.wire.emitted("mouse-move").isEmpty)
    }

    func testMouseMovesAreThrottledAndTheLastPositionStillArrives() async throws {
        let r = try await streaming()
        for i in 1...6 { try r.session.moveMouse(x: Double(i) * 10, y: 5) }
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 1, "the first goes out at once, the burst waits")
        assertPayload(r.wire, "mouse-move", ["x": 10.0, "y": 5.0])
        await r.clock.advance(0.02)
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 2, "one trailing move, not five")
        assertPayload(r.wire, "mouse-move", ["x": 60.0, "y": 5.0], 1)
        await r.clock.advance(0.1)
        try r.session.moveMouse(x: 70, y: 5)
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 3, "after a quiet moment a move goes out at once again")
    }

    func testNoTrailingMoveAfterStop() async throws {
        let r = try await streaming()
        try r.session.moveMouse(x: 1, y: 1)
        try r.session.moveMouse(x: 2, y: 2)                   // waiting for its turn
        r.session.stop()
        await r.clock.advance(1)
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 1, "the waiting move was cancelled with the stream")
    }

    func testNoTrailingMoveAfterTheScreenLeaves() async throws {
        let r = try await streaming()
        try r.session.moveMouse(x: 1, y: 1)
        try r.session.moveMouse(x: 2, y: 2)
        try r.session.selectMonitor(1)
        await r.clock.advance(1)
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 1)
    }

    func testAClickReplacesAMoveThatWasStillWaiting() async throws {
        let r = try await streaming()
        try r.session.moveMouse(x: 1, y: 1)
        try r.session.moveMouse(x: 2, y: 2)              // waiting
        try r.session.click(x: 3, y: 3)
        await r.clock.advance(0.2)
        XCTAssertEqual(r.wire.emitted("mouse-move").count, 1, "the waiting move was superseded by the click's own position")
        XCTAssertEqual(Array(sent(r.wire).suffix(2)), ["mouse-move", "mouse-click"])
    }

    // MARK: keyboard

    func testKeyPressPayloads() async throws {
        let r = try await streaming()
        try r.session.press(key: "enter")
        assertPayload(r.wire, "key-press", ["key": "enter", "modifier": [String]()])
        await r.clock.advance(0.05)
        try r.session.press(key: "c", modifiers: [.command])
        assertPayload(r.wire, "key-press", ["key": "c", "modifier": ["command"]], 1)
        await r.clock.advance(0.05)
        try r.session.press(key: "tab", modifiers: [.control, .alt, .shift])
        assertPayload(r.wire, "key-press", ["key": "tab", "modifier": ["control", "alt", "shift"]], 2)
        try r.session.press(key: "")
        XCTAssertEqual(r.wire.emitted("key-press").count, 3, "an empty key is not sent")
    }

    func testTypeTextPayloadAndEmptyText() async throws {
        let r = try await streaming()
        try r.session.typeText("héllo 世界 😀")
        assertPayload(r.wire, "type-text", ["text": "héllo 世界 😀"])
        try r.session.typeText("")
        XCTAssertEqual(r.wire.emitted("type-text").count, 1)
    }

    func testTextTypedInQuickSuccessionIsMergedIntoFewerCalls() async throws {
        let r = try await streaming()
        try r.session.typeText("a")
        try r.session.typeText("b")
        try r.session.typeText("c")
        XCTAssertEqual(r.wire.emitted("type-text").count, 1)
        await r.clock.advance(0.2)
        XCTAssertEqual(r.wire.emitted("type-text").count, 2)
        assertPayload(r.wire, "type-text", ["text": "a"])
        assertPayload(r.wire, "type-text", ["text": "bc"], 1)
    }

    func testLongTextIsCutIntoChunksUnderTheHostLimitAndPaced() async throws {
        let r = try await streaming()
        let text = String(repeating: "x", count: 1200) + "世"
        try r.session.typeText(text)
        XCTAssertEqual(r.wire.emitted("type-text").count, 1, "only the first chunk goes out at once")
        await r.clock.advance(1)
        let chunks = (0..<r.wire.emitted("type-text").count).map { payload(r.wire, "type-text", $0)["text"] as? String ?? "" }
        XCTAssertEqual(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= RemoteDesktopSession.textChunkLimit })
        XCTAssertEqual(chunks.joined(), text, "nothing lost or reordered")
    }

    func testTextIsNotSplitInsideACharacter() async throws {
        let r = try await streaming()
        let emoji = String(repeating: "👨‍👩‍👧", count: 100)           // 8 UTF-16 units each
        try r.session.typeText(emoji)
        await r.clock.advance(2)
        let chunks = (0..<r.wire.emitted("type-text").count).map { payload(r.wire, "type-text", $0)["text"] as? String ?? "" }
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.unicodeScalars.count % 5 == 0 }, "whole family emoji only")
        XCTAssertEqual(chunks.joined(), emoji)
    }

    func testOneCharacterLongerThanTheLimitIsStillCutUnderIt() async throws {
        let r = try await streaming()
        let zalgo = "a" + String(repeating: "\u{0301}", count: 800)       // one Character of 801 UTF-16 units
        XCTAssertEqual(zalgo.count, 1)
        try r.session.typeText(zalgo)
        await r.clock.advance(2)
        let chunks = (0..<r.wire.emitted("type-text").count).map { payload(r.wire, "type-text", $0)["text"] as? String ?? "" }
        XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= RemoteDesktopSession.textChunkLimit }, "\(chunks.map { $0.utf16.count })")
        XCTAssertEqual(chunks.joined(), zalgo)
    }

    func testLineBreaksAndTabsInTextBecomeKeyPresses() async throws {
        let r = try await streaming()
        try r.session.typeText("ls\r\npwd\u{7}\tx\n")
        await r.clock.advance(2)
        XCTAssertEqual(Array(sent(r.wire).dropFirst(3)), ["type-text", "key-press", "type-text", "key-press", "type-text", "key-press"])
        assertPayload(r.wire, "type-text", ["text": "ls"])
        assertPayload(r.wire, "key-press", ["key": "enter", "modifier": [String]()])
        assertPayload(r.wire, "type-text", ["text": "pwd"], 1)
        assertPayload(r.wire, "key-press", ["key": "tab", "modifier": [String]()], 1)
        assertPayload(r.wire, "type-text", ["text": "x"], 2)
        for n in 0..<r.wire.emitted("type-text").count {
            let text = payload(r.wire, "type-text", n)["text"] as? String ?? ""
            XCTAssertFalse(text.unicodeScalars.contains { $0.value < 0x20 }, "no control character reaches type-text: \(text.debugDescription)")
        }
    }

    func testKeysAndTextKeepTheirOrder() async throws {
        let r = try await streaming()
        try r.session.typeText("ls")
        try r.session.press(key: "enter")
        try r.session.typeText("pwd")
        try r.session.press(key: "enter")
        await r.clock.advance(1)
        XCTAssertEqual(Array(sent(r.wire).dropFirst(3)), ["type-text", "key-press", "type-text", "key-press"])
        assertPayload(r.wire, "type-text", ["text": "ls"])
        assertPayload(r.wire, "type-text", ["text": "pwd"], 1)
    }

    func testStopDropsKeysStillWaitingForTheirTurn() async throws {
        let r = try await streaming()
        try r.session.typeText("a")
        try r.session.typeText("b")
        r.session.stop()
        await r.clock.advance(1)
        XCTAssertEqual(r.wire.emitted("type-text").count, 1, "what was queued is not typed into the computer after the user left")
    }

    /// The host types text and key presses in arrival order and never drops one, so correctness must not depend on the
    /// phone's pacing: with every interval at zero the same events go out in the same order, all at once.
    func testCorrectnessDoesNotDependOnThePacingIntervals() async throws {
        var t = RemoteDesktopSession.Timing(); t.typeTextInterval = 0; t.keyInterval = 0; t.moveInterval = 0
        let r = try await streaming(timing: t)
        try r.session.typeText("rm -rf .")
        try r.session.press(key: "tab")
        try r.session.typeText("/build")
        try r.session.press(key: "enter")
        XCTAssertEqual(Array(sent(r.wire).dropFirst(3)), ["type-text", "key-press", "type-text", "key-press"], "no clock tick was needed")
        assertPayload(r.wire, "type-text", ["text": "rm -rf ."])
        assertPayload(r.wire, "type-text", ["text": "/build"], 1)
    }

    /// The defaults against what the host enforces (host/features/remote/REMOTE_CONFIG.js, handlers/): a default below one of
    /// these would have the host dropping events.
    func testDefaultTimingRespectsTheHostsLimits() {
        let t = RemoteDesktopSession.Timing()
        let hostMouseThrottle = 0.008, hostSameKeyWindow = 0.010, hostMaxTextUnits = 1000
        XCTAssertGreaterThanOrEqual(t.moveInterval, hostMouseThrottle)
        XCTAssertGreaterThanOrEqual(t.keyInterval, hostSameKeyWindow)
        XCTAssertLessThanOrEqual(RemoteDesktopSession.textChunkLimit, hostMaxTextUnits / 2)
        XCTAssertLessThan(t.noFrameRetry, t.slowHint)
        XCTAssertLessThan(t.slowHint, t.noFrameTimeout)
    }

    func testQualityModesEmitFocusFieldsAndReceiveStreamQualityUpdates() async throws {
        let r = try await admitted()
        var reported: [RemoteDesktopSession.StreamQuality] = []
        r.session.onQualityChange = { reported.append($0) }

        // Auto mode starts at Ultra HD target (1.0, q=92) with adaptive=true.
        try r.session.start(viewerWidth: 402, dpr: 3, quality: .auto)
        let p0 = payload(r.wire, "set-focus", 0)
        XCTAssertEqual(p0["quality"] as? String, "auto")
        XCTAssertEqual(p0["adaptive"] as? Bool, true)
        XCTAssertEqual(p0["targetScale"] as? Double ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(p0["targetQuality"] as? Int, 92)

        // Manual switch to Standard locks adaptive=false and targetScale=0.60, targetQuality=60.
        try r.session.setQuality(.standard)
        let p1 = payload(r.wire, "set-focus", 1)
        XCTAssertEqual(p1["quality"] as? String, "standard")
        XCTAssertEqual(p1["adaptive"] as? Bool, false)
        XCTAssertEqual(p1["targetScale"] as? Double ?? 0, 0.60, accuracy: 0.001)
        XCTAssertEqual(p1["targetQuality"] as? Int, 60)

        // Incoming host stream-quality event notifies observer with live tier & RTT.
        r.wire.deliver("stream-quality", [["mode": "auto", "tier": "high", "outputScale": 0.82, "jpegQuality": 78, "rttMs": 320]])
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first, RemoteDesktopSession.StreamQuality(mode: .auto, tier: .high, outputScale: 0.82, jpegQuality: 78, rttMs: 320))
    }

    func testFastStartAndRawKeyPayloads() async throws {
        let r = try await admitted()
        try r.session.start(viewerWidth: 400, dpr: 3, quality: .auto, fastStart: true)
        XCTAssertEqual(payload(r.wire, "set-focus", 0)["fastStart"] as? Bool, true)
        XCTAssertEqual(payload(r.wire, "start-streaming", 0)["fastStart"] as? Bool, true)
        r.wire.deliver("screen-dimensions", dims())
        r.wire.deliver("tiles-bin-v2", [frame(1, tiles: [tile()])])

        try r.session.press(key: "n", modifiers: [], raw: true)
        let kp = payload(r.wire, "key-press", 0)
        XCTAssertEqual(kp["key"] as? String, "n")
        XCTAssertEqual(kp["raw"] as? Bool, true)
    }
}

/// Time that moves only when a test says so. `sleep` suspends until `advance` reaches its deadline; deadlines are reached in
/// order, and a task that wakes and sleeps again is measured from the moment it woke, as with a real clock.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval = 1000
    private var waiters: [(deadline: TimeInterval, id: Int, resume: () -> Void)] = []
    private var counter = 0

    var now: TimeInterval { locked { current } }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func register(_ seconds: TimeInterval, _ resume: @escaping () -> Void) {
        locked { counter += 1; waiters.append((current + max(seconds, 0), counter, resume)) }
    }

    func sleep(_ seconds: TimeInterval) async throws {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in register(seconds) { c.resume() } }
    }

    /// The next sleeper due by `target`, removed, with time moved to its deadline.
    private func nextDue(by target: TimeInterval) -> (() -> Void)? {
        locked {
            guard let due = waiters.filter({ $0.deadline <= target }).min(by: { ($0.deadline, $0.id) < ($1.deadline, $1.id) }) else { return nil }
            waiters.removeAll { $0.id == due.id }
            current = max(current, due.deadline)
            return due.resume
        }
    }

    @MainActor
    func advance(_ seconds: TimeInterval) async {
        await settle()                                   // tasks started by the code under test register their sleeps first
        let target = now + seconds
        while let resume = nextDue(by: target) {
            resume()
            await settle()
        }
        locked { current = max(current, target) }
        await settle()
    }

    @MainActor
    func settle() async { for _ in 0..<30 { await Task.yield() } }
}
