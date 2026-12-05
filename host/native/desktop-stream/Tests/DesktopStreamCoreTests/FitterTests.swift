import CoreVideo
import XCTest
@testable import DesktopStreamCore

/// Roadmap 1.7: the part of the display a viewer enlarged is cut out of a picture made in memory, nothing is captured.
final class FitterTests: XCTestCase {
    func testARegionStaysOnTheDisplay() {
        XCTAssertEqual(Region.fitted(x: 0.4, y: 0.4, w: 0.2, h: 0.1), Region(x: 0.4, y: 0.4, w: 0.2, h: 0.1))
        XCTAssertEqual(Region.fitted(x: 0.9, y: -0.2, w: 0.3, h: 0.3), Region(x: 0.7, y: 0, w: 0.3, h: 0.3))
        XCTAssertEqual(Region.fitted(x: 0.495, y: 0.2, w: 0.01, h: 0.5), Region(x: 0.45, y: 0.2, w: 0.1, h: 0.5), "at least a tenth")
        XCTAssertEqual(Region.fitted(x: 0.25, y: -0.1, w: 0.5, h: 1.2), Region(x: 0.25, y: 0, w: 0.5, h: 1), "a portrait phone: all the height")
        XCTAssertNil(Region.fitted(x: 0, y: 0, w: 1, h: 1), "the whole display is no region")
        XCTAssertNil(Region.fitted(x: -0.1, y: 0, w: 1.4, h: 1))
        XCTAssertNil(Region.fitted(x: .nan, y: 0, w: 0.5, h: 0.5))
        XCTAssertNil(Region.fitted(x: 0, y: 0, w: 0, h: 0.5))
        XCTAssertEqual(Region.parse("0.25,0.25,0.5,0.5"), Region(x: 0.25, y: 0.25, w: 0.5, h: 0.5))
        XCTAssertNil(Region.parse("0.25,0.25,0.5"))
        XCTAssertEqual(Region(x: 0.25, y: 0.5, w: 0.5, h: 0.5).wire, [16384, 32768, 32768, 32768])
        let p = Region(x: 0.5, y: 0.25, w: 0.5, h: 0.5).pixels(width: 320, height: 180)
        XCTAssertEqual([p.x, p.y, p.width, p.height], [160, 46, 160, 90])
    }

    func testTheRegionIsCutOutAndScaledToTheWholeSize() throws {
        // Brightness grows to the right in one picture and downwards in the other.
        let across = try Self.picture(width: 320, height: 180) { x, _ in UInt8(x * 255 / 319) }
        let down = try Self.picture(width: 320, height: 180) { _, y in UInt8(y * 255 / 179) }
        let fitter = try PictureFitter(width: 320, height: 180)
        let region = Region(x: 0.5, y: 0.5, w: 0.5, h: 0.5)

        let right = try fitter.fit(across, region: region)
        XCTAssertEqual([CVPixelBufferGetWidth(right), CVPixelBufferGetHeight(right)], [320, 180])
        XCTAssertEqual(Double(Self.luma(right, x: 2, y: 90)), 128, accuracy: 6, "the left edge is the middle of the display")
        XCTAssertEqual(Double(Self.luma(right, x: 317, y: 90)), 254, accuracy: 6)
        XCTAssertEqual(Double(Self.luma(right, x: 160, y: 90)), 191, accuracy: 6)

        let lower = try fitter.fit(down, region: region)
        XCTAssertEqual(Double(Self.luma(lower, x: 160, y: 2)), 128, accuracy: 6, "the top edge is the middle of the display")
        XCTAssertEqual(Double(Self.luma(lower, x: 160, y: 177)), 254, accuracy: 6)
        XCTAssertNil(CVBufferCopyAttachment(lower, kCVImageBufferCleanApertureKey, nil), "the encoder gets a whole picture")

        // The same fitter shrinks the whole picture again, and the captured one was not changed.
        let whole = try fitter.fit(across)
        XCTAssertEqual(Double(Self.luma(whole, x: 2, y: 90)), 2, accuracy: 6)
        XCTAssertEqual(Double(Self.luma(whole, x: 317, y: 90)), 253, accuracy: 6)
        XCTAssertNil(CVBufferCopyAttachment(across, kCVImageBufferCleanApertureKey, nil))

        let smaller = try PictureFitter(width: 160, height: 90).fit(down, region: Region(x: 0, y: 0, w: 0.5, h: 0.5))
        XCTAssertEqual(Double(Self.luma(smaller, x: 80, y: 88)), 126, accuracy: 6, "the bottom edge of the upper half")

        // Another shape: the right half at full height fills the whole picture, stretched.
        let tall = Region(x: 0.5, y: 0, w: 0.5, h: 1)
        let stretched = try fitter.fit(across, region: tall)
        XCTAssertEqual(Double(Self.luma(stretched, x: 2, y: 10)), 128, accuracy: 6, "no black bars at the side")
        XCTAssertEqual(Double(Self.luma(stretched, x: 317, y: 170)), 254, accuracy: 6)
        let full = try fitter.fit(down, region: tall)
        XCTAssertEqual(Double(Self.luma(full, x: 160, y: 1)), 1, accuracy: 6, "and none at the top")
        XCTAssertEqual(Double(Self.luma(full, x: 160, y: 178)), 254, accuracy: 6)
        XCTAssertNil(CVBufferCopyAttachment(stretched, kCVImageBufferPixelAspectRatioKey, nil))
    }

    // MARK: pictures in memory

    static func picture(width: Int, height: Int, luma: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var made: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &made)
        let image = try XCTUnwrap(made, "\(status)")
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        for row in 0..<height { for column in 0..<width { y[row * yRow + column] = luma(column, row) } }
        let c = CVPixelBufferGetBaseAddressOfPlane(image, 1)!.assumingMemoryBound(to: UInt8.self)
        memset(c, 128, CVPixelBufferGetBytesPerRowOfPlane(image, 1) * CVPixelBufferGetHeightOfPlane(image, 1))
        return image
    }

    static func luma(_ image: CVPixelBuffer, x: Int, y: Int) -> UInt8 {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self)
        return base[y * CVPixelBufferGetBytesPerRowOfPlane(image, 0) + x]
    }
}
