import CoreVideo
import Metal
import simd

/// Musí odpovídat struktuře v Lens.metal.
private struct LensParams {
    var size = SIMD4<Float>()
    var layout = SIMD4<UInt32>()
    var blur = SIMD4<Float>()
    var shape = SIMD4<Float>(1, 1, 0, 0)
    var light = SIMD4<Float>()
    var streak = SIMD4<Float>()
    var flare = SIMD4<Float>()
    var warp = SIMD4<Float>(0, 1, 1, 0)
    var stored = SIMD4<Float>()
}

/// Musí odpovídat struktuře LensFilm v Lens.metal.
private struct LensFilm {
    var amount = SIMD4<Float>()
    var steps = SIMD4<Float>()
    var layers = SIMD4<Float>()
    var curve = SIMD4<Float>()
    var place = SIMD4<Float>()
    var flips = SIMD4<Float>(1, 1, 1, 1)
    var apart = SIMD4<Float>()
    var red = SIMD4<Float>(1, 0, 0, 0)
    var green = SIMD4<Float>(0, 1, 0, 0)
    var blue = SIMD4<Float>(0, 0, 1, 0)
    var extra = SIMD4<Float>()
}

/// Musí odpovídat struktuře v Lens.metal.
private struct GhostParams {
    var place = SIMD4<Float>()
    var color = SIMD4<Float>()
}

/// Jaký film patří ke klipu a jestli už je v záznamu.
struct LensTexture: Equatable {
    var film = FilmTexture.off
    /// Klip má zrno ze záznamu. Doplní se jen tam, kde ho rozostření smazalo.
    var baked = true
}

/// Co objektiv v posledním snímku zjistil, pro ukazatele v přehrávači.
struct LensReadout: Equatable {
    /// Místo ostření ve vzpřímeném obrazu 0–1.
    var place = CGPoint(x: 0.5, y: 0.5)
    var face = false
    /// Odhad vzdálenosti ostré roviny v metrech.
    var distance = 2.0
    /// Obličeje v záběru, klepnutím na ně jde ostřit.
    var faces: [CGRect] = []
}

/// Co je v záběru jak daleko a jak moc se to má rozostřit. Počítá se pomaleji než obraz, několik snímků ho může sdílet.
struct LensView {
    let id = UUID()
    let split: LensSplit
    /// Jednotka rozostření v podílu šířky obrazu.
    let unit: Float
    let zoom: Double
    let readout: LensReadout
}

/// Sousední snímek klipu, podle kterého se pozná pohyb.
struct LensNeighbor {
    let image: CVPixelBuffer
    let time: Double
}

/// Načtené sítě. Jsou velké, rychlý i přesný výpočet proto používají tytéž.
final class LensNetShelf {
    fileprivate var nets: [String: LensNet] = [:]
}

/// Spočítá snímek tak, jak by ho nakreslil velký nebo anamorfotický objektiv. Vstup i výstup je log.
/// Jedna instance patří jednomu vláknu a pamatuje si předchozí snímek kvůli stálosti ve videu.
final class LensRenderer {
    enum Quality {
        /// Při přehrávání: malý obraz, bez sítě na vlasy.
        case fast
        /// Stojící snímek a export.
        case full
    }

    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let library: MTLLibrary
    private let cache: CVMetalTextureCache
    private var states: [String: MTLComputePipelineState] = [:]
    private var textures: [String: MTLTexture] = [:]
    private let shelf: LensNetShelf
    private var grain: MTLTexture?
    private var profile: (width: Int, buffer: MTLBuffer)?
    private let peakBuffer: MTLBuffer
    private let blank: MTLTexture

    private(set) var readout = LensReadout()

    // Stav z předchozího snímku
    private var lastTime: Double?
    private var lastDepth: Plane?
    private var lastGray: CVPixelBuffer?
    private var puller = FocusPuller()
    #if targetEnvironment(simulator)
    /// Pro zkoušku: co vyšlo z výpočtu pohybu u posledních snímků.
    static var motionNotes: [String] = []
    #endif
    private var lastFar: Float?
    private var lastNear: Float?
    /// Měřítko pochází z obličeje nebo od člověka, ne z obvyklého odhadu.
    private var scaleIsKnown = false
    /// Která hloubka už na GPU je, ať se nenahrává s každým snímkem.
    private var uploaded: [String: UUID] = [:]
    private var current: UUID?
    private var lastScale: Double?
    private var lastPeak: Float?
    private var batch: MTLCommandBuffer?
    private var lastFaces: (list: [CGRect], age: Int)?
    private var hasAlpha: Set<String> = []
    private var lastHead: SIMD4<Float>?
    private var lastHair: Float?
    private var liveTurn = 0
    private var lastMotion: (gray: CVPixelBuffer, time: Double)?

    init(shelf: LensNetShelf = LensNetShelf()) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { throw SimpleError("Metal není k dispozici") }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        guard let cache, let peak = device.makeBuffer(length: 16, options: .storageModeShared),
              let blank = device.makeTexture(descriptor: d) else { throw SimpleError("Málo paměti GPU") }
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [Float16](repeating: 0, count: 4),
                      bytesPerRow: 8)
        self.shelf = shelf
        self.device = device
        self.commands = commands
        self.library = library
        self.cache = cache
        self.peakBuffer = peak
        self.blank = blank
    }

    /// Další snímek na předchozí nenavazuje.
    func reset() {
        lastTime = nil
        lastDepth = nil
        lastGray = nil
        puller = FocusPuller()
        lastFar = nil
        lastNear = nil
        scaleIsKnown = false
        lastScale = nil
        lastPeak = nil
        lastFaces = nil
        lastHead = nil
        lastHair = nil
        lastMotion = nil
        hasAlpha = []
    }

    /// Delší strana obrazu při přehrávání a u stojícího snímku na displeji.
    static let movingLong = 1344, stillLong = 2688

    /// Rozměr výsledku v uloženém otočení, nikdy větší než klip.
    static func size(_ clip: ClipSource, long: Int?) -> (width: Int, height: Int) {
        let whole = max(clip.width, clip.height)
        guard let long, long < whole else { return (clip.width, clip.height) }
        let scale = Double(long) / Double(whole)
        func even(_ v: Int) -> Int { max(Int((Double(v) * scale / 4).rounded()) * 4, 4) }
        return (even(clip.width), even(clip.height))
    }

    /// Prázdný snímek ve stejném formátu, jako má klip.
    static func buffer(_ width: Int, _ height: Int, is420: Bool) throws -> CVPixelBuffer {
        let attributes: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, is420 ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                                                      : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                            attributes as CFDictionary, &made)
        guard let made else { throw SimpleError("Málo paměti") }
        return made
    }

    /// Odkud snímek je: rozměr v uloženém otočení, otočení a barvy.
    private struct Origin {
        let width: Int, height: Int
        let turns: Int
        let profile: LogTarget
        var is420 = true
        var squeeze = 1.0
    }

    /// Velikost výsledku určuje `output`, otočení a formát má stejné jako vstup.
    /// `next` je snímek vedle, zpřesní neostrost pohybem u věcí, které se zakrývají.
    func render(_ image: CVPixelBuffer, clip: ClipSource, recipe: LensRecipe, time: Double, quality: Quality,
                next: LensNeighbor? = nil, view: LensView? = nil, into output: CVPixelBuffer) throws {
        var keep: [CVMetalTexture] = []
        guard let sourceLuma = wrap(image, 0, .r16Unorm, .shaderRead, &keep),
              let sourceChroma = wrap(image, 1, .rg16Unorm, .shaderRead, &keep),
              let luma = wrap(output, 0, .r16Unorm, .shaderWrite, &keep),
              let chroma = wrap(output, 1, .rg16Unorm, .shaderWrite, &keep) else {
            throw SimpleError("GPU nemůže číst snímky klipu")
        }
        let origin = Origin(width: sourceLuma.width, height: sourceLuma.height, turns: clip.quarterTurns, profile: clip.profile,
                            is420: clip.is420, squeeze: clip.squeeze)
        if let last = lastTime, time < last - 0.001 || time > last + 1.5 { reset() }
        let share = quality == .fast ? 0 : ShutterMath.missing(angle: recipe.settings.shutter, exposure: recipe.exposure, fps: clip.fps)
        let motion = share > 0.02 ? try self.motion(sourceLuma, origin: origin, time: time, fps: clip.fps, quality: quality, next: next) : nil
        func draw() throws {
            var made = try develop([sourceLuma, sourceChroma], "lensLoad", origin, width: luma.width, height: luma.height,
                                   settings: recipe.settings, equivalent: recipe.equivalent, texture: recipe.texture, time: time,
                                   quality: quality, motion: motion, share: Float(share),
                                   weave: recipe.settings.weave ? FilmWeave.at(time: time, fps: clip.fps, amount: recipe.texture.film.look.weave) : .zero,
                                   sight: quality == .fast ? .given(view) : .measure)
            try run { encoder in
                try self.step(encoder, "lensPack", [made.log, luma, chroma], chroma.width, chroma.height, &made.params)
            }
        }
        if quality == .fast { try together(draw) } else { try draw() }
        withExtendedLifetime(keep) {}
    }

    /// Jen hloubka, ostření a vrstvy pro snímek klipu.
    func look(_ image: CVPixelBuffer, clip: ClipSource, recipe: LensRecipe, time: Double, long: Int?) throws -> LensView? {
        guard recipe.settings.depth else { return nil }
        var keep: [CVMetalTexture] = []
        guard let luma = wrap(image, 0, .r16Unorm, .shaderRead, &keep), let chroma = wrap(image, 1, .rg16Unorm, .shaderRead, &keep) else {
            throw SimpleError("GPU nemůže číst snímky klipu")
        }
        let origin = Origin(width: luma.width, height: luma.height, turns: clip.quarterTurns, profile: clip.profile,
                            is420: clip.is420, squeeze: clip.squeeze)
        let size = Self.size(clip, long: long)
        let made = try open([luma, chroma], "lensLoad", origin, width: size.width, height: size.height, settings: recipe.settings,
                            equivalent: recipe.equivalent, time: time, quality: .fast, measure: true)
        withExtendedLifetime(keep) {}
        return made.view
    }

    private static func liveSize(_ image: MTLTexture, long: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(long) / Double(max(image.width, image.height)))
        return (max(Int(Double(image.width) * scale / 4) * 4, 4), max(Int(Double(image.height) * scale / 4) * 4, 4))
    }

    /// Totéž pro živý náhled.
    func lookLive(_ image: MTLTexture, profile: LogTarget, turns: Int, settings: LensSettings, equivalent: Double,
                  time: Double) throws -> LensView? {
        guard settings.depth else { return nil }
        let size = Self.liveSize(image, long: 1152)
        return try open([image], "lensLoadLog", Origin(width: image.width, height: image.height, turns: turns, profile: profile),
                        width: size.width, height: size.height, settings: settings, equivalent: equivalent, time: time,
                        quality: .fast, measure: true).view
    }

    /// Přibližný obraz objektivu do živého náhledu, v logu a ve stejném otočení jako vstup. Hloubku dostane hotovou, pracuje jen GPU.
    func renderLive(_ image: MTLTexture, profile: LogTarget, turns: Int, settings: LensSettings, equivalent: Double,
                    film: FilmTexture, time: Double, view: LensView?, long: Int) throws -> MTLTexture {
        let size = Self.liveSize(image, long: long), w = size.width, h = size.height
        return try together {
            var made = try develop([image], "lensLoadLog", Origin(width: image.width, height: image.height, turns: turns, profile: profile),
                                   width: w, height: h, settings: settings, equivalent: equivalent,
                                   texture: LensTexture(film: film, baked: false), time: time, quality: .fast, sight: .given(view))
            // Předchozí obraz se ještě může kreslit na displej, proto se střídají tři.
            liveTurn = (liveTurn + 1) % 3
            let out = try make("live\(liveTurn)", w, h, .rgba16Unorm)
            try run { encoder in try self.step(encoder, "lensTurnBack", [made.log, out], w, h, &made.params) }
            return out
        }
    }

    private enum Sight {
        case measure
        case given(LensView?)
    }

    /// Obraz v lineárním světle, jeho poloviční kopie a s `measure` i hloubka rozdělená na vrstvy.
    private func open(_ sources: [MTLTexture], _ loader: String, _ origin: Origin, width: Int, height: Int, settings: LensSettings,
                      equivalent: Double, time: Double, quality: Quality,
                      measure: Bool) throws -> (sharp: MTLTexture, half: MTLTexture, view: LensView?, params: LensParams) {
        // Skok v čase nebo střih: nic z minulého snímku neplatí.
        if let last = lastTime, time < last - 0.001 || time > last + 1.5 { reset() }
        lastTime = time
        let turned = origin.turns % 2 == 1
        let w = turned ? height : width, h = turned ? width : height
        let hw = max(w / 2, 1), hh = max(h / 2, 1)

        var p = LensParams()
        p.size = SIMD4(Float(w), Float(h), Float(hw), Float(hh))
        p.layout = SIMD4(UInt32(origin.turns), origin.is420 ? 1 : 0, 0, 0)
        p.stored = SIMD4(Float(origin.width), Float(origin.height), 1, 0)

        let sharp = try make("sharp", w, h, .rgba16Float)
        let half = try make("half", hw, hh, .rgba16Float, mips: true)
        let depthNet = measure ? try net(wide: w >= h, matte: false, fine: quality == .full) : nil
        // Obraz 16:9 se do sítě roztáhne. S doplněným okrajem by popředí odhadla moc daleko.
        let depthFrame = depthNet.map { SIMD4(Float($0.width), Float($0.height), Float($0.width), Float($0.height)) }
        var gamut = Self.gamut(origin.profile)
        func brightest() -> Float { Float(ColorScience.decodeAppleLog(Double(peakBuffer.contents().load(as: UInt32.self)) / 65535)) }
        let before = batch == nil ? nil : brightest()
        memset(peakBuffer.contents(), 0, 16)
        try run { encoder in
            try self.step(encoder, loader, sources + [sharp], w, h, &p)
            encoder.setBuffer(self.peakBuffer, offset: 0, index: 1)
            try self.step(encoder, "lensHalf", [sharp, half], hw, hh, &p)
        } mips: { [half] }
        if let depthNet, var frame = depthFrame {
            var whole = SIMD4<Float>(0, 0, 1, 1)
            try run { encoder in
                encoder.setBuffer(depthNet["image"], offset: 0, index: 1)
                encoder.setBytes(&frame, length: 16, index: 2)
                encoder.setBytes(&gamut, length: MemoryLayout<simd_float4x4>.stride, index: 3)
                encoder.setBytes(&whole, length: 16, index: 4)
                try self.step(encoder, "lensNetInput", [half], depthNet.width, depthNet.height, &p)
            }
        }
        let found = before ?? brightest()
        let peak = lastPeak.map { $0 * 0.8 + found * 0.2 } ?? found
        lastPeak = peak
        p.light = SIMD4(peak, settings.depth ? Float(settings.fringe) : 0, min(max(0.3 * peak, 1.2), 4), 5)

        var view: LensView?
        if let depthNet {
            let depth = try measureDepth(depthNet, shape: Double(w) / Double(h), quality: quality)
            let focus = self.focus(depth.plane, faces: depth.faces, settings: settings, equivalent: equivalent, time: time)
            // Pás se mění pomalu, aby výřez neposkočil, když se obličej na snímek ztratí.
            let wanted = LensHead.hair(faces, near: readout.place, shape: Double(w) / Double(h))
            let hair = lastHair.map { $0 * 0.9 + wanted * 0.1 } ?? wanted
            lastHair = hair
            let focal = LensOptics.focal(equivalent: equivalent, format: settings.format)
            let radius = LensOptics.infinityRadius(focal: focal, aperture: settings.aperture, distance: focus.scale.unitDistance,
                                                   format: settings.format, width: 1) * settings.strength(equivalent: equivalent)
            let unit = min(max(radius, 1e-5), 0.045)
            let split = LensSplit(depth: depth.plane, focus: focus.value, far: focus.far, side: settings.side, hair: hair,
                                  span: Float(focus.scale.span), nearest: Float(min(4, max(0.09 / unit, 1))))
            let zoom = settings.breathing ? min(LensOptics.breathing(focal: focal, distance: focus.distance), 1.12) : 1
            view = LensView(split: split, unit: Float(unit), zoom: zoom, readout: readout)
        }
        return (sharp, half, view, p)
    }

    /// `width` a `height` je velikost výsledku v uloženém otočení. Vrací vzpřímený log.
    private func develop(_ sources: [MTLTexture], _ loader: String, _ origin: Origin, width: Int, height: Int,
                         settings: LensSettings, equivalent: Double, texture: LensTexture, time: Double,
                         quality: Quality, motion: MTLTexture? = nil, share: Float = 0,
                         weave: SIMD3<Double> = .zero, sight: Sight) throws -> (log: MTLTexture, params: LensParams) {
        // 1. Obraz v lineárním světle, hloubka, ostření a vrstvy
        var measures = false
        if case .measure = sight { measures = settings.depth }
        let opened = try open(sources, loader, origin, width: width, height: height, settings: settings, equivalent: equivalent,
                              time: time, quality: quality, measure: measures)
        let sharp = opened.sharp, half = opened.half
        var p = opened.params, view = opened.view
        if case .given(let ready) = sight, settings.depth {
            view = ready
            hasAlpha = [] // bez pohybu mezi snímky by se výřez při ustálení rozmazal
        }
        current = view?.id
        let w = sharp.width, h = sharp.height, hw = half.width, hh = half.height
        let turned = origin.turns % 2 == 1
        var gamut = Self.gamut(origin.profile)

        // 2. Optika
        let split = view?.split, zoom = view?.zoom ?? 1
        if let view {
            p.blur = SIMD4(view.unit * Float(hw), quality == .full ? 13 : 5, Float(settings.blades), 1)
            p.shape.z = Float(settings.catEye)
            p.shape.w = Float(settings.ring)
        }
        if settings.anamorphic {
            // Pro stejně široký záběr má anamorfot delší ohnisko a větší clonu. Vodorovně rozostřuje jako kulatý objektiv,
            // svisle tolikrát víc, kolikrát stlačuje. Poloměr je proto svislý a do šířky se zmenší.
            let squeeze = Float(max(settings.squeeze, 1))
            p.blur.x *= squeeze
            p.shape.x = 1 / squeeze
        }
        if origin.squeeze > 1 {
            // Se skutečným nástavcem je obraz v souboru stlačený a kotoučky v něm dvojnásob užší.
            let share = Float(1 / (origin.squeeze * origin.squeeze))
            if turned { p.shape.y *= share } else { p.shape.x *= share }
        }

        // 3. Vrstvy a jejich rozostření
        let bright = try make("bright", hw, hh, .rgba16Float, mips: true)
        try run { encoder in try self.step(encoder, "lensBright", [half, bright], hw, hh, &p) } mips: { [bright] }
        var composed: MTLTexture
        if let split {
            composed = try focusImage(sharp: sharp, bright: bright, split: split, params: &p, gamut: &gamut, quality: quality)
        } else {
            composed = sharp
        }
        if let motion {
            let trailed = try make("trailed", w, h, .rgba16Float), still = composed
            var open = SIMD4<Float>(share, 0.12, quality == .full ? 48 : 12, Float(max(origin.width, origin.height)) / Float(max(w, h)))
            try run { encoder in
                encoder.setBytes(&open, length: 16, index: 1)
                try self.step(encoder, "lensShutter", [still, motion, trailed], w, h, &p)
            }
            composed = trailed
        }

        // 4. Odlesky, tvar obrazu, film a uložení
        let log = try finish(composed, bright: bright, settings: settings, texture: texture, target: origin.profile, zoom: zoom, weave: weave,
                             shrunk: Float(max(origin.width, origin.height)) / Float(max(w, h)), params: &p)
        return (log, p)
    }

    // MARK: Pohyb

    /// Posun každého bodu za jeden snímek, nil = není s čím srovnávat.
    private func motion(_ luma: MTLTexture, origin: Origin, time: Double, fps: Double, quality: Quality,
                        next: LensNeighbor?) throws -> MTLTexture? {
        let turned = origin.turns % 2 == 1, tall = Double(origin.height) / origin.squeeze
        let across = turned ? tall : Double(origin.width), down = turned ? Double(origin.width) : tall
        let scale = min(504 / max(across, down), 1)
        let w = max(Int(across * scale / 4) * 4, 16), h = max(Int(down * scale / 4) * 4, 16)

        func gray(_ source: MTLTexture) throws -> CVPixelBuffer {
            var keep: [CVMetalTexture] = []
            guard let made = LensEye.empty(width: w, height: h),
                  let target = wrap(made, 0, .r8Unorm, .shaderWrite, &keep) else { throw SimpleError("Málo paměti") }
            var p = LensParams()
            p.layout.x = UInt32(origin.turns)
            p.stored = SIMD4(Float(origin.width), Float(origin.height), Float(origin.squeeze), 0)
            try run { encoder in try self.step(encoder, "lensGray", [source, target], w, h, &p) }
            withExtendedLifetime(keep) {}
            return made
        }
        let now = try gray(luma)
        let old = lastMotion
        lastMotion = (now, time)

        let mine = LensEye.bytes(now)
        typealias Side = (flow: (x: [Float], y: [Float]), gray: CVPixelBuffer, gap: Double)
        var sides: [Side] = []
        if let old, CVPixelBufferGetWidth(old.gray) == w, CVPixelBufferGetHeight(old.gray) == h {
            let gap = (old.time - time) * fps
            if gap < -0.5, gap > -4.5, let flow = FlowMath.flow(now: mine, old: LensEye.bytes(old.gray), width: w, height: h) {
                sides.append((flow, old.gray, gap))
            }
        }
        if let next {
            let gap = (next.time - time) * fps
            var keep: [CVMetalTexture] = []
            if abs(gap) > 0.5, abs(gap) < 4.5, let source = wrap(next.image, 0, .r16Unorm, .shaderRead, &keep) {
                let other = try gray(source)
                if let flow = FlowMath.flow(now: mine, old: LensEye.bytes(other), width: w, height: h) { sides.append((flow, other, gap)) }
            }
            withExtendedLifetime(keep) {}
        }
        #if targetEnvironment(simulator)
        let longest = sides.map { side in zip(side.flow.x, side.flow.y).map { hypotf($0 * Float(w), $1 * Float(h)) }.max() ?? 0 }
        Self.motionNotes.append("pohyb \(String(format: "%.3f", time)) s: jas \(mine.reduce(0) { $0 + Int($1) } / max(mine.count, 1)), sousedů \(sides.count), nejdelší posun \(longest)")
        #endif
        guard let first = sides.first else { return nil }
        var field = ShutterMath.field(first.flow, width: w, height: h, gap: first.gap)
        if sides.count > 1 {
            let second = sides[1]
            field = ShutterMath.join(
                field, ShutterMath.mismatch(mine, LensEye.bytes(first.gray), first.flow, width: w, height: h),
                ShutterMath.field(second.flow, width: w, height: h, gap: second.gap),
                ShutterMath.mismatch(mine, LensEye.bytes(second.gray), second.flow, width: w, height: h))
        }
        var pairs = [Float16](repeating: 0, count: w * h * 2)
        for i in 0..<w * h {
            pairs[2 * i] = Float16(field.x[i])
            pairs[2 * i + 1] = Float16(field.y[i])
        }
        let texture = try make("motion", w, h, .rg16Float, shared: true)
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pairs, bytesPerRow: w * 4)
        return texture
    }

    // MARK: Hloubka a ostření

    private func measureDepth(_ net: LensNet, shape: Double, quality: Quality) throws -> (plane: Plane, faces: [CGRect]) {
        // Mapa dostane zpátky poměr stran záběru, aby okolí hran bylo ve všech směrech stejně široké.
        let wide = Double(net.width) / Double(net.height) <= shape
        let width = wide ? net.width : Int((Double(net.height) * shape).rounded())
        let height = wide ? Int((Double(net.width) / shape).rounded()) : net.height
        let raw = try net.run()
        var plane = PlaneMath.resized(Plane(net.width, net.height, raw.map { max(Float($0), 0) }), width, height)
        let gray = LensEye.gray(net["image"], netWidth: net.width, netHeight: net.height, width: width, height: height)
        let faces: [CGRect]
        if quality == .fast, let last = lastFaces, last.age < 2 { // obličej se mezi dvěma měřeními daleko nedostane
            faces = last.list
            lastFaces = (last.list, last.age + 1)
        } else {
            faces = gray.map { LensEye.faces($0) } ?? []
            lastFaces = (faces, 0)
        }

        var flow: (x: [Float], y: [Float])?
        if let old = lastDepth, old.width == width, old.height == height {
            if quality == .full, let gray, let lastGray { flow = LensEye.flow(from: lastGray, to: gray) }
            var moved = old
            if let flow {
                for y in 0..<height {
                    for x in 0..<width {
                        let i = y * width + x
                        let u = Int((Float(x) + flow.x[i] * Float(width)).rounded())
                        let v = Int((Float(y) + flow.y[i] * Float(height)).rounded())
                        moved.values[i] = old[min(max(u, 0), width - 1), min(max(v, 0), height - 1)]
                    }
                }
            }
            var new: [Float] = [], before: [Float] = []
            for i in stride(from: 0, to: plane.values.count, by: 29) {
                new.append(plane.values[i])
                before.append(moved.values[i])
            }
            let fit = DepthScale.fit(new, to: before)
            // Měřítko se pomalu vrací k tomu, co říká síť, aby se chyba nehromadila.
            let a = 1 + (fit.a - 1) * 0.95, b = fit.b * 0.95
            let floor = max(plane.quantile(0.5), 0.05)
            for i in 0..<plane.values.count {
                let value = max(plane.values[i] * a + b, 0), old = moved.values[i]
                // Rychlý výpočet pohyb nezná, ustálí proto jen místa, která se skoro nezměnila.
                guard flow != nil || quality == .fast else { plane.values[i] = value; continue }
                let change = abs(value - old) / max(old, floor)
                let t = min(max((change - 0.06) / 0.10, 0), 1)
                plane.values[i] = value + (old - value) * (flow == nil ? 0.5 : 0.7) * (1 - t * t * (3 - 2 * t))
            }
        }
        lastDepth = plane
        lastGray = gray
        if let flow {
            var pairs = [Float16](repeating: 0, count: width * height * 2)
            for i in 0..<width * height {
                pairs[2 * i] = Float16(flow.x[i])
                pairs[2 * i + 1] = Float16(flow.y[i])
            }
            let texture = try make("flow", width, height, .rg16Float, shared: true)
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pairs, bytesPerRow: width * 4)
        } else {
            hasAlpha = [] // bez pohybu mezi snímky by se výřez při ustálení rozmazal
        }
        return (plane, faces)
    }

    private func focus(_ depth: Plane, faces: [CGRect], settings: LensSettings, equivalent: Double,
                       time: Double) -> (value: Float, far: Float, distance: Double, scale: FocusScale) {
        let nowFar = depth.quantile(0.005), nowNear = depth.quantile(0.98)
        let far = lastFar.map { $0 * 0.85 + nowFar * 0.15 } ?? nowFar
        let near = max(lastNear.map { $0 * 0.85 + nowNear * 0.15 } ?? nowNear, far + 1e-3)
        lastFar = far
        lastNear = near

        func target(_ key: FocusKey) -> (value: Float, place: CGPoint, face: CGRect?) {
            let place = CGPoint(x: key.x, y: key.y)
            func gap(_ r: CGRect) -> CGFloat { hypot(r.midX - place.x, r.midY - place.y) }
            if key.face, let face = faces.min(by: { gap($0) < gap($1) }) {
                let radius = max(Int(Double(face.width) * Double(depth.width) * 0.2), 1)
                return (depth.median(x: face.midX, y: face.midY, radius: radius), CGPoint(x: face.midX, y: face.midY), face)
            }
            return (depth.median(x: key.x, y: key.y, radius: max(depth.width / 80, 2)), place, nil)
        }
        let plan = settings.focus(at: time)
        let to = target(plan.to)
        var value = to.value
        if plan.share < 1 {
            let from = target(plan.from)
            value = from.value + (to.value - from.value) * Float(plan.share)
            puller.set(value)
        } else {
            value = puller.follow(to.value, time: time, sure: to.face != nil)
        }

        // Síť zná jen poměry. Skutečné měřítko dá velikost obličeje nebo vzdálenost zadaná ručně, jinak obvyklý záběr.
        let least = 0.004 * Double(near - far)
        let share = max(Double((plan.share < 1 ? to.value : value) - far), least)
        var scale = lastScale ?? FocusScale.usual(near: Double(near), far: Double(far))
        if let distance = settings.distance {
            scale = share * distance
            scaleIsKnown = true
        } else if let face = to.face ?? faces.max(by: { $0.width < $1.width }) {
            let at = max(Double(depth.median(x: face.midX, y: face.midY, radius: 3) - far), least)
            let now = at * LensOptics.distance(faceWidth: face.width, equivalent: equivalent)
            scale = scaleIsKnown ? scale * 0.9 + now * 0.1 : now
            scaleIsKnown = true
        } else if !scaleIsKnown {
            scale = scale * 0.9 + FocusScale.usual(near: Double(near), far: Double(far)) * 0.1
        }
        lastScale = scale
        let span = FocusScale.span(focus: Double(value), near: Double(near), far: Double(far))
        let distance = min(max(scale / max(Double(value - far), least), 0.2), 60)
        readout = LensReadout(place: to.place, face: to.face != nil, distance: distance, faces: faces)
        return (value, far, distance, FocusScale(scale: scale, span: span))
    }

    // MARK: Hloubka ostrosti

    private func focusImage(sharp: MTLTexture, bright: MTLTexture, split: LensSplit, params p: inout LensParams,
                            gamut: inout simd_float4x4, quality: Quality) throws -> MTLTexture {
        var rest = bright
        var over: Cut?, front: Cut?
        if let layer = split.overlay { over = try cut(layer, "over", from: rest, params: &p, gamut: &gamut, quality: quality) }
        if let over { rest = over.back }
        let restForFront = rest
        if let layer = split.front { front = try cut(layer, "front", from: rest, params: &p, gamut: &gamut, quality: quality) }
        if let front { rest = front.back }

        let backRadius = try upload("backRadius", split.back)
        let backBlur = try blur("back", image: rest, radius: backRadius, plane: split.back, params: &p)
        var frontRadius = blank, frontBlur = blank, overBlur = blank
        if let front, let layer = split.front {
            frontRadius = try upload("frontRadius", layer.radius)
            frontBlur = try blur("front", image: front.front, radius: frontRadius, plane: layer.radius, params: &p)
        }
        if let over, let layer = split.overlay {
            let radius = try upload("overRadius", layer.radius)
            overBlur = try blur("over", image: over.front, radius: radius, plane: layer.radius, params: &p)
        }
        p.layout.z = front == nil ? 0 : 1
        p.layout.w = over == nil ? 0 : 1
        let out = try make("composed", sharp.width, sharp.height, .rgba16Float)
        try run { encoder in
            try self.step(encoder, "lensCompose",
                          [sharp, backBlur, backRadius, front?.color ?? self.blank, frontBlur, frontRadius,
                           front?.alpha ?? self.blank, front?.guide ?? self.blank, overBlur, over?.alpha ?? self.blank,
                           restForFront, out], out.width, out.height, &p)
        }
        return out
    }

    private struct Cut {
        let alpha: MTLTexture
        let guide: MTLTexture
        /// Doplněné pozadí v malém rozlišení.
        let color: MTLTexture
        /// Vrstva sama a obraz bez ní, poloviční rozlišení se zmenšeninami.
        let front: MTLTexture
        let back: MTLTexture
    }

    /// Vyřízne přední vrstvu i s vlasy a doplní, co je za ní.
    private func cut(_ layer: LensLayer, _ name: String, from image: MTLTexture, params p: inout LensParams,
                     gamut: inout simd_float4x4, quality: Quality) throws -> Cut {
        let trimap = try upload(name + "Trimap", layer.trimap), away = try upload(name + "Away", layer.away)
        let wide = image.width >= image.height
        let aw: Int, ah: Int
        var frame = SIMD4<Float>(), box = SIMD4<Float>(0, 0, 1, 1)
        var net: LensNet?, matte: MTLBuffer?
        if quality == .full {
            let made = try self.net(wide: wide, matte: true)
            frame = Self.frame(made, image.width, image.height)
            // Krytí má dvojnásobnou velikost sítě, aby se do něj vešel i detail hlavy z druhého průchodu.
            aw = Int(frame.z) * 2
            ah = Int(frame.w) * 2
            net = made
            var gamutCopy = gamut
            try run { encoder in
                encoder.setBytes(&frame, length: 16, index: 2)
                encoder.setBytes(&gamutCopy, length: MemoryLayout<simd_float4x4>.stride, index: 3)
                encoder.setBytes(&box, length: 16, index: 4)
                encoder.setBuffer(made["image"], offset: 0, index: 1)
                try self.step(encoder, "lensNetInput", [image], made.width, made.height, &p)
                encoder.setBuffer(made["trimap"], offset: 0, index: 1)
                try self.step(encoder, "lensNetTrimap", [trimap], made.width, made.height, &p)
            }
            matte = try matteBuffer(made)
        } else {
            aw = image.width / 2
            ah = image.height / 2
        }
        let raw = try make(name + "Raw", aw, ah, .r16Float, mips: true)
        let before = try make(name + "Before", aw, ah, .r16Float)
        let alpha = try make(name + "Alpha", aw, ah, .r16Float, mips: true)
        let guideRaw = try make(name + "GuideRaw", aw, ah, .rg16Float), guide = try make(name + "Guide", aw, ah, .rg16Float)
        let steadied = hasAlpha.contains(name)
        var amount = SIMD2<Float>(steadied ? 0.6 : 0, 1)
        var reach: Int32 = quality == .full ? 3 : 5
        let flow = steadied ? textures["flow"] ?? blank : blank
        try run { encoder in
            if let matte {
                encoder.setBuffer(matte, offset: 0, index: 1)
                encoder.setBytes(&frame, length: 16, index: 2)
                try self.step(encoder, "lensAlphaRaw", [trimap, raw], aw, ah, &p)
            } else {
                try self.step(encoder, "lensAlphaFast", [trimap, away, raw], aw, ah, &p)
            }
        } mips: { [raw] }
        var found = raw
        // Rozmazané popředí vlasy neukáže, druhý průchod je jen pro osobu.
        if let net, name == "front" {
            var part = SIMD4(Float(net.width), Float(net.height), Float(net.width), Float(net.height))
            if let head = headBox(wide: wide, width: image.width, height: image.height) { box = head } else { part = frame }
            var gamutCopy = gamut
            try run { encoder in
                encoder.setBytes(&part, length: 16, index: 2)
                encoder.setBytes(&gamutCopy, length: MemoryLayout<simd_float4x4>.stride, index: 3)
                encoder.setBytes(&box, length: 16, index: 4)
                encoder.setBuffer(net["image"], offset: 0, index: 1)
                try self.step(encoder, "lensNetInput", [image], net.width, net.height, &p)
                encoder.setBuffer(net["trimap"], offset: 0, index: 1)
                try self.step(encoder, "lensNetTrimapFine", [trimap, raw], net.width, net.height, &p)
            }
            let second = try matteBuffer(net)
            let merged = try make(name + "Merged", aw, ah, .r16Float, mips: true)
            try run { encoder in
                encoder.setBuffer(second, offset: 0, index: 1)
                encoder.setBytes(&part, length: 16, index: 2)
                encoder.setBuffer(net["trimap"], offset: 0, index: 3)
                encoder.setBytes(&box, length: 16, index: 4)
                try self.step(encoder, "lensAlphaMerge", [raw, merged], aw, ah, &p)
            } mips: { [merged] }
            found = merged
            amount.y = 0.3 // stopy pozadí odstranil už druhý průchod
        }
        let source = found
        try run { encoder in
            encoder.setBytes(&amount, length: 8, index: 1)
            try self.step(encoder, "lensAlphaClean", [source, away, before, flow, alpha], aw, ah, &p)
        } mips: { [alpha] } copy: { [(alpha, before)] }
        hasAlpha.insert(name)
        try run { encoder in
            encoder.setBytes(&reach, length: 4, index: 1)
            try self.step(encoder, "lensGuide", [alpha, image, guideRaw], aw, ah, &p)
            try self.step(encoder, "lensGuideSoft", [guideRaw, guide], aw, ah, &p)
        }

        let color = try paint(name, image: image, alpha: alpha, params: &p, rounds: quality == .full ? 10 : 4)
        let front = try make(name + "Front", image.width, image.height, .rgba16Float, mips: true)
        let back = try make(name + "Back", image.width, image.height, .rgba16Float, mips: true)
        try run { encoder in
            try self.step(encoder, "lensSplit", [image, alpha, guide, color, front, back], front.width, front.height, &p)
        } mips: { [front, back] }
        return Cut(alpha: alpha, guide: guide, color: color, front: front, back: back)
    }

    private func matteBuffer(_ net: LensNet) throws -> MTLBuffer {
        let values = try net.run()
        guard let buffer = device.makeBuffer(bytes: values, length: values.count * 2, options: .storageModeShared) else {
            throw SimpleError("Málo paměti GPU")
        }
        return buffer
    }

    private var faces: [CGRect] {
        #if targetEnvironment(simulator)
        if let known = DemoLens.face { return [known] }
        #endif
        return readout.faces
    }

    /// Okolí hlavy, na kterou se ostří, ve stejném poměru stran jako síť. nil = obličej není vidět nebo je přes celý obraz.
    private func headBox(wide: Bool, width: Int, height: Int) -> SIMD4<Float>? {
        guard let box = LensHead.box(faces, near: readout.place, wide: wide, width: width, height: height) else {
            lastHead = nil
            return nil
        }
        // Výřez se drží na místě, dokud v něm hlava pohodlně je. Jinak by se vlasy třepaly s každým cuknutím.
        if let last = lastHead, abs(last.x + last.z / 2 - box.x - box.z / 2) < 0.08 * box.z,
           abs(last.y + last.w / 2 - box.y - box.w / 2) < 0.08 * box.w, abs(last.z / box.z - 1) < 0.12 { return last }
        lastHead = box
        return box
    }

    /// Odhad barvy pozadí pod vlasy a za osobou, od nejmenšího obrázku po velikost krytí.
    private func paint(_ name: String, image: MTLTexture, alpha: MTLTexture, params p: inout LensParams,
                       rounds: Int) throws -> MTLTexture {
        // Barvy jsou hladké, stačí jim poloviční velikost přesného krytí.
        let part = alpha.width > image.width / 2 ? 2 : 1
        var sizes = [(alpha.width / part, alpha.height / part)]
        while let last = sizes.last, min(last.0, last.1) > 4 { sizes.append(((last.0 + 1) / 2, (last.1 + 1) / 2)) }
        var result = blank
        try run { encoder in
            var front = self.blank, back = self.blank
            for (level, size) in sizes.enumerated().reversed() {
                let pair = try (0..<2).map { n in
                    (try self.make("paintF\(level)\(n)", size.0, size.1, .rgba16Float),
                     try self.make("\(name)PaintB\(level)\(n)", size.0, size.1, .rgba16Float))
                }
                let smallest = level == sizes.count - 1
                // Na nejmenším obrázku se hodnoty musejí stihnout rozlít přes celou plochu.
                for round in 0..<(smallest ? 24 : rounds) {
                    var first: UInt32 = smallest && round == 0 ? 2 : 0
                    encoder.setBytes(&first, length: 4, index: 1)
                    let target = pair[round % 2]
                    try self.step(encoder, "lensPaint", [image, alpha, front, back, target.0, target.1], size.0, size.1, &p)
                    front = target.0
                    back = target.1
                }
            }
            result = back
        }
        return result
    }

    private func blur(_ name: String, image: MTLTexture, radius: MTLTexture, plane: Plane,
                      params p: inout LensParams) throws -> MTLTexture {
        let ready = textures[name + "Reach"]
        let reach: MTLTexture
        if let ready, let current, uploaded[name + "Reach"] == current {
            reach = ready
        } else {
            reach = try upload(name + "Reach", Self.reach(plane, infinity: p.blur.x, width: image.width))
        }
        let out = try make(name + "Blur", image.width, image.height, .rgba16Float)
        try run { encoder in
            try self.step(encoder, "lensBlur", [image, radius, reach, out], out.width, out.height, &p)
        }
        return out
    }

    /// Jak velké kotoučky sem můžou dosáhnout. V místech s malým rozostřením se pak projde jen malé okolí.
    static func reach(_ plane: Plane, infinity: Float, width: Int) -> Plane {
        var small = Plane(max(plane.width / 4, 1), max(plane.height / 4, 1))
        for y in 0..<small.height {
            for x in 0..<small.width {
                var best: Float = 0
                for j in 0..<4 {
                    for i in 0..<4 { best = max(best, abs(plane[min(x * 4 + i, plane.width - 1), min(y * 4 + j, plane.height - 1)])) }
                }
                small[x, y] = best
            }
        }
        guard infinity > 0, let largest = small.values.max(), largest > 0 else { return small }
        let cells = Float(small.width) / Float(width) // z polovičních bodů na políčka
        var out = small
        var step = largest
        for _ in 0..<4 {
            var strong = small
            for i in 0..<strong.values.count where strong.values[i] <= step * 0.5 { strong.values[i] = 0 }
            let spread = PlaneMath.spread(strong, radius: Int((step * infinity * cells).rounded(.up)) + 1, largest: true)
            for i in 0..<out.values.count { out.values[i] = max(out.values[i], min(spread.values[i], step)) }
            step *= 0.5
        }
        return out
    }

    // MARK: Odlesky a film

    private func finish(_ image: MTLTexture, bright: MTLTexture, settings: LensSettings, texture: LensTexture, target: LogTarget,
                        zoom: Double, weave: SIMD3<Double>, shrunk: Float, params p: inout LensParams) throws -> MTLTexture {
        let w = image.width, h = image.height
        var streak = blank, ghostImage = blank
        p.warp = SIMD4(0, Float(zoom), Float(zoom), 0)
        if settings.anamorphic {
            let level = settings.kind.levels, color = settings.kind.streak
            p.streak = SIMD4(color.x, color.y, color.z, Float(level.streak * settings.streak) * 0.9)
            p.flare = SIMD4(Float(level.ghosts * settings.ghosts) * 0.02, Float(level.veil * settings.veil),
                            Float(level.soft * settings.bend), Float(level.dark))
            // Anamorfot při ostření mění hlavně výšku obrazu.
            // Širokoúhlé anamorfoty prohýbají víc než dlouhé.
            p.warp = SIMD4(Float(level.bend * settings.bend * (settings.isWide ? 1.8 : 1)), Float(1 + (zoom - 1) * 0.4), Float(1 + (zoom - 1) * 1.6),
                           settings.kind == .vintage ? 0.0012 : 0)
            let lw = max(w / 8, 8), lh = max(h / 2, 8)
            let lights = try make("lights", lw, lh, .rgba16Float, mips: true)
            streak = try make("streak", lw, lh, .rgba16Float)
            ghostImage = try make("ghosts", max(w / 4, 8), max(h / 4, 8), .rgba16Float)
            if profile?.width != lw {
                let values = LensFlare.streakProfile(width: lw)
                guard let buffer = device.makeBuffer(bytes: values, length: values.count * 4, options: .storageModeShared) else {
                    throw SimpleError("Málo paměti GPU")
                }
                profile = (lw, buffer)
            }
            var ghosts = LensFlare.ghosts.map { g in
                GhostParams(place: SIMD4(g.place.x, g.place.y, g.size.x, g.size.y),
                            color: SIMD4(g.color.x, g.color.y, g.color.z, g.power))
            }
            if settings.kind == .vintage { for i in ghosts.indices { ghosts[i].color = SIMD4(1, 0.62, 0.35, ghosts[i].color.w) } }
            var count = UInt32(ghosts.count)
            try run { encoder in try self.step(encoder, "lensLights", [bright, lights], lw, lh, &p) } mips: { [lights] }
            let streakImage = streak, ghostTarget = ghostImage
            try run { encoder in
                encoder.setBuffer(self.profile?.buffer, offset: 0, index: 1)
                try self.step(encoder, "lensStreak", [lights, streakImage], lw, lh, &p)
                encoder.setBytes(&ghosts, length: MemoryLayout<GhostParams>.stride * ghosts.count, index: 1)
                encoder.setBytes(&count, length: 4, index: 2)
                try self.step(encoder, "lensGhosts", [lights, ghostTarget], ghostTarget.width, ghostTarget.height, &p)
            }
        }

        let look = texture.film.look
        var film = LensFilm()
        var glow = blank, tile = blank
        if texture.film != .off {
            tile = try grainTile()
            // Kolik světla je v záběru, podle toho se na filmu rozptylem zvedá černá.
            // V malém náhledu by se zrno místo zprůměrování zvětšilo, proto je slabší.
            let shrink = 1 + 0.6 * max(shrunk - 1, 0)
            film.amount = SIMD4(look.grain / shrink, look.halation, look.spill, look.fog + look.flare * 0.2)
            let pixel: Float = 1.3 / 1024 * 4032 / Float(max(w, h))
            film.steps = SIMD4(pixel / look.fine, pixel / look.coarse, (1 - look.share).squareRoot(), look.share.squareRoot())
            film.layers = SIMD4(look.layers, 0.10)
            film.curve = SIMD4(look.shadows, look.lights, look.fade.x, look.fade.y)
            film.apart = SIMD4(look.apart.x, look.apart.y, 0, 0)
            let dyes = ColorScience.fromRec709Rows(target)
            film.red = dyes[0]
            film.green = dyes[1]
            film.blue = dyes[2]
            func shift() -> Float { Float(Int.random(in: 0..<1024)) / 1024 }
            func flip() -> Float { Bool.random() ? 1 : -1 }
            film.place = SIMD4(shift(), shift(), shift(), shift())
            film.flips = SIMD4(flip(), flip(), flip(), flip())
            film.extra = SIMD4(texture.baked ? 1 : 0, Float((weave.x * Double(w)).rounded()), Float((weave.y * Double(h)).rounded()), Float(weave.z))
            if !texture.baked {
                let gw = max(w / 8, 1), gh = max(h / 8, 1)
                let glows = [try make("glow0", gw, gh, .rgba16Float), try make("glow1", gw, gh, .rgba16Float)]
                try run { encoder in
                    try self.step(encoder, "lensGlow", [image, glows[0]], gw, gh, &p)
                    for pass in 0..<2 {
                        var step = SIMD2<Float>(Float(pass), look.reach)
                        encoder.setBytes(&step, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                        try self.step(encoder, "glowBlur", [glows[pass], glows[1 - pass]], gw, gh, &p)
                    }
                }
                glow = glows[0]
            }
        }
        let out = try make("log", w, h, .rgba16Unorm)
        let glowImage = glow, tileImage = tile, streakImage = streak, ghosts = ghostImage
        try run { encoder in
            encoder.setBytes(&film, length: MemoryLayout<LensFilm>.stride, index: 1)
            try self.step(encoder, "lensFinish", [image, streakImage, ghosts, bright, glowImage, tileImage, out], w, h, &p)
        }
        return out
    }

    private func grainTile() throws -> MTLTexture {
        if let grain { return grain }
        let tile = try make("grain", 1024, 1024, .rgba16Float)
        var p = LensParams()
        try run { encoder in try self.step(encoder, "makeGrain", [tile], 1024, 1024, &p) }
        grain = tile
        return tile
    }

    // MARK: Pomocné

    private func net(wide: Bool, matte: Bool, fine: Bool = false) throws -> LensNet {
        let name = (matte ? "Vlasy" : "Hloubka") + (wide ? "Sirka" : "Vyska") + (fine ? "Jemna" : "")
        if let ready = shelf.nets[name] { return ready }
        let long = matte ? 1024 : fine ? 700 : 518, short = matte ? 768 : fine ? 532 : 392
        let made = try LensNet(name, width: wide ? long : short, height: wide ? short : long,
                               inputs: matte ? ["image": 3, "trimap": 1] : ["image": 3],
                               output: matte ? "alpha" : "depth", device: device)
        shelf.nets[name] = made
        return made
    }

    /// Rozměr sítě a kolik z ní zabere obraz se zachovaným poměrem stran.
    private static func frame(_ net: LensNet, _ w: Int, _ h: Int) -> SIMD4<Float> {
        let scale = min(Double(net.width) / Double(w), Double(net.height) / Double(h))
        let cw = min(Int((Double(w) * scale).rounded()), net.width), ch = min(Int((Double(h) * scale).rounded()), net.height)
        return SIMD4(Float(net.width), Float(net.height), Float(cw), Float(ch))
    }

    private static func gamut(_ profile: LogTarget) -> simd_float4x4 {
        let m = ColorScience.toRec709(profile)
        func column(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
        return simd_float4x4(columns: (column(m.columns.0), column(m.columns.1), column(m.columns.2), SIMD4(0, 0, 0, 1)))
    }

    private func make(_ name: String, _ width: Int, _ height: Int, _ format: MTLPixelFormat, mips: Bool = false,
                      shared: Bool = false) throws -> MTLTexture {
        if let ready = textures[name], ready.width == width, ready.height == height, ready.pixelFormat == format { return ready }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: mips)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = shared ? .shared : .private
        guard let texture = device.makeTexture(descriptor: d) else { throw SimpleError("Málo paměti GPU") }
        textures[name] = texture
        return texture
    }

    private func upload(_ name: String, _ plane: Plane) throws -> MTLTexture {
        let known = textures[name]
        let texture = try make(name, plane.width, plane.height, .r16Float, shared: true)
        if let current, uploaded[name] == current, known === texture { return texture }
        uploaded[name] = current
        let half = plane.values.map { Float16($0) }
        texture.replace(region: MTLRegionMake2D(0, 0, plane.width, plane.height), mipmapLevel: 0, withBytes: half,
                        bytesPerRow: plane.width * 2)
        return texture
    }

    private func step(_ encoder: MTLComputeCommandEncoder, _ name: String, _ list: [MTLTexture], _ width: Int, _ height: Int,
                      _ p: inout LensParams) throws {
        let state: MTLComputePipelineState
        if let ready = states[name] {
            state = ready
        } else {
            guard let function = library.makeFunction(name: name) else { throw SimpleError("Chybí shader \(name)") }
            state = try device.makeComputePipelineState(function: function)
            states[name] = state
        }
        encoder.setComputePipelineState(state)
        encoder.setBytes(&p, length: MemoryLayout<LensParams>.stride, index: 0)
        for (i, texture) in list.enumerated() { encoder.setTexture(texture, index: i) }
        let across = state.threadExecutionWidth, down = state.maxTotalThreadsPerThreadgroup / across
        encoder.dispatchThreadgroups(
            MTLSize(width: (width + across - 1) / across, height: (height + down - 1) / down, depth: 1),
            threadsPerThreadgroup: MTLSize(width: across, height: down, depth: 1))
    }

    /// Jedna dávka práce pro GPU, po ní zmenšeniny a kopie. Čeká na konec, výsledky hned potřebuje procesor.
    private func run(_ work: (MTLComputeCommandEncoder) throws -> Void, mips: () -> [MTLTexture] = { [] },
                     copy: () -> [(MTLTexture, MTLTexture)] = { [] }) throws {
        guard let buffer = batch ?? commands.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else {
            throw SimpleError("Nejde připravit práci pro GPU")
        }
        do {
            try work(encoder)
        } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        let small = mips(), copies = copy()
        if !small.isEmpty || !copies.isEmpty, let blit = buffer.makeBlitCommandEncoder() {
            for texture in small where texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
            for (from, to) in copies {
                blit.copy(from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: from.width, height: from.height, depth: 1),
                          to: to, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            }
            blit.endEncoding()
        }
        guard batch == nil else { return }
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
    }

    /// Celý snímek najednou. Procesor čeká jen jednou na konci místo po každém kroku.
    private func together<T>(_ work: () throws -> T) throws -> T {
        // První snímek potřebuje nejjasnější bod hned, další si ho vezmou z předchozího.
        guard lastPeak != nil, batch == nil, let buffer = commands.makeCommandBuffer() else { return try work() }
        batch = buffer
        defer { batch = nil }
        let made = try work()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
        return made
    }

    private func wrap(_ buffer: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat, _ usage: MTLTextureUsage,
                      _ keep: inout [CVMetalTexture]) -> MTLTexture? {
        let planes = CVPixelBufferGetPlaneCount(buffer)
        guard planes == 2 || (planes == 0 && plane == 0) else { return nil }
        let width = planes == 0 ? CVPixelBufferGetWidth(buffer) : CVPixelBufferGetWidthOfPlane(buffer, plane)
        let height = planes == 0 ? CVPixelBufferGetHeight(buffer) : CVPixelBufferGetHeightOfPlane(buffer, plane)
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, [kCVMetalTextureUsage: usage.rawValue] as CFDictionary, format, width, height, plane, &texture)
        guard let texture, let result = CVMetalTextureGetTexture(texture) else { return nil }
        keep.append(texture)
        return result
    }
}
