import CoreVideo
import Foundation

/// Co se o senzoru dá zjistit jen ze skutečných snímků: kde doopravdy přepálí a jak moc šumí.
/// Metadata slibují bílou výš, než kam se senzor dostane, a přepaly by pak zůstaly růžové.
/// Volá se jen z fronty `work`.
final class SensorProbe {
    /// Skutečný strop jako podíl bílé z metadat.
    private(set) var saturation = 1.0
    /// Rozptyl šumu zeleného bodu je `noise.x` * jas + `noise.y`.
    private(set) var noise = SIMD2<Double>(2e-4, 1e-6)
    private(set) var milliseconds = 0.0

    private var key = ""
    private var measured = false
    private var counter = 0

    /// Stačí pár měření za sekundu. `lens` odlišuje objektivy, každý má svůj senzor.
    func look(at raw: CVPixelBuffer, info: RawColorInfo, lens: String) {
        if lens != key || counter == 0 {
            key = lens
            measured = false
            counter = 0
            let saved = UserDefaults.standard.double(forKey: "saturation." + lens)
            saturation = saved > 0.4 && saved <= 1 ? saved : 1
        }
        counter += 1
        guard counter % 6 == 1 else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        measure(raw, info)
        milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private func measure(_ raw: CVPixelBuffer, _ info: RawColorInfo) {
        guard let red = RawProcessor.redPosition(CVPixelBufferGetPixelFormatType(raw)) else { return }
        CVPixelBufferLockBaseAddress(raw, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raw) else { return }
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        let rowBytes = CVPixelBufferGetBytesPerRow(raw)
        // Řádky s červenou: zelená v nich leží na opačných sloupcích.
        let column = 1 - red.x
        let black = Float(info.blackLevel[red.y * 2 + column])
        let scale = 1 / (Float(info.whiteLevel) - black)

        var levels = [Int](repeating: 0, count: 540) // po 1/512 bílé
        var differences = [[Float]](repeating: [], count: Self.edges.count - 1)
        var sums = [Float](repeating: 0, count: Self.edges.count - 1)
        var y = red.y
        while y < height {
            let line = (base + y * rowBytes).assumingMemoryBound(to: UInt16.self)
            var x = column
            while x + 2 < width {
                let a = (Float(line[x]) - black) * scale
                let b = (Float(line[x + 2]) - black) * scale
                levels[min(max(Int(a * 512), 0), 539)] += 1
                let mean = (a + b) / 2
                if let bin = Self.bin(mean) {
                    differences[bin].append(abs(a - b))
                    sums[bin] += mean
                }
                x += 8
            }
            y += 36
        }
        updateSaturation(levels)
        updateNoise(&differences, sums)
    }

    /// Přepálené body se nakupí na jediné hodnotě. Skutečná plocha tak ostrou hranu nemá, rozmaže ji šum.
    private func updateSaturation(_ levels: [Int]) {
        var i = levels.count - 2
        while i > 205 {
            let here = levels[i - 1] + levels[i] + levels[i + 1]
            if here >= 40 {
                let best = max(here, levels[i - 2] + levels[i - 1] + levels[i])
                let below = levels[i - 8] + levels[i - 7] + levels[i - 6]
                if best >= 6 * max(below, 4) {
                    var weight = 0, sum = 0
                    for k in (i - 2)...(i + 1) {
                        weight += levels[k]
                        sum += levels[k] * k
                    }
                    store(min((Double(sum) / Double(weight) + 0.5) / 512, 1))
                } else if Double(i) / 512 > saturation * 1.02 {
                    store(min(Double(i + 1) / 512, 1)) // senzor zvládl víc, než jsme čekali
                }
                return
            }
            i -= 1
        }
    }

    private func store(_ value: Double) {
        guard abs(value - saturation) > 0.002 else { return }
        saturation = value
        UserDefaults.standard.set(value, forKey: "saturation." + key)
    }

    private static let edges: [Float] = [-1, 0.004, 0.008, 0.016, 0.03, 0.06, 0.12, 0.25, 0.5, 0.8]

    private static func bin(_ value: Float) -> Int? {
        guard value >= edges[0], value < edges[edges.count - 1] else { return nil }
        var i = 0
        while value >= edges[i + 1] { i += 1 }
        return i
    }

    /// Přímka rozptyl = a * jas + b. Dolní čtvrtina rozdílů sousedů skoro nevnímá kresbu ve scéně.
    private func updateNoise(_ differences: inout [[Float]], _ sums: [Float]) {
        var s = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
        for i in differences.indices {
            let count = differences[i].count
            guard count >= 600 else { continue }
            let x = Double(sums[i]) / Double(count)
            differences[i].sort()
            let quarter = Double(differences[i][count / 4])
            let sigma = max(quarter / 1.4142136 / 0.3186, 2e-4)
            let variance = sigma * sigma
            let w = Double(min(count, 6000)) / (variance * variance)
            s += w
            sx += w * x
            sy += w * variance
            sxx += w * x * x
            sxy += w * x * variance
        }
        guard s > 0 else { return }
        let determinant = s * sxx - sx * sx
        var a = 0.0, b = sy / s
        if determinant > 1e-9 * s * sxx {
            a = (s * sxy - sx * sy) / determinant
            b = (sxx * sy - sx * sxy) / determinant
            if a < 0 {
                a = 0
                b = sy / s
            } else if b < 0 {
                a = sxy / sxx
                b = 0
            }
        }
        guard a.isFinite, b.isFinite else { return }
        // Meze drží převod v přesnosti polovičních čísel na GPU.
        a = min(max(a, 2e-5), 0.1)
        b = min(max(b, 1e-7), 0.01)
        if measured {
            // Pozvolný přechod, aby se zrno během záběru skokem neměnilo.
            a = noise.x * pow(a / noise.x, 0.25)
            b = noise.y * pow(b / noise.y, 0.25)
        }
        noise = SIMD2(a, b)
        measured = true
    }
}
