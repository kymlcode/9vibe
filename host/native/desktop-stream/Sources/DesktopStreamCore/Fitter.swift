import CoreVideo
import Foundation
import IOSurface
import VideoToolbox

/// A part of the display a viewer has enlarged (roadmap 1.7), as fractions of the display's width and height. It always has the
/// display's shape: as fractions that means `w == h`, so the picture keeps its size and the encoder is not made again.
public struct Region: Equatable, Sendable {
    public let x: Double, y: Double, w: Double, h: Double

    /// The smallest part a viewer gets: a tenth of the display's width.
    public static let minSize = 0.1

    /// What a viewer asked for, grown around its middle to the display's shape and at least `minSize`, moved inside the
    /// display. nil for the whole display, or for numbers that are no rectangle.
    public static func fitted(x: Double, y: Double, w: Double, h: Double) -> Region? {
        guard [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0 else { return nil }
        let size = min(max(w, h, minSize), 1)
        guard size < 0.999 else { return nil }
        let clamp = { (v: Double) in min(max(v, 0), 1 - size) }
        return Region(x: clamp(x + w / 2 - size / 2), y: clamp(y + h / 2 - size / 2), w: size, h: size)
    }

    /// `"x,y,w,h"` as the host sends it.
    public static func parse(_ text: String) -> Region? {
        let numbers = text.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 4 else { return nil }
        return fitted(x: numbers[0], y: numbers[1], w: numbers[2], h: numbers[3])
    }

    /// In the packet: each value in 1/65535 of the display.
    public var wire: [UInt16] { [x, y, w, h].map { UInt16(($0 * 65535).rounded()) } }

    /// The pixels of a picture of this size that it covers. Even numbers, as 4:2:0 pictures need.
    public func pixels(width: Int, height: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        func even(_ v: Double) -> Int { Int((v / 2).rounded()) * 2 }
        let w = max(min(even(self.w * Double(width)), width), 2), h = max(min(even(self.h * Double(height)), height), 2)
        return (min(even(x * Double(width)), width - w), min(even(y * Double(height)), height - h), w, h)
    }
}

public enum FitError: Error, CustomStringConvertible {
    case failed(String)
    public var description: String { if case .failed(let why) = self { return why }; return "" }
}

/// Makes a captured picture smaller, or cuts a region out of it and scales that to the size, on the GPU. The captured picture is
/// shared by all viewers of a display and stays untouched: the cut is described on a second buffer over the same memory.
public final class PictureFitter {
    public let width: Int
    public let height: Int
    private let session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    private var cropping = false

    public init(width: Int, height: Int) throws {
        self.width = width
        self.height = height
        var session: VTPixelTransferSession?
        let made = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        guard made == noErr, let session else { throw FitError.failed("shrink: \(made)") }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw FitError.failed("shrink pool: \(status)") }
        (self.session, self.pool) = (session, pool)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    /// The whole picture in this size, or only `region` of it.
    public func fit(_ image: CVPixelBuffer, region: Region? = nil) throws -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { throw FitError.failed("shrink: no buffer") }
        // The same colours on both sides, so that only the size changes.
        CVBufferPropagateAttachments(image, out)
        let source = try region.map { try Self.view(of: image, region: $0) } ?? image
        let crop = region != nil
        if crop != cropping {
            cropping = crop
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode,
                                 value: crop ? kVTScalingMode_CropSourceToCleanAperture : kVTScalingMode_Normal)
        }
        let status = VTPixelTransferSessionTransferImage(session, from: source, to: out)
        guard status == noErr else { throw FitError.failed("shrink: \(status)") }
        // What the encoder gets is the whole picture.
        CVBufferRemoveAttachment(out, kCVImageBufferCleanApertureKey)
        return out
    }

    /// A second buffer over the same memory, whose clean aperture is the region.
    private static func view(of image: CVPixelBuffer, region: Region) throws -> CVPixelBuffer {
        guard let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { throw FitError.failed("crop: no IOSurface") }
        var view: Unmanaged<CVPixelBuffer>?
        let status = CVPixelBufferCreateWithIOSurface(nil, surface, nil, &view)
        guard status == kCVReturnSuccess, let view = view?.takeRetainedValue() else { throw FitError.failed("crop: \(status)") }
        CVBufferPropagateAttachments(image, view)
        let (width, height) = (CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image))
        let part = region.pixels(width: width, height: height)
        // Counted from the middle of the picture, downwards.
        let aperture: [CFString: Any] = [
            kCVImageBufferCleanApertureWidthKey: part.width, kCVImageBufferCleanApertureHeightKey: part.height,
            kCVImageBufferCleanApertureHorizontalOffsetKey: Double(part.x) + Double(part.width) / 2 - Double(width) / 2,
            kCVImageBufferCleanApertureVerticalOffsetKey: Double(part.y) + Double(part.height) / 2 - Double(height) / 2,
        ]
        CVBufferSetAttachment(view, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldNotPropagate)
        return view
    }
}
