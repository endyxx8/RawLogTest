import Foundation
import Metal
import QuartzCore

/// Bodové měření z obrazu pro displej. Kopíruje jen malý čtverec okolo prstu, na vlastní frontě
/// GPU, a jen dokud je prst na obraze. Vyvolání ani záznamu se nedotkne.
final class SpotMeter: ObservableObject {
    /// Mění se jen na hlavním vlákně.
    @Published private(set) var reading: SpotReading?

    /// Místo v souřadnicích senzoru 0 až 1. Nil = neměří se. Nastavuje se z hlavního vlákna.
    var point: CGPoint? {
        get { lock.withLock { wanted } }
        set {
            lock.withLock { wanted = newValue }
            if newValue == nil { reading = nil }
        }
    }
    /// Prst měří, nebo právě přestal. Klepnutí, které měření ukončí, nemá přeostřit. Jen hlavní vlákno.
    var holding = false

    private static let side = 9

    private let lock = NSLock()
    private var wanted: CGPoint?
    private var busy = false

    // Jen fronta `queue`
    private let queue = DispatchQueue(label: "monitor.spot")
    private var commands: MTLCommandQueue?
    private var buffer: MTLBuffer?

    /// Volá se s každým hotovým snímkem z libovolného vlákna.
    func look(at frame: MonitorFrame) {
        lock.lock()
        guard let place = wanted, !busy else {
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        queue.async { self.measure(frame, at: place) }
    }

    private func finish() { lock.withLock { busy = false } }

    private func measure(_ frame: MonitorFrame, at place: CGPoint) {
        let texture = frame.texture, side = Self.side
        guard texture.pixelFormat == .rgba16Unorm, texture.width > side, texture.height > side else { return finish() }
        if commands == nil { commands = texture.device.makeCommandQueue() }
        if buffer == nil { buffer = texture.device.makeBuffer(length: side * side * 8, options: .storageModeShared) }
        guard let commands, let buffer, let work = commands.makeCommandBuffer(),
              let blit = work.makeBlitCommandEncoder() else { return finish() }
        let x = min(max(Int(place.x * Double(texture.width)) - side / 2, 0), texture.width - side)
        let y = min(max(Int(place.y * Double(texture.height)) - side / 2, 0), texture.height - side)
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x, y: y, z: 0),
                  sourceSize: MTLSize(width: side, height: side, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: side * 8, destinationBytesPerImage: side * side * 8)
        blit.endEncoding()
        let clip = frame.clip
        work.addCompletedHandler { done in
            guard done.error == nil else { return self.finish() }
            let values = buffer.contents().bindMemory(to: UInt16.self, capacity: side * side * 4)
            var pixels: [SIMD4<Double>] = []
            pixels.reserveCapacity(side * side)
            for i in 0..<(side * side) {
                let v = SIMD4<Double>(Double(values[i * 4]), Double(values[i * 4 + 1]),
                                      Double(values[i * 4 + 2]), Double(values[i * 4 + 3]))
                pixels.append(v / 65535)
            }
            let result = ExposureZones.spot(pixels, clip: clip)
            self.finish()
            DispatchQueue.main.async {
                // Mezitím mohl prst zmizet.
                if self.point != nil, self.reading != result { self.reading = result }
            }
        }
        work.commit()
    }
}
