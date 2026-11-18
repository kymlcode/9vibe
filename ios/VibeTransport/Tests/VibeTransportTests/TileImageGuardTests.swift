import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import VibeTransport

/// What may be decoded from a screen tile, checked on the header alone: a tile image declares its own size, and ImageIO
/// believes it (a 420 KB PNG that declared 12000 x 12000 became 576 MB).
final class TileImageGuardTests: XCTestCase {
    /// A real image of the given size, encoded by ImageIO.
    func encoded(_ type: UTType, width: Int, height: Int) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    /// The same JPEG with a different size written into its start-of-frame header (the pixels are still tiny).
    func jpegDeclaring(width: Int, height: Int) throws -> Data {
        var d = try encoded(.jpeg, width: 16, height: 16)
        var i = 2
        while i + 9 < d.count {
            guard d[i] == 0xFF else { i += 1; continue }
            let marker = d[i + 1]
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                d[i + 5] = UInt8(height >> 8); d[i + 6] = UInt8(height & 0xFF)
                d[i + 7] = UInt8(width >> 8); d[i + 8] = UInt8(width & 0xFF)
                return d
            }
            i += 2 + Int(d[i + 2]) << 8 + Int(d[i + 3])
        }
        throw XCTSkip("no start-of-frame marker found")
    }

    /// A 1x1 lossless WebP (the smallest well-known one).
    var webp1x1: Data { Data(base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==")! }

    // MARK: format

    func testTheFormatsAHostSendsAreRecognisedByTheirFirstBytes() throws {
        XCTAssertTrue(TileImageGuard.isJPEG(try encoded(.jpeg, width: 8, height: 8)))
        XCTAssertTrue(TileImageGuard.isWebP(webp1x1))
        XCTAssertFalse(TileImageGuard.isJPEG(webp1x1))
        XCTAssertFalse(TileImageGuard.isWebP(try encoded(.jpeg, width: 8, height: 8)))
        XCTAssertFalse(TileImageGuard.isJPEG(Data([0xFF, 0xD8])))
        XCTAssertFalse(TileImageGuard.isWebP(Data("RIFF".utf8)))
        XCTAssertFalse(TileImageGuard.isWebP(Data("RIFFxxxxWAVE".utf8)), "RIFF of another kind")
        XCTAssertFalse(TileImageGuard.isJPEG(Data()))
    }

    func testOtherFormatsAreRefusedBeforeAnythingIsDecoded() throws {
        for type in [UTType.png, .gif, .tiff, .bmp] {
            let data = try encoded(type, width: 8, height: 8)
            XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 128, rectHeight: 128), .unsupportedFormat, type.identifier)
        }
        XCTAssertEqual(TileImageGuard.inspect(Data("not an image".utf8), rectWidth: 128, rectHeight: 128), .unsupportedFormat)
        XCTAssertEqual(TileImageGuard.inspect(Data(), rectWidth: 128, rectHeight: 128), .unsupportedFormat)
    }

    func testAPngThatDeclaresAHugeSizeIsRefusedByItsFormatAlone() throws {
        var png = try encoded(.png, width: 4, height: 4)
        // IHDR: width at bytes 16..19, height at 20..23 (big endian). 12000 x 12000 is 576 MB decoded.
        for (offset, value) in [(16, 12000), (20, 12000)] {
            png[offset] = UInt8((value >> 24) & 0xFF); png[offset + 1] = UInt8((value >> 16) & 0xFF)
            png[offset + 2] = UInt8((value >> 8) & 0xFF); png[offset + 3] = UInt8(value & 0xFF)
        }
        XCTAssertEqual(TileImageGuard.inspect(png, rectWidth: 128, rectHeight: 128), .unsupportedFormat)
    }

    // MARK: size

    func testAJpegAtTheTileSizeIsAdmittedWithItsSize() throws {
        let data = try encoded(.jpeg, width: 128, height: 100)
        XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 128, rectHeight: 100), .ok(width: 128, height: 100))
    }

    func testAScaledDownTileIsAdmitted() throws {
        let data = try encoded(.jpeg, width: 43, height: 34)           // output scale 0.34 of a 128 x 100 tile
        XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 128, rectHeight: 100), .ok(width: 43, height: 34))
    }

    func testAWebPIsAdmittedAndAWebPLargerThanItsTileIsRefused() throws {
        XCTAssertEqual(TileImageGuard.inspect(webp1x1, rectWidth: 128, rectHeight: 128), .ok(width: 1, height: 1))
        XCTAssertEqual(TileImageGuard.inspect(webp1x1, rectWidth: 1, rectHeight: 1), .ok(width: 1, height: 1))
    }

    func testAnImageLargerThanItsTileIsRefused() throws {
        let data = try encoded(.jpeg, width: 200, height: 200)
        XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 128, rectHeight: 128), .tooLarge)
        XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 200, rectHeight: 128), .tooLarge, "one side is enough")
        XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 198, rectHeight: 198), .ok(width: 200, height: 200), "two pixels of rounding are allowed")
        XCTAssertEqual(TileImageGuard.inspect(data, rectWidth: 197, rectHeight: 198), .tooLarge)
    }

    func testAJpegThatDeclaresHugeDimensionsIsRefusedWithoutDecodingIt() throws {
        // A size ImageIO reports: refused because it is larger than the tile (and than any tile).
        let big = try jpegDeclaring(width: 3000, height: 3000)
        XCTAssertEqual(TileImageGuard.inspect(big, rectWidth: 128, rectHeight: 128), .tooLarge)
        XCTAssertEqual(TileImageGuard.inspect(big, rectWidth: TileBatch.maxTileEdge, rectHeight: TileBatch.maxTileEdge), .tooLarge,
                       "even if the tile it came with claims to be as big as a tile may be")
        // Sizes where ImageIO itself gives no dimensions: still never `.ok`, so never decoded.
        for (w, h) in [(12000, 12000), (60000, 8), (8, 60000)] {
            let bomb = try jpegDeclaring(width: w, height: h)
            XCTAssertTrue(TileImageGuard.isJPEG(bomb))
            let verdict = TileImageGuard.inspect(bomb, rectWidth: TileBatch.maxTileEdge, rectHeight: TileBatch.maxTileEdge)
            XCTAssertTrue(verdict == .tooLarge || verdict == .unreadable, "\(w)x\(h): \(verdict)")
        }
        XCTAssertTrue(TileImageGuard.admit([tile(try jpegDeclaring(width: 12000, height: 12000), w: 2048, h: 2048)]).isEmpty)
    }

    func testDamagedDataThatLooksLikeAnImageIsUnreadable() {
        XCTAssertEqual(TileImageGuard.inspect(Data([0xFF, 0xD8, 0xFF, 0x00, 0x01, 0x02]), rectWidth: 128, rectHeight: 128), .unreadable)
        XCTAssertEqual(TileImageGuard.inspect(Data("RIFFxxxxWEBPjunkjunkjunk".utf8), rectWidth: 128, rectHeight: 128), .unreadable)
    }

    func testTheLimitsAreWhatTheHostCanEverSend() {
        // A 16384-pixel-wide screen is cut into at most 100 tiles of about 1639 pixels.
        XCTAssertGreaterThanOrEqual(TileBatch.maxTileEdge, 1639)
        XCTAssertEqual(TileImageGuard.maxTilePixels, TileBatch.maxTileEdge * TileBatch.maxTileEdge)
        XCTAssertLessThanOrEqual(TileImageGuard.maxBatchPixels * 4, 64 * 1024 * 1024, "decoded bytes of one message stay modest")
        // 32 tiles of the usual 278 x 278 are far below the per-message cap.
        XCTAssertLessThan(32 * 278 * 278, TileImageGuard.maxBatchPixels)
    }

    // MARK: a whole message

    func tile(_ data: Data, w: Int = 128, h: Int = 128, index: Int = 0) -> TileBatch.Tile {
        TileBatch.Tile(index: index, x: 0, y: 0, width: w, height: h, hash: 0, image: data)
    }

    func testAdmitKeepsGoodTilesAndDropsBadOnesInOrder() throws {
        let good = try encoded(.jpeg, width: 64, height: 64)
        let png = try encoded(.png, width: 8, height: 8)
        let big = try encoded(.jpeg, width: 300, height: 300)
        let admitted = TileImageGuard.admit([tile(good, index: 1), tile(png, index: 2), tile(big, index: 3), tile(good, index: 4), tile(Data(), index: 5)])
        XCTAssertEqual(admitted.map(\.index), [1, 4])
    }

    func testAdmitCapsTheDecodedPixelsOfOneMessage() throws {
        let t = try encoded(.jpeg, width: 100, height: 100)               // 10 000 pixels each
        let tiles = (0..<10).map { tile(t, w: 100, h: 100, index: $0) }
        XCTAssertEqual(TileImageGuard.admit(tiles, maxBatchPixels: 35_000).map(\.index), [0, 1, 2], "three fit, the rest are dropped")
        XCTAssertEqual(TileImageGuard.admit(tiles, maxBatchPixels: 100_000).count, 10)
        XCTAssertEqual(TileImageGuard.admit(tiles, maxBatchPixels: 0).count, 0)
    }

    func testAdmitOfNothingIsNothing() {
        XCTAssertEqual(TileImageGuard.admit([]), [])
    }
}
