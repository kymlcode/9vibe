import CoreVideo
import DesktopStreamCore

/// Makes a captured picture fit one viewer: smaller, or only the region it enlarged (`PictureFitter`). Its failures are the encoder's.
final class Shrinker {
    let width: Int
    let height: Int
    private let fitter: PictureFitter

    init(width: Int, height: Int) throws {
        (self.width, self.height) = (width, height)
        do { fitter = try PictureFitter(width: width, height: height) } catch { throw StreamError.encoder("\(error)") }
    }

    func shrink(_ image: CVPixelBuffer, region: Region?) throws -> CVPixelBuffer {
        do { return try fitter.fit(image, region: region) } catch { throw StreamError.encoder("\(error)") }
    }
}
