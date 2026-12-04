import CoreVideo
import VideoToolbox

/// Makes a captured picture smaller on the GPU, for a viewer that wants less than the one the display is captured for.
final class Shrinker {
    let width: Int
    let height: Int
    private let session: VTPixelTransferSession
    private let pool: CVPixelBufferPool

    init(width: Int, height: Int) throws {
        self.width = width
        self.height = height
        var session: VTPixelTransferSession?
        let made = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        guard made == noErr, let session else { throw StreamError.encoder("shrink: \(made)") }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw StreamError.encoder("shrink pool: \(status)") }
        (self.session, self.pool) = (session, pool)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    func shrink(_ image: CVPixelBuffer) throws -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { throw StreamError.encoder("shrink: no buffer") }
        // The same colours on both sides, so that only the size changes.
        CVBufferPropagateAttachments(image, out)
        let status = VTPixelTransferSessionTransferImage(session, from: image, to: out)
        guard status == noErr else { throw StreamError.encoder("shrink: \(status)") }
        return out
    }
}
