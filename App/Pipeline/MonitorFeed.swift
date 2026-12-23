import Foundation
import Metal
import QuartzCore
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
    var extra = SIMD4<Float>(1, 0, 0, 0)
}

/// Poslední hotový snímek a jeho vykreslení na displej.
/// Kreslí na vlastní frontě hned, jak snímek přijde. Obraz tak nečeká na tlačítka ani měřáky
/// a nemíjí se s kamerou, která běží jinou rychlostí než displej.
final class MonitorFeed {
    let device = MTLCreateSystemDefaultDevice()

    // Mění se z hlavního vlákna.
    var settings: CameraSettings {
        get { locked { look.settings } }
        set { change { $0.settings = newValue } }
    }
    var loupe: Bool {
        get { locked { look.loupe } }
        set { change { $0.loupe = newValue } }
    }
    var quarterTurns: Int {
        get { locked { look.quarterTurns } }
        set { change { $0.quarterTurns = newValue } }
    }
    var paused: Bool {
        get { locked { look.paused } }
        set { change { $0.paused = newValue } }
    }

    private struct Look {
        var settings = CameraSettings()
        var loupe = false
        var quarterTurns = 0
        var paused = false
    }

    private let lock = NSLock()
    private var look = Look()
    private var latest: MonitorFrame?
    private var latestTime = 0.0
    private var scheduled = false

    // Jen fronta `display`
    private let display = DispatchQueue(label: "monitor.display", qos: .userInteractive,
                                        autoreleaseFrequency: .workItem)
    private weak var layer: CAMetalLayer?
    private var delay = 0.0
    private lazy var commands = device?.makeCommandQueue()
    private lazy var pipeline: MTLRenderPipelineState? = {
        guard let device, let library = device.makeDefaultLibrary() else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "monitorVertex")
        d.fragmentFunction = library.makeFunction(name: "monitorFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: d)
    }()
    private lazy var lut: MTLTexture? = try? makeLUT(
        size: 2, values: [0, 0, 0, 1, 1, 0, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 0, 1, 1, 1, 0, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1])

    /// Hotová tabulka filmového vzhledu a název té, která se zrovna počítá.
    private var film: (key: String, table: MTLTexture)?
    private var computing: String?

    private func locked<T>(_ action: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return action()
    }

    private func change(_ action: (inout Look) -> Void) {
        locked { action(&look) }
        redraw()
    }

    /// `time` je okamžik, kdy snímek vznikl, v sekundách systémových hodin.
    func publish(_ frame: MonitorFrame, time: Double) {
        locked {
            latest = frame
            latestTime = time
        }
        redraw()
    }

    func setLUT(_ cube: CubeLUT) throws {
        let texture = try makeLUT(size: cube.size, values: cube.values)
        display.async { self.lut = texture }
        redraw()
    }

    func attach(_ layer: CAMetalLayer) {
        display.async { self.layer = layer }
    }

    func resize(to size: CGSize) {
        display.async {
            guard let layer = self.layer, size.width >= 1, size.height >= 1, layer.drawableSize != size else { return }
            layer.drawableSize = size
        }
        redraw()
    }

    /// Víc žádostí najednou se sloučí do jednoho vykreslení nejnovějšího snímku.
    private func redraw() {
        let first = locked { () -> Bool in
            defer { scheduled = true }
            return !scheduled
        }
        guard first else { return }
        display.async { self.draw() }
    }

    /// Tabulka vzhledu, nebo nil, dokud není hotová. Počítá se bokem, náhled mezitím ukazuje Rec.709.
    private func filmTable(_ name: String, _ profile: LogTarget) -> MTLTexture? {
        let key = name + profile.rawValue
        if let film, film.key == key { return film.table }
        guard computing != key, let look = FilmLook.named(name) else { return nil }
        computing = key
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let values = look.cube(profile, parallel: false)
            self?.display.async {
                // Mezitím si mohl někdo vybrat jiný vzhled, ten se počítá zvlášť.
                guard let self, self.computing == key else { return }
                if let table = try? self.makeLUT(size: 65, values: values) {
                    self.film = (key, table)
                    self.computing = nil
                }
                self.redraw()
            }
        }
        return nil
    }

    private func makeLUT(size: Int, values: [Float]) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float // na rozdíl od 32bit umí všechny iPhony hladce prokládat
        d.width = size
        d.height = size
        d.depth = size
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device?.makeTexture(descriptor: d) else { throw SimpleError("málo paměti GPU") }
        let half = values.map { Float16($0) }
        texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0,
                        withBytes: half, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
        return texture
    }

    private func draw() {
        let (frame, time, look) = locked { () -> (MonitorFrame?, Double, Look) in
            scheduled = false
            return (latest, latestTime, self.look)
        }
        let settings = look.settings, loupe = look.loupe, quarterTurns = look.quarterTurns
        guard !look.paused, let frame, let pipeline, let lut, let layer, layer.drawableSize.width >= 1,
              let drawable = layer.nextDrawable(), let buffer = commands?.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        var p = DisplayParams()
        let rows = ColorScience.toRec709(frame.profile).transpose
        func row(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
        p.row0 = row(rows.columns.0)
        p.row1 = row(rows.columns.1)
        p.row2 = row(rows.columns.2)
        let chosen = settings.monitor == .film && !settings.falseColor ? filmTable(settings.look, frame.profile) : nil
        let usesTable = settings.monitor == .lut || chosen != nil
        let mode: UInt32 = settings.falseColor ? 3 : settings.monitor == .log ? 0 : usesTable ? 2 : 1
        if chosen != nil { p.extra.x = Float(settings.lookStrength) }
        p.extra.y = settings.falseColor && settings.zones ? 1 : 0
        p.options = SIMD4(mode, settings.zebra ? 1 : 0, settings.peaking ? 1 : 0, UInt32(quarterTurns))
        p.values = SIMD4(Float(frame.clip * exp2(-settings.zebraLevel.stopsBelowClip)), Float(frame.clip),
                         loupe ? 3 : 1, Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(frame.texture, index: 0)
        encoder.setFragmentTexture(chosen ?? lut, index: 1)
        encoder.setFragmentBytes(&p, length: MemoryLayout<DisplayParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        present(drawable, in: buffer, time: time)
        buffer.commit()
    }

    /// RAW snímky chodí nepravidelně, i když vznikly v přesném rytmu. Rychlejší proto chvilku počkají
    /// na pomalejší, nejvýš 40 ms, aby byl pohyb plynulý.
    private func present(_ drawable: CAMetalDrawable, in buffer: MTLCommandBuffer, time: Double) {
        #if targetEnvironment(simulator)
        buffer.present(drawable)
        #else
        let now = CACurrentMediaTime()
        let late = now - time
        guard time > 0, late > 0, late < 1 else { return buffer.present(drawable) }
        delay = max(late, delay + (late - delay) * 0.03)
        let wait = min(delay - late, 0.04)
        if wait > 0.004 { buffer.present(drawable, atTime: now + wait) } else { buffer.present(drawable) }
        #endif
    }
}
