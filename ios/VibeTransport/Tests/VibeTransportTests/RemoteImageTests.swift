import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import VibeTransport

/// Decoding of pictures that came from the computer, with ImageIO on this Mac (the phone uses the same framework; formats
/// the phone supports and this Mac does not, or the reverse, are not covered: see docs/ios-app.md).
final class RemoteImageTests: XCTestCase {
    /// A solid-colour (red) bitmap; `noisy` fills it with pseudo-random pixels so the encoded file is large.
    static func bitmap(_ w: Int, _ h: Int, noisy: Bool = false) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var seed: UInt32 = 12345
        for i in 0..<(w * h) {
            if noisy {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                pixels[i * 4] = UInt8(seed >> 24); pixels[i * 4 + 1] = UInt8(seed >> 16 & 0xFF); pixels[i * 4 + 2] = UInt8(seed >> 8 & 0xFF)
            } else {
                pixels[i * 4] = 255
            }
            pixels[i * 4 + 3] = 255
        }
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    static func encode(_ image: CGImage, as type: UTType, orientation: Int? = nil) throws -> Data {
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil), "this system cannot encode \(type)")
        var props: [CFString: Any] = [:]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testCommonFormatsDecode() throws {
        let src = Self.bitmap(40, 30)
        for type in [UTType.png, .jpeg, .gif, .tiff, .bmp] {
            let img = try RemoteImage.decode(try Self.encode(src, as: type))
            XCTAssertEqual(img.width, 40, "\(type)")
            XCTAssertEqual(img.height, 30, "\(type)")
            XCTAssertFalse(img.wasShrunk)
        }
    }

    func testHEICDecodesWhereTheSystemCanEncodeIt() throws {
        let data: Data
        do { data = try Self.encode(Self.bitmap(64, 48), as: .heic) } catch { throw XCTSkip("no HEIC encoder here: \(error)") }
        let img = try RemoteImage.decode(data)
        XCTAssertEqual(img.width, 64)
        XCTAssertEqual(img.height, 48)
    }

    /// Red at the first pixel.
    static func isRed(_ image: CGImage) -> Bool {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return px[0] > 200 && px[2] < 60
    }

    func testAnAnimatedGIFShowsItsFirstFrame() throws {
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(dest, Self.bitmap(10, 10), nil)                       // red
        var blue = [UInt8](repeating: 0, count: 400)
        for i in 0..<100 { blue[i * 4 + 2] = 255; blue[i * 4 + 3] = 255 }
        let ctx = CGContext(data: &blue, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 40, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let img = try RemoteImage.decode(out as Data)
        XCTAssertTrue(Self.isRed(img.cgImage), "frame 0 is the red one")
    }

    func testABigPictureIsShrunkToTheLimitAndKeepsItsShape() throws {
        let data = try Self.encode(Self.bitmap(600, 300), as: .png)
        let img = try RemoteImage.decode(data, maxPixel: 200)
        XCTAssertEqual(max(img.width, img.height), 200)
        XCTAssertEqual(Double(img.width) / Double(img.height), 2, accuracy: 0.05)
        XCTAssertTrue(img.wasShrunk)
        XCTAssertEqual(img.originalWidth, 600)
        XCTAssertEqual(img.originalHeight, 300)
        let same = try RemoteImage.decode(data, maxPixel: 1000)
        XCTAssertEqual(same.width, 600, "a picture under the limit is not scaled up or down")
    }

    func testExifOrientationIsAppliedAndSwapsTheSides() throws {
        let data = try Self.encode(Self.bitmap(60, 20), as: .jpeg, orientation: 6)          // stored 60x20, shown 20x60
        let img = try RemoteImage.decode(data)
        XCTAssertEqual(img.width, 20)
        XCTAssertEqual(img.height, 60)
        XCTAssertEqual(img.originalWidth, 20)
        XCTAssertEqual(img.originalHeight, 60)
    }

    func testGarbageIsAnErrorNotACrash() {
        let junk: [Data] = [Data(), Data([1, 2, 3]), Data(repeating: 0xFF, count: 5000), Data("not a picture at all".utf8),
                            Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0, count: 20))]
        for d in junk {
            XCTAssertThrowsError(try RemoteImage.decode(d), "\(d.count) bytes") { XCTAssertEqual($0 as? RemoteImage.DecodeError, .unreadable) }
        }
    }

    func testATruncatedPictureIsAnErrorOrAPartialImageNeverACrash() throws {
        let full = try Self.encode(Self.bitmap(300, 300, noisy: true), as: .png)
        let cut = full.prefix(full.count / 2)
        _ = try? RemoteImage.decode(Data(cut))              // either outcome is fine; the point is that it returns
        XCTAssertThrowsError(try RemoteImage.decode(Data(full.prefix(20))))
    }

    /// The pixel count comes from the header and is checked before any bitmap is made.
    func testAPictureWithTooManyPixelsIsRefused() throws {
        let data = try Self.encode(Self.bitmap(100, 100), as: .png)
        XCTAssertThrowsError(try RemoteImage.decode(data, maxPixelCount: 9_999)) {
            XCTAssertEqual($0 as? RemoteImage.DecodeError, .tooManyPixels(width: 100, height: 100))
        }
        XCTAssertNoThrow(try RemoteImage.decode(data, maxPixelCount: 10_000))
        XCTAssertEqual(RemoteImage.maxPixelCount, 150_000_000)
    }

    /// A PNG whose header claims 20000 x 20000 pixels and has no real data: refused one way or the other, never decoded.
    func testAHeaderClaimingHugeDimensionsWithNoDataIsRefused() throws {
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let t = Array(type.utf8)
            var out = [UInt8]()
            let len = UInt32(body.count)
            out += [UInt8(len >> 24), UInt8(len >> 16 & 0xFF), UInt8(len >> 8 & 0xFF), UInt8(len & 0xFF)]
            out += t + body
            var crc: UInt32 = 0xFFFF_FFFF
            for b in t + body {
                crc ^= UInt32(b)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            crc ^= 0xFFFF_FFFF
            out += [UInt8(crc >> 24), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc & 0xFF)]
            return out
        }
        let side: UInt32 = 20_000
        let be = [UInt8(side >> 24), UInt8(side >> 16 & 0xFF), UInt8(side >> 8 & 0xFF), UInt8(side & 0xFF)]
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", be + be + [8, 0, 0, 0, 0]) + chunk("IDAT", [0x78, 0x9C, 0x03, 0, 0, 0, 0, 1]) + chunk("IEND", []))
        let t0 = Date()
        XCTAssertThrowsError(try RemoteImage.decode(png))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2)
    }

    func testDecodingOffTheMainThreadGivesTheSameImage() async throws {
        let data = try Self.encode(Self.bitmap(50, 40), as: .png)
        let img = try await RemoteImage.decodeAsync(data)
        XCTAssertEqual(img.width, 50)
        do { _ = try await RemoteImage.decodeAsync(Data([1, 2, 3])); XCTFail() } catch { XCTAssertEqual(error as? RemoteImage.DecodeError, .unreadable) }
    }
}
