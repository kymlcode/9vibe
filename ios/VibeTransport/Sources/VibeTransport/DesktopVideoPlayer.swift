import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

/// Decodes the computer's screen in hardware and shows it. Works on its own queue and hands finished pictures straight to
/// the layers, so a busy main thread does not delay them.
///
/// The order of pictures and whether one can be decoded at all (a gap, a missing key frame) is decided by
/// `RemoteDesktopSession`; everything that arrives here is meant to be decoded.
public final class DesktopVideoPlayer: @unchecked Sendable {
    public struct Shown: Sendable {
        public var sequence: UInt32
        public var decodeMs: Double
        /// The part of the display this picture shows, nil for all of it.
        public var region: DesktopVideoPacket.Region? = nil
    }

    /// What this device decodes in hardware, best first. Empty when it decodes neither: then the host sends image tiles.
    public static let codecs: [DesktopVideoPacket.Codec] = {
        #if targetEnvironment(simulator)
        // The simulator reports none and decodes both, slowly: good enough to look at the picture.
        return [.hevc, .h264]
        #else
        var found: [DesktopVideoPacket.Codec] = []
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) { found.append(.hevc) }
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) { found.append(.h264) }
        return found
        #endif
    }()

    /// A picture was decoded and given to the layers. Called on the decoding queue, in order.
    public var onShown: (@Sendable (Shown) -> Void)?
    /// A picture could not be decoded; the ones after it are skipped (and reported here too) until a key frame. Same queue.
    public var onFailed: (@Sendable (_ sequence: UInt32) -> Void)?

    private let queue = DispatchQueue(label: "cc.9vibe.desktop.video", qos: .userInteractive)
    private let layers = NSHashTable<AVSampleBufferDisplayLayer>.weakObjects()
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var lastPicture: CVPixelBuffer?
    private var broken = true

    public init() {}

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// A new layer that shows the stream from now on, starting with the last picture. The player does not keep it alive.
    @MainActor
    public func makeLayer() -> AVSampleBufferDisplayLayer {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resize
        layer.isOpaque = true
        queue.async { [self, weak layer] in
            guard let layer else { return }
            layers.add(layer)
            if let lastPicture { Self.show(lastPicture, on: layer) }
        }
        return layer
    }

    /// The last picture, for tests and for a still image of the screen.
    public func picture(_ completion: @escaping @Sendable (CVPixelBuffer?) -> Void) {
        queue.async { [self] in completion(lastPicture) }
    }

    /// The last picture as an image, after everything played before this call and before anything played after it.
    public func still(_ completion: @escaping @Sendable (CGImage?) -> Void) {
        queue.async { [self] in
            var image: CGImage?
            if let lastPicture { VTCreateCGImageFromCVPixelBuffer(lastPicture, options: nil, imageOut: &image) }
            completion(image)
        }
    }

    public func play(_ packet: DesktopVideoPacket) {
        queue.async { [self] in decode(packet) }
    }

    /// Forget the picture: what comes next belongs to another screen.
    public func reset() {
        queue.async { [self] in
            lastPicture = nil
            broken = true
            for layer in layers.allObjects { layer.flushAndRemoveImage() }
        }
    }

    // MARK: decoding queue

    private func decode(_ packet: DesktopVideoPacket) {
        let began = DispatchTime.now().uptimeNanoseconds
        do {
            let picture = try picture(of: packet)
            broken = false
            lastPicture = picture
            for layer in layers.allObjects { Self.show(picture, on: layer) }
            onShown?(Shown(sequence: packet.sequence, decodeMs: Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000,
                           region: packet.region))
        } catch {
            broken = true
            endSession()
            onFailed?(packet.sequence)
        }
    }

    private func picture(of packet: DesktopVideoPacket) throws -> CVPixelBuffer {
        guard packet.isKey else {
            if broken { throw Failure.needsKey }
            return try decodeNow(packet)
        }
        let reused = session != nil
        do {
            try prepare(for: packet)
            return try decodeNow(packet)
        } catch where reused {
            // The system takes a session away while the app is in the background; a key frame needs nothing from the old one.
            endSession()
            try prepare(for: packet)
            return try decodeNow(packet)
        }
    }

    private func endSession() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    private enum Failure: Error { case needsKey, format(OSStatus), session(OSStatus), sample(OSStatus), decode(OSStatus) }

    private func prepare(for packet: DesktopVideoPacket) throws {
        if session != nil, packet.parameterSets == parameterSets { return }
        let format = try Self.format(of: packet)
        self.format = format
        parameterSets = packet.parameterSets
        if let session {
            if VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) { return }
            endSession()
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var made: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                  imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                                                  decompressionSessionOut: &made)
        guard status == noErr, let made else { throw Failure.session(status) }
        VTSessionSetProperty(made, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = made
    }

    private static func format(of packet: DesktopVideoPacket) throws -> CMVideoFormatDescription {
        // One block of memory that outlives the call, because the API takes an array of pointers.
        let joined = packet.parameterSets.reduce(into: Data()) { $0.append($1) }
        let sizes = packet.parameterSets.map(\.count)
        var made: CMVideoFormatDescription?
        let status: OSStatus = joined.withUnsafeBytes { raw in
            var offset = 0
            let pointers = sizes.map { size -> UnsafePointer<UInt8> in
                defer { offset += size }
                return raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            }
            return packet.codec == .h264
                ? CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sizes.count, parameterSetPointers: pointers,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &made)
                : CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sizes.count, parameterSetPointers: pointers,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &made)
        }
        guard status == noErr, let made else { throw Failure.format(status) }
        return made
    }

    private func decodeNow(_ packet: DesktopVideoPacket) throws -> CVPixelBuffer {
        guard let session, let format else { throw Failure.needsKey }
        var block: CMBlockBuffer?
        let size = packet.payload.count
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                                        offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw Failure.sample(status) }
        status = packet.payload.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }
        guard status == noErr else { throw Failure.sample(status) }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(packet.sequence), timescale: 1000), decodeTimeStamp: .invalid)
        var sampleSize = size
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                           sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Failure.sample(status) }
        // No asynchronous flag: the picture is there when the call returns, which is what keeps the order simple.
        nonisolated(unsafe) var result: (OSStatus, CVPixelBuffer?) = (noErr, nil)
        status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            result = (status, image)
        }
        guard status == noErr else { throw Failure.decode(status) }
        guard result.0 == noErr, let picture = result.1 else { throw Failure.decode(result.0) }
        return picture
    }

    private static func show(_ picture: CVPixelBuffer, on layer: AVSampleBufferDisplayLayer) {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format) == noErr, let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        let renderer = layer.sampleBufferRenderer
        // Back from the background the layer refuses pictures until it is flushed.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(sample)
    }
}
