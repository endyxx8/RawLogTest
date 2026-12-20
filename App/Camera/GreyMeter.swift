import CoreVideo
import Foundation
import simd

/// Změří střed obrazu přímo z RAW dat v několika snímcích po sobě. Volá se jen z fronty `work`.
final class GreyMeter {
    private var wanted = 0
    private var readings: [GreyReading] = []
    private var done: ((GreyReading?) -> Void)?
    private var id = 0

    /// `done` se zavolá právě jednou. Vrácené číslo patří do `giveUp`.
    func start(frames: Int, done: @escaping (GreyReading?) -> Void) -> Int {
        finish(nil)
        id += 1
        wanted = frames
        readings = []
        self.done = done
        return id
    }

    /// Ukončí měření, ke kterému nepřišlo dost snímků.
    func giveUp(_ id: Int) {
        if id == self.id { finish(nil) }
    }

    func look(at frame: RawFrame, info: RawColorInfo, saturation: Double) {
        guard done != nil else { return }
        guard var reading = Self.measure(frame.pixels, info: info, saturation: saturation) else { return finish(nil) }
        let exif = frame.metadata["{Exif}"] as? [String: Any]
        reading.iso = (exif?["ISOSpeedRatings"] as? [NSNumber])?.first?.doubleValue ?? 0
        reading.seconds = (exif?["ExposureTime"] as? NSNumber)?.doubleValue ?? 0
        reading.info = info
        readings.append(reading)
        if readings.count >= wanted { finish(GreyCard.average(readings)) }
    }

    private func finish(_ result: GreyReading?) {
        let action = done
        done = nil
        action?(result)
    }

    private static func measure(_ raw: CVPixelBuffer, info: RawColorInfo, saturation: Double) -> GreyReading? {
        guard let red = RawProcessor.redPosition(CVPixelBufferGetPixelFormatType(raw)) else { return nil }
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(raw)
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)

        // Sudý počátek i rozměr dílku, aby každý začínal stejným bodem mozaiky.
        let n = GreyCard.blocks
        let blockWidth = Int(Double(width) * GreyCard.area) / n & ~1
        let blockHeight = Int(Double(height) * GreyCard.area) / n & ~1
        guard blockWidth >= 8, blockHeight >= 8 else { return nil }
        let left = (width - blockWidth * n) / 2 & ~1, top = (height - blockHeight * n) / 2 & ~1

        let black = info.blackLevel
        let scale = black.map { 1 / (info.whiteLevel - $0) }
        let limit = 0.97 * saturation
        var blocks: [SIMD3<Double>] = []
        var clipped = 0, total = 0
        for by in 0..<n {
            for bx in 0..<n {
                var sum = SIMD3<Double>()
                var count = 0.0
                // Každá druhá čtveřice bodů stačí.
                for y in stride(from: top + by * blockHeight, to: top + (by + 1) * blockHeight - 1, by: 4) {
                    let first = (base + y * rowBytes).assumingMemoryBound(to: UInt16.self)
                    let second = (base + (y + 1) * rowBytes).assumingMemoryBound(to: UInt16.self)
                    for x in stride(from: left + bx * blockWidth, to: left + (bx + 1) * blockWidth - 1, by: 4) {
                        var values = SIMD3<Double>()
                        var highest = 0.0
                        for site in 0..<4 {
                            let sx = site & 1, sy = site >> 1
                            let code = Double(sy == 0 ? first[x + sx] : second[x + sx])
                            let value = (code - black[site]) * scale[site]
                            highest = max(highest, value)
                            if sx == red.x && sy == red.y {
                                values.x += value
                            } else if sx != red.x && sy != red.y {
                                values.z += value
                            } else {
                                values.y += value / 2
                            }
                        }
                        sum += values
                        count += 1
                        if highest >= limit { clipped += 1 }
                        total += 1
                    }
                }
                blocks.append(sum / max(count, 1))
            }
        }
        return GreyCard.reading(blocks: blocks, clipped: Double(clipped) / Double(max(total, 1)))
    }
}
