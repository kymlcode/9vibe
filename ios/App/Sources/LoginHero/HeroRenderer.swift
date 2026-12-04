import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

/// Draws the login animation with Metal (Hero.metal).
final class HeroRenderer {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private static let inFlight = 3

    // The same layout as in Hero.metal.
    private struct Field {
        var center, vignette, pointer: SIMD2<Float>
        var fadeY, halfW, halfH, light, beat, beatProgress, flash, pointerAlpha, dockY, busY, pipsY: Float
        var unused: Float = 0
        var bg, ink, accent: SIMD4<Float>
    }
    private struct Quad {
        var center, size, viewport: SIMD2<Float>
        var scale, cell: Float
        var light: Float = 0, reveal: Float = 0, act: Float = 0, press: Float = 0, halfCells: Float = 0, logo: Float = 0
        var surface, ink, accent: SIMD4<Float>
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let field, grid, vignette, text, tile: MTLRenderPipelineState
    private let logos: MTLTexture
    // One for every picture the graphics chip may still be working on.
    private let pictures, texts: [MTLTexture]
    private var pictureIndex = 0, textIndex = 0
    private var cells: MTLTexture?
    private let slots = DispatchSemaphore(value: inFlight)

    private var palette = HeroPalette(light: false)
    private var typewriter: HeroTypewriter
    private(set) var beats: [HeroScore.Beat]
    private var isChinese: Bool
    private var shownPicture: (Int, Int)?
    private var shownText: HeroTypewriter.Moment?

    init?(palette: HeroPalette, isChinese: Bool, library: MTLLibrary? = nil, logos logoFile: URL? = Bundle.main.url(forResource: "HeroLogos", withExtension: "png")) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let library = library ?? device.makeDefaultLibrary(),
              let logoFile, let logos = Self.logoTexture(logoFile, device) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, blends: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let target = d.colorAttachments[0]!
            target.pixelFormat = Self.pixelFormat
            target.isBlendingEnabled = blends
            (target.sourceRGBBlendFactor, target.destinationRGBBlendFactor) = (.one, .oneMinusSourceAlpha)
            (target.sourceAlphaBlendFactor, target.destinationAlphaBlendFactor) = (.one, .oneMinusSourceAlpha)
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        func textures(_ width: Int, _ height: Int) -> [MTLTexture] {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            return (0..<(Self.inFlight + 1)).compactMap { _ in device.makeTexture(descriptor: d) }
        }
        guard let field = pipeline("heroWholeTarget", "heroField"), let grid = pipeline("heroWholeTarget", "heroGrid"),
              let vignette = pipeline("heroQuad", "heroVignette", blends: true), let text = pipeline("heroQuad", "heroText", blends: true),
              let tile = pipeline("heroQuad", "heroTile", blends: true) else { return nil }
        (self.device, self.queue, self.logos) = (device, queue, logos)
        (self.field, self.grid, self.vignette, self.text, self.tile) = (field, grid, vignette, text, tile)
        pictures = textures(HeroPixelScene.width, HeroPixelScene.height)
        texts = textures(HeroTypewriter.pixelWidth, HeroTypewriter.pixelHeight)
        guard pictures.count == Self.inFlight + 1, texts.count == Self.inFlight + 1 else { return nil }
        (self.palette, self.isChinese) = (palette, isChinese)
        typewriter = HeroTypewriter(palette: palette, isChinese: isChinese)
        beats = isChinese ? HeroScore.zh : HeroScore.en
    }

    func show(_ palette: HeroPalette) {
        guard palette != self.palette else { return }
        self.palette = palette
        typewriter = HeroTypewriter(palette: palette, isChinese: isChinese)
        (shownPicture, shownText) = (nil, nil)
    }

    private static func logoTexture(_ url: URL, _ device: MTLDevice) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width, height: image.height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: image.width * 4)
        return texture
    }

    private func updateTextures(_ frame: HeroStage.Frame) {
        let step = HeroPixelScene.step(progress: frame.progress)
        if shownPicture.map({ $0 != (frame.beat, step) }) ?? true {
            shownPicture = (frame.beat, step)
            pictureIndex = (pictureIndex + 1) % pictures.count
            pictures[pictureIndex].replace(region: MTLRegionMake2D(0, 0, HeroPixelScene.width, HeroPixelScene.height), mipmapLevel: 0,
                                           withBytes: HeroPixelScene(beat: frame.beat, step: step, palette: palette).pixels, bytesPerRow: HeroPixelScene.width * 4)
        }
        let moment = typewriter.moment(beat: frame.beat, seconds: frame.seconds)
        if moment != shownText {
            shownText = moment
            textIndex = (textIndex + 1) % texts.count
            texts[textIndex].replace(region: MTLRegionMake2D(0, 0, HeroTypewriter.pixelWidth, HeroTypewriter.pixelHeight), mipmapLevel: 0,
                                     withBytes: typewriter.draw(moment), bytesPerRow: HeroTypewriter.pixelWidth * 4)
        }
    }

    private func cellTexture(_ width: Int, _ height: Int) -> MTLTexture? {
        if let cells, cells.width == width, cells.height == height { return cells }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        cells = device.makeTexture(descriptor: d)
        return cells
    }

    /// Draws into `target`, `scale` pixels per point. The caller presents and commits.
    func draw(_ stage: HeroStage, _ frame: HeroStage.Frame, into target: MTLTexture, scale: Double) -> MTLCommandBuffer? {
        let l = stage.layout
        guard let buffer = queue.makeCommandBuffer(), let cells = cellTexture(max(1, Int((l.width / l.cell).rounded(.up))), max(1, Int((l.height / l.cell).rounded(.up)))) else { return nil }
        slots.wait()
        buffer.addCompletedHandler { [slots] _ in slots.signal() }
        updateTextures(frame)

        func f(_ v: SIMD2<Double>) -> SIMD2<Float> { SIMD2(Float(v.x), Float(v.y)) }
        let light: Float = palette.light ? 1 : 0
        let middle = (l.width / 2 / l.cell).rounded()
        var u = Field(center: f(SIMD2(middle, l.row((l.top + l.bottom) / 2))), vignette: f(SIMD2(middle, l.row(l.vignette.y))), pointer: f(stage.pointerCell),
                      fadeY: Float(l.row(l.bottom)), halfW: Float((l.fieldHalfWidth / l.cell).rounded()), halfH: Float((max(210, l.bottom - l.top) / 2 / l.cell).rounded()),
                      light: light, beat: Float(frame.beat), beatProgress: Float(frame.progress), flash: Float(frame.flash), pointerAlpha: Float(stage.pointerAlpha),
                      dockY: Float(l.row(l.dockY - l.tileSize / 2)), busY: Float(l.row(l.busY)), pipsY: Float(l.row(l.pipsY)),
                      bg: palette.bg.vector, ink: palette.ink.vector, accent: palette.accent.vector)
        var agents = (0..<HeroStage.agentCount).map { SIMD4(Float((l.tileX[$0] / l.cell).rounded()), Float(frame.act[$0]), Float(frame.packet[$0]), 0) }
        var colors = (HeroPalette.agents + [palette.accent]).map(\.vector)
        var ripples = stage.ripples.map { SIMD4(Float($0.x), Float($0.y), Float($0.progress), Float($0.radius)) }
        var sparks = stage.sparks.map { SIMD4(Float(($0.x + 0.5).rounded(.down)), Float(($0.y + 0.5).rounded(.down)), $0.life > 0 ? Float(min(1, $0.life / $0.maxLife)) : 0, Float($0.color)) }

        guard let first = encoder(buffer, cells) else { return nil }
        first.setRenderPipelineState(field)
        first.setFragmentBytes(&u, length: MemoryLayout<Field>.stride, index: 0)
        for (index, size) in [(1, agents.count), (2, colors.count), (3, ripples.count), (4, sparks.count)] {
            let length = size * MemoryLayout<SIMD4<Float>>.stride
            switch index {
            case 1: first.setFragmentBytes(&agents, length: length, index: index)
            case 2: first.setFragmentBytes(&colors, length: length, index: index)
            case 3: first.setFragmentBytes(&ripples, length: length, index: index)
            default: first.setFragmentBytes(&sparks, length: length, index: index)
            }
        }
        first.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        first.endEncoding()

        guard let second = encoder(buffer, target) else { return nil }
        var enlarge = SIMD2(Float(target.height), Float(l.cell * scale))
        second.setRenderPipelineState(grid)
        second.setFragmentBytes(&enlarge, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        second.setFragmentTexture(cells, index: 0)
        second.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        func quad(_ center: SIMD2<Double>, _ size: SIMD2<Double>, _ state: MTLRenderPipelineState, _ texture: MTLTexture, _ change: (inout Quad) -> Void = { _ in }) {
            var q = Quad(center: f(SIMD2(center.x, l.height - center.y)), size: f(size), viewport: f(SIMD2(l.width, l.height)), scale: Float(scale), cell: Float(l.cell), light: light,
                         surface: palette.surface.vector, ink: palette.ink.vector, accent: palette.accent.vector)
            change(&q)
            second.setRenderPipelineState(state)
            second.setVertexBytes(&q, length: MemoryLayout<Quad>.stride, index: 0)
            second.setFragmentBytes(&q, length: MemoryLayout<Quad>.stride, index: 0)
            second.setFragmentTexture(texture, index: 0)
            second.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        quad(l.vignette, l.vignetteSize, vignette, pictures[pictureIndex]) { $0.reveal = Float(frame.reveal) }
        quad(l.text, l.textSize, text, texts[textIndex])
        for i in 0..<HeroStage.agentCount {
            quad(SIMD2(l.tileX[i], l.dockY), SIMD2(repeating: l.tileSize * 2), tile, logos) {
                $0.act = Float(frame.act[i])
                $0.press = frame.pressed[i] ? 1 : 0
                $0.halfCells = Float(l.tileHalfCells)
                $0.logo = Float(i)
                $0.accent = HeroPalette.agents[i].vector
            }
        }
        second.endEncoding()
        return buffer
    }

    private func encoder(_ buffer: MTLCommandBuffer, _ target: MTLTexture) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        return buffer.makeRenderCommandEncoder(descriptor: pass)
    }
}
