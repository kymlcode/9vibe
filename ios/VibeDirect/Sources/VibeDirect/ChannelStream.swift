import Foundation
@preconcurrency import WebRTC

/// A WebRTC data channel as a `ByteStream`. The library calls from its own threads; everything is moved to `queue`.
final class ChannelStream: NSObject, ByteStream, RTCDataChannelDelegate, @unchecked Sendable {
    private static let messageBytes = 16 * 1024
    private static let highBytes: UInt64 = 1024 * 1024
    private static let lowBytes: UInt64 = 256 * 1024

    var onData: ((Data) -> Void)?
    var onWritable: (() -> Void)?
    var onClose: (() -> Void)?
    var onOpen: (() -> Void)?

    private let channel: RTCDataChannel
    private let queue: DispatchQueue
    private var isOpen = false
    private var isClosed = false
    private var isFull = false
    /// Sent before the channel was open.
    private var early = Data()

    init(channel: RTCDataChannel, queue: DispatchQueue) {
        self.channel = channel
        self.queue = queue
        super.init()
        channel.delegate = self
        queue.async { self.stateChanged() }         // it may be open already
    }

    func send(_ data: Data) -> Bool {
        guard !isClosed else { return false }
        guard isOpen else {
            early.append(data)
            isFull = true
            return false
        }
        var rest = data[...]
        while !rest.isEmpty {
            let part = rest.prefix(Self.messageBytes)
            guard channel.sendData(RTCDataBuffer(data: Data(part), isBinary: true)) else {
                finish()
                return false
            }
            rest = rest.dropFirst(part.count)
        }
        isFull = channel.bufferedAmount > Self.highBytes
        return !isFull
    }

    func close() {
        onClose = nil
        finish()
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        channel.close()
        let tell = onClose
        (onData, onWritable, onClose, onOpen) = (nil, nil, nil, nil)
        tell?()
    }

    private func stateChanged() {
        switch channel.readyState {
        case .open:
            guard !isOpen, !isClosed else { return }
            isOpen = true
            onOpen?()
            onOpen = nil
            let waiting = early
            early = Data()
            if !waiting.isEmpty, send(waiting) { onWritable?() }
        case .closing, .closed: finish()
        default: break
        }
    }

    private func drained() {
        guard isFull, isOpen, !isClosed, channel.bufferedAmount <= Self.lowBytes else { return }
        isFull = false
        onWritable?()
    }

    // MARK: RTCDataChannelDelegate

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) { queue.async { self.stateChanged() } }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        queue.async { if !self.isClosed { self.onData?(data) } }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didChangeBufferedAmount amount: UInt64) { queue.async { self.drained() } }
}
