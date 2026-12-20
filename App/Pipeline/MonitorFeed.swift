import Foundation
import Metal
import MetalKit
import simd

/// LUT ve formátu .cube, používá se jen pro náhled.
struct CubeLUT {
    let size: Int
    let values: [Float] // RGBA, červená běží nejrychleji

    init(text: String) throws {
        var size = 0
        var values: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let first = parts.first, !first.hasPrefix("#") else { continue }
            if first == "LUT_3D_SIZE", parts.count > 1 {
                size = Int(parts[1]) ?? 0
                values.reserveCapacity(size * size * size * 4)
            } else if first == "LUT_1D_SIZE" {
                throw SimpleError("jde o 1D LUT, potřeba je 3D")
            } else if parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                values += [r, g, b, 1]
            }
        }
        guard (2...65).contains(size), values.count == size * size * size * 4 else {
            throw SimpleError("soubor není platný 3D LUT")
        }
        self.size = size
        self.values = values
    }
}

/// Musí odpovídat struktuře v Shaders.metal.
private struct DisplayParams {
    var row0 = SIMD4<Float>()
    var row1 = SIMD4<Float>()
    var row2 = SIMD4<Float>()
    var options = SIMD4<UInt32>()
    var values = SIMD4<Float>()
}

/// Poslední hotový snímek a jeho vykreslení na displej.
final class MonitorFeed: NSObject {
    let device = MTLCreateSystemDefaultDevice()

    // Hlavní vlákno
    var settings = CameraSettings()
    var loupe = false
    var quarterTurns = 0

    fileprivate let lock = NSLock()
    fileprivate var latest: MonitorFrame?
    fileprivate lazy var commands = device?.makeCommandQueue()
    fileprivate lazy var pipeline: MTLRenderPipelineState? = {
        guard let device, let library = device.makeDefaultLibrary() else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "monitorVertex")
        d.fragmentFunction = library.makeFunction(name: "monitorFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: d)
    }()
    fileprivate lazy var lut: MTLTexture? = try? makeLUT(
        CubeLUT(text: "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1"))

    func publish(_ frame: MonitorFrame) {
        lock.lock()
        latest = frame
        lock.unlock()
    }

    func setLUT(_ cube: CubeLUT) throws { lut = try makeLUT(cube) }

    private func makeLUT(_ cube: CubeLUT) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float // na rozdíl od 32bit umí všechny iPhony hladce prokládat
        d.width = cube.size
        d.height = cube.size
        d.depth = cube.size
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device?.makeTexture(descriptor: d) else { throw SimpleError("málo paměti GPU") }
        let half = cube.values.map { Float16($0) }
        texture.replace(region: MTLRegionMake3D(0, 0, 0, cube.size, cube.size, cube.size), mipmapLevel: 0, slice: 0,
                        withBytes: half, bytesPerRow: cube.size * 8, bytesPerImage: cube.size * cube.size * 8)
        return texture
    }

}

// V rozšíření schválně: jinak by protokol celou třídu připoutal k hlavnímu vláknu.
extension MonitorFeed: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let frame = latest
        lock.unlock()
        guard let frame, let pipeline, let lut, let pass = view.currentRenderPassDescriptor,
              let buffer = commands?.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        var p = DisplayParams()
        let rows = ColorScience.toRec709(frame.profile).transpose
        func row(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
        p.row0 = row(rows.columns.0)
        p.row1 = row(rows.columns.1)
        p.row2 = row(rows.columns.2)
        let look: UInt32 = settings.falseColor ? 3 : settings.monitor == .log ? 0 : settings.monitor == .lut ? 2 : 1
        p.options = SIMD4(look, settings.zebra ? 1 : 0, settings.peaking ? 1 : 0, UInt32(quarterTurns))
        p.values = SIMD4(Float(frame.clip * exp2(-settings.zebraLevel.stopsBelowClip)), Float(frame.clip),
                         loupe ? 3 : 1, Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(frame.texture, index: 0)
        encoder.setFragmentTexture(lut, index: 1)
        encoder.setFragmentBytes(&p, length: MemoryLayout<DisplayParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        if let drawable = view.currentDrawable { buffer.present(drawable) }
        buffer.commit()
    }
}
