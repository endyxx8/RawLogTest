import CoreVideo
import Metal
import simd

struct SimpleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum OutputSize: String, CaseIterable, Identifiable {
    case uhd = "4K"
    case openGate = "Open Gate"
    case hd = "Full HD"

    var id: String { rawValue }
    var scale: Int { self == .hd ? 2 : 1 }

    /// Výsledný rozměr pro daný RAW. Vždy sudý a nikdy větší než senzor.
    func dimensions(rawWidth: Int, rawHeight: Int) -> (width: Int, height: Int) {
        func even(_ v: Int) -> Int { v & ~1 }
        switch self {
        case .uhd: return (even(min(3840, rawWidth)), even(min(2160, rawHeight)))
        case .openGate: return (even(rawWidth), even(rawHeight))
        case .hd: return (even(min(1920, rawWidth / 2)), even(min(1080, rawHeight / 2)))
        }
    }
}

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

/// Vyvolá RAW snímek na GPU rovnou do 10bit bufferu pro enkodér.
final class RawProcessor {
    private let device: MTLDevice
    private let commands: MTLCommandQueue
    private let develop: MTLComputePipelineState
    private let pack: MTLComputePipelineState
    private var cache: CVMetalTextureCache

    private var params = DevelopParams()
    private var working: MTLTexture?
    private var copies: [MTLTexture] = []
    private var copyIndex = 0

    private(set) var usedCopy = false

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commands = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let developFunction = library.makeFunction(name: "developRaw"),
              let packFunction = library.makeFunction(name: "packVideo") else {
            throw SimpleError("Metal není k dispozici")
        }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw SimpleError("Nejde vytvořit Metal texture cache") }
        self.device = device
        self.commands = commands
        self.cache = cache
        self.develop = try device.makeComputePipelineState(function: developFunction)
        self.pack = try device.makeComputePipelineState(function: packFunction)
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

    /// Připraví převod podle prvního snímku. Pro celý klip pak zůstává stejný, aby obraz neblikal.
    func configure(raw: CVPixelBuffer, info: RawColorInfo, target: LogTarget, size: OutputSize,
                   subsampled420: Bool) throws {
        guard let red = Self.redPosition(CVPixelBufferGetPixelFormatType(raw)) else {
            throw SimpleError("Neznámý formát RAW dat")
        }
        let rawWidth = CVPixelBufferGetWidth(raw), rawHeight = CVPixelBufferGetHeight(raw)
        let (width, height) = size.dimensions(rawWidth: rawWidth, rawHeight: rawHeight)
        let matrix = ColorScience.cameraToTarget(info, target: target) ?? matrix_identity_double3x3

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
        let x = ((rawWidth - width * size.scale) / 2) & ~1
        let y = ((rawHeight - height * size.scale) / 2) & ~1
        p.geometry = SIMD4(UInt32(x), UInt32(y), UInt32(rawWidth), UInt32(rawHeight))
        p.layout = SIMD4(UInt32(red.x), UInt32(red.y), UInt32(size.scale), subsampled420 ? 1 : 0)
        params = p

        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d) else { throw SimpleError("Málo paměti GPU") }
        working = texture
        copies = []
        usedCopy = false
    }

    /// `completion` dostane chybu a čas GPU v milisekundách.
    func process(raw: CVPixelBuffer, into output: CVPixelBuffer,
                 completion: @escaping (Error?, Double) -> Void) throws {
        guard let working else { throw SimpleError("Převod není nastavený") }
        var keep: [CVMetalTexture] = [] // musí přežít až do konce práce GPU

        let input: MTLTexture
        if let direct = wrap(raw, plane: 0, format: .r16Uint, usage: .shaderRead, keep: &keep) {
            input = direct
        } else {
            input = try copy(raw)
            usedCopy = true
        }
        guard let luma = wrap(output, plane: 0, format: .r16Unorm, usage: .shaderWrite, keep: &keep),
              let chroma = wrap(output, plane: 1, format: .rg16Unorm, usage: .shaderWrite, keep: &keep),
              let buffer = commands.makeCommandBuffer(),
              let encoder = buffer.makeComputeCommandEncoder() else {
            throw SimpleError("Nejde připravit práci pro GPU")
        }
        encoder.setBytes(&params, length: MemoryLayout<DevelopParams>.stride, index: 0)
        encoder.setComputePipelineState(develop)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(working, index: 1)
        dispatch(encoder, develop, working.width, working.height)
        encoder.setComputePipelineState(pack)
        encoder.setTexture(working, index: 0)
        encoder.setTexture(luma, index: 1)
        encoder.setTexture(chroma, index: 2)
        dispatch(encoder, pack, chroma.width, chroma.height)
        encoder.endEncoding()
        buffer.addCompletedHandler { done in
            withExtendedLifetime((keep, raw, output)) {
                completion(done.error, (done.gpuEndTime - done.gpuStartTime) * 1000)
            }
        }
        buffer.commit()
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
        if copies.isEmpty {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Uint, width: width, height: height, mipmapped: false)
            d.usage = .shaderRead
            d.storageMode = .shared
            // O jednu víc, než kolik snímků smí být na GPU zároveň.
            copies = (0..<4).compactMap { _ in device.makeTexture(descriptor: d) }
        }
        guard copies.count == 4 else { throw SimpleError("Málo paměti pro kopii RAW") }
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { throw SimpleError("RAW data nejdou přečíst") }
        let texture = copies[copyIndex % 4]
        copyIndex += 1
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: base, bytesPerRow: CVPixelBufferGetBytesPerRow(raw))
        return texture
    }

    /// Skutečné minimum a maximum v RAW datech, pro kontrolu černé a bílé z metadat.
    static func valueRange(_ raw: CVPixelBuffer) -> (low: Int, high: Int)? {
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(raw)
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        var low = Int.max, high = Int.min
        for y in Swift.stride(from: 0, to: height, by: 7) {
            let line = (base + y * stride).assumingMemoryBound(to: UInt16.self)
            for x in Swift.stride(from: 0, to: width, by: 5) {
                let v = Int(line[x])
                low = min(low, v)
                high = max(high, v)
            }
        }
        return (low, high)
    }
}
