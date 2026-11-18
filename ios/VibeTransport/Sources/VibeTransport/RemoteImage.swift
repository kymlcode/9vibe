import CoreGraphics
import Foundation
import ImageIO

/// A picture that came from the computer, decoded and shrunk to a size the phone can hold.
///
/// The bytes are untrusted: the decoder reads the declared size from the header first and refuses an absurd one, then asks
/// ImageIO for a bitmap no larger than `maxPixel` on its longest side (ImageIO downsamples while decoding, so a 40-megapixel
/// photo never exists in memory at full size). EXIF orientation is applied. An animated GIF yields its first frame.
public final class DecodedImage: @unchecked Sendable, Equatable {
    public let cgImage: CGImage
    /// Size of the picture as stored (before shrinking), in pixels.
    public let originalWidth: Int
    public let originalHeight: Int

    init(cgImage: CGImage, originalWidth: Int, originalHeight: Int) {
        self.cgImage = cgImage; self.originalWidth = originalWidth; self.originalHeight = originalHeight
    }

    public var width: Int { cgImage.width }
    public var height: Int { cgImage.height }
    public var wasShrunk: Bool { max(originalWidth, originalHeight) > max(width, height) }

    public static func == (a: DecodedImage, b: DecodedImage) -> Bool { a === b }
}

public enum RemoteImage {
    public enum DecodeError: Error, Equatable {
        /// ImageIO does not recognise the bytes (not a picture, a format this system lacks, or damaged).
        case unreadable
        /// The header declares more pixels than `maxPixelCount`: a decompression bomb or a huge scan.
        case tooManyPixels(width: Int, height: Int)
    }

    /// Longest side of the bitmap handed to the screen: 4096 x 4096 x 4 bytes is 64 MB at most, because `decode` makes
    /// sure the result is 8 bits per channel (ImageIO keeps a 16-bit PNG at 16 bits: twice that).
    public static let maxPixel = 4096
    /// What the header may declare (40 megapixels, a 7000 x 5700 photo; half of that for a source deeper than 8 bits). Measured on macOS ImageIO (docs/ios-app.md): the
    /// decode itself costs well above the size of the result, a 144 MP PNG peaked at ~330 MB of memory, which an iPhone
    /// does not give an app.
    public static let maxPixelCount = 40_000_000

    /// Synchronous: call it off the main thread for anything big (`decodeAsync`).
    public static func decode(_ data: Data, maxPixel: Int = RemoteImage.maxPixel, maxPixelCount: Int = RemoteImage.maxPixelCount) throws -> DecodedImage {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0
        else { throw DecodeError.unreadable }
        // A source deeper than 8 bits is decoded at its own depth before it is brought down (measured: a 36 MP 16-bit PNG
        // peaked at ~550 MB against ~290 MB for the 8-bit one), so it gets half the pixel allowance.
        let depth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? 8
        let allowed = depth > 8 ? maxPixelCount / 2 : maxPixelCount
        guard w <= allowed / h else { throw DecodeError.tooManyPixels(width: w, height: h) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw DecodeError.unreadable }
        guard let image = eightBit(decoded) else { throw DecodeError.unreadable }
        // With the orientation applied a rotated picture swaps its sides.
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapped = (5...8).contains(orientation)
        return DecodedImage(cgImage: image, originalWidth: swapped ? h : w, originalHeight: swapped ? w : h)
    }

    /// The same picture with 8 bits per channel (a 16-bit or float bitmap is two to four times the memory for nothing the
    /// screen can show). Already-8-bit images are returned as they are.
    static func eightBit(_ image: CGImage) -> CGImage? {
        guard image.bitsPerComponent > 8 else { return image }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    public static func decodeAsync(_ data: Data, maxPixel: Int = RemoteImage.maxPixel) async throws -> DecodedImage {
        try await Task.detached(priority: .userInitiated) { try decode(data, maxPixel: maxPixel) }.value
    }
}
