import CoreGraphics
import CoreMedia
import DesktopStreamCore
import Foundation
import ScreenCaptureKit

/// What was on the display, and when (ms since 1970).
struct Picture {
    var image: CVPixelBuffer
    var shownAt: Double
}

/// One display, captured once for everybody who watches it, in the largest size and rate one of them wants. It goes on for a
/// while after the last one left: whoever is back by then has a picture at once. Everything lives on the hub's queue.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private enum State { case starting, running, ended }

    private let bounds: CGRect
    private let queue: DispatchQueue
    private let onEnd: (Capture) -> Void
    private var state = State.starting
    private var display: SCDisplay?
    private var stream: SCStream?
    private var viewers: [Viewer] = []
    private var last: Picture?
    private var shape = Shape(width: 0, height: 0, fps: 0)
    /// Since when less than `shape` would do.
    private var lessSince: DispatchTime?
    private var timer: DispatchSourceTimer?
    private var leftAt = DispatchTime.now()
    /// The capture service calls at the frame rate, with "nothing changed" on a still screen. Silence means it is gone.
    private var lastCallAt = DispatchTime.now()
    /// `end()` came while the capture service was still starting: it can only end what runs.
    private var shouldEnd = false

    private static let silenceLimit = 5.0
    private static let lingerSeconds = 15.0
    private static let shrinkAfter = 4.0

    private struct Shape: Equatable { var width: Int, height: Int, fps: Int }

    init(bounds: CGRect, queue: DispatchQueue, onEnd: @escaping (Capture) -> Void) {
        self.bounds = bounds
        self.queue = queue
        self.onEnd = onEnd
    }

    /// Whether a viewer of this rectangle can join. A display that was moved or changed since is another one.
    func shows(_ wanted: CGRect) -> Bool {
        guard state != .ended, !shouldEnd, Self.isSame(bounds, wanted) else { return false }
        return display.map { Self.isSame(CGDisplayBounds($0.displayID), wanted) } ?? true
    }

    /// The same display has the same corner and size in both APIs; a point of rounding is allowed.
    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1.5 && abs(a.minY - b.minY) < 1.5 && abs(a.width - b.width) < 1.5 && abs(a.height - b.height) < 1.5
    }

    // MARK: viewers

    func add(_ viewer: Viewer) {
        viewers.append(viewer)
        viewer.capture = self
        guard state == .running else { return }
        viewer.started(nativeSize)
        reshape()
        if let last { viewer.join(last) }
    }

    func remove(_ viewer: Viewer) {
        viewers.removeAll { $0 === viewer }
        leftAt = .now()
        reshape()
    }

    /// The size a viewer of this scale wants. Encoders want even sizes.
    func size(for scale: Double) -> (width: Int, height: Int) {
        let native = nativeSize
        return (max(Int((Double(native.width) * scale).rounded()) & ~1, 64), max(Int((Double(native.height) * scale).rounded()) & ~1, 64))
    }

    private var nativeSize: (width: Int, height: Int) {
        guard let display else { return (0, 0) }
        guard let mode = CGDisplayCopyDisplayMode(display.displayID) else { return (display.width, display.height) }
        return (mode.pixelWidth, mode.pixelHeight)
    }

    /// Somebody wants more or less than before, or the display has another resolution. More happens at once. Less waits: a viewer
    /// starts small for a moment, and until then each one makes the picture smaller for itself.
    func reshape() {
        guard state == .running, let stream, let wanted = wantedShape, wanted != shape else { lessSince = nil; return }
        let full = size(for: 1)
        if wanted.width <= shape.width, wanted.height <= shape.height, wanted.fps <= shape.fps, shape.width <= full.width, shape.height <= full.height {
            guard let since = lessSince else { lessSince = .now(); return }
            guard Self.seconds(since: since) > Self.shrinkAfter else { return }
        }
        lessSince = nil
        shape = wanted
        stream.updateConfiguration(configuration(wanted)) { [weak self, queue] error in
            guard let error else { return }
            queue.async { self?.viewers.forEach { $0.warn("updateConfiguration: \(error.localizedDescription)") } }
        }
    }

    /// nil when nobody watches: then it stays as it is.
    private var wantedShape: Shape? {
        guard let scale = viewers.map(\.request.scale).max(), let fps = viewers.map(\.request.fps).max() else { return nil }
        let (width, height) = size(for: scale)
        return Shape(width: width, height: height, fps: fps)
    }

    private func configuration(_ shape: Shape) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = shape.width
        c.height = shape.height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(shape.fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        // With the 709 curve the two ends disagree about dark tones, and black comes out grey.
        c.colorSpaceName = CGColorSpace.sRGB
        c.queueDepth = 6
        // The viewer draws its own pointer the moment the finger moves; a pointer in the picture would trail behind it.
        c.showsCursor = false
        c.scalesToFit = true
        return c
    }

    // MARK: start and end

    func start() {
        Task {
            do {
                guard CGPreflightScreenCaptureAccess() else { throw StreamError.permission }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { Self.isSame(CGDisplayBounds($0.displayID), bounds) }) else {
                    throw StreamError.display("no display at \(bounds)")
                }
                guard let stream = try queue.sync(execute: { try self.prepare(display) }) else { return }
                try await stream.startCapture()
                queue.async { self.started() }
            } catch {
                queue.async { self.failed(code: (error as? StreamError)?.code ?? "capture", "\(error)") }
            }
        }
    }

    private func prepare(_ display: SCDisplay) throws -> SCStream? {
        guard !shouldEnd else { finish(); return nil }
        self.display = display
        let full = size(for: 1)
        shape = Shape(width: full.width, height: full.height, fps: wantedShape?.fps ?? 60)
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration(shape), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        return stream
    }

    private func started() {
        guard state == .starting else { return }
        state = .running
        if shouldEnd { return end() }
        lastCallAt = .now()
        leftAt = .now()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.look() }
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        self.timer = timer
        timer.resume()
        viewers.forEach { $0.started(nativeSize) }
        reshape()
        // The first picture may have been there before somebody who joined since.
        if let last { viewers.forEach { $0.join(last) } }
    }

    private func look() {
        if viewers.isEmpty, Self.seconds(since: leftAt) > Self.lingerSeconds { return end() }
        guard let display, CGDisplayIsAsleep(display.displayID) == 0 else { lastCallAt = .now(); return }
        let silent = Self.seconds(since: lastCallAt)
        if silent > Self.silenceLimit { return failed(code: "capture", "no call from the capture service for \(Int(silent)) s") }
        reshape()
    }

    func end() {
        guard state != .ended else { return }
        shouldEnd = true
        guard state == .running, let stream else { return }
        state = .ended
        timer?.cancel()
        last = nil
        stream.stopCapture { [self] _ in queue.async { self.finish() } }
    }

    private func finish() {
        state = .ended
        onEnd(self)
    }

    /// Its viewers are told and gone; the host opens them again when it wants to.
    private func failed(code: String, _ message: String) {
        guard state != .ended else { return }
        state = .ended
        timer?.cancel()
        last = nil
        let told = viewers
        viewers = []
        told.forEach { $0.fail(code: code, message) }
        guard let stream else { return finish() }
        // One that failed by itself answers at once with an error.
        stream.stopCapture { [self] _ in queue.async { self.finish() } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // "Stop sharing" in the menu bar is a decision of the person at this computer; everything else may pass.
        let code = (error as? SCStreamError)?.code == .userStopped ? "user-stopped" : "capture"
        queue.async { self.failed(code: code, error.localizedDescription) }
    }

    // MARK: pictures

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        lastCallAt = .now()
        guard type == .screen, state != .ended, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let nowMach = mach_absolute_time()
        let shownMach = (info[.displayTime] as? UInt64) ?? nowMach
        let ageMs = shownMach < nowMach ? Self.milliseconds(nowMach - shownMach) : 0
        let picture = Picture(image: image, shownAt: Date().timeIntervalSince1970 * 1000 - ageMs)
        last = picture
        viewers.forEach { $0.show(picture, ageMs: ageMs) }
    }

    private static func seconds(since t: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1_000_000_000 }

    private static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()

    private static func milliseconds(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
    }
}
