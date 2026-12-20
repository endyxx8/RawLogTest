import CoreVideo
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

/// Vyvolá RAW snímek na GPU: zmenšeninu pro displej a při záznamu i 10bit buffer pro enkodér.
/// Volá se jen z jedné fronty a nejvýš `maxInFlight` snímků smí být rozpracovaných.
final class RawProcessor {
    static let maxInFlight = 3

    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let develop: MTLComputePipelineState
    private let pack: MTLComputePipelineState
    private let monitor: MTLComputePipelineState
    private let cache: CVMetalTextureCache

    private var recordTexture: MTLTexture?
    private var previewTexture: MTLTexture?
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
    func render(raw: CVPixelBuffer, info: RawColorInfo, profile: LogTarget, frame: FrameSize,
                output: CVPixelBuffer?, is420: Bool,
                completion: @escaping (Result<MonitorFrame, Error>, Double) -> Void) throws {
        let rawWidth = CVPixelBufferGetWidth(raw), rawHeight = CVPixelBufferGetHeight(raw)
        let full = frame.dimensions(rawWidth: rawWidth, rawHeight: rawHeight)
        let halve = output == nil && frame.scale == 1
        let width = halve ? full.width / 2 : full.width
        let height = halve ? full.height / 2 : full.height
        var params = try Self.makeParams(raw: raw, info: info, profile: profile, width: width, height: height,
                                         scale: halve ? 2 : frame.scale, is420: is420)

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
        encoder.setComputePipelineState(develop)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(working, index: 1)
        dispatch(encoder, develop, working.width, working.height)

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

        let clip = exp2(info.baselineExposure)
        buffer.addCompletedHandler { done in
            withExtendedLifetime((keep, raw, output)) {
                let time = (done.gpuEndTime - done.gpuStartTime) * 1000
                if let error = done.error {
                    completion(.failure(error), time)
                    return
                }
                let bins = slot.histogram.contents().bindMemory(to: UInt32.self, capacity: 512)
                let histogram = Array(UnsafeBufferPointer(start: bins, count: 512))
                completion(.success(MonitorFrame(texture: slot.texture, profile: profile, clip: clip,
                                                 histogram: histogram)), time)
            }
        }
        buffer.commit()
    }

    private static func makeParams(raw: CVPixelBuffer, info: RawColorInfo, profile: LogTarget,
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
        let ceiling = min(1 / info.neutral.x, 1 / info.neutral.z)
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
