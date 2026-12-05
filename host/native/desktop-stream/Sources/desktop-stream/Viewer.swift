import CoreMedia
import DesktopStreamCore
import Foundation

/// One viewer's picture: its own size, rate, bitrate, credit and encoder. Everything lives on the hub's queue.
final class Viewer {
    let id: UInt32
    private(set) var request: Request
    weak var capture: Capture?
    private let queue: DispatchQueue
    private let output: OutputPipe
    private let onGone: () -> Void
    private var encoder: Encoder?
    private var shrinker: Shrinker?
    /// The part of the display this viewer enlarged, nil for all of it.
    private var region: Region?
    private var gate: FrameGate
    private var pacer = FramePacer()
    /// Counts the pictures that really went out; only the encoder's callback touches it.
    private var sequence: UInt32 = 0
    private var needsKey = true
    private var current: Picture?
    private var lastPresentation = CMTime.zero
    private var idleTimer: DispatchSourceTimer?
    private var failedInARow = 0
    private var isGone = false
    private var stats = Stats()

    /// A picture is encoded again this long after the last change, and then at this interval, to sharpen it.
    private static let refineAfter = 0.12
    private static let encodeFailureLimit = 5

    private struct Stats {
        var since = DispatchTime.now().uptimeNanoseconds
        var captured = 0, encoded = 0, held = 0, refined = 0, dropped = 0, bytes = 0
        var encodeMs = 0.0, captureMs = 0.0
    }

    init(id: UInt32, request: Request, queue: DispatchQueue, output: OutputPipe, onGone: @escaping () -> Void) {
        self.id = id
        self.request = request
        self.queue = queue
        self.output = output
        self.onGone = onGone
        gate = FrameGate(credits: request.credits)
    }

    // MARK: from the capture

    func started(_ native: (width: Int, height: Int)) {
        guard !isGone, idleTimer == nil else { return }
        output.event(["event": "started", "codec": request.codec.name, "nativeWidth": native.width, "nativeHeight": native.height], to: id)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.idleTick() }
        idleTimer = timer
        restartIdleTimer()
        timer.resume()
    }

    /// The display was being captured already: what it shows now, without waiting for a change.
    func join(_ picture: Picture) {
        guard !isGone, current == nil else { return }
        current = picture
        if gate.keyRequested() { encode(refinement: false) }
    }

    func show(_ picture: Picture, ageMs: Double) {
        guard !isGone else { return }
        current = picture
        stats.captured += 1
        stats.captureMs += ageMs
        switch pacer.captured(at: picture.shownAt, fps: request.fps) {
        case .now: take()
        case .covered: break
        case .wait(let ms, let number):
            queue.asyncAfter(deadline: .now() + ms / 1000) { [weak self] in
                guard let self, !self.isGone, self.pacer.isDue(number, fps: self.request.fps) else { return }
                self.take()
            }
        }
    }

    private func take() {
        switch gate.captured() {
        case .encode: encode(refinement: false)
        case .hold: stats.held += 1
        }
        restartIdleTimer()
    }

    func warn(_ message: String) { output.event(["event": "warning", "message": message], to: id) }

    func fail(code: String, _ message: String) {
        guard !isGone else { return }
        output.event(["event": "error", "code": code, "message": message], to: id)
        leave()
        onGone()
    }

    func leave() {
        guard !isGone else { return }
        isGone = true
        idleTimer?.cancel()
        current = nil
        encoder = nil
        capture?.remove(self)
    }

    // MARK: from the host

    func handle(_ command: Command) {
        guard !isGone else { return }
        switch command {
        case .credit(let n):
            if gate.credited(n) { encode(refinement: false) }
        case .key:
            needsKey = true
            if current != nil, gate.keyRequested() { encode(refinement: false) }
        case .tune(let bitrate, let scale, let fps):
            let before = request
            if let bitrate { request.bitrate = bitrate }
            if let scale { request.scale = scale }
            if let fps { request.fps = fps }
            if request.bitrate != before.bitrate || request.fps != before.fps { encoder?.tune(bitrate: request.bitrate, fps: request.fps) }
            if request.scale != before.scale || request.fps != before.fps { capture?.reshape() }
            // A still screen brings no new picture by itself, and what is shown was made for less.
            if request.bitrate > before.bitrate { gate.sharpen() }
            if request.scale > before.scale, current != nil, gate.keyRequested() { encode(refinement: false) }
        case .region(let region):
            guard region != self.region else { return }
            self.region = region
            // The same size of picture, but other content: a new start for the viewer, which places it by the packet.
            needsKey = true
            capture?.reshape()
            if current != nil, gate.keyRequested() { encode(refinement: false) }
        case .open, .close, .ping, .hit, .typing, .windows, .show: break
        }
    }

    // MARK: encode

    /// Of the display's pixels, what the capture must have for this viewer: more while it looks at a region.
    var captureScale: Double { min(request.scale / min(region?.w ?? 1, region?.h ?? 1), 1) }

    /// The capture may be larger than this viewer wants, for the sake of another or until it has changed. Smaller is taken as it
    /// is. A region is cut out and scaled to the size the whole display would have.
    private func fitted(_ image: CVPixelBuffer, region: Region?) throws -> CVPixelBuffer {
        guard let capture else { return image }
        let wanted = capture.size(for: request.scale)
        guard region != nil || CVPixelBufferGetWidth(image) > wanted.width else { shrinker = nil; return image }
        if shrinker == nil || shrinker!.width != wanted.width || shrinker!.height != wanted.height {
            shrinker = try Shrinker(width: wanted.width, height: wanted.height)
        }
        return try shrinker!.shrink(image, region: region)
    }

    private func encode(refinement: Bool) {
        guard let picture = current else { return }
        let region = self.region
        do {
            let image = try fitted(picture.image, region: region)
            let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
            if encoder == nil || encoder!.width != width || encoder!.height != height {
                encoder?.drain()
                encoder = try Encoder(codec: request.codec, width: width, height: height, bitrate: request.bitrate, fps: request.fps)
                needsKey = true
            }
            var time = CMClockGetTime(CMClockGetHostTimeClock())
            if time <= lastPresentation { time = lastPresentation + CMTime(value: 1, timescale: 1_000_000) }
            lastPresentation = time
            let key = needsKey
            needsKey = false
            let (shownAt, codec) = (picture.shownAt, request.codec)
            let began = DispatchTime.now().uptimeNanoseconds
            try encoder!.encode(image, at: time, key: key) { [weak self] result in
                let encodeMs = Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
                self?.finish(result, askedKey: key, shownAt: shownAt, refinement: refinement, width: width, height: height, codec: codec,
                             region: region, encodeMs: encodeMs)
            }
        } catch {
            fail(code: (error as? StreamError)?.code ?? "encoder", "\(error)")
        }
    }

    private func finish(_ result: Result<Encoder.Output, Error>, askedKey: Bool, shownAt: Double, refinement: Bool, width: Int,
                        height: Int, codec: VideoCodec, region: Region?, encodeMs: Double) {
        switch result {
        case .success(let picture):
            sequence &+= 1
            let delay = refinement ? encodeMs : max(Date().timeIntervalSince1970 * 1000 - shownAt, 0)
            let packet = VideoPacket(codec: codec, isKey: picture.isKey, isRefinement: refinement, sequence: sequence, timestamp: shownAt,
                                     width: UInt16(clamping: width), height: UInt16(clamping: height),
                                     hostDelay: UInt16(clamping: Int((delay * 10).rounded())),
                                     parameterSets: picture.parameterSets, payload: picture.payload, region: region)
            output.video(packet, to: id)
            queue.async {
                self.failedInARow = 0
                self.stats.encoded += 1
                self.stats.encodeMs += encodeMs
                self.stats.bytes += picture.payload.count
                if refinement { self.stats.refined += 1 }
            }
        case .failure(StreamError.dropped):
            queue.async {
                self.stats.dropped += 1
                if askedKey { self.needsKey = true }
                self.gate.encodeSkipped()
                // Once more in a moment, unless a newer picture comes first: the last state of the screen must arrive.
                self.queue.asyncAfter(deadline: .now() + 1 / Double(self.request.fps)) {
                    if !self.isGone, self.gate.credited(0) { self.encode(refinement: false) }
                }
            }
        case .failure(let error):
            queue.async {
                guard !self.isGone else { return }
                self.warn("\(error)")
                self.failedInARow += 1
                if self.failedInARow >= Self.encodeFailureLimit {
                    return self.fail(code: (error as? StreamError)?.code ?? "encoder", "\(error)")
                }
                // A broken session does not recover; the next picture gets a new one and starts over with a key frame.
                self.encoder = nil
                self.needsKey = true
                self.gate.encodeSkipped()
            }
        }
    }

    // MARK: sharpening and statistics

    private func restartIdleTimer() {
        idleTimer?.schedule(deadline: .now() + Self.refineAfter, repeating: Self.refineAfter, leeway: .milliseconds(10))
    }

    private func idleTick() {
        guard !isGone else { return }
        if current != nil, gate.idle() { encode(refinement: true) }
        reportStats()
    }

    private func reportStats() {
        let now = DispatchTime.now().uptimeNanoseconds
        let seconds = Double(now - stats.since) / 1_000_000_000
        guard seconds >= 2, stats.captured + stats.encoded > 0 else { return }
        func mean(_ total: Double, _ n: Int) -> Double { n > 0 ? (total / Double(n) * 10).rounded() / 10 : 0 }
        output.event(["event": "stats", "seconds": (seconds * 10).rounded() / 10, "captured": stats.captured, "encoded": stats.encoded,
                      "held": stats.held, "dropped": stats.dropped, "refined": stats.refined, "bytes": stats.bytes,
                      "captureMs": mean(stats.captureMs, stats.captured), "encodeMs": mean(stats.encodeMs, stats.encoded)], to: id)
        stats = Stats()
    }
}
