import CoreVideo
import Metal
import MetalKit
import QuartzCore
import SwiftUI
import simd

/// Musí odpovídat struktuře v Gallery.metal.
private struct GalleryParams {
    var row0 = SIMD4<Float>()
    var row1 = SIMD4<Float>()
    var row2 = SIMD4<Float>()
    var crop = SIMD4<Float>()
    var target = SIMD4<Float>()
    var options = SIMD4<UInt32>()
    var extra = SIMD4<Float>(1, 0, 1, 0)
    var gains = SIMD4<Float>(1, 1, 1, 1)
    var tone = SIMD4<Float>(0, 0, 1, 0)
    var low = SIMD4<Float>()
    var mid = SIMD4<Float>()
    var high = SIMD4<Float>()
    var label = SIMD4<Float>()
}

/// Popisek vypálený do exportu. Levý horní roh je ve výsledných pixelech.
struct GalleryLabel {
    let texture: MTLTexture
    let x: Int
    let y: Int
}

/// Převádí uložené snímky na obraz ve zvoleném vzhledu. Nic mezi souborem a výsledkem nepočítá
/// systém, takže barvy odpovídají živému náhledu. Jedna instance patří jednomu vláknu.
final class GalleryRenderer {
    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let render: MTLComputePipelineState
    private let pack: MTLComputePipelineState
    private let display: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private var lut: MTLTexture
    /// Prázdný popisek, shader chce nějaký vždycky.
    private let blank: MTLTexture
    private var working: MTLTexture?
    private var films: [String: MTLTexture] = [:]
    private let cubeSize: Int

    /// Malým náhledům stačí menší tabulka, zato jich je v paměti víc.
    init(lut cube: CubeLUT?, cubeSize: Int = 65) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else {
            throw SimpleError("Metal není k dispozici")
        }
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw SimpleError("Chybí shader \(name)") }
            return try device.makeComputePipelineState(function: function)
        }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "galleryVertex")
        d.fragmentFunction = library.makeFunction(name: "galleryFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw SimpleError("Nejde vytvořit Metal texture cache") }
        self.device = device
        self.commands = commands
        self.cubeSize = cubeSize
        self.cache = cache
        self.render = try kernel("galleryRender")
        self.pack = try kernel("galleryPack")
        self.display = try device.makeRenderPipelineState(descriptor: d)
        // Shader chce nějaký LUT vždycky, i když se zrovna nepoužije.
        let neutral = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1"
        let chosen = try cube ?? CubeLUT(text: neutral)
        self.lut = try Self.makeLUT(size: chosen.size, values: chosen.values, device: device)
        let d1 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        d1.usage = .shaderRead
        guard let blank = device.makeTexture(descriptor: d1) else { throw SimpleError("Málo paměti GPU") }
        self.blank = blank
    }

    /// Nakreslí snímek doprostřed displeje s černými okraji. `crop` je ve vzpřímených pixelech klipu.
    @MainActor
    func draw(_ image: CVPixelBuffer, clip: ClipSource, look: GalleryLook, grade: ClipGrade, strength: Double,
              split: Double?, crop: CGRect, in view: MTKView) -> Bool {
        let screen = view.drawableSize
        guard screen.width >= 1, screen.height >= 1, crop.width >= 1, crop.height >= 1 else { return false }
        var keep: [CVMetalTexture] = []
        guard let planes = wrapPlanes(image, usage: .shaderRead, keep: &keep),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = commands.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }

        let scale = min(screen.width / crop.width, screen.height / crop.height)
        let width = crop.width * scale, height = crop.height * scale
        encoder.setViewport(MTLViewport(originX: Double((screen.width - width) / 2),
                                        originY: Double((screen.height - height) / 2),
                                        width: Double(width), height: Double(height), znear: 0, zfar: 1))
        var p = Self.params(clip: clip, look: look, grade: grade, crop: Self.scaled(crop, image, clip), width: Double(width), height: Double(height))
        p.extra.x = Float(strength)
        p.extra.y = Float(split ?? 0)
        encoder.setRenderPipelineState(display)
        encoder.setFragmentTexture(planes.luma, index: 0)
        encoder.setFragmentTexture(planes.chroma, index: 1)
        encoder.setFragmentTexture(table(look, clip), index: 2)
        encoder.setFragmentBytes(&p, length: MemoryLayout<GalleryParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        let held = keep
        buffer.addCompletedHandler { _ in withExtendedLifetime((held, image)) {} }
        buffer.present(drawable)
        buffer.commit()
        return true
    }

    /// Vyrobí jeden snímek exportu a počká, až ho GPU dopočítá. Velikost určuje `output`.
    func export(_ image: CVPixelBuffer, clip: ClipSource, look: GalleryLook, grade: ClipGrade, strength: Double,
                crop: CGRect, label: GalleryLabel?, into output: CVPixelBuffer) throws {
        let width = CVPixelBufferGetWidth(output), height = CVPixelBufferGetHeight(output)
        var keep: [CVMetalTexture] = []
        guard let source = wrapPlanes(image, usage: .shaderRead, keep: &keep),
              let target = wrapPlanes(output, usage: .shaderWrite, keep: &keep) else {
            throw SimpleError("GPU nemůže číst snímky klipu")
        }
        let rgb = try workingTexture(width, height)
        guard let buffer = commands.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else {
            throw SimpleError("Nejde připravit práci pro GPU")
        }
        var p = Self.params(clip: clip, look: look, grade: grade, crop: Self.scaled(crop, image, clip), width: Double(width), height: Double(height))
        p.extra.x = Float(strength)
        if let label {
            p.label = SIMD4<Float>(Float(label.x), Float(label.y), Float(label.texture.width), Float(label.texture.height))
        }
        encoder.setBytes(&p, length: MemoryLayout<GalleryParams>.stride, index: 0)
        encoder.setComputePipelineState(render)
        encoder.setTexture(source.luma, index: 0)
        encoder.setTexture(source.chroma, index: 1)
        encoder.setTexture(table(look, clip), index: 2)
        encoder.setTexture(rgb, index: 3)
        encoder.setTexture(label?.texture ?? blank, index: 4)
        dispatch(encoder, render, width, height)

        encoder.setComputePipelineState(pack)
        encoder.setTexture(rgb, index: 0)
        encoder.setTexture(target.luma, index: 1)
        encoder.setTexture(target.chroma, index: 2)
        dispatch(encoder, pack, target.chroma.width, target.chroma.height)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        withExtendedLifetime(keep) {}
        if let error = buffer.error { throw error }
    }

    /// Malý obrázek do nabídky vzhledů.
    func thumbnail(_ image: CVPixelBuffer, clip: ClipSource, look: GalleryLook, grade: ClipGrade = .none,
                   strength: Double = 1, width: Int, height: Int) -> CGImage? {
        let whole = CGSize(width: clip.uprightWidth, height: clip.uprightHeight)
        let scale = min(whole.width / CGFloat(width), whole.height / CGFloat(height))
        let size = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        let crop = CGRect(x: (whole.width - size.width) / 2, y: (whole.height - size.height) / 2,
                          width: size.width, height: size.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        var keep: [CVMetalTexture] = []
        guard let planes = wrapPlanes(image, usage: .shaderRead, keep: &keep),
              let small = device.makeTexture(descriptor: d),
              let buffer = commands.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else {
            return nil
        }
        var p = Self.params(clip: clip, look: look, grade: grade, crop: Self.scaled(crop, image, clip), width: Double(width), height: Double(height))
        p.extra.x = Float(strength)
        encoder.setBytes(&p, length: MemoryLayout<GalleryParams>.stride, index: 0)
        encoder.setComputePipelineState(render)
        encoder.setTexture(planes.luma, index: 0)
        encoder.setTexture(planes.chroma, index: 1)
        encoder.setTexture(table(look, clip), index: 2)
        encoder.setTexture(small, index: 3)
        encoder.setTexture(blank, index: 4)
        dispatch(encoder, render, width, height)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        withExtendedLifetime(keep) {}
        guard buffer.error == nil else { return nil }

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        small.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Tabulka barev pro daný vzhled. Filmové se počítají, až když jsou potřeba.
    private func table(_ look: GalleryLook, _ clip: ClipSource) -> MTLTexture {
        guard let film = look.filmLook else { return lut }
        // U vlastních vzhledů se po smazání může stejný název vrátit s jinými barvami.
        let key = "\(film.name) \(clip.profile.rawValue) \(film.exposure) \(film.contrast) \(film.balance)"
        if let ready = films[key] { return ready }
        guard let made = try? Self.makeLUT(size: cubeSize, values: film.cube(clip.profile, size: cubeSize),
                                           device: device) else { return lut }
        if cubeSize > 33, films.count >= 8 { films = [:] } // velká tabulka má přes 2 MB
        films[key] = made
        return made
    }

    /// Snímek z objektivu může být menší než klip, výřez se zmenší s ním.
    private static func scaled(_ crop: CGRect, _ image: CVPixelBuffer, _ clip: ClipSource) -> CGRect {
        let share = CGFloat(CVPixelBufferGetWidth(image)) / CGFloat(max(clip.width, 1))
        return share == 1 ? crop : crop.applying(CGAffineTransform(scaleX: share, y: share))
    }

    private static func params(clip: ClipSource, look: GalleryLook, grade: ClipGrade, crop: CGRect,
                               width: Double, height: Double) -> GalleryParams {
        var p = GalleryParams()
        let rows = ColorScience.toRec709(clip.profile).transpose
        func row(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
        p.row0 = row(rows.columns.0)
        p.row1 = row(rows.columns.1)
        p.row2 = row(rows.columns.2)
        p.crop = SIMD4(Float(crop.minX), Float(crop.minY), Float(crop.width), Float(crop.height))
        // Log zůstává v matici Rec. 2020 jako originál, hotový obraz má Rec. 709.
        let kr: Float = look == .log ? 0.2627 : 0.2126
        let kb: Float = look == .log ? 0.0593 : 0.0722
        p.target = SIMD4(Float(width), Float(height), kr, kb)
        p.options = SIMD4(look.code, UInt32(clip.quarterTurns), clip.is420 ? 1 : 0, 0)
        p.extra.z = Float(clip.squeeze)
        // Log je originál pro další práci, korekce do něj nepatří.
        guard look != .log, !grade.isNeutral else { return p }
        func offset(_ place: SIMD2<Double>) -> SIMD4<Float> { row(ClipGrade.push(place)) }
        let stops = grade.gains
        p.gains = SIMD4<Float>(Float(exp2(stops.x)), Float(exp2(stops.y)), Float(exp2(stops.z)), Float(grade.contrast))
        p.tone = SIMD4<Float>(Float(grade.shadows), Float(grade.highlights), Float(grade.saturation), 1)
        p.low = offset(grade.low)
        p.mid = offset(grade.mid)
        p.high = offset(grade.high)
        p.extra.w = Float(grade.vignette)
        return p
    }

    // MARK: Paměť GPU

    private static func makeLUT(size: Int, values: [Float], device: MTLDevice) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = size
        d.height = size
        d.depth = size
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw SimpleError("Málo paměti GPU") }
        let half = values.map { Float16($0) }
        texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0,
                        withBytes: half, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
        return texture
    }

    private func workingTexture(_ width: Int, _ height: Int) throws -> MTLTexture {
        if let working, working.width == width, working.height == height { return working }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d) else { throw SimpleError("Málo paměti GPU") }
        working = texture
        return texture
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ state: MTLComputePipelineState,
                          _ width: Int, _ height: Int) {
        let w = state.threadExecutionWidth
        let group = MTLSize(width: w, height: state.maxTotalThreadsPerThreadgroup / w, depth: 1)
        let count = MTLSize(width: (width + group.width - 1) / group.width,
                            height: (height + group.height - 1) / group.height, depth: 1)
        encoder.dispatchThreadgroups(count, threadsPerThreadgroup: group)
    }

    private func wrapPlanes(_ buffer: CVPixelBuffer, usage: MTLTextureUsage,
                            keep: inout [CVMetalTexture]) -> (luma: MTLTexture, chroma: MTLTexture)? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                || format == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
              let luma = wrap(buffer, plane: 0, format: .r16Unorm, usage: usage, keep: &keep),
              let chroma = wrap(buffer, plane: 1, format: .rg16Unorm, usage: usage, keep: &keep) else { return nil }
        return (luma, chroma)
    }

    private func wrap(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat, usage: MTLTextureUsage,
                      keep: inout [CVMetalTexture]) -> MTLTexture? {
        let attributes = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, attributes, format, CVPixelBufferGetWidthOfPlane(buffer, plane),
            CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &texture)
        guard status == kCVReturnSuccess, let texture, let result = CVMetalTextureGetTexture(texture) else {
            return nil
        }
        keep.append(texture)
        return result
    }
}

// MARK: Plátno na displeji

/// Drží poslední snímek a kreslí ho, jen když se něco změní. Vzhled jde proto přepnout i při pauze.
@MainActor
final class GalleryCanvas: NSObject {
    let renderer: GalleryRenderer
    let clip: ClipSource
    var look = GalleryLook.rec709 { didSet { if look != oldValue { changed = true } } }
    var strength = 1.0 { didSet { if strength != oldValue { changed = true } } }
    var grade = ClipGrade.none { didSet { if grade != oldValue { changed = true } } }
    /// Porovnání: kde na obrazu začíná vzhled, vlevo od toho je Rec.709 bez korekcí. nil = vzhled všude.
    var split: Double? { didSet { if split != oldValue { changed = true } } }
    /// Výřez ve vzpřímených pixelech klipu, nil = celý obraz.
    var crop: CGRect? { didSet { if crop != oldValue { changed = true } } }
    var image: CVPixelBuffer? {
        didSet {
            changed = true
            stale = true
        }
    }
    /// Čas snímku v klipu.
    var time = 0.0
    /// Napodobený objektiv a dopočítaná textura filmu.
    var recipe = LensRecipe() {
        didSet {
            guard recipe != oldValue else { return }
            stale = true
            changed = true
        }
    }
    /// Přehrávač tudy dodává nové snímky, nil znamená beze změny.
    var pull: (@MainActor () -> (image: CVPixelBuffer, time: Double)?)?
    /// Jestli klip běží. Přesný výpočet objektivu počká na zastavení.
    var isMoving: (@MainActor () -> Bool)?
    /// Kam objektiv ostří, nebo proč se nepovedl.
    var report: (@MainActor (Result<LensReadout, Error>) -> Void)?

    private var changed = true
    private let stage = LensStage()
    private var lensed: CVPixelBuffer?
    private var stale = true
    private var busy = false
    private var exact = false
    private var asked = 0.0

    init(renderer: GalleryRenderer, clip: ClipSource) {
        self.renderer = renderer
        self.clip = clip
        super.init()
    }

    func refresh() { changed = true }

    /// Snímek tak, jak je právě vidět, ale ještě bez barev.
    var shown: CVPixelBuffer? { recipe.isNeeded ? lensed ?? image : image }

    /// Nejdřív rychlý výsledek, a když se obraz zastaví, spočítá se znovu pořádně.
    private func updateLens() {
        guard recipe.isNeeded, let image else {
            lensed = nil
            return
        }
        guard !busy else { return }
        let moving = isMoving?() ?? false, now = CACurrentMediaTime()
        if moving, !recipe.isNeededWhileMoving {
            lensed = nil
            stale = false
            exact = false
            return
        }
        let precise: Bool
        if stale {
            precise = false
        } else if !exact, !moving, now - asked > 0.25 {
            precise = true
        } else {
            return
        }
        stale = false
        exact = precise
        busy = true
        asked = now
        let wanted = recipe
        stage.run(image, clip: clip, time: time, recipe: wanted, quality: precise ? .full : .fast,
                  long: precise ? LensRenderer.stillLong : LensRenderer.movingLong, fresh: precise || !moving) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let made):
                guard self.recipe.isNeeded else { return }
                self.lensed = made.0
                self.changed = true
                self.report?(.success(made.1))
            case .failure(let error):
                self.exact = true // znovu se zkusí až s dalším snímkem
                self.report?(.failure(error))
            }
        }
    }

    /// Právě zobrazený snímek v plné velikosti klipu, pro uložení fotky.
    func fullFrame() async throws -> CVPixelBuffer {
        guard let image else { throw SimpleError("Není co uložit") }
        guard recipe.isNeeded else { return image }
        return try await withCheckedThrowingContinuation { done in
            stage.run(image, clip: clip, time: time, recipe: recipe, quality: .full, long: nil, fresh: true) { result in
                done.resume(with: result.map { $0.0 })
            }
        }
    }
}

extension GalleryCanvas: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { changed = true }

    func draw(in view: MTKView) {
        if let fresh = pull?() {
            time = fresh.time
            image = fresh.image
        }
        updateLens()
        guard changed, let shown else { return }
        let whole = CGRect(x: 0, y: 0, width: clip.uprightWidth, height: clip.uprightHeight)
        if renderer.draw(shown, clip: clip, look: look, grade: grade, strength: strength, split: split,
                         crop: crop ?? whole, in: view) {
            changed = false
        }
    }
}

struct GallerySurface: UIViewRepresentable {
    let canvas: GalleryCanvas
    let look: GalleryLook
    var grade = ClipGrade.none
    var strength = 1.0
    var split: Double?
    var crop: CGRect?
    var recipe = LensRecipe()

    func makeUIView(context: Context) -> MTKView {
        // Stejné nastavení jako živý náhled, aby i displej ukázal stejné barvy.
        let view = MTKView(frame: .zero, device: canvas.renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 60
        view.delegate = canvas
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        canvas.look = look
        canvas.grade = grade
        canvas.strength = strength
        canvas.split = split
        canvas.crop = crop
        canvas.recipe = recipe
    }
}
