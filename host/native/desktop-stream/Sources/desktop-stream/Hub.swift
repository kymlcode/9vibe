import CoreGraphics
import DesktopStreamCore
import Foundation

enum StreamError: Error, CustomStringConvertible {
    case permission
    case display(String)
    case encoder(String)
    /// The encoder left a picture out to keep its bitrate. The ones after it do not build on it, so nothing is broken.
    case dropped

    var description: String {
        switch self {
        case .permission: "Screen Recording is not allowed"
        case .display(let why): "display: \(why)"
        case .encoder(let why): "encoder: \(why)"
        case .dropped: "picture left out by the encoder"
        }
    }

    /// What the host decides on.
    var code: String {
        switch self {
        case .permission: "permission"
        case .display: "display"
        case .encoder, .dropped: "encoder"
        }
    }
}

/// Who watches what. Everything in this process that changes lives on `queue`.
final class Hub {
    private let output: OutputPipe
    private let assist: Assist
    private let queue = DispatchQueue(label: "desktop-stream", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private var viewers: [UInt32: Viewer] = [:]
    private var captures: [Capture] = []
    private var isStopping = false

    /// The capture service takes 2 to 4 s to end a capture, and one after the other.
    private static let stopLimit = 8.0

    init(output: OutputPipe) {
        self.output = output
        assist = Assist(output: output)
    }

    func handle(_ command: Command, for id: UInt32) {
        queue.async {
            guard !self.isStopping else { return }
            switch command {
            case .open(let request): self.open(id, request)
            case .close: self.viewers.removeValue(forKey: id)?.leave()
            case .ping: self.output.event(["event": "pong"], to: id)
            case .hit(let point): self.assist.hit(point, for: id)
            case .typing(let on): self.assist.watchTyping(on, for: id)
            case .windows: self.assist.windows(for: id)
            case .show(let window): self.assist.show(window, for: id)
            default: self.viewers[id]?.handle(command)
            }
        }
    }

    private func open(_ id: UInt32, _ request: Request) {
        guard viewers[id] == nil else { return }
        let viewer = Viewer(id: id, request: request, queue: queue, output: output) { [weak self] in self?.viewers[id] = nil }
        viewers[id] = viewer
        let capture = captures.first { $0.shows(request.bounds) } ?? {
            let new = Capture(bounds: request.bounds, queue: queue) { [weak self] ended in self?.ended(ended) }
            captures.append(new)
            new.start()
            return new
        }()
        capture.add(viewer)
    }

    private func ended(_ capture: Capture) {
        captures.removeAll { $0 === capture }
        if isStopping, captures.isEmpty { exit(0) }
    }

    func stop() {
        // Neither a capture service that does not answer nor a queue that hangs must keep this process alive.
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.stopLimit) { exit(0) }
        queue.async {
            guard !self.isStopping else { return }
            self.isStopping = true
            guard !self.captures.isEmpty else { exit(0) }
            self.captures.forEach { $0.end() }
        }
    }
}
