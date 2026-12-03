import CoreGraphics
import CoreMedia
import DesktopStreamCore
import Foundation
import ScreenCaptureKit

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

    /// What the host decides on (it falls back to image tiles for every one of these).
    var code: String {
        switch self {
        case .permission: "permission"
        case .display: "display"
        case .encoder, .dropped: "encoder"
        }
    }
}

struct Options {
    /// The display's rectangle in the global desktop space, in points: how the host and this process name a display.
    var bounds: CGRect
    var codec: VideoCodec
    var bitrate: Int
    var scale: Double
    var fps: Int
    var credits: Int
}

/// Captures one display, encodes what changed and writes packets. Everything mutable lives on `queue`.
final class Streamer: NSObject, SCStreamOutput, SCStreamDelegate {
    private let output: OutputPipe
    private let queue = DispatchQueue(label: "desktop-stream", qos: .userInteractive)
    private var options: Options
    private var display: SCDisplay?
    private var stream: SCStream?
    private var encoder: Encoder?
    private var gate: FrameGate
    /// Counts the pictures that really went out; only the encoder's callback touches it.
    private var sequence: UInt32 = 0
    private var needsKey = true
    private var lastImage: CVPixelBuffer?
    private var lastShownAt: Double = 0                        // ms since 1970
    private var lastPresentation = CMTime.zero
    private var idleTimer: DispatchSourceTimer?
    private var watchTimer: DispatchSourceTimer?
    /// The capture service calls at the frame rate, with "nothing changed" on a still screen. Silence means it is gone.
    private var lastCallAt = DispatchTime.now()
    private var failedInARow = 0
    private var stopped = false
    private var stats = Stats()

    /// A picture is encoded again this long after the last change, and then at this interval, to sharpen it.
    private static let refineAfter = 0.12
    private static let silenceLimit = 5.0
    private static let encodeFailureLimit = 5

    private struct Stats {
        var since = DispatchTime.now().uptimeNanoseconds
        var captured = 0, encoded = 0, held = 0, refined = 0, dropped = 0, bytes = 0
        var encodeMs = 0.0, captureMs = 0.0
    }

    init(options: Options, output: OutputPipe) {
        self.options = options
        self.output = output
        gate = FrameGate(credits: options.credits)
    }

    // MARK: start and stop

    func start() async throws {
        guard CGPreflightScreenCaptureAccess() else { throw StreamError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let wanted = options.bounds
        // The same display has the same corner and size in both APIs; a point of rounding is allowed.
        guard let display = content.displays.first(where: {
            let b = CGDisplayBounds($0.displayID)
            return abs(b.minX - wanted.minX) < 1.5 && abs(b.minY - wanted.minY) < 1.5
                && abs(b.width - wanted.width) < 1.5 && abs(b.height - wanted.height) < 1.5
        }) else { throw StreamError.display("no display at \(wanted)") }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration(for: display), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        queue.sync {
            self.display = display
            self.stream = stream
        }
        try await stream.startCapture()
        queue.async { self.startTimer() }
        let size = nativeSize(of: display)
        output.event(["event": "started", "codec": options.codec.name, "nativeWidth": size.width, "nativeHeight": size.height])
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.idleTimer?.cancel()
            self.watchTimer?.cancel()
            self.stream?.stopCapture { _ in exit(0) }
            // A capture service that does not answer must not keep this process alive.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { exit(0) }
        }
    }

    private func nativeSize(of display: SCDisplay) -> (width: Int, height: Int) {
        guard let mode = CGDisplayCopyDisplayMode(display.displayID) else { return (display.width, display.height) }
        return (mode.pixelWidth, mode.pixelHeight)
    }

    private func configuration(for display: SCDisplay) -> SCStreamConfiguration {
        let native = nativeSize(of: display)
        let c = SCStreamConfiguration()
        // Encoders want even sizes.
        c.width = max(Int((Double(native.width) * options.scale).rounded()) & ~1, 64)
        c.height = max(Int((Double(native.height) * options.scale).rounded()) & ~1, 64)
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.itur_709
        c.queueDepth = 6
        // The viewer draws its own pointer the moment the finger moves; a pointer in the picture would trail behind it.
        c.showsCursor = false
        c.scalesToFit = true
        return c
    }

    // MARK: commands

    func handle(_ command: Command) {
        queue.async {
            guard !self.stopped else { return }
            switch command {
            case .credit(let n):
                if self.gate.credited(n) { self.encodeLast(refinement: false) }
            case .key:
                self.needsKey = true
                if self.lastImage != nil, self.gate.keyRequested() { self.encodeLast(refinement: false) }
            case .tune(let bitrate, let scale, let fps):
                self.tune(bitrate: bitrate, scale: scale, fps: fps)
            case .stop:
                self.stop()
            }
        }
    }

    private func tune(bitrate: Int?, scale: Double?, fps: Int?) {
        let before = options
        if let bitrate { options.bitrate = bitrate }
        if let scale { options.scale = scale }
        if let fps { options.fps = fps }
        if options.bitrate != before.bitrate || options.fps != before.fps { encoder?.tune(bitrate: options.bitrate, fps: options.fps) }
        guard options.scale != before.scale || options.fps != before.fps, let stream, let display else { return }
        stream.updateConfiguration(configuration(for: display)) { [output] error in
            if let error { output.event(["event": "warning", "message": "updateConfiguration: \(error.localizedDescription)"]) }
        }
    }

    // MARK: capture

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        lastCallAt = .now()
        guard type == .screen, !stopped, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let nowMach = mach_absolute_time()
        let shownMach = (info[.displayTime] as? UInt64) ?? nowMach
        let ageMs = shownMach < nowMach ? Self.milliseconds(nowMach - shownMach) : 0
        lastImage = image
        lastShownAt = Date().timeIntervalSince1970 * 1000 - ageMs
        stats.captured += 1
        stats.captureMs += ageMs
        switch gate.captured() {
        case .encode: encodeLast(refinement: false)
        case .hold: stats.held += 1
        }
        restartIdleTimer()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // "Stop sharing" in the menu bar is a decision of the person at this computer; everything else may pass.
        captureEnded(code: (error as? SCStreamError)?.code == .userStopped ? "user-stopped" : "capture", error.localizedDescription)
    }

    private func captureEnded(code: String, _ message: String) {
        output.event(["event": "error", "code": code, "message": message])
        output.finish { exit(4) }
    }

    private func watch() {
        guard let display, CGDisplayIsAsleep(display.displayID) == 0 else { lastCallAt = .now(); return }
        let silent = Double(DispatchTime.now().uptimeNanoseconds - lastCallAt.uptimeNanoseconds) / 1_000_000_000
        if silent > Self.silenceLimit { captureEnded(code: "capture", "no call from the capture service for \(Int(silent)) s") }
    }

    private static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()

    private static func milliseconds(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
    }

    // MARK: encode

    private func encodeLast(refinement: Bool) {
        guard let image = lastImage else { return }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        do {
            if encoder == nil || encoder!.width != width || encoder!.height != height {
                encoder?.drain()
                encoder = try Encoder(codec: options.codec, width: width, height: height, bitrate: options.bitrate, fps: options.fps)
                needsKey = true
            }
            var time = CMClockGetTime(CMClockGetHostTimeClock())
            if time <= lastPresentation { time = lastPresentation + CMTime(value: 1, timescale: 1_000_000) }
            lastPresentation = time
            let key = needsKey
            needsKey = false
            let (shownAt, codec) = (lastShownAt, options.codec)
            let began = DispatchTime.now().uptimeNanoseconds
            try encoder!.encode(image, at: time, key: key) { [weak self] result in
                let encodeMs = Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
                self?.finish(result, askedKey: key, shownAt: shownAt, refinement: refinement, width: width, height: height, codec: codec, encodeMs: encodeMs)
            }
        } catch {
            fail(error)
        }
    }

    private func finish(_ result: Result<Encoder.Output, Error>, askedKey: Bool, shownAt: Double, refinement: Bool, width: Int,
                        height: Int, codec: VideoCodec, encodeMs: Double) {
        switch result {
        case .success(let picture):
            sequence &+= 1
            let delay = refinement ? encodeMs : max(Date().timeIntervalSince1970 * 1000 - shownAt, 0)
            let packet = VideoPacket(codec: codec, isKey: picture.isKey, isRefinement: refinement, sequence: sequence, timestamp: shownAt,
                                     width: UInt16(clamping: width), height: UInt16(clamping: height),
                                     hostDelay: UInt16(clamping: Int((delay * 10).rounded())),
                                     parameterSets: picture.parameterSets, payload: picture.payload)
            output.video(packet)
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
                self.queue.asyncAfter(deadline: .now() + 1 / Double(self.options.fps)) {
                    if !self.stopped, self.gate.credited(0) { self.encodeLast(refinement: false) }
                }
            }
        case .failure(let error):
            output.event(["event": "warning", "message": "\(error)"])
            queue.async {
                self.failedInARow += 1
                if self.failedInARow >= Self.encodeFailureLimit { return self.fail(error) }
                // A broken session does not recover; the next picture gets a new one and starts over with a key frame.
                self.encoder = nil
                self.needsKey = true
                self.gate.encodeSkipped()
            }
        }
    }

    private func fail(_ error: Error) {
        output.event(["event": "error", "code": (error as? StreamError)?.code ?? "encoder", "message": "\(error)"])
        output.finish { exit(5) }
    }

    // MARK: sharpening and statistics

    private func startTimer() {
        guard !stopped, idleTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.idleTick() }
        idleTimer = timer
        restartIdleTimer()
        timer.resume()
        let watch = DispatchSource.makeTimerSource(queue: queue)
        watch.setEventHandler { [weak self] in self?.watch() }
        watch.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        watchTimer = watch
        lastCallAt = .now()
        watch.resume()
    }

    private func restartIdleTimer() {
        idleTimer?.schedule(deadline: .now() + Self.refineAfter, repeating: Self.refineAfter, leeway: .milliseconds(10))
    }

    private func idleTick() {
        if lastImage != nil, gate.idle() { encodeLast(refinement: true) }
        reportStats()
    }

    private func reportStats() {
        let now = DispatchTime.now().uptimeNanoseconds
        let seconds = Double(now - stats.since) / 1_000_000_000
        guard seconds >= 2, stats.captured + stats.encoded > 0 else { return }
        func mean(_ total: Double, _ n: Int) -> Double { n > 0 ? (total / Double(n) * 10).rounded() / 10 : 0 }
        output.event(["event": "stats", "seconds": (seconds * 10).rounded() / 10, "captured": stats.captured, "encoded": stats.encoded,
                      "held": stats.held, "dropped": stats.dropped, "refined": stats.refined, "bytes": stats.bytes,
                      "captureMs": mean(stats.captureMs, stats.captured), "encodeMs": mean(stats.encodeMs, stats.encoded)])
        stats = Stats()
    }
}
