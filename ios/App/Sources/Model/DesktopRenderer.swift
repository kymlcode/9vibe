import CoreGraphics
import Foundation
import ImageIO
import VibeTransport

/// The computer's screen as one persistent bitmap. Tiles arrive as small WebP or JPEG images placed at pixel rectangles;
/// they are decoded and drawn here, on a background queue, and the view only ever receives finished snapshots.
///
/// The bitmap is capped (`maxPixels`, 4 bytes each): a screen larger than that is kept at a smaller scale and the tile
/// rectangles are scaled with it. Everything about the bitmap lives on `queue`; `dirty` and `newest` are shared and
/// guarded by `lock`.
final class DesktopRenderer: @unchecked Sendable {
    /// 16 million pixels is 64 MB: a 5K display (14.7 million) fits at full size.
    static let maxPixels = 16_000_000

    struct Snapshot: @unchecked Sendable {
        let image: CGImage
        /// The newest frame timestamp drawn into `image`: what to acknowledge once the image is on screen.
        let timestamp: Double
    }

    private let queue = DispatchQueue(label: "cc.9vibe.desktop.render", qos: .userInteractive)
    private var context: CGContext?
    private var canvas = (width: 0, height: 0)
    private var scale = 1.0
    private let lock = NSLock()
    private var dirty = false
    private var newest = 0.0

    /// The canvas size (capture pixels), or nil before the host announced one. Read on the main thread only.
    @MainActor private(set) var canvasSize: (width: Int, height: Int)?

    /// Start over with an empty (black) canvas for a screen of this size.
    @MainActor
    func reset(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        canvasSize = (width, height)
        queue.async { [self] in
            canvas = (width, height)
            scale = min(1, (Double(Self.maxPixels) / (Double(width) * Double(height))).squareRoot())
            let pw = max(1, Int((Double(width) * scale).rounded())), ph = max(1, Int((Double(height) * scale).rounded()))
            let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx?.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
            ctx?.interpolationQuality = .low
            context = ctx
            lock.lock(); dirty = true; newest = 0; lock.unlock()
        }
    }

    /// Decode every tile of the batch (in parallel) and draw it. Tiles that do not decode are skipped; the frame still counts.
    func draw(_ batch: TileBatch) {
        queue.async { [self] in
            if let context {
                let decoded = Self.decode(batch.tiles)
                let height = Double(context.height)
                for (tile, image) in zip(batch.tiles, decoded) {
                    guard let image else { continue }
                    // CoreGraphics counts y from the bottom.
                    let rect = CGRect(x: Double(tile.x) * scale, y: height - Double(tile.y + tile.height) * scale,
                                      width: Double(tile.width) * scale, height: Double(tile.height) * scale)
                    context.draw(image, in: rect)
                }
            }
            lock.lock(); dirty = true; newest = max(newest, batch.timestamp); lock.unlock()
        }
    }

    /// Hands over the picture if anything changed since the last call, else nil. Called back on the main queue.
    func snapshot(_ completion: @escaping @MainActor @Sendable (Snapshot?) -> Void) {
        queue.async { [self] in
            lock.lock()
            let changed = dirty, timestamp = newest
            dirty = false
            lock.unlock()
            let image = changed ? context?.makeImage() : nil
            let result = image.map { Snapshot(image: $0, timestamp: timestamp) }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    /// Cheap; the decoder is the cost, so it runs one tile per core.
    private static func decode(_ tiles: [TileBatch.Tile]) -> [CGImage?] {
        let box = ResultBox(count: tiles.count)
        DispatchQueue.concurrentPerform(iterations: tiles.count) { i in
            box.set(i, decodeImage(tiles[i].image))
        }
        return box.values
    }

    static func decodeImage(_ data: Data) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0 else { return nil }
        // Decode now, here, rather than lazily on the main thread when the layer is first drawn.
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [CGImage?]
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ image: CGImage?) { lock.lock(); items[i] = image; lock.unlock() }
        var values: [CGImage?] { lock.lock(); defer { lock.unlock() }; return items }
    }
}
