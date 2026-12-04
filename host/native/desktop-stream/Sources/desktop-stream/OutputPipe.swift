import DesktopStreamCore
import Foundation

/// Writes messages to stdout in order, off the capture and encoder threads. When the host is gone, so is this process.
final class OutputPipe {
    private let queue = DispatchQueue(label: "desktop-stream.out", qos: .userInteractive, autoreleaseFrequency: .workItem)

    func event(_ object: [String: Any], to viewer: UInt32) {
        guard let body = try? JSONSerialization.data(withJSONObject: object) else { return }
        write(HelperMessage.frame(kind: HelperMessage.eventKind, viewer: viewer, body: body))
    }

    func video(_ packet: VideoPacket, to viewer: UInt32) {
        write(HelperMessage.frame(kind: HelperMessage.videoKind, viewer: viewer, body: packet.encoded()))
    }

    private func write(_ data: Data) {
        queue.async {
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(STDOUT_FILENO, raw.baseAddress! + offset, raw.count - offset)
                    if n > 0 { offset += n; continue }
                    if n < 0, errno == EINTR { continue }
                    exit(0)
                }
            }
        }
    }
}
