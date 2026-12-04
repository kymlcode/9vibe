import Network
import XCTest
@testable import VibeDirect

/// The door on this device's loopback: who gets in, and that bytes arrive whole. Without WebRTC.
final class LocalBridgeTests: XCTestCase {
    /// Gives back what it gets, and asks for a pause after every piece.
    final class Echo: ByteStream, @unchecked Sendable {
        var onData: ((Data) -> Void)?
        var onWritable: (() -> Void)?
        var onClose: (() -> Void)?
        let queue: DispatchQueue
        var received = Data()
        var closed = false
        init(queue: DispatchQueue) { self.queue = queue }
        func send(_ data: Data) -> Bool {
            received.append(data)
            onData?(data)
            queue.asyncAfter(deadline: .now() + 0.0005) { if !self.closed { self.onWritable?() } }
            return false
        }
        func close() { closed = true }
    }

    final class Box: @unchecked Sendable { var streams: [Echo] = [] }
    let queue = DispatchQueue(label: "test.bridge")
    let box = Box()

    func makeBridge() -> LocalBridge {
        LocalBridge(queue: queue, token: "secret") { [box, queue] in
            box.streams.append(Echo(queue: queue))
            return box.streams.last
        }
    }

    /// Sends `bytes` in the given pieces and reads until `count` bytes came or the connection ended.
    func talk(_ port: UInt16, _ pieces: [Data], expecting count: Int) async -> Data {
        let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp)
        let own = DispatchQueue(label: "test.client")
        connection.start(queue: own)
        defer { connection.cancel() }
        for piece in pieces {
            connection.send(content: piece, completion: .contentProcessed { _ in })
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        var all = Data()
        while all.count < count {
            let (data, ended): (Data?, Bool) = await withCheckedContinuation { done in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, ended, error in
                    done.resume(returning: (data, ended || error != nil))
                }
            }
            all.append(data ?? Data())
            if ended { break }
        }
        return all
    }

    func testARequestWithTheSecretGetsThroughWithoutIt() async throws {
        let bridge = makeBridge()
        let port = try await bridge.start()
        defer { bridge.stop() }
        let pieces = ["GET /socket.io HTTP/1.1\r\nHost: 127.0.0.1\r\nX-9Vibe-Dir", "ect: secret\r\nUpgrade: websocket\r\n", "\r\nafter"].map { Data($0.utf8) }
        let expected = Data("GET /socket.io HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n\r\nafter".utf8)
        let back = await talk(port, pieces, expecting: expected.count)
        XCTAssertEqual(String(decoding: back, as: UTF8.self), String(decoding: expected, as: UTF8.self))
    }

    func testNobodyElseGetsIn() async throws {
        let bridge = makeBridge()
        let port = try await bridge.start()
        defer { bridge.stop() }
        for request in ["GET / HTTP/1.1\r\nHost: x\r\n\r\n", "GET / HTTP/1.1\r\nx-9vibe-direct: guess\r\n\r\n", "GET / HTTP/1.1\r\nx-other: secret\r\n\r\n",
                        "GET / HTTP/1.1\r\nHost: x\r\n\r\nx-9vibe-direct: secret\r\n\r\n", String(repeating: "a", count: 40_000)] {
            let back = await talk(port, [Data(request.utf8)], expecting: 1)
            XCTAssertTrue(back.isEmpty, request.prefix(60).description)
        }
        XCTAssertTrue(queue.sync { box.streams.isEmpty }, "no stream to the computer was opened")
    }

    func testMegabytesArriveWholeThroughAStreamThatOftenPauses() async throws {
        let bridge = makeBridge()
        let port = try await bridge.start()
        defer { bridge.stop() }
        let head = Data("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n".utf8)
        let body = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ ($0 >> 8)) })
        let back = await talk(port, [head, body], expecting: 18 + body.count)
        XCTAssertEqual(back, Data("GET / HTTP/1.1\r\n\r\n".utf8) + body)
    }

    func testTheEndOfOneSideEndsTheOther() async throws {
        let bridge = makeBridge()
        let port = try await bridge.start()
        defer { bridge.stop() }
        _ = await talk(port, [Data("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n".utf8)], expecting: 5)     // then the client goes away
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(queue.sync { box.streams[0].closed })
        async let ended = talk(port, [Data("GET / HTTP/1.1\r\nx-9vibe-direct: secret\r\n\r\n".utf8)], expecting: .max)
        try await Task.sleep(nanoseconds: 100_000_000)
        queue.sync { box.streams[1].onClose?() }                                                                  // the computer closes
        let rest = await ended
        XCTAssertFalse(rest.isEmpty)
    }
}
