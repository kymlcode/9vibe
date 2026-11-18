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

    /// Longest side of the bitmap handed to the screen: 4096 x 4096 x 4 bytes is 64 MB at most.
    public static let maxPixel = 4096
    /// What the header may declare (150 megapixels): beyond that even a downsampling decode can take too long or too much.
    public static let maxPixelCount = 150_000_000

    /// Synchronous: call it off the main thread for anything big (`decodeAsync`).
    public static func decode(_ data: Data, maxPixel: Int = RemoteImage.maxPixel, maxPixelCount: Int = RemoteImage.maxPixelCount) throws -> DecodedImage {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0
        else { throw DecodeError.unreadable }
        guard w <= maxPixelCount / h else { throw DecodeError.tooManyPixels(width: w, height: h) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw DecodeError.unreadable }
        // With the orientation applied a rotated picture swaps its sides.
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapped = (5...8).contains(orientation)
        return DecodedImage(cgImage: image, originalWidth: swapped ? h : w, originalHeight: swapped ? w : h)
    }

    public static func decodeAsync(_ data: Data, maxPixel: Int = RemoteImage.maxPixel) async throws -> DecodedImage {
        try await Task.detached(priority: .userInitiated) { try decode(data, maxPixel: maxPixel) }.value
    }
}
