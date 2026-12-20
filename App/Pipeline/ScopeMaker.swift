import Combine
import CoreGraphics
import Foundation
import Metal
import simd

/// Musí odpovídat struktuře v Scopes.metal.
private struct ScopeParams {
    var row0 = SIMD4<Float>()
    var row1 = SIMD4<Float>()
    var row2 = SIMD4<Float>()
    var options = SIMD4<UInt32>()
    var size = SIMD4<UInt32>()
    var limits = SIMD4<Float>()
}

/// Waveform, parade a vektorskop. Počítá je z malého obrazu pro displej, jen když jsou vidět,
/// a jen z každého třetího snímku. Na vyvolání a záznam nesahá, má i vlastní frontu na GPU.
final class ScopeMaker: ObservableObject {
    struct Picture {
        let kind: ScopeKind
        let image: CGImage
    }

    /// Mění se jen na hlavním vlákně.
    @Published private(set) var picture: Picture?

    // Nastavuje se z hlavního vlákna.
    var kind: ScopeKind? {
        get { lock.withLock { wish.kind } }
        set { lock.withLock { wish.kind = newValue } }
    }
    var quarterTurns: Int {
        get { lock.withLock { wish.quarterTurns } }
        set { lock.withLock { wish.quarterTurns = newValue } }
    }

    private struct Wish {
        var kind: ScopeKind?
        var quarterTurns = 0
        /// Kolik grafů je na obrazovce. Při překreslení může nový přijít dřív, než starý zmizí.
        var shown = 0
    }

    private struct Machine {
        let commands: MTLCommandQueue
        let pipeline: MTLComputePipelineState
        let bins: MTLBuffer
    }

    private let lock = NSLock()
    private var wish = Wish()
    private var busy = false
    private var counter = 0

    // Jen fronta `queue`
    private let queue = DispatchQueue(label: "monitor.scopes")
    private var machine: Machine?

    func appeared() { lock.withLock { wish.shown += 1 } }
    func disappeared() { lock.withLock { wish.shown = max(wish.shown - 1, 0) } }

    /// Volá se s každým hotovým snímkem z libovolného vlákna.
    func look(at frame: MonitorFrame) {
        lock.lock()
        // Když se minulý graf ještě počítá, tenhle snímek se vynechá.
        guard let kind = wish.kind, kind != .histogram, wish.shown > 0, !busy else {
            lock.unlock()
            return
        }
        counter += 1
        let turn = counter % 3 == 0
        if turn { busy = true }
        let quarterTurns = wish.quarterTurns
        lock.unlock()
        guard turn else { return }
        queue.async { self.measure(frame, kind: kind, quarterTurns: quarterTurns) }
    }

    private func finish() { lock.withLock { busy = false } }

    private func prepare(_ device: MTLDevice) -> Machine? {
        if let machine { return machine }
        guard let commands = device.makeCommandQueue(), let library = device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "measureScope"),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let bins = device.makeBuffer(length: ScopeMath.cells * 4, options: .storageModeShared) else { return nil }
        let made = Machine(commands: commands, pipeline: pipeline, bins: bins)
        machine = made
        return made
    }

    private func measure(_ frame: MonitorFrame, kind: ScopeKind, quarterTurns: Int) {
        let texture = frame.texture
        guard let machine = prepare(texture.device), let buffer = machine.commands.makeCommandBuffer(),
              let encoder = buffer.makeComputeCommandEncoder() else { return finish() }
        memset(machine.bins.contents(), 0, machine.bins.length)

        // Zhruba 700 bodů na delší straně grafu bohatě stačí.
        let step = max(1, (max(texture.width, texture.height) + 350) / 700)
        let width = (texture.width - step / 2 + step - 1) / step
        let height = (texture.height - step / 2 + step - 1) / step

        var p = ScopeParams()
        let rows = ColorScience.toRec709(frame.profile).transpose
        func row(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4<Float>(Float(v.x), Float(v.y), Float(v.z), 0) }
        p.row0 = row(rows.columns.0)
        p.row1 = row(rows.columns.1)
        p.row2 = row(rows.columns.2)
        let mode: UInt32 = kind == .vectorscope ? 3 : kind == .parade ? 2 : 1
        p.options = SIMD4<UInt32>(mode, UInt32(quarterTurns), UInt32(step), 0)
        p.size = SIMD4<UInt32>(UInt32(ScopeMath.columns), UInt32(ScopeMath.levels), UInt32(ScopeMath.side), 0)
        p.limits = SIMD4<Float>(Float(ScopeMath.chromaEdge), 0, 0, 0)

        encoder.setComputePipelineState(machine.pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBuffer(machine.bins, offset: 0, index: 0)
        encoder.setBytes(&p, length: MemoryLayout<ScopeParams>.stride, index: 1)
        let w = machine.pipeline.threadExecutionWidth
        let group = MTLSize(width: w, height: machine.pipeline.maxTotalThreadsPerThreadgroup / w, depth: 1)
        let count = MTLSize(width: (width + group.width - 1) / group.width,
                            height: (height + group.height - 1) / group.height, depth: 1)
        encoder.dispatchThreadgroups(count, threadsPerThreadgroup: group)
        encoder.endEncoding()

        buffer.addCompletedHandler { done in
            guard done.error == nil else { return self.finish() }
            let cells = ScopeMath.cells
            let values = machine.bins.contents().bindMemory(to: UInt32.self, capacity: cells)
            let bins = Array(UnsafeBufferPointer(start: values, count: cells))
            self.finish()
            let pixels = ScopeMath.pixels(kind, bins: bins, samples: width * height)
            guard let image = Self.image(pixels, size: ScopeMath.size(kind)) else { return }
            DispatchQueue.main.async { self.picture = Picture(kind: kind, image: image) }
        }
        buffer.commit()
    }

    private static func image(_ pixels: [UInt8], size: (width: Int, height: Int)) -> CGImage? {
        guard pixels.count == size.width * size.height * 4,
              let data = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: size.width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
