import Foundation
import ImageIO

/// What may be decoded from a screen tile. The bytes come from the computer (or from whoever sits on the path to it), and
/// ImageIO decodes whatever it is given at its declared size: a 420 KB PNG that declares 12000 x 12000 took 576 MB. A host
/// only sends WebP (macOS, Linux) or JPEG (Windows), never larger than the rectangle the tile is announced for, so
/// everything else is refused BEFORE it is decoded: the format by its first bytes, the size by the header alone.
public enum TileImageGuard {
    public enum Verdict: Equatable, Sendable {
        /// Fine to decode; the encoded size (at most the rectangle).
        case ok(width: Int, height: Int)
        case unsupportedFormat
        case unreadable
        /// The header declares a picture larger than the tile it is meant for, or more pixels than any tile has.
        case tooLarge
    }

    /// Pixels per tile after decoding: no tile is wider than `TileBatch.maxTileEdge`.
    public static let maxTilePixels = TileBatch.maxTileEdge * TileBatch.maxTileEdge
    /// Pixels in all the tiles of one message. A host sends at most 32 tiles of a few hundred pixels per side.
    public static let maxBatchPixels = 16_000_000
    /// The host scales a tile down and rounds, never up.
    public static let sizeTolerance = 2

    public static func isJPEG(_ d: Data) -> Bool {
        d.count >= 3 && d[d.startIndex] == 0xFF && d[d.startIndex + 1] == 0xD8 && d[d.startIndex + 2] == 0xFF
    }

    public static func isWebP(_ d: Data) -> Bool {
        guard d.count >= 12 else { return false }
        let s = d.startIndex
        return d[s] == 0x52 && d[s + 1] == 0x49 && d[s + 2] == 0x46 && d[s + 3] == 0x46        // "RIFF"
            && d[s + 8] == 0x57 && d[s + 9] == 0x45 && d[s + 10] == 0x42 && d[s + 11] == 0x50   // "WEBP"
    }

    /// Reads the declared size from the header (no pixels are decoded).
    public static func inspect(_ image: Data, rectWidth: Int, rectHeight: Int) -> Verdict {
        guard isJPEG(image) || isWebP(image) else { return .unsupportedFormat }
        guard let source = CGImageSourceCreateWithData(image as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return .unreadable }
        guard w <= rectWidth + sizeTolerance, h <= rectHeight + sizeTolerance, w <= TileBatch.maxTileEdge, h <= TileBatch.maxTileEdge,
              w * h <= maxTilePixels else { return .tooLarge }
        return .ok(width: w, height: h)
    }

    /// The tiles of a message that may be decoded, with a cap on the total decoded pixels. The rest are dropped.
    public static func admit(_ tiles: [TileBatch.Tile], maxBatchPixels: Int = TileImageGuard.maxBatchPixels) -> [TileBatch.Tile] {
        var total = 0
        var admitted: [TileBatch.Tile] = []
        for tile in tiles {
            guard case .ok(let w, let h) = inspect(tile.image, rectWidth: tile.width, rectHeight: tile.height) else { continue }
            guard total + w * h <= maxBatchPixels else { continue }
            total += w * h
            admitted.append(tile)
        }
        return admitted
    }
}
