import Foundation

/// Lets the WebRTC library, which opens its own sockets, use the one that met the computer: it is told that the computer is at an
/// address of this device, and what it sends there goes on through that socket, and back.
final class PunchedPath: @unchecked Sendable {
    /// Where the library finds "the computer": this device's own address on the network of the socket.
    let address: String
    let port: UInt16

    private let outside: Int32
    private let inside: Int32
    private let queue = DispatchQueue(label: "cc.9vibe.direct.punched", qos: .userInteractive)
    private var sources: [DispatchSourceRead] = []
    private var library: sockaddr_in?
    private var buffer = [UInt8](repeating: 0, count: 65536)

    /// Takes over `socket` and closes it.
    init?(socket outside: Int32) {
        let inside = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard inside >= 0, var own = sockaddr_in.filled(by: { getsockname(outside, $0, $1) }) else {
            Darwin.close(outside)
            if inside >= 0 { Darwin.close(inside) }
            return nil
        }
        let address = own.addressText
        own.sin_port = 0
        guard fcntl(inside, F_SETFL, O_NONBLOCK) == 0, own.call({ bind(inside, $0, $1) }) == 0,
              let bound = sockaddr_in.filled(by: { getsockname(inside, $0, $1) }) else {
            Darwin.close(outside)
            Darwin.close(inside)
            return nil
        }
        (self.outside, self.inside, self.address) = (outside, inside, address)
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

    private func pass(from fd: Int32) {
        // What has arrived, but not for ever: the other direction runs on this queue too.
        for _ in 0..<64 {
            if fd == outside {
                let count = recv(outside, &buffer, buffer.count, 0)
                guard count >= 0 else { return }
                guard count > 0, let library, !buffer.withUnsafeBytes({ HolePunch.isPunch(UnsafeRawBufferPointer(rebasing: $0[..<count])) }) else { continue }
                _ = library.call { sendto(inside, buffer, count, 0, $0, $1) }
            } else {
                var count = 0
                guard let from = sockaddr_in.filled(by: { address, length in
                    count = recvfrom(inside, &buffer, buffer.count, 0, address, length)
                    return count >= 0 ? 0 : -1
                }) else { return }
                // The library has one port on this network. Nobody else on the device gets in between.
                guard from.addressText == address, library == nil || library?.sin_port == from.sin_port else { continue }
                library = from
                _ = Darwin.send(outside, buffer, count, 0)
            }
        }
    }
}
