import CoreVideo
import Foundation
import simd

/// Sbírá bílou plochu z RAW pro kalibraci objektivu. Volá se jen z fronty `work`.
final class LensMeter {
    static let columns = 48
    static let rows = 36

    private var wanted = 0
    private var grids: [FalloffGrid] = []
    private var done: ((FalloffGrid?, Int) -> Void)?
    private var id = 0

    /// `done` dostane průměr snímků a jejich počet, právě jednou. Vrácené číslo patří do `giveUp`.
    func start(frames: Int, done: @escaping (FalloffGrid?, Int) -> Void) -> Int {
        finish()
        id += 1
        wanted = frames
        grids = []
        self.done = done
        return id
    }

    /// Ukončí měření s tím, co stihlo přijít.
    func giveUp(_ id: Int) {
        if id == self.id { finish() }
    }

    func look(at frame: RawFrame, info: RawColorInfo, saturation: Double) {
        guard done != nil else { return }
        guard let grid = Self.measure(frame.pixels, info: info, saturation: saturation) else { return finish() }
        grids.append(grid)
        if grids.count >= wanted { finish() }
    }

    private func finish() {
        let action = done
        done = nil
        let count = grids.count
        let result = count > 0 ? FalloffGrid.average(grids) : nil
        grids = []
        action?(result, count)
    }

    /// Průměr každého dílku zvlášť pro R, G, B. Bere se každá druhá čtveřice bodů v obou směrech.
    private static func measure(_ raw: CVPixelBuffer, info: RawColorInfo, saturation: Double) -> FalloffGrid? {
        guard let red = RawProcessor.redPosition(CVPixelBufferGetPixelFormatType(raw)) else { return nil }
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(raw)
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        let cellWidth = width / columns & ~1, cellHeight = height / rows & ~1
        guard cellWidth >= 8, cellHeight >= 8 else { return nil }
        // Dílky pokryjí celý senzor, zbytek po dělení se rozdělí na oba okraje.
        let left = (width - cellWidth * columns) / 2 & ~1, top = (height - cellHeight * rows) / 2 & ~1

        let black = info.blackLevel
        let scale = black.map { 1 / max(info.whiteLevel - $0, 1) }
        let limit = 0.97 * saturation
        var values: [SIMD3<Double>] = []
        values.reserveCapacity(columns * rows)
        var clipped = 0, total = 0
        for row in 0..<rows {
            for column in 0..<columns {
                var sum = SIMD3<Double>()
                var count = 0.0
                let x0 = left + column * cellWidth, y0 = top + row * cellHeight
                for y in stride(from: y0, to: y0 + cellHeight - 1, by: 4) {
                    let first = (base + y * rowBytes).assumingMemoryBound(to: UInt16.self)
                    let second = (base + (y + 1) * rowBytes).assumingMemoryBound(to: UInt16.self)
                    for x in stride(from: x0, to: x0 + cellWidth - 1, by: 4) {
                        var quad = SIMD3<Double>()
                        var highest = 0.0
                        for site in 0..<4 {
                            let sx = site & 1, sy = site >> 1
                            let code = Double(sy == 0 ? first[x + sx] : second[x + sx])
                            let value = (code - black[site]) * scale[site]
                            highest = max(highest, value)
                            if sx == red.x && sy == red.y {
                                quad.x += value
                            } else if sx != red.x && sy != red.y {
                                quad.z += value
                            } else {
                                quad.y += value / 2
                            }
                        }
                        sum += quad
                        count += 1
                        if highest >= limit { clipped += 1 }
                        total += 1
                    }
                }
                values.append(sum / max(count, 1))
            }
        }
        return FalloffGrid(columns: columns, rows: rows, width: width, height: height, values: values,
                           clipped: Double(clipped) / Double(max(total, 1)))
    }
}
