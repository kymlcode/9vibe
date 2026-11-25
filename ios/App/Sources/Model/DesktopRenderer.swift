import CoreGraphics
import Foundation
import ImageIO
import VibeTransport

/// The computer's screen as one persistent bitmap. Tiles arrive as small WebP or JPEG images placed at pixel rectangles;
/// they are checked (`TileImageGuard`), decoded and drawn here, on a background queue, and the view only ever receives
/// finished snapshots.
///
/// Memory: the bitmap is capped at `maxPixels` (8 megapixels, 32 MB: a 4K screen fits at full size, a larger one is kept at
/// a smaller scale and the tile rectangles are scaled with it). A snapshot shares the bitmap's memory until the next draw,
/// which then copies it, so at most about twice that (64 MB) is live. Decoding is bounded too: at most `maxDecodeWorkers`
/// tiles at once, and at most `maxPendingBatches` messages wait to be drawn.
///
/// Acknowledging: `snapshot` reports the newest frame timestamp that has been drawn, or deliberately dropped because the
/// queue overflowed, once. The host releases every frame up to that timestamp, so it never stalls waiting for a frame
/// that was skipped; a dropped frame leaves stale pixels, so the snapshot also says `needsResync` and the owner asks the
/// host for a full frame.
final class DesktopRenderer: @unchecked Sendable {
    static let maxPixels = 8_388_608
    static let maxDecodeWorkers = 3
    static let maxPendingBatches = 16

    struct Snapshot: @unchecked Sendable {
        /// A new picture, or nil when nothing was drawn since the last snapshot.
        let image: CGImage?
        /// The newest frame timestamp not reported before (drawn, or dropped on purpose); 0 when none.
        let timestamp: Double
        /// Frames were dropped: the picture can be stale until the host sends everything again.
        let needsResync: Bool
        /// Nothing at all to report: the caller can stop polling until `onDirty`.
        var isIdle: Bool { image == nil && timestamp == 0 && !needsResync }
    }

    private let queue = DispatchQueue(label: "cc.9vibe.desktop.render", qos: .userInteractive)
    private var context: CGContext?
    private var scale = 1.0
    private let lock = NSLock()
    private var pending: [TileBatch] = []
    private var dirty = false
    private var newest = 0.0
    private var reported = 0.0
    private var resync = false

    /// Something changed (a frame was drawn or dropped, the canvas was reset): poll `snapshot`. Called from any thread.
    var onDirty: (@Sendable () -> Void)?

    /// The canvas size (capture pixels), or nil before the host announced one. Read on the main thread only.
    @MainActor private(set) var canvasSize: (width: Int, height: Int)?

    /// Forces the next `snapshot` call to re-emit the currently buffered CGImage (used when a view re-attaches
    /// to a cached renderer after switching pages so Frame 0 displays the full cached desktop immediately).
    func markDirtyForReattach() {
        lock.lock()
        dirty = true
        lock.unlock()
        onDirty?()
    }

    /// Start over with an empty (black) canvas for a screen of this size.
    @MainActor
    func reset(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        canvasSize = (width, height)
        queue.async { [self] in
            scale = min(1, (Double(Self.maxPixels) / (Double(width) * Double(height))).squareRoot())
            let pw = max(1, Int((Double(width) * scale).rounded())), ph = max(1, Int((Double(height) * scale).rounded()))
            let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx?.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
            ctx?.interpolationQuality = .low
            context = ctx
            // Queued messages belong to the old canvas: dropped, but their timestamps are still reported so the host never
            // waits for a frame that was thrown away.
            lock.lock()
            for old in pending { newest = max(newest, old.timestamp) }
            pending = []
            dirty = true
            lock.unlock()
            onDirty?()
        }
    }

    /// Queue a message for drawing. When too many wait, the oldest are dropped (and counted as acknowledged, see above).
    func draw(_ batch: TileBatch) {
        lock.lock()
        pending.append(batch)
        if pending.count > Self.maxPendingBatches {
            let overflow = pending.count - Self.maxPendingBatches
            for old in pending.prefix(overflow) { newest = max(newest, old.timestamp) }
            pending.removeFirst(overflow)
            resync = true
            dirty = true
        }
        lock.unlock()
        queue.async { [self] in drain() }
    }

    private func drain() {
        while true {
            lock.lock()
            let batch = pending.isEmpty ? nil : pending.removeFirst()
            lock.unlock()
            guard let batch else { break }
            drawNow(batch)
        }
        onDirty?()
    }

    private func drawNow(_ batch: TileBatch) {
        if let context {
            let tiles = TileImageGuard.admit(batch.tiles)
            let decoded = Self.decode(tiles)
            let height = Double(context.height)
            for (tile, image) in zip(tiles, decoded) {
                guard let image else { continue }
                // CoreGraphics counts y from the bottom.
                let rect = CGRect(x: Double(tile.x) * scale, y: height - Double(tile.y + tile.height) * scale,
                                  width: Double(tile.width) * scale, height: Double(tile.height) * scale)
                context.draw(image, in: rect)
            }
        }
        lock.lock(); dirty = true; newest = max(newest, batch.timestamp); lock.unlock()
    }

    /// Hands over what changed since the last call. Called back on the main queue.
    func snapshot(_ completion: @escaping @MainActor @Sendable (Snapshot) -> Void) {
        queue.async { [self] in
            lock.lock()
            let changed = dirty
            let timestamp = newest > reported ? newest : 0
            let needsResync = resync
            dirty = false; resync = false
            if timestamp > 0 { reported = timestamp }
            lock.unlock()
            let image = changed ? context?.makeImage() : nil
            let result = Snapshot(image: image, timestamp: timestamp, needsResync: needsResync)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    /// One tile per worker at a time, never more than `maxDecodeWorkers`: a message of many tiles must not spike memory.
    private static func decode(_ tiles: [TileBatch.Tile]) -> [CGImage?] {
        let box = ResultBox(count: tiles.count)
        let workers = min(tiles.count, maxDecodeWorkers)
        guard workers > 0 else { return [] }
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var i = worker
            while i < tiles.count { box.set(i, decodeImage(tiles[i].image)); i += workers }
        }
        return box.values
    }

    /// Only called on bytes `TileImageGuard` has already measured.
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
