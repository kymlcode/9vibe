import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import VibeTransport

/// Manual probe, skipped in normal runs. Two steps in two processes so the encoder's memory is not counted:
///   VIBE_IMAGE_PROBE=make   VIBE_IMAGE_DIR=/tmp/x swift test --filter ImageMemoryProbeTests   (writes the files)
///   VIBE_IMAGE_PROBE=decode VIBE_IMAGE_DIR=/tmp/x VIBE_IMAGE_FILE=name swift test --filter ImageMemoryProbeTests   (decodes one, prints peak RSS)
final class ImageMemoryProbeTests: XCTestCase {
    func testProbe() throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["VIBE_IMAGE_PROBE"], let dir = env["VIBE_IMAGE_DIR"] else { throw XCTSkip("manual probe") }
        func rss() -> Int { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Int(u.ru_maxrss) / 1_048_576 }
        if mode == "make" {
            func write(_ name: String, _ w: Int, _ h: Int, bits: Int, type: UTType) throws {
                let bpp = bits / 8 * 4
                var px = [UInt8](repeating: 0x80, count: w * h * bpp)
                let info: UInt32 = bits == 16 ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
                let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: bits, bytesPerRow: w * bpp, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)!
                let out = NSMutableData()
                let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
                XCTAssertTrue(CGImageDestinationFinalize(dest))
                try (out as Data).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                print("PROBE wrote \(name) \(w)x\(h) \(bits)-bit, \(out.length) bytes")
            }
            try write("png8-36mp.png", 6000, 6000, bits: 8, type: .png)
            try write("png16-36mp.png", 6000, 6000, bits: 16, type: .png)
            try write("jpeg-36mp.jpg", 6000, 6000, bits: 8, type: .jpeg)
            try write("png8-144mp.png", 12000, 12000, bits: 8, type: .png)
            try write("png16-19mp.png", 4400, 4400, bits: 16, type: .png)
            return
        }
        let name = try XCTUnwrap(env["VIBE_IMAGE_FILE"])
        let data = try Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(name))
        let before = rss()
        do {
            let img = try RemoteImage.decode(data)
            print("PROBE \(name): decoded \(img.width)x\(img.height) \(img.cgImage.bitsPerComponent)-bit, result \(img.cgImage.bytesPerRow * img.cgImage.height / 1_048_576) MiB; peak RSS before \(before) MiB, after \(rss()) MiB")
        } catch {
            print("PROBE \(name): \(error); peak RSS before \(before) MiB, after \(rss()) MiB")
        }
    }
}
