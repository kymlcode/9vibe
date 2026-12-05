import CoreMedia
import VibeProtocol
import VideoToolbox
import XCTest
@testable import VibeTransport
@testable import VibeTransportTesting

/// Hardware video of the computer's screen: the packet, what the session passes on, and real encoded pictures decoded again.
@MainActor
final class DesktopVideoTests: XCTestCase {
    // MARK: packets

    /// The layout of host/native/desktop-stream (VideoPacket.encoded), written out here so that both sides are checked against bytes.
    nonisolated static func packet(_ seq: UInt32, key: Bool = false, refinement: Bool = false, codec: UInt8 = 2, width: UInt16 = 640, height: UInt16 = 400,
                                   delay: UInt16 = 151, sets: [Data]? = nil, payload: Data = Data([0, 0, 0, 2, 9, 9])) -> Data {
        var d = Data([1, codec, (key ? 1 : 0) | (refinement ? 2 : 0)])
        let sets = sets ?? (key ? [Data([1]), Data([2, 2]), Data([3])] : [])
        d.append(UInt8(sets.count))
        func add<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        add(seq); add((1_700_000_000_123.5).bitPattern); add(width); add(height); add(delay); add(UInt16(0))
        for set in sets { add(UInt16(set.count)); d.append(set) }
        d.append(payload)
        return d
    }

    func testPacketIsRead() throws {
        let p = try XCTUnwrap(DesktopVideoPacket.parse(Self.packet(0x0102_0304, key: true, refinement: true)))
        XCTAssertEqual(p, DesktopVideoPacket(codec: .hevc, isKey: true, isRefinement: true, sequence: 0x0102_0304, timestamp: 1_700_000_000_123.5, width: 640,
                                             height: 400, hostDelayMs: 15.1, parameterSets: [Data([1]), Data([2, 2]), Data([3])], payload: Data([0, 0, 0, 2, 9, 9])))
        // A slice whose indices do not start at 0.
        let slice = (Data([7, 7, 7]) + Self.packet(5)).dropFirst(3)
        XCTAssertEqual(DesktopVideoPacket.parse(slice)?.sequence, 5)
    }

    func testUnusablePacketsAreRefusedButStillNumbered() {
        let bad: [(String, Data)] = [
            ("unknown codec", Self.packet(5, codec: 9)),
            ("no size", Self.packet(5, width: 0)),
            ("a key frame without parameter sets", Self.packet(5, key: true, sets: [])),
            ("parameter sets on a normal picture", Self.packet(5, sets: [Data([1])])),
            ("no picture", Self.packet(5, payload: Data())),
            ("a unit longer than the data", Self.packet(5, payload: Data([0, 0, 0, 9, 1]))),
            ("an empty unit", Self.packet(5, payload: Data([0, 0, 0, 0]))),
            ("bytes after the last unit", Self.packet(5, payload: Data([0, 0, 0, 1, 1, 7]))),
            ("an empty parameter set", Self.packet(5, key: true, sets: [Data()])),
            ("only the header", Self.packet(5).prefix(24)),
        ]
        for (why, data) in bad {
            XCTAssertNil(DesktopVideoPacket.parse(data), why)
            XCTAssertEqual(DesktopVideoPacket.sequence(in: data), 5, why)
        }
        XCTAssertNil(DesktopVideoPacket.sequence(in: Data([1, 2, 3])))
        var state: UInt64 = 42
        for _ in 0..<20_000 {
            var d = Self.packet(1, key: state & 1 == 0)
            for _ in 0..<3 { state = state &* 6_364_136_223_846_793_005 &+ 1; d[Int(state >> 40) % d.count] = UInt8(truncatingIfNeeded: state >> 33) }
            _ = DesktopVideoPacket.parse(d.prefix(Int(state >> 20) % (d.count + 1)))
        }
    }

    // MARK: session

    struct Rig {
        let session: RemoteDesktopSession
        let wire: FakeWire
        let clock: ManualClock
        let seen: Seen
    }
    final class Seen { var pictures: [UInt32] = []; var stopped = 0; var batches = 0 }

    func started(codecs: [DesktopVideoPacket.Codec] = [.hevc, .h264]) async throws -> Rig {
        let wire = FakeWire.admitting()
        let conn = HostConnection(endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2208")!), identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        let clock = ManualClock()
        let session = RemoteDesktopSession(connection: { conn }, clock: { clock.now }, sleep: { try await clock.sleep($0) })
        let seen = Seen()
        session.videoCodecs = codecs
        session.onVideo = { seen.pictures.append($0.sequence) }
        session.onVideoStopped = { seen.stopped += 1 }
        session.onBatch = { _ in seen.batches += 1 }
        try session.start(viewerWidth: 390, dpr: 3, fastStart: true)
        return Rig(session: session, wire: wire, clock: clock, seen: seen)
    }

    func announce(_ r: Rig) { r.wire.deliver("screen-dimensions", [["width": 2992, "height": 1934] as [String: Any]]) }
    func deliver(_ r: Rig, _ seq: UInt32, key: Bool = false) { r.wire.deliver("video-bin-v1", [Self.packet(seq, key: key)]) }
    func acks(_ r: Rig) -> [Int] { r.wire.emitted("video-ack").compactMap { ($0.first as? [String: Any])?["seq"] as? Int } }

    func testStartOffersWhatThisDevicePlays() async throws {
        let r = try await started()
        XCTAssertEqual(r.wire.emitted("start-streaming").first?.first as? NSDictionary,
                       ["fastStart": true, "video": ["codecs": ["hevc", "h264"], "maxFps": 60]] as NSDictionary)
        let tiles = try await started(codecs: [])
        XCTAssertEqual(tiles.wire.emitted("start-streaming").first?.first as? NSDictionary, ["fastStart": true] as NSDictionary)
    }

    func testPicturesArePassedOnAndAcknowledgedWhenShown() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true); deliver(r, 2)
        XCTAssertEqual(r.seen.pictures, [1, 2])
        XCTAssertTrue(r.session.isVideo)
        XCTAssertEqual(r.session.state, .waitingForHost, "there is nothing to tap on yet")
        XCTAssertEqual(acks(r), [], "not before it is shown")
        r.session.videoShown(1, decodeMs: 4)
        XCTAssertEqual(r.session.state, .streaming)
        r.session.videoShown(2, decodeMs: 6)
        XCTAssertEqual(acks(r), [1, 2])
    }

    func testAfterAHoleOnlyAKeyFrameIsPassedOnAndItIsAskedForOnce() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true); deliver(r, 3); deliver(r, 4); deliver(r, 5)
        XCTAssertEqual(r.seen.pictures, [1])
        XCTAssertEqual(acks(r), [3, 4, 5], "what is skipped is acknowledged, or the host would stop")
        XCTAssertEqual(r.wire.emitted("video-key").count, 1)
        deliver(r, 6, key: true); deliver(r, 7)
        XCTAssertEqual(r.seen.pictures, [1, 6, 7])
    }

    func testPicturesFromBeforeTheScreenWasAnnouncedAreSkipped() async throws {
        let r = try await started()
        deliver(r, 1, key: true); deliver(r, 2)
        XCTAssertEqual(r.seen.pictures, [])
        XCTAssertEqual(acks(r), [1, 2])
        XCTAssertEqual(r.wire.emitted("video-key").count, 0, "the new stream starts with one anyway")
        announce(r)
        deliver(r, 3)
        XCTAssertEqual(r.seen.pictures, [], "it builds on a skipped one")
        deliver(r, 4, key: true)
        XCTAssertEqual(r.seen.pictures, [4])
    }

    func testAPictureThatCannotBeDecodedAsksAgainEvenOnAStillScreen() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true)
        r.session.videoFailed(1)
        XCTAssertEqual(r.wire.emitted("video-key").count, 1)
        deliver(r, 2, key: true)
        r.session.videoFailed(2)
        XCTAssertEqual(r.wire.emitted("video-key").count, 1, "too soon")
        await r.clock.advance(0.5)
        XCTAssertEqual(r.wire.emitted("video-key").count, 2, "nothing else arrived, and it still asks")
        XCTAssertEqual(acks(r), [1, 2])
        deliver(r, 3, key: true)
        r.session.videoShown(3, decodeMs: 3)
        await r.clock.advance(5)
        XCTAssertEqual(r.wire.emitted("video-key").count, 2, "and stops once it has one")
    }

    func testADeviceThatCannotPlayTheVideoGetsTiles() async throws {
        let r = try await started()
        announce(r)
        for seq: UInt32 in 1...3 {
            deliver(r, seq, key: true)
            r.session.videoFailed(seq)
            await r.clock.advance(0.5)
        }
        XCTAssertEqual(r.seen.stopped, 1)
        let starts = r.wire.emitted("start-streaming")
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(starts.last?.first as? NSDictionary, ["fastStart": true] as NSDictionary, "without the offer")
        let keys = r.wire.emitted("video-key").count
        await r.clock.advance(2)
        XCTAssertEqual(r.wire.emitted("video-key").count, keys)
        XCTAssertNotEqual(r.session.state, .streaming, "nothing has shown")
    }

    func testOnePictureThatShowsClearsTheFailuresBeforeIt() async throws {
        let r = try await started()
        announce(r)
        for seq: UInt32 in stride(from: 1, to: 20, by: 2) {
            deliver(r, seq, key: true)
            r.session.videoFailed(seq)
            await r.clock.advance(0.5)
            deliver(r, seq + 1, key: true)
            r.session.videoShown(seq + 1, decodeMs: 3)
        }
        XCTAssertEqual(r.wire.emitted("start-streaming").count, 1)
        XCTAssertEqual(r.session.state, .streaming)
    }

    func testAPictureOfTheDisplayBeforeDoesNotCountForTheNewOne() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true)
        r.session.videoShown(1, decodeMs: 3)
        try r.session.selectMonitor(1)
        r.session.videoShown(1, decodeMs: 3)
        announce(r)
        r.session.videoShown(1, decodeMs: 3)
        XCTAssertEqual(r.session.state, .waitingForHost)
        deliver(r, 2, key: true)
        r.session.videoShown(2, decodeMs: 3)
        XCTAssertEqual(r.session.state, .streaming)
    }

    func testStoppedAtTheComputerIsSaidAndNotWaitedFor() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true)
        r.session.videoShown(1, decodeMs: 3)
        r.wire.deliver("video-stopped", [["reason": "user-stopped"]])
        XCTAssertEqual(r.session.state, .unavailable(.stoppedAtComputer))
        await r.clock.advance(100)
        XCTAssertEqual(r.session.state, .unavailable(.stoppedAtComputer))
    }

    func testAnAnswerIsKnownBeforeTheFirstPicture() async throws {
        let r = try await started()
        XCTAssertFalse(r.session.isAnswered)
        announce(r)
        XCTAssertTrue(r.session.isAnswered)
        r.session.stop()
        XCTAssertFalse(r.session.isAnswered)
    }

    func testABrokenPacketCountsAsAHole() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true)
        r.wire.deliver("video-bin-v1", [Self.packet(2, payload: Data([0, 0, 0, 99, 1]))])
        deliver(r, 3)
        XCTAssertEqual(r.seen.pictures, [1])
        XCTAssertEqual(acks(r), [2, 3])
        XCTAssertEqual(r.session.malformedFrames, 1)
    }

    func testWhenTheHostGivesUpOnVideoTilesTakeOver() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true)
        r.session.videoShown(1, decodeMs: 3)
        r.wire.deliver("video-stopped", [["reason": "capture"]])
        XCTAssertEqual(r.seen.stopped, 1)
        XCTAssertFalse(r.session.isVideo)
        XCTAssertEqual(r.session.state, .streaming, "the last picture stays until the first tiles")
        var tile = Data([1, 0, 0, 0])
        withUnsafeBytes(of: (1000.0).bitPattern.bigEndian) { tile.append(contentsOf: $0) }
        for v: UInt32 in [0, 0, 0, 10, 10, 1, 0] { withUnsafeBytes(of: v.littleEndian) { tile.append(contentsOf: $0) } }
        tile.append(1)
        r.wire.deliver("tiles-bin-v2", [tile])
        XCTAssertEqual(r.seen.batches, 1)
        XCTAssertEqual(r.seen.stopped, 1, "told once")
        // Without the message (an older host after a reconnect) the tiles themselves say it.
        deliver(r, 2, key: true)
        XCTAssertTrue(r.session.isVideo)
        r.wire.deliver("tiles-bin-v2", [tile])
        XCTAssertEqual(r.seen.stopped, 2)
    }

    func testVideoThatTheHostTriesAgainTakesOverFromTheTiles() async throws {
        let r = try await started()
        announce(r)
        deliver(r, 1, key: true)
        r.session.videoShown(1, decodeMs: 3)
        XCTAssertNil(r.session.videoPause)
        r.wire.deliver("video-stopped", [["reason": "capture", "retryInMs": 15000] as [String: Any]])
        XCTAssertEqual(r.session.videoPause, .init(reason: "capture", retryIn: 15))
        var tile = Data([1, 0, 0, 0])
        withUnsafeBytes(of: (1000.0).bitPattern.bigEndian) { tile.append(contentsOf: $0) }
        for v: UInt32 in [0, 0, 0, 10, 10, 1, 0] { withUnsafeBytes(of: v.littleEndian) { tile.append(contentsOf: $0) } }
        tile.append(1)
        r.wire.deliver("tiles-bin-v2", [tile])
        XCTAssertEqual(r.seen.batches, 1)
        // The host's new stream numbers from 1 again, and announces the screen once its first picture went out.
        deliver(r, 1, key: true)
        XCTAssertTrue(r.session.isVideo)
        XCTAssertNil(r.session.videoPause)
        XCTAssertEqual(r.seen.pictures, [1, 1])
        announce(r)
        deliver(r, 2)
        XCTAssertEqual(r.seen.pictures, [1, 1, 2])
        // A refusal is not tried again, and a new start forgets it.
        r.wire.deliver("video-stopped", [["reason": "permission"]])
        XCTAssertEqual(r.session.videoPause, .init(reason: "permission", retryIn: nil))
        r.wire.deliver("video-stopped", [["reason": 7, "retryInMs": "x"] as [String: Any]])
        XCTAssertEqual(r.session.videoPause, .init(reason: "", retryIn: nil))
        try r.session.start(viewerWidth: 400, dpr: 3)
        XCTAssertNil(r.session.videoPause)
    }

    func testAPictureOfARegionSaysWhichPart() throws {
        var d = Self.packet(3)
        d[2] |= 4
        d.insert(contentsOf: [0x00, 0x40, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80] as [UInt8], at: 24)
        let p = try XCTUnwrap(DesktopVideoPacket.parse(d))
        let region = try XCTUnwrap(p.region)
        XCTAssertEqual(region.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(region.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual([region.w, region.h].map { ($0 * 1000).rounded() }, [500, 500])
        XCTAssertEqual(p.payload, Data([0, 0, 0, 2, 9, 9]))
        XCTAssertNil(DesktopVideoPacket.parse(Self.packet(3))?.region)
        var beyond = d
        beyond.replaceSubrange(24..<26, with: [0x00, 0xC0])            // 0.75 + 0.5 is past the edge
        XCTAssertNil(DesktopVideoPacket.parse(beyond))
        var short = Self.packet(3, payload: Data())
        short[2] |= 4
        XCTAssertNil(DesktopVideoPacket.parse(short))
    }

    func testTheRegionIsToldAndToldAgainAfterEachStart() async throws {
        let r = try await started()
        func regions() -> [NSDictionary] { r.wire.emitted("video-region").compactMap { $0.first as? NSDictionary } }
        XCTAssertEqual(regions(), [], "nothing while the whole display shows")
        r.session.videoRegion = .init(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
        r.session.videoRegion = .init(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
        XCTAssertEqual(regions(), [["x": 0.25, "y": 0.25, "w": 0.5, "h": 0.5]])
        try r.session.start(viewerWidth: 400, dpr: 3)
        XCTAssertEqual(regions().count, 2, "the host forgot it with the start")
        let order = r.wire.emitted.map { $0.event }.filter { $0 == "start-streaming" || $0 == "video-region" }
        XCTAssertEqual(order.suffix(2), ["start-streaming", "video-region"])
        r.session.videoRegion = nil
        XCTAssertEqual(regions().last, [:])
    }

    func testAFullPictureIsAKeyFrameWhileVideoRuns() async throws {
        let r = try await started()
        announce(r)
        try r.session.requestFullFrame()
        XCTAssertEqual(r.wire.emitted("request-screen-with-hashes").count, 1)
        deliver(r, 1, key: true)
        try r.session.requestFullFrame()
        XCTAssertEqual(r.wire.emitted("request-screen-with-hashes").count, 1)
        XCTAssertEqual(r.wire.emitted("video-key").count, 1)
    }

    func testStats() async throws {
        let r = try await started()
        XCTAssertNil(r.session.stats())
        announce(r)
        r.wire.deliver("stream-quality", [["mode": "auto", "tier": "high", "outputScale": 0.75, "jpegQuality": 0, "rttMs": 41, "codec": "hevc", "bitrate": 4_000_000, "fps": 60] as [String: Any]])
        for i in 1...60 {
            deliver(r, UInt32(i), key: i == 1)
            r.session.videoShown(UInt32(i), decodeMs: 5)
            await r.clock.advance(1.0 / 60)
        }
        let s = try XCTUnwrap(r.session.stats())
        XCTAssertEqual(s.picturesPerSecond, 30, "60 pictures in a window of two seconds")
        XCTAssertEqual(s.codec, "HEVC")
        XCTAssertEqual(s.roundTripMs, 41)
        XCTAssertEqual(s.limitKbps, 4000)
        XCTAssertEqual(try XCTUnwrap(s.hostDelayMs), 15.1, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(s.decodeMs), 5, accuracy: 0.01)
        XCTAssertEqual([s.width, s.height], [640, 400])
        await r.clock.advance(3)
        XCTAssertEqual(r.session.stats()?.picturesPerSecond, 0, "a still screen")
        // Tiles: their own size, and no delay, because what the host measures there includes the capture.
        r.wire.deliver("video-stopped", [["reason": "capture"]])
        r.wire.deliver("stream-quality", [["mode": "auto", "tier": "standard", "outputScale": 0.5, "jpegQuality": 60, "rttMs": 900] as [String: Any]])
        let t = try XCTUnwrap(r.session.stats())
        XCTAssertNil(t.delayMs)
        XCTAssertEqual([t.width, t.height], [1496, 967])
    }

    // MARK: real pictures

    final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var shown_: [UInt32] = [], failed_: [UInt32] = [], decodeMs_: [Double] = []
        func show(_ s: DesktopVideoPlayer.Shown) { lock.withLock { shown_.append(s.sequence); decodeMs_.append(s.decodeMs) } }
        func fail(_ s: UInt32) { lock.withLock { failed_.append(s) } }
        var shown: [UInt32] { lock.withLock { shown_ } }
        var failed: [UInt32] { lock.withLock { failed_ } }
        var decodeMs: [Double] { lock.withLock { decodeMs_ } }
    }

    func player() -> (DesktopVideoPlayer, Results) {
        let player = DesktopVideoPlayer(), results = Results()
        player.onShown = { results.show($0) }
        player.onFailed = { results.fail($0) }
        return (player, results)
    }

    func lastPicture(_ player: DesktopVideoPlayer) async -> CVPixelBuffer? {
        struct Box: @unchecked Sendable { let picture: CVPixelBuffer? }
        return await withCheckedContinuation { c in player.picture { c.resume(returning: Box(picture: $0)) } }.picture
    }

    func testEncodedPicturesComeBackAsTheyWere() async throws {
        for codec in DesktopVideoPlayer.codecs {
            let (player, results) = player()
            let small = try TestEncoder(codec: codec, width: 640, height: 400), large = try TestEncoder(codec: codec, width: 1280, height: 800)
            var seq: UInt32 = 0
            var last: CVPixelBuffer?
            for encoder in [small, large] {                       // the size changes in the middle of the stream, as it does on a slow link
                for i in 0..<12 {
                    seq += 1
                    last = TestEncoder.picture(width: encoder.width, height: encoder.height, step: i)
                    let data = try encoder.packet(last!, seq: seq, key: i == 0 || i == 6)
                    player.play(try XCTUnwrap(DesktopVideoPacket.parse(data), codec.name))
                }
            }
            let shown = await lastPicture(player)
            XCTAssertEqual(results.shown, Array(1...seq), codec.name)
            XCTAssertEqual(results.failed, [], codec.name)
            let picture = try XCTUnwrap(shown)
            XCTAssertEqual([CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture)], [1280, 800])
            let quality = TestEncoder.psnr(picture, last!)
            XCTAssertGreaterThan(quality, 34, "\(codec.name): \(quality) dB")
        }
    }

    func testDamageIsReportedAndAKeyFrameRepairsIt() async throws {
        let (player, results) = player()
        let encoder = try TestEncoder(codec: .hevc, width: 640, height: 400)
        var packets: [DesktopVideoPacket] = []
        for i in 0..<6 {
            let data = try encoder.packet(TestEncoder.picture(width: 640, height: 400, step: i), seq: UInt32(i + 1), key: i == 0 || i == 4)
            packets.append(try XCTUnwrap(DesktopVideoPacket.parse(data)))
        }
        player.play(packets[1])                                  // nothing to build on
        player.play(packets[0])
        var sets = packets[0]
        sets.parameterSets = [Data([1, 2, 3]), Data([4]), Data([5])]
        sets.sequence = 99
        player.play(sets)                                        // a key frame whose parameter sets are garbage
        player.play(packets[2])                                  // skipped: after a failure only a key frame counts
        player.play(packets[4]); player.play(packets[5])
        let picture = await lastPicture(player)
        XCTAssertEqual(results.shown, [1, 5, 6])
        XCTAssertEqual(results.failed, [2, 99, 3])
        XCTAssertGreaterThan(TestEncoder.psnr(try XCTUnwrap(picture), TestEncoder.picture(width: 640, height: 400, step: 5)), 34)
        player.reset()
        let nothing = await lastPicture(player)
        XCTAssertNil(nothing)
    }

    /// Packets a real host sent: `remote-view-probe.mjs --video hevc --save file` (they show the real screen, so none are in the repo).
    func testPacketsOfARealHost() async throws {
        guard let file = ProcessInfo.processInfo.environment["VIBE_VIDEO_PACKETS"] else { throw XCTSkip("VIBE_VIDEO_PACKETS not set") }
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        let (player, results) = player()
        var at = 0, count = 0
        while at + 4 <= data.count {
            let size = Int(data.subdata(in: at..<at + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            let packet = try XCTUnwrap(DesktopVideoPacket.parse(data.subdata(in: at + 4..<at + 4 + size)), "packet \(count)")
            player.play(packet)
            at += 4 + size
            count += 1
        }
        let last = await lastPicture(player)
        let picture = try XCTUnwrap(last)
        let ms = results.decodeMs.sorted()
        print("decoded \(results.shown.count) of \(count), last \(CVPixelBufferGetWidth(picture))x\(CVPixelBufferGetHeight(picture)),",
              "decode median \(ms[ms.count / 2]) ms, p95 \(ms[ms.count * 95 / 100]) ms")
        XCTAssertEqual(results.failed, [])
        XCTAssertEqual(results.shown.count, count)
    }
}

/// Encodes test pictures the way the capture program does.
final class TestEncoder {
    let codec: DesktopVideoPacket.Codec, width: Int, height: Int
    private let session: VTCompressionSession

    init(codec: DesktopVideoPacket.Codec, width: Int, height: Int) throws {
        self.codec = codec; self.width = width; self.height = height
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                codecType: codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC, encoderSpecification: nil,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard status == noErr, let made else { throw NSError(domain: "encoder", code: Int(status)) }
        session = made
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: 20_000_000 as CFNumber)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func packet(_ image: CVPixelBuffer, seq: UInt32, key: Bool) throws -> Data {
        nonisolated(unsafe) var out: CMSampleBuffer?
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMTime(value: Int64(seq), timescale: 60), duration: .invalid,
                                        frameProperties: options, infoFlagsOut: nil) { _, _, sample in out = sample }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        let sample = try XCTUnwrap(out), block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
        var payload = Data(count: CMBlockBufferGetDataLength(block))
        let size = payload.count
        _ = payload.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }
        var sets: [Data] = []
        if key {
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
            for i in 0..<(codec == .h264 ? 2 : 3) {
                var pointer: UnsafePointer<UInt8>?, n = 0
                _ = codec == .h264
                    ? CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer, parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer, parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                sets.append(Data(bytes: try XCTUnwrap(pointer), count: n))
            }
        }
        return DesktopVideoTests.packet(seq, key: key, codec: codec.rawValue, width: UInt16(width), height: UInt16(height), sets: sets, payload: payload)
    }

    /// Sharp edges on a gradient, like text on a window, moving with `step`.
    static func picture(width: Int, height: Int, step: Int) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let image = made!
        CVPixelBufferLockBaseAddress(image, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        for y in 0..<height { for x in 0..<width {
            let line = (y + step * 4) % 24 < 8 && (x / 5) % 3 != 0
            luma[y * row + x] = line ? 20 : UInt8(160 + (x * 60) / width)
        } }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(image, 1)!.assumingMemoryBound(to: UInt8.self), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        for y in 0..<height / 2 { for x in 0..<width { chroma[y * chromaRow + x] = 128 } }
        CVPixelBufferUnlockBaseAddress(image, [])
        return image
    }

    /// Likeness of the brightness of two pictures in dB; above 34 a person sees no difference in text.
    static func psnr(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0)!.assumingMemoryBound(to: UInt8.self), pb = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let (ra, rb) = (CVPixelBufferGetBytesPerRowOfPlane(a, 0), CVPixelBufferGetBytesPerRowOfPlane(b, 0))
        let (w, h) = (CVPixelBufferGetWidth(a), CVPixelBufferGetHeight(a))
        var sum = 0.0
        for y in 0..<h { for x in 0..<w { let d = Double(pa[y * ra + x]) - Double(pb[y * rb + x]); sum += d * d } }
        return sum == 0 ? 99 : 10 * log10(255 * 255 / (sum / Double(w * h)))
    }
}
