import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public enum QRCode {
    /// A black-on-white QR code for `text`, each module `scale` pixels wide, with a quiet zone of four modules.
    public static func image(for text: String, scale: Int = 8) -> CGImage? {
        guard !text.isEmpty, scale > 0, let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let modules = Int(out.extent.width)
        let quiet = 4
        let side = (modules + 2 * quiet) * scale
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let cg = context.createCGImage(out, from: out.extent) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: CGRect(x: quiet * scale, y: quiet * scale, width: modules * scale, height: modules * scale))
        return ctx.makeImage()
    }
}
