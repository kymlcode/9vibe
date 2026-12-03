import DesktopStreamCore
import Foundation

/// Writes messages to stdout in order, off the capture and encoder threads. When the host is gone, so is this process.
final class OutputPipe {
    private let queue = DispatchQueue(label: "desktop-stream.out", qos: .userInteractive)

    func event(_ object: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: object) else { return }
        write(HelperMessage.frame(kind: HelperMessage.eventKind, body: body))
    }

    func video(_ packet: VideoPacket) { write(HelperMessage.frame(kind: HelperMessage.videoKind, body: packet.encoded())) }

    func finish(_ then: @escaping () -> Void) { queue.async(execute: then) }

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
