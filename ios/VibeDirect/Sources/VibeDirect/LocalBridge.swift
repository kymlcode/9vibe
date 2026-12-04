import Foundation
import Network

/// One byte stream to the computer. Every call and callback is on the bridge's queue.
protocol ByteStream: AnyObject {
    var onData: ((Data) -> Void)? { get set }
    /// The stream can take more again after `send` returned false.
    var onWritable: (() -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    /// False: taken, but hold back the next one until `onWritable`.
    func send(_ data: Data) -> Bool
    func close()
}

/// A door on this device's loopback through which the Socket.IO library, which only speaks to an address, reaches a `ByteStream`.
/// Other apps on the device can knock on it too, so only a request that carries the secret header gets through, and the header
/// stays here.
final class LocalBridge: @unchecked Sendable {
    static let header = "x-9vibe-direct"
    private static let maxHeadBytes = 16 * 1024
    private static let headTimeout: TimeInterval = 5
    private static let maxConnections = 4
    private static let chunkBytes = 64 * 1024

    let queue: DispatchQueue
    let token: String
    /// The listener broke (the app was suspended, for example).
    var onFailed: (() -> Void)?
    private let openStream: () -> ByteStream?
    private var listener: NWListener?
    private var isStopped = false
    private var pipes: [ObjectIdentifier: Pipe] = [:]

    init(queue: DispatchQueue, token: String = UUID().uuidString + UUID().uuidString, openStream: @escaping () -> ByteStream?) {
        self.queue = queue
        self.token = token
        self.openStream = openStream
    }

    /// The port it listens on.
    func start() async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        return try await withCheckedThrowingContinuation { done in
            queue.async { [self] in
                guard !isStopped else { return done.resume(throwing: CancellationError()) }
                self.listener = listener
                var waiting: CheckedContinuation<UInt16, Error>? = done
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        waiting?.resume(returning: listener.port?.rawValue ?? 0)
                        waiting = nil
                    case .failed(let error):
                        listener.cancel()
                        if let first = waiting { first.resume(throwing: error) } else { self?.onFailed?() }
                        waiting = nil
                    case .cancelled:
                        waiting?.resume(throwing: CancellationError())
                        waiting = nil
                    default: break
                    }
                }
                listener.start(queue: self.queue)
            }
        }
    }

    func stop() {
        queue.async {
            self.isStopped = true
            self.onFailed = nil
            self.listener?.cancel()
            self.listener = nil
            for pipe in Array(self.pipes.values) { pipe.close() }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard pipes.count < Self.maxConnections else { return connection.cancel() }
        let pipe = Pipe(connection: connection)
        pipes[ObjectIdentifier(pipe)] = pipe
        pipe.onClose = { [weak self, unowned pipe] in self?.pipes[ObjectIdentifier(pipe)] = nil }
        connection.stateUpdateHandler = { [weak pipe] state in
            if case .failed = state { pipe?.close() }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.headTimeout) { [weak pipe] in if let pipe, pipe.stream == nil { pipe.close() } }
        readHead(of: pipe, soFar: Data())
    }

    private func readHead(of pipe: Pipe, soFar: Data) {
        pipe.connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxHeadBytes) { [weak self] data, _, ended, error in
            guard let self, !pipe.isClosed else { return }
            let head = soFar + (data ?? Data())
            if let allowed = Self.withoutToken(head, token: self.token) {
                guard let stream = self.openStream() else { return pipe.close() }
                pipe.join(stream, first: allowed)
                return
            }
            guard error == nil, !ended, head.count < Self.maxHeadBytes, head.range(of: Data("\r\n\r\n".utf8)) == nil else { return pipe.close() }
            self.readHead(of: pipe, soFar: head)
        }
    }

    /// The request without the secret header, or nil when it is incomplete or does not carry it.
    static func withoutToken(_ request: Data, token: String) -> Data? {
        guard let end = request.range(of: Data("\r\n\r\n".utf8)), let head = String(data: request[..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let others = lines.filter { line in
            guard let colon = line.firstIndex(of: ":") else { return true }
            return line[..<colon].lowercased() != header || line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) != token
        }
        guard others.count == lines.count - 1 else { return nil }
        return Data(others.joined(separator: "\r\n").utf8) + request[end.lowerBound...]
    }

    /// One connection of the library and its stream.
    private final class Pipe: @unchecked Sendable {
        let connection: NWConnection
        private(set) var stream: ByteStream?
        private(set) var isClosed = false
        var onClose: (() -> Void)?

        init(connection: NWConnection) { self.connection = connection }

        func join(_ stream: ByteStream, first: Data) {
            self.stream = stream
            stream.onData = { [weak self] data in
                self?.connection.send(content: data, completion: .contentProcessed { error in if error != nil { self?.close() } })
            }
            stream.onClose = { [weak self] in self?.close() }
            stream.onWritable = { [weak self] in self?.readMore() }
            if stream.send(first) { readMore() }
        }

        private func readMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: LocalBridge.chunkBytes) { [weak self] data, _, ended, error in
                guard let self, !self.isClosed, let stream = self.stream else { return }
                let goOn = data.map { stream.send($0) } ?? true
                if ended || error != nil { return self.close() }
                if goOn { self.readMore() }
            }
        }

        func close() {
            guard !isClosed else { return }
            isClosed = true
            stream?.close()
            // What has been handed over is still delivered; then the connection ends.
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
                connection.cancel()
            })
            onClose?()
        }
    }
}
