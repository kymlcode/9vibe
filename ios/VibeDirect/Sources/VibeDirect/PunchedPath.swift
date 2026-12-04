import Foundation

/// Lets the WebRTC library, which opens its own sockets, use the one that met the computer: it is told that the computer is at a
/// port of this device, and what it sends there goes on through that socket, and back.
///
/// That port is on the loopback address, never on the device's address on the network: on a phone network (a point-to-point
/// interface) a packet to one's own address goes out to the network and is lost.
final class PunchedPath: @unchecked Sendable {
    /// Where the library finds "the computer".
    static let address = "127.0.0.1"
    let port: UInt16

    private let outside: Int32
    private let inside: Int32
    private let queue = DispatchQueue(label: "cc.9vibe.direct.punched", qos: .userInteractive)
    private var sources: [DispatchSourceRead] = []
    private var library: sockaddr_in?
    private var records = RecordCounter()
    private var buffer = [UInt8](repeating: 0, count: 65536)

    /// Takes over `socket` and closes it.
    init?(socket outside: Int32) {
        let inside = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard inside >= 0, fcntl(inside, F_SETFL, O_NONBLOCK) == 0, sockaddr_in(Self.address, port: 0)!.call({ bind(inside, $0, $1) }) == 0,
              let bound = sockaddr_in.filled(by: { getsockname(inside, $0, $1) }) else {
            Darwin.close(outside)
            if inside >= 0 { Darwin.close(inside) }
            return nil
        }
        (self.outside, self.inside) = (outside, inside)
        port = UInt16(bigEndian: bound.sin_port)
        for fd in [outside, inside] {
            var size: Int32 = 1 << 20
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.pass(from: fd) }
            source.setCancelHandler { Darwin.close(fd) }
            sources.append(source)
        }
        sources.forEach { $0.activate() }
    }

    deinit { sources.forEach { $0.cancel() } }

    func close() { queue.async { self.sources.forEach { $0.cancel() } } }

    /// Packets from the computer since the last call.
    func takeCounts() -> (received: Int, lost: Int)? { queue.sync { records.take() } }

    private func pass(from fd: Int32) {
        // What has arrived, but not for ever: the other direction runs on this queue too.
        for _ in 0..<64 {
            if fd == outside {
                let count = recv(outside, &buffer, buffer.count, 0)
                guard count >= 0 else { return }
                guard count > 0, let library, !buffer.withUnsafeBytes({ HolePunch.isPunch(UnsafeRawBufferPointer(rebasing: $0[..<count])) }) else { continue }
                buffer.withUnsafeBytes { records.add(UnsafeRawBufferPointer(rebasing: $0[..<count])) }
                _ = library.call { sendto(inside, buffer, count, 0, $0, $1) }
            } else {
                var count = 0
                guard let from = sockaddr_in.filled(by: { address, length in
                    count = recvfrom(inside, &buffer, buffer.count, 0, address, length)
                    return count >= 0 ? 0 : -1
                }) else { return }
                // The library has one port, on the loopback address. Nobody else on the device gets in between.
                guard from.sin_addr.s_addr == inet_addr(Self.address), library == nil || library?.sin_port == from.sin_port else { continue }
                library = from
                _ = Darwin.send(outside, buffer, count, 0)
            }
        }
    }
}
