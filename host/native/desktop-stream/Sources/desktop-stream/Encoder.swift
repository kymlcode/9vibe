import CoreMedia
import DesktopStreamCore
import Foundation
import VideoToolbox

/// One hardware encoder for one picture size. All calls come from the streamer's queue; finished pictures are handed to
/// `onPacket` on VideoToolbox's own thread, in order.
final class Encoder {
    struct Output {
        var isKey: Bool
        var parameterSets: [Data]
        var payload: Data
    }

    let codec: VideoCodec
    let width: Int
    let height: Int
    private let session: VTCompressionSession

    init(codec: VideoCodec, width: Int, height: Int, bitrate: Int, fps: Int) throws {
        self.codec = codec
        self.width = width
        self.height = height
        // Low-latency rate control: one picture in, one picture out, and the bitrate holds over a few frames instead of seconds.
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
        ]
        var made: VTCompressionSession?
        let type = codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: type,
                                                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                                compressionSessionOut: &made)
        guard status == noErr, let made else { throw StreamError.encoder("create \(codec.name) \(width)x\(height): \(status)") }
        session = made
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        // Key frames only when asked for: on a still screen a periodic one is a burst of bytes and a visible flicker.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: Int32.max))
        set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel,
            codec == .h264 ? kVTProfileLevel_H264_ConstrainedHigh_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2)
        tune(bitrate: bitrate, fps: fps)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    /// Waits until every picture handed in has been reported, so that the next encoder's pictures come after them.
    func drain() { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }

    private func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(session, key: key, value: value) }

    func tune(bitrate: Int, fps: Int) {
        set(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps))
        set(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
    }

    func encode(_ image: CVPixelBuffer, at time: CMTime, key: Bool, done: @escaping (Result<Output, Error>) -> Void) throws {
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let codec = self.codec
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid,
                                                     frameProperties: options, infoFlagsOut: nil) { status, flags, sample in
            if status == noErr, flags.contains(.frameDropped) { done(.failure(StreamError.dropped)); return }
            guard status == noErr, let sample else { done(.failure(StreamError.encoder("frame: \(status)"))); return }
            done(Result { try Self.output(of: sample, codec: codec) })
        }
        guard status == noErr else { throw StreamError.encoder("submit: \(status)") }
    }

    private static func output(of sample: CMSampleBuffer, codec: VideoCodec) throws -> Output {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { throw StreamError.encoder("no data") }
        var payload = Data(count: CMBlockBufferGetDataLength(block))
        let size = payload.count
        let copied = payload.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }
        guard copied == noErr else { throw StreamError.encoder("copy: \(copied)") }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !((attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        return Output(isKey: isKey, parameterSets: isKey ? try parameterSets(of: sample, codec: codec) : [], payload: payload)
    }

    private static func parameterSets(of sample: CMSampleBuffer, codec: VideoCodec) throws -> [Data] {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw StreamError.encoder("no format") }
        func one(_ index: Int) -> (data: Data?, count: Int) {
            var pointer: UnsafePointer<UInt8>?
            var size = 0, count = 0
            let status = codec == .h264
                ? CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                : CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let pointer else { return (nil, count) }
            return (Data(bytes: pointer, count: size), count)
        }
        let sets = (0..<max(one(0).count, 1)).compactMap { one($0).data }
        guard sets.count >= (codec == .h264 ? 2 : 3) else { throw StreamError.encoder("parameter sets: \(sets.count)") }
        return sets
    }
}
