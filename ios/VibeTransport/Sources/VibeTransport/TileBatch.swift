import Foundation

/// One `tiles-bin-v2` frame from the computer's screen (shared/protocol.md section 11a):
///   u32 LE tileCount, f64 BIG-endian timestamp, then per tile seven u32 LE
///   (tileIndex, x, y, width, height, imageSize, hash) and `imageSize` bytes of WebP (macOS, Linux) or JPEG (Windows).
/// The mixed endianness is the real wire format. Everything here is host-controlled input, so every length is checked
/// against the data and a corrupt frame yields fewer tiles, never a crash.
public struct TileBatch: Equatable, Sendable {
    public struct Tile: Equatable, Sendable {
        public var index: Int
        /// Where the tile goes, in capture pixels of the screen (the size `screen-dimensions` announced).
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
        /// The host's change checksum for the tile (kept for `request-screen-with-hashes`).
        public var hash: UInt32
        /// The encoded image. It can be smaller than `width` x `height` (the host scales down on slow links): draw it
        /// stretched into the rect.
        public var image: Data
    }

    public enum ParseError: Error, Equatable {
        /// Shorter than the 12-byte frame header.
        case tooShort
        /// The timestamp is not a finite number: it cannot be acknowledged.
        case badTimestamp
        /// More tiles than any host sends; treated as garbage rather than allocating for it.
        case tooManyTiles(Int)
    }

    /// Exactly as sent (milliseconds since the epoch as a double). The ack must carry this value unchanged.
    public var timestamp: Double
    public var tiles: [Tile]
    /// Tiles the header promised that were not usable: cut off, over a size limit, or empty.
    public var skipped: Int

    public static let headerSize = 12
    public static let tileHeaderSize = 28
    /// A host sends at most a few dozen tiles per message (its chunk size is 8 to 32).
    public static let maxTiles = 1024
    public static let maxImageBytes = 2 * 1024 * 1024
    public static let maxTileEdge = 2048
    public static let maxOrigin = 65_536

    public static func parse(_ data: Data) throws -> TileBatch {
        guard data.count >= headerSize else { throw ParseError.tooShort }
        return try data.withUnsafeBytes { raw -> TileBatch in
            let declared = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
            let timestamp = Double(bitPattern: UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt64.self)))
            guard timestamp.isFinite else { throw ParseError.badTimestamp }
            guard declared <= maxTiles else { throw ParseError.tooManyTiles(declared) }

            var tiles: [Tile] = []
            var offset = headerSize
            var seen = 0
            while seen < declared {
                guard raw.count - offset >= tileHeaderSize else { break }          // cut off: nothing more can be read
                func field(_ i: Int) -> Int {
                    Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + i * 4, as: UInt32.self)))
                }
                let size = field(5)
                guard size <= raw.count - offset - tileHeaderSize else { break }   // the image runs past the end
                let (index, x, y, w, h) = (field(0), field(1), field(2), field(3), field(4))
                let hash = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 24, as: UInt32.self))
                let imageStart = offset + tileHeaderSize
                offset = imageStart + size
                seen += 1
                // Out-of-range tiles are skipped but the stream stays in step, because `size` was in bounds.
                guard size > 0, size <= maxImageBytes, w > 0, h > 0, w <= maxTileEdge, h <= maxTileEdge,
                      x <= maxOrigin, y <= maxOrigin else { continue }
                let image = Data(bytes: raw.baseAddress! + imageStart, count: size)
                tiles.append(Tile(index: index, x: x, y: y, width: w, height: h, hash: hash, image: image))
            }
            return TileBatch(timestamp: timestamp, tiles: tiles, skipped: declared - tiles.count)
        }
    }
}
