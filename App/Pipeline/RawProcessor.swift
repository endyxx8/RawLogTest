import CoreVideo
import Foundation
import Metal
import simd

/// Musí odpovídat struktuře v Shaders.metal.
struct DevelopParams {
    var black = SIMD4<Float>()
    var gain = SIMD4<Float>()
    var row0 = SIMD4<Float>()
    var row1 = SIMD4<Float>()
    var row2 = SIMD4<Float>()
    var geometry = SIMD4<UInt32>()
    var layout = SIMD4<UInt32>()
    var sensor = SIMD4<Float>()
    var corners = SIMD4<Float>()
    var noise = SIMD4<Float>(1, 1, 1, 0)
    var bias = SIMD4<Float>()
    var tintRed = SIMD4<Float>()
    var tintBlue = SIMD4<Float>()
}

/// Musí odpovídat struktuře v Shaders.metal.
struct GrainParams {
    var threshold = SIMD4<Float>()
    var keep = SIMD4<Float>()
    var color = SIMD4<Float>(1, 1, 0, 0)
}

/// Musí odpovídat struktuře v Shaders.metal.
struct FilmParams {
    var amount = SIMD4<Float>()
    var steps = SIMD4<Float>()
    var layers = SIMD4<Float>()
    var curve = SIMD4<Float>()
    var place = SIMD4<Float>()
    var flips = SIMD4<Float>()
    var apart = SIMD4<Float>()
    var red = SIMD4<Float>(1, 0, 0, 0)
    var green = SIMD4<Float>(0, 1, 0, 0)
    var blue = SIMD4<Float>(0, 0, 1, 0)
}

/// Co se má s obrazem udělat navíc k převodu barev.
struct RawFixes {
    /// Skutečný strop senzoru jako podíl bílé z metadat.
    var saturation = 1.0
    /// Rozptyl šumu = x * jas + y.
    var noise = SIMD2<Double>(2e-4, 1e-6)
    var corners = false
    var denoise = false
    var film = FilmTexture.off
    /// Změřené rohy objektivu. Nil = vestavěné měření hlavního objektivu.
    var falloff: LensFalloff?

    var needsLevels: Bool { denoise || film != .off }
}

/// Hotový snímek pro displej.
struct MonitorFrame {
    let texture: MTLTexture
    let profile: LogTarget
    /// Lineární jas, na kterém senzor přepálí.
    let clip: Double
    /// 4 x 128 hodnot: R, G, B, jas.
    let histogram: [UInt32]
}

/// Průměrné světlo v záběru z posledních snímků. Podle něj se na filmu rozptylem zvedá černá.
private final class SceneLight: @unchecked Sendable {
    /// Lineární jas uprostřed každého sloupce histogramu. Přepaly se započítají nejvýš čtyřnásobkem bílé.
    private static let light = (0..<128).map { Float(min(ColorScience.decodeAppleLog((Double($0) + 0.5) / 128), 4)) }
    private let lock = NSLock()
    private var average: Float?

    var value: Float { lock.withLock { average ?? 0.2 } }

    /// `histogram` má jako poslední čtvrtinu jas. Mění se pozvolna, aby černá mezi snímky neposkočila.
    func add(_ histogram: [UInt32]) {
        var sum: Float = 0, count: Float = 0
        for i in 0..<128 {
            let n = Float(histogram[384 + i])
            sum += n * max(Self.light[i], 0)
            count += n
        }
        guard count > 0 else { return }
        lock.withLock { average = average.map { $0 * 0.9 + 0.1 * sum / count } ?? sum / count }
    }
}

/// Vyvolá RAW snímek na GPU: zmenšeninu pro displej a při záznamu i 10bit buffer pro enkodér.
/// Volá se jen z jedné fronty a nejvýš `maxInFlight` snímků smí být rozpracovaných.
final class RawProcessor {
    static let maxInFlight = 3

    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let develop: MTLComputePipelineState
    private let pack: MTLComputePipelineState
    private let monitor: MTLComputePipelineState
    private let developEven: MTLComputePipelineState
    private let halve: MTLComputePipelineState
    private let cleanLevel: MTLComputePipelineState
    private let cleanFinish: MTLComputePipelineState
    private let glowSource: MTLComputePipelineState
    private let glowBlur: MTLComputePipelineState
    private let makeGrain: MTLComputePipelineState
    private let cache: CVMetalTextureCache

    private var recordTexture: MTLTexture?
    private var previewTexture: MTLTexture?
    /// Obraz v pěti velikostech a prostřední tři ještě jednou po vyčištění.
    private var levels: [MTLTexture] = []
    private var cleaned: [MTLTexture] = []
    private var glow: [MTLTexture] = []
    private var grainTile: MTLTexture?
    private let sceneLight = SceneLight()
    private var slots: [(texture: MTLTexture, histogram: MTLBuffer)] = []
    private var slotIndex = 0
    private var copies: [MTLTexture] = []
    private var copyIndex = 0

    private(set) var usedCopy = false

    init(device: MTLDevice) throws {
        guard let commands = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
            throw SimpleError("Metal není k dispozici")
        }
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw SimpleError("Chybí shader \(name)") }
            return try device.makeComputePipelineState(function: function)
        }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw SimpleError("Nejde vytvořit Metal texture cache") }
        self.device = device
        self.commands = commands
        self.cache = cache
        self.develop = try pipeline("developRaw")
        self.pack = try pipeline("packVideo")
        self.monitor = try pipeline("makeMonitor")
        self.developEven = try pipeline("developEven")
        self.halve = try pipeline("halveImage")
        self.cleanLevel = try pipeline("cleanLevel")
        self.cleanFinish = try pipeline("cleanFinish")
        self.glowSource = try pipeline("glowSource")
        self.glowBlur = try pipeline("glowBlur")
        self.makeGrain = try pipeline("makeGrain")
    }

    /// Poloha červeného bodu v mozaice 2x2, nebo nil pro formát, který neumíme.
    static func redPosition(_ format: OSType) -> (x: Int, y: Int)? {
        switch format {
        case kCVPixelFormatType_14Bayer_RGGB: return (0, 0)
        case kCVPixelFormatType_14Bayer_GRBG: return (1, 0)
        case kCVPixelFormatType_14Bayer_GBRG: return (0, 1)
        case kCVPixelFormatType_14Bayer_BGGR: return (1, 1)
        default: return nil
        }
    }

    /// `output` je nil, když se jen zobrazuje. Pak se počítá v poloviční velikosti a telefon méně hřeje.
    func render(raw: CVPixelBuffer, info: RawColorInfo, fixes: RawFixes, profile: LogTarget, frame: FrameSize,
                output: CVPixelBuffer?, is420: Bool,
                completion: @escaping (Result<MonitorFrame, Error>, Double) -> Void) throws {
        let rawWidth = CVPixelBufferGetWidth(raw), rawHeight = CVPixelBufferGetHeight(raw)
        let full = frame.dimensions(rawWidth: rawWidth, rawHeight: rawHeight)
        let half = output == nil && frame.scale == 1
        let width = half ? full.width / 2 : full.width
        let height = half ? full.height / 2 : full.height
        let scale = half ? 2 : frame.scale
        var params = try Self.makeParams(raw: raw, info: info, fixes: fixes, profile: profile,
                                         width: width, height: height, scale: scale, is420: is420)
        if fixes.needsLevels { try prepareLevels(width: width, height: height) }

        let working = try workingTexture(width: width, height: height, recording: output != nil)
        let factor = max(1, (width + 1399) / 1400)
        let slot = try nextSlot(width: width / factor, height: height / factor)
        memset(slot.histogram.contents(), 0, slot.histogram.length)

        var keep: [CVMetalTexture] = [] // musí přežít až do konce práce GPU
        let input: MTLTexture
        if let direct = wrap(raw, plane: 0, format: .r16Uint, usage: .shaderRead, keep: &keep) {
            input = direct
        } else {
            input = try copy(raw)
            usedCopy = true
        }
        guard let buffer = commands.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else {
            throw SimpleError("Nejde připravit práci pro GPU")
        }
        encoder.setBytes(&params, length: MemoryLayout<DevelopParams>.stride, index: 0)
        if fixes.needsLevels {
            do {
                try developClean(encoder, input: input, output: working, neutral: info.neutral,
                                 binned: scale == 2, fixes: fixes, profile: profile)
            } catch {
                encoder.endEncoding()
                throw error
            }
        } else {
            encoder.setComputePipelineState(develop)
            encoder.setTexture(input, index: 0)
            encoder.setTexture(working, index: 1)
            dispatch(encoder, develop, working.width, working.height)
        }

        if let output {
            guard let luma = wrap(output, plane: 0, format: .r16Unorm, usage: .shaderWrite, keep: &keep),
                  let chroma = wrap(output, plane: 1, format: .rg16Unorm, usage: .shaderWrite, keep: &keep) else {
                encoder.endEncoding()
                throw SimpleError("GPU nemůže zapisovat do bufferu enkodéru")
            }
            encoder.setComputePipelineState(pack)
            encoder.setTexture(working, index: 0)
            encoder.setTexture(luma, index: 1)
            encoder.setTexture(chroma, index: 2)
            dispatch(encoder, pack, chroma.width, chroma.height)
        }

        var boxSize = UInt32(factor)
        encoder.setComputePipelineState(monitor)
        encoder.setTexture(working, index: 0)
        encoder.setTexture(slot.texture, index: 1)
        encoder.setBuffer(slot.histogram, offset: 0, index: 0)
        encoder.setBytes(&boxSize, length: 4, index: 1)
        dispatch(encoder, monitor, slot.texture.width, slot.texture.height)
        encoder.endEncoding()

        let clip = exp2(info.baselineExposure) * fixes.saturation
        let sceneLight = self.sceneLight
        buffer.addCompletedHandler { done in
            withExtendedLifetime((keep, raw, output)) {
                let time = (done.gpuEndTime - done.gpuStartTime) * 1000
                if let error = done.error {
                    completion(.failure(error), time)
                    return
                }
                let bins = slot.histogram.contents().bindMemory(to: UInt32.self, capacity: 512)
                let histogram = Array(UnsafeBufferPointer(start: bins, count: 512))
                sceneLight.add(histogram)
                completion(.success(MonitorFrame(texture: slot.texture, profile: profile, clip: clip,
                                                 histogram: histogram)), time)
            }
        }
        buffer.commit()
    }

    // MARK: Odšumění a textura filmu

    /// Kolik rozptylu zbude v detailu každé velikosti z jednotkového šumu červených, zelených a modrých bodů.
    /// Na velikost devět čísel: řádky jas, barva R-G a barva B-G. Spočítáno simulací rozkladu na čistém šumu.
    private static let fullNoise: [Double] = [
        0.09369, 0.26977, 0.09346, 0.09076, 0.07266, 0.01630, 0.01634, 0.07262, 0.09065,
        0.05323, 0.10236, 0.05317, 0.16258, 0.10463, 0.00476, 0.00477, 0.10460, 0.16243,
        0.01311, 0.02645, 0.01305, 0.10750, 0.05800, 0.00035, 0.00035, 0.05800, 0.10691,
        0.00322, 0.00654, 0.00320, 0.03823, 0.01979, 0.00004, 0.00004, 0.01976, 0.03800,
    ]
    /// Totéž pro obraz, kde jeden pixel vzniká ze čtyř bodů senzoru.
    private static let binnedNoise: [Double] = [
        0.05087, 0.10205, 0.05110, 0.81396, 0.40822, 0.00000, 0.00000, 0.40822, 0.81767,
        0.01269, 0.02540, 0.01280, 0.20304, 0.10160, 0.00000, 0.00000, 0.10160, 0.20473,
        0.00318, 0.00638, 0.00320, 0.05081, 0.02551, 0.00000, 0.00000, 0.02551, 0.05115,
        0.00080, 0.00155, 0.00080, 0.01280, 0.00619, 0.00000, 0.00000, 0.00619, 0.01276,
    ]
    private static let steps = 4
    /// Ze které velikosti se počítá záře (3 = osmina).
    private static let glowLevel = 3
    /// Kolik jasového šumu zůstane, od nejjemnějšího po nejhrubší. S texturou filmu je ho méně
    /// v nejjemnější velikosti, kde vypadá digitálně, a víc v hrubších, kde připomíná zrno.
    private static let keptGrain: [Float] = [0.6, 0.45, 0.3, 0.2]
    private static let keptUnderFilm: [Float] = [0.35, 0.45, 0.35, 0.25]

    private static func grain(level: Int, neutral: SIMD3<Double>, binned: Bool, fixes: RawFixes) -> GrainParams {
        var g = GrainParams()
        // Červená a modrá se při vyvážení bílé zesilují a šum s nimi.
        let red = 1 / (neutral.x * neutral.x), blue = 1 / (neutral.z * neutral.z)
        let table = binned ? binnedNoise : fullNoise
        let kept = fixes.film != .off ? keptUnderFilm : keptGrain
        // Polovičnímu obrazu odpovídá měkkost o jednu velikost hrubší.
        let look = fixes.film.look
        let first = binned ? 1 : 0
        let softness = (0..<steps).map { i -> Float in
            let place = i + first
            return place < look.detail.count ? look.detail[place] : 1
        }
        if fixes.denoise {
            let strength: [Double] = [1.6, 4, 4]
            for row in 0..<3 {
                let i = level * 9 + row * 3
                let energy = table[i] * red + table[i + 1] + table[i + 2] * blue
                g.threshold[row] = Float(energy * strength[row])
            }
        }
        var left = 0.0
        for i in 0..<steps {
            let energy = table[i * 9] * red + table[i * 9 + 1] + table[i * 9 + 2] * blue
            let share = Double((fixes.denoise ? kept[i] : 1) * softness[i])
            left += energy * share * share
        }
        g.keep = SIMD4(kept[level], softness[level], Float(left.squareRoot()), look.blend)
        // Barevná kresba je na filmu měkčí než jas, ale jen v jemných velikostech.
        let finer = Float(max(2 - level - first, 0)), limit = min(softness[level], 1)
        g.color = SIMD4(limit * pow(look.color.x, finer), limit * pow(look.color.y, finer),
                        look.breakup * (binned ? 0.5 : 1), 0)
        return g
    }

    private func prepareLevels(width: Int, height: Int) throws {
        if let first = levels.first, first.width == width, first.height == height { return }
        levels = []
        cleaned = []
        glow = []
        var made: [MTLTexture] = [], madeClean: [MTLTexture] = []
        for level in 0...Self.steps {
            let w = max(width >> level, 1), h = max(height >> level, 1)
            made.append(try makeTexture(w, h, .rgba16Float))
            if level > 0, level < Self.steps { madeClean.append(try makeTexture(w, h, .rgba16Float)) }
        }
        let small = made[Self.glowLevel]
        glow = try (0..<2).map { _ in try makeTexture(small.width, small.height, .rgba16Float) }
        cleaned = madeClean
        levels = made
    }

    private func grainTexture(_ encoder: MTLComputeCommandEncoder) throws -> MTLTexture {
        if let grainTile { return grainTile }
        let tile = try makeTexture(1024, 1024, .rgba16Float)
        encoder.setComputePipelineState(makeGrain)
        encoder.setTexture(tile, index: 0)
        dispatch(encoder, makeGrain, tile.width, tile.height)
        grainTile = tile
        return tile
    }

    private func developClean(_ encoder: MTLComputeCommandEncoder, input: MTLTexture, output: MTLTexture,
                              neutral: SIMD3<Double>, binned: Bool, fixes: RawFixes, profile: LogTarget) throws {
        let tile = try grainTexture(encoder)
        let smallest = levels[Self.steps]
        encoder.setComputePipelineState(developEven)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(levels[0], index: 1)
        dispatch(encoder, developEven, levels[0].width, levels[0].height)

        encoder.setComputePipelineState(halve)
        for level in 1...Self.steps {
            encoder.setTexture(levels[level - 1], index: 0)
            encoder.setTexture(levels[level], index: 1)
            dispatch(encoder, halve, levels[level].width, levels[level].height)
        }

        let look = fixes.film.look
        if fixes.film != .off {
            encoder.setComputePipelineState(glowSource)
            let source = levels[Self.glowLevel]
            encoder.setTexture(source, index: 0)
            encoder.setTexture(glow[0], index: 1)
            dispatch(encoder, glowSource, source.width, source.height)
            encoder.setComputePipelineState(glowBlur)
            for pass in 0..<2 {
                var step = SIMD2<Float>(Float(pass), look.reach)
                encoder.setBytes(&step, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                encoder.setTexture(glow[pass], index: 0)
                encoder.setTexture(glow[1 - pass], index: 1)
                dispatch(encoder, glowBlur, source.width, source.height)
            }
        }

        // Každý snímek dostane jiný kus vzorku, jinak by zrno stálo na místě jako špína na skle.
        var film = FilmParams()
        let fog = look.fog + look.flare * sceneLight.value
        film.amount = SIMD4(look.grain, look.halation, look.spill, fog)
        let pixel: Float = (binned ? 2 : 1) * 1.3 / 1024 // zrno ve vzorku má poloměr 1,3 bodu
        film.steps = SIMD4(pixel / look.fine, pixel / look.coarse, (1 - look.share).squareRoot(), look.share.squareRoot())
        film.layers = SIMD4(look.layers, 0.10)
        film.curve = SIMD4(look.shadows, look.lights, look.fade.x, look.fade.y)
        film.apart = SIMD4(look.apart.x, look.apart.y, 0, 0)
        let dyes = ColorScience.fromRec709Rows(profile)
        film.red = dyes[0]
        film.green = dyes[1]
        film.blue = dyes[2]
        // Posun jen o celé body vzorku, aby se zrno mezi snímky různě nerozmazávalo.
        func shift() -> Float { Float(Int.random(in: 0..<1024)) / 1024 }
        func flip() -> Float { Bool.random() ? 1 : -1 }
        film.place = SIMD4(shift(), shift(), shift(), shift())
        film.flips = SIMD4(flip(), flip(), flip(), flip())
        encoder.setBytes(&film, length: MemoryLayout<FilmParams>.stride, index: 2)
        encoder.setTexture(glow[0], index: 4)
        encoder.setTexture(tile, index: 5)

        // Od nejhrubšího po nejjemnější, poslední krok rovnou převede výsledek do logu.
        var clean = smallest
        for level in stride(from: Self.steps - 1, through: 0, by: -1) {
            let target = level == 0 ? output : cleaned[level - 1]
            let state = level == 0 ? cleanFinish : cleanLevel
            var grain = Self.grain(level: level, neutral: neutral, binned: binned, fixes: fixes)
            encoder.setComputePipelineState(state)
            encoder.setBytes(&grain, length: MemoryLayout<GrainParams>.stride, index: 1)
            encoder.setTexture(levels[level], index: 0)
            encoder.setTexture(levels[level + 1], index: 1)
            encoder.setTexture(clean, index: 2)
            encoder.setTexture(target, index: 3)
            dispatch(encoder, state, target.width, target.height)
            clean = target
        }
    }

    /// Ztmavení hlavního objektivu od středu k rohu, změřené ze skutečného klipu: v rohu 1,9 EV.
    static let cornerCurve = LensFalloff.curve

    private static func makeParams(raw: CVPixelBuffer, info: RawColorInfo, fixes: RawFixes, profile: LogTarget,
                                   width: Int, height: Int, scale: Int, is420: Bool) throws -> DevelopParams {
        guard let red = redPosition(CVPixelBufferGetPixelFormatType(raw)) else {
            throw SimpleError("Neznámý formát RAW dat")
        }
        let rawWidth = CVPixelBufferGetWidth(raw), rawHeight = CVPixelBufferGetHeight(raw)
        let matrix = ColorScience.cameraToTarget(info, target: profile) ?? matrix_identity_double3x3

        var p = DevelopParams()
        for site in 0..<4 {
            let x = site & 1, y = site >> 1
            let channel = (x == red.x && y == red.y) ? 0 : (x != red.x && y != red.y) ? 2 : 1
            p.black[site] = Float(info.blackLevel[site])
            p.gain[site] = Float(1 / (info.whiteLevel - info.blackLevel[site]) / info.neutral[channel])
        }
        // Kde po vyvážení bílé přepálí červená a modrá: nižší z obou je společný strop.
        let ceiling = min(1 / info.neutral.x, 1 / info.neutral.z) * fixes.saturation
        let rows = matrix.transpose
        func row(_ v: SIMD3<Double>, _ w: Double) -> SIMD4<Float> {
            SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(w))
        }
        p.row0 = row(rows.columns.0, exp2(info.baselineExposure))
        p.row1 = row(rows.columns.1, ceiling)
        p.row2 = row(rows.columns.2, 0)
        // Počátek výřezu musí být sudý, jinak by se prohodily barvy.
        let x = ((rawWidth - width * scale) / 2) & ~1
        let y = ((rawHeight - height * scale) / 2) & ~1
        p.geometry = SIMD4(UInt32(x), UInt32(y), UInt32(rawWidth), UInt32(rawHeight))
        p.layout = SIMD4(UInt32(red.x), UInt32(red.y), UInt32(scale), is420 ? 1 : 0)

        let halfWidth = Double(rawWidth) / 2, halfHeight = Double(rawHeight) / 2
        let diagonal = halfWidth * halfWidth + halfHeight * halfHeight
        p.sensor = SIMD4(Float(halfWidth), Float(halfHeight), Float(1 / diagonal), Float(fixes.saturation))
        if fixes.corners {
            let f = fixes.falloff ?? LensFalloff.builtIn
            func ev(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
            p.corners = ev(f.green)
            p.tintRed = ev(f.red - f.green)
            p.tintBlue = ev(f.blue - f.green)
            // Optická osa nemusí ležet přesně ve středu senzoru.
            let reach = diagonal.squareRoot()
            p.sensor.x = Float(halfWidth + f.center.x * reach)
            p.sensor.y = Float(halfHeight + f.center.y * reach)
        }
        p.noise = SIMD4(Float(fixes.noise.x), Float(fixes.noise.y), Float(fixes.noise.y.squareRoot()), 0)
        if fixes.denoise {
            let share = fixes.noise.x / 4
            p.bias = SIMD4(Float(share * max(1 / info.neutral.x - 0.15, 0)), Float(share * 0.85),
                           Float(share * max(1 / info.neutral.z - 0.15, 0)), 0)
        }
        return p
    }

    // MARK: Paměť GPU

    private func makeTexture(_ width: Int, _ height: Int, _ format: MTLPixelFormat,
                             storage: MTLStorageMode = .private) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = storage
        guard let texture = device.makeTexture(descriptor: d) else { throw SimpleError("Málo paměti GPU") }
        return texture
    }

    private func workingTexture(width: Int, height: Int, recording: Bool) throws -> MTLTexture {
        let current = recording ? recordTexture : previewTexture
        if let current, current.width == width, current.height == height { return current }
        let texture = try makeTexture(width, height, .rgba16Unorm)
        if recording { recordTexture = texture } else { previewTexture = texture }
        return texture
    }

    /// Víc míst, než kolik snímků se počítá a zobrazuje naráz, aby se nepřepsal obraz na displeji.
    private func nextSlot(width: Int, height: Int) throws -> (texture: MTLTexture, histogram: MTLBuffer) {
        if slots.first?.texture.width != width || slots.first?.texture.height != height {
            slots = try (0..<(Self.maxInFlight + 3)).map { _ in
                guard let histogram = device.makeBuffer(length: 512 * 4, options: .storageModeShared) else {
                    throw SimpleError("Málo paměti GPU")
                }
                return (try makeTexture(width, height, .rgba16Unorm), histogram)
            }
        }
        slotIndex = (slotIndex + 1) % slots.count
        return slots[slotIndex]
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ state: MTLComputePipelineState,
                          _ width: Int, _ height: Int) {
        let w = state.threadExecutionWidth
        let group = MTLSize(width: w, height: state.maxTotalThreadsPerThreadgroup / w, depth: 1)
        let count = MTLSize(width: (width + group.width - 1) / group.width,
                            height: (height + group.height - 1) / group.height, depth: 1)
        encoder.dispatchThreadgroups(count, threadsPerThreadgroup: group)
    }

    private func wrap(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat, usage: MTLTextureUsage,
                      keep: inout [CVMetalTexture]) -> MTLTexture? {
        let planar = CVPixelBufferIsPlanar(buffer)
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        let attributes = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, attributes, format, width, height, plane, &texture)
        guard status == kCVReturnSuccess, let texture, let result = CVMetalTextureGetTexture(texture) else {
            return nil
        }
        keep.append(texture)
        return result
    }

    /// Pomalejší záloha pro případ, že GPU nemůže číst RAW buffer napřímo.
    private func copy(_ raw: CVPixelBuffer) throws -> MTLTexture {
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        if copies.first?.width != width || copies.first?.height != height {
            copies = try (0..<(Self.maxInFlight + 1)).map { _ in
                try makeTexture(width, height, .r16Uint, storage: .shared)
            }
        }
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { throw SimpleError("RAW data nejdou přečíst") }
        copyIndex = (copyIndex + 1) % copies.count
        let texture = copies[copyIndex]
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: base, bytesPerRow: CVPixelBufferGetBytesPerRow(raw))
        return texture
    }

    /// Skutečné minimum a maximum v RAW datech, pro kontrolu černé a bílé z metadat.
    static func valueRange(_ raw: CVPixelBuffer) -> (low: Int, high: Int)? {
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(raw)
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        var low = Int.max, high = Int.min
        for y in stride(from: 0, to: height, by: 7) {
            let line = (base + y * rowBytes).assumingMemoryBound(to: UInt16.self)
            for x in stride(from: 0, to: width, by: 5) {
                let v = Int(line[x])
                low = min(low, v)
                high = max(high, v)
            }
        }
        return (low, high)
    }
}
