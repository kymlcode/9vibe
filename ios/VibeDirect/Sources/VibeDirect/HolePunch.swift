import Foundation

/// Finds a way to the computer from a network that gives every destination another port (most phone networks), so that nobody can tell
/// this device's port in advance. The device opens many ports towards the one port of the computer, and the computer sends to many
/// ports of this device's public address (host/transport/holePunch.js, shared/protocol.md 1b). The pair that meets stays open.
///
/// The packets carry a one-time token and nothing else; who the other side is, is checked by the link that runs over the pair.
final class HolePunch: @unchecked Sendable {
    enum Kind: UInt8 { case hello = 1, heard = 2 }
    enum Failure: Error { case badAddress, noSockets, notMet }

    static let socketCount = 128
    private static let magic: [UInt8] = [0xf9, 0x56, 0x48, 0x50]
    /// Open ports say hello this often: the computer's router lets a packet in only after the computer has sent to that very port.
    private static let roundInterval: TimeInterval = 0.5
    /// A phone network may take a burst of new connections badly.
    private static let burst = 16
    private static let burstPause: useconds_t = 5000

    static func packet(_ kind: Kind, token: Data) -> Data { Data(magic + [kind.rawValue]) + token }

    static func kind(of packet: Data, token: Data) -> Kind? {
        let bytes = [UInt8](packet)
        guard token.count == 16, bytes.count == magic.count + 1 + token.count, bytes.starts(with: magic), bytes[(magic.count + 1)...].elementsEqual(token) else { return nil }
        return Kind(rawValue: bytes[magic.count])
    }

    /// One of ours, with whatever token.
    static func isPunch(_ bytes: UnsafeRawBufferPointer) -> Bool { bytes.starts(with: magic) }

    private let lock = NSLock()
    private var cancelled = false
    private var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    /// The connected socket of the pair that met. The caller closes it.
    func meet(address: String, port: UInt16, token: Data, timeout: TimeInterval, socketCount: Int = HolePunch.socketCount) async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    done.resume(with: Result { try run(address: address, port: port, token: token, timeout: timeout, socketCount: socketCount) })
                }
            }
        } onCancel: { cancel() }
    }

    private func run(address: String, port: UInt16, token: Data, timeout: TimeInterval, socketCount: Int) throws -> Int32 {
        guard let target = sockaddr_in(address, port: port) else { throw Failure.badAddress }
        Self.allowFiles(socketCount + 256)
        var fds: [Int32] = []
        var met: Int32 = -1
        defer { for fd in fds where fd != met { close(fd) } }
        for _ in 0..<socketCount {
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { break }
            // Connected: packets from anybody else do not reach it.
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, target.call({ connect(fd, $0, $1) }) == 0 else { close(fd); break }
            fds.append(fd)
        }
        guard !fds.isEmpty else { throw Failure.noSockets }

        let hello = Self.packet(.hello, token: token)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var nextRound: TimeInterval = 0
        var polls = fds.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        while !isCancelled {
            let now = ProcessInfo.processInfo.systemUptime
            guard now < deadline else { break }
            if now >= nextRound {
                nextRound = now + Self.roundInterval
                for (index, fd) in fds.enumerated() {
                    if index % Self.burst == Self.burst - 1 { usleep(Self.burstPause) }
                    Self.send(hello, over: fd)
                }
            }
            guard poll(&polls, nfds_t(polls.count), 20) > 0 else { continue }
            for one in polls where one.revents != 0 {
                var buffer = [UInt8](repeating: 0, count: 64)
                let count = recv(one.fd, &buffer, buffer.count, 0)
                guard count > 0 else { continue }       // also an error that an earlier packet met
                switch Self.kind(of: Data(buffer[..<count]), token: token) {
                case .heard:
                    met = one.fd
                    return met
                case .hello: Self.send(hello, over: one.fd)
                case nil: break
                }
            }
        }
        throw isCancelled ? CancellationError() : Failure.notMet
    }

    private static func send(_ packet: Data, over fd: Int32) {
        _ = packet.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
    }

    /// An app may have 256 files and sockets open at first; the system allows it to raise that.
    private static func allowFiles(_ wanted: Int) {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < rlim_t(wanted) else { return }
        limit.rlim_cur = min(rlim_t(wanted), limit.rlim_max)
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}

extension sockaddr_in {
    init?(_ address: String, port: UInt16) {
        self.init()
        sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin_family = sa_family_t(AF_INET)
        sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &sin_addr) == 1 else { return nil }
    }

    func call<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: self) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }

    /// Filled by a system call such as `getsockname`.
    static func filled(by body: (UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32) -> sockaddr_in? {
        var value = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &value) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, &length) } }
        return result == 0 ? value : nil
    }

    var addressText: String {
        var (address, text) = (sin_addr, [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN)))
        inet_ntop(AF_INET, &address, &text, socklen_t(INET_ADDRSTRLEN))
        return String(cString: text)
    }
}
