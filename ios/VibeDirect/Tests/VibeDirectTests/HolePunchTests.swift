import VibeTransport
import XCTest
@testable import VibeDirect

final class HolePunchTests: XCTestCase {
    /// The computer's port, played by a plain socket.
    final class Computer: @unchecked Sendable {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        let port: UInt16
        init() {
            let any = sockaddr_in("127.0.0.1", port: 0)!
            let fd = self.fd
            _ = any.call { Darwin.bind(fd, $0, $1) }
            port = UInt16(bigEndian: sockaddr_in.filled { getsockname(fd, $0, $1) }!.sin_port)
        }
        deinit { close(fd) }
        func next(within seconds: Int = 2) -> (Data, sockaddr_in)? {
            var limit = timeval(tv_sec: seconds, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            var (buffer, count) = ([UInt8](repeating: 0, count: 2048), 0)
            let from = sockaddr_in.filled { count = recvfrom(fd, &buffer, 2048, 0, $0, $1); return count >= 0 ? 0 : -1 }
            return from.map { (Data(buffer[..<count]), $0) }
        }
        func send(_ data: Data, to: sockaddr_in) { _ = data.withUnsafeBytes { bytes in to.call { sendto(fd, bytes.baseAddress, bytes.count, 0, $0, $1) } } }
    }

    let token = Data(0..<16)

    func testThePacketsAreTheOnesOfTheHost() {
        // The same bytes are in host/test/directLink.test.mjs.
        XCTAssertEqual(HolePunch.packet(.hello, token: token), Data(hex: "f956485001000102030405060708090a0b0c0d0e0f"))
        XCTAssertEqual(HolePunch.kind(of: HolePunch.packet(.heard, token: token), token: token), .heard)
        XCTAssertNil(HolePunch.kind(of: HolePunch.packet(.heard, token: token), token: Data(1...16)))
        XCTAssertNil(HolePunch.kind(of: Data([0xf9]), token: token))
        XCTAssertNil(Data(hex: "0"))
        XCTAssertNil(Data(hex: "zz"))
    }

    func testTheSocketThatWasHeardIsTheOneThatIsKept() async throws {
        let computer = Computer()
        let wrong = HolePunch.packet(.heard, token: Data(repeating: 9, count: 16))
        async let met = HolePunch().meet(address: "127.0.0.1", port: computer.port, token: token, timeout: 5, socketCount: 20)
        var ports = Set<UInt16>()
        for _ in 0..<20 {
            let (data, from) = try XCTUnwrap(computer.next())
            XCTAssertEqual(HolePunch.kind(of: data, token: token), .hello)
            ports.insert(from.sin_port)
            computer.send(wrong, to: from)                  // without the token it says nothing
        }
        XCTAssertEqual(ports.count, 20, "each from a port of its own")
        let (_, chosen) = try XCTUnwrap(computer.next())    // the next round
        computer.send(HolePunch.packet(.heard, token: token), to: chosen)
        let fd = try await met
        defer { close(fd) }
        XCTAssertEqual(sockaddr_in.filled { getsockname(fd, $0, $1) }?.sin_port, chosen.sin_port)
    }

    func testNobodyAnswersAndGivingUp() async throws {
        let computer = Computer()
        do {
            _ = try await HolePunch().meet(address: "127.0.0.1", port: computer.port, token: token, timeout: 0.3)
            XCTFail("met nobody")
        } catch { XCTAssertEqual(error as? HolePunch.Failure, .notMet) }
        let punch = HolePunch()
        let began = Date()
        Task { try? await Task.sleep(nanoseconds: 100_000_000); punch.cancel() }
        do { _ = try await punch.meet(address: "127.0.0.1", port: computer.port, token: token, timeout: 10); XCTFail("met nobody") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
    }

    func testWhatTheLibrarySendsGoesOutOfThePairAndBack() throws {
        let computer = Computer()
        let outside = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertEqual(sockaddr_in("127.0.0.1", port: computer.port)!.call { connect(outside, $0, $1) }, 0)
        let path = try XCTUnwrap(PunchedPath(socket: outside))
        let (library, stranger) = (Computer(), Computer())
        let door = sockaddr_in(PunchedPath.address, port: path.port)!
        library.send(Data("question".utf8), to: door)
        let (question, from) = try XCTUnwrap(computer.next())
        XCTAssertEqual(String(decoding: question, as: UTF8.self), "question")
        stranger.send(Data("me too".utf8), to: door)        // another app on this device
        XCTAssertNil(computer.next(within: 1))
        computer.send(HolePunch.packet(.hello, token: token), to: from)     // late: not for the library
        computer.send(Data("answer".utf8), to: from)
        XCTAssertEqual(library.next().map { String(decoding: $0.0, as: UTF8.self) }, "answer")
        path.close()
    }

    func testLostPacketsAreCountedByTheNumbersOfTheRecords() {
        func record(_ number: UInt64, type: UInt8 = 23) -> [UInt8] {
            [type, 0xfe, 0xfd] + (0..<8).reversed().map { UInt8(truncatingIfNeeded: (1 << 48 | number) >> ($0 * 8)) } + [0, 3, 1, 2, 3]
        }
        var counter = RecordCounter()
        func add(_ bytes: [UInt8]) { bytes.withUnsafeBytes { counter.add($0) } }
        XCTAssertNil(counter.take())
        add(record(5))
        add(record(9, type: 22))                // the handshake
        add(record(7) + record(6))              // two in one packet, and late
        add(record(10))
        add([23, 0xfe])                         // too short
        var counts = counter.take()
        XCTAssertEqual([counts?.received, counts?.lost], [4, 2])
        XCTAssertNil(counter.take())
        add(record(9))                          // was counted as lost
        add(record(12))
        counts = counter.take()
        XCTAssertEqual([counts?.received, counts?.lost], [1, 1])
        // Forged: the largest numbers there are, also as the last one before the count is taken.
        add([23] + [UInt8](repeating: 0xff, count: 12))
        XCTAssertEqual(counter.take()?.received, 1)
        add([23, 0xfe, 0xfd] + [UInt8](repeating: 0xff, count: 8) + [0, 0] + record(20) + record(22))
        counts = counter.take()
        XCTAssertEqual([counts?.received, counts?.lost], [2, 1], "the count goes on with the real ones")
    }

    func testANetworkWithAnotherPortPerDestinationIsRecognised() {
        func seen(_ candidates: String...) -> PublicAddresses { candidates.reduce(into: PublicAddresses(own: "10.1.1.1")) { $0.add($1) } }
        func public_(_ address: String, _ port: Int, own: String) -> String {
            "candidate:842163049 1 udp 1677729535 \(address) \(port) typ srflx raddr \(own.split(separator: ":")[0]) rport \(own.split(separator: ":")[1]) generation 0 ufrag x network-id 1"
        }
        let host = "candidate:1 1 udp 2122260223 10.1.1.1 5000 typ host generation 0"
        XCTAssertFalse(seen(host, public_("198.51.100.1", 6000, own: "10.1.1.1:5000")).isHard)
        XCTAssertFalse(seen(public_("198.51.100.1", 6000, own: "10.1.1.1:5000"), public_("198.51.100.2", 6001, own: "192.168.1.1:5001")).isHard, "two networks of the device")
        let hard = seen(public_("198.51.100.1", 6000, own: "10.1.1.1:5000"), public_("198.51.100.1", 6007, own: "10.1.1.1:5000"))
        XCTAssertTrue(hard.isHard)
        XCTAssertEqual(hard.addresses, ["198.51.100.1"])
        XCTAssertEqual(hard.ports, [6000, 6007])
        let other = seen(public_("198.51.100.9", 6000, own: "10.9.9.9:5000"), public_("198.51.100.9", 6007, own: "10.9.9.9:5000"))
        XCTAssertEqual(other, PublicAddresses(own: "10.1.1.1"), "the phone network behind a phone that is on Wi-Fi")
        XCTAssertEqual(seen(public_("2001:db8::1", 6000, own: "10.1.1.1:1")), PublicAddresses(own: "10.1.1.1"), "only IPv4 needs this")
    }
}

/// When the hole punch is tried, and what its failures say.
@MainActor
final class PunchingLinkTests: XCTestCase {
    final class FakeLink: OrdinaryLink {
        var publicSeen: PublicAddresses
        var path: DirectPath?
        var isUsable: Bool { !closed }
        var onClosed: (() -> Void)?
        var closed = false
        var result: Result<HostEndpoint, Error>
        init(_ result: Result<HostEndpoint, Error>, hard: Bool = true) {
            self.result = result
            publicSeen = PublicAddresses(own: "10.1.1.1")
            for port in hard ? [1, 2] : [1] { publicSeen.add("candidate:1 1 udp 1 198.51.100.1 \(6000 + port) typ srflx raddr 10.1.1.1 rport 5000") }
        }
        func open() async throws -> HostEndpoint { try result.get() }
        func close() { closed = true }
    }

    let there = HostEndpoint(url: URL(string: "http://127.0.0.1:1")!)
    var met = 0

    func link(_ ordinary: FakeLink, canPunch: Bool = true, meet: @escaping @MainActor () async throws -> DirectLink) -> PunchingLink {
        PunchingLink(ordinary: ordinary, canPunch: { canPunch }, meet: { _ in self.met += 1; return try await meet() })
    }

    func error(of link: PunchingLink) async -> Error? {
        do { _ = try await link.open(); return nil } catch { return error }
    }

    func testOnlyWhereTheOrdinaryLinkCannotWork() async {
        let failed = Result<HostEndpoint, Error>.failure(WebRTCLink.Failure.notOpened)
        let never: @MainActor () async throws -> DirectLink = { throw HostError.timeout }
        _ = await error(of: link(FakeLink(.success(there)), meet: never))
        _ = await error(of: link(FakeLink(failed, hard: false), meet: never))
        _ = await error(of: link(FakeLink(failed), canPunch: false, meet: never))
        _ = await error(of: link(FakeLink(.failure(WebRTCLink.Failure.badSignature)), meet: never))
        XCTAssertEqual(met, 0)
        let second = FakeLink(.success(there))
        second.path = .internet
        let works = link(FakeLink(failed), meet: { second })
        var closed = 0
        works.onClosed = { closed += 1 }
        let error = await error(of: works)
        XCTAssertNil(error)
        XCTAssertEqual(met, 1)
        XCTAssertEqual(works.path, .internet)
        second.onClosed?()
        XCTAssertEqual(closed, 1, "the owner hears of the link that is used")
        works.close()
        XCTAssertTrue(second.closed)
    }

    func testOnlyTheNetworksMakeItUnlikely() async {
        let failed = Result<HostEndpoint, Error>.failure(WebRTCLink.Failure.notOpened)
        for error in [HolePunch.Failure.notMet, WebRTCLink.Failure.refused("hard NAT")] as [Error] {
            let result = await self.error(of: link(FakeLink(failed), meet: { throw error }))
            XCTAssertTrue(result is DirectLinkUnlikely, "\(error)")
        }
        let dead = await error(of: link(FakeLink(failed), meet: { FakeLink(failed) }))
        XCTAssertTrue(dead is DirectLinkUnlikely)
        for error in [HostError.timeout, WebRTCLink.Failure.refused("too many punches")] as [Error] {
            let result = await self.error(of: link(FakeLink(failed), meet: { throw error }))
            XCTAssertFalse(result is DirectLinkUnlikely, "\(error)")
        }
    }

    func testASecondTryAtOnceWhenNoPairMet() async {
        let failed = Result<HostEndpoint, Error>.failure(WebRTCLink.Failure.notOpened)
        let second = FakeLink(.success(there))
        let works = link(FakeLink(failed), meet: {
            if self.met == 1 { throw HolePunch.Failure.notMet }
            return second
        })
        let error = await error(of: works)
        XCTAssertNil(error)
        XCTAssertEqual(met, 2)
        met = 0
        _ = await self.error(of: link(FakeLink(failed), meet: { throw HolePunch.Failure.notMet }))
        XCTAssertEqual(met, 2, "and not for ever")
        met = 0
        _ = await self.error(of: link(FakeLink(failed), meet: { throw WebRTCLink.Failure.refused("hard NAT") }))
        XCTAssertEqual(met, 1, "another try gives the same answer")
    }

    func testClosingWhileThePairIsLookedFor() async {
        let late = FakeLink(.success(there))
        var punching: PunchingLink!
        punching = link(FakeLink(.failure(WebRTCLink.Failure.notOpened)), meet: {
            punching.close()
            XCTAssertTrue(Task.isCancelled)
            return late
        })
        let error = await error(of: punching)
        XCTAssertEqual(error as? WebRTCLink.Failure, .closed)
        XCTAssertTrue(late.closed)
    }
}
