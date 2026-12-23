import Foundation
import simd

/// Cílový záznam. Obě varianty mají stejnou křivku, liší se jen gamut.
enum LogTarget: String, CaseIterable, Identifiable, Codable {
    case appleLog2 = "Apple Log 2"
    case appleLog = "Apple Log"

    var id: String { rawValue }
    var fileTag: String { rawValue.filter { $0 != " " } }

    /// Primární barvy R, G, B (souřadnice xy). Bílá je vždy D65.
    var primaries: (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>) {
        switch self {
        case .appleLog2: // Apple Gamut
            return (SIMD2(0.725, 0.301), SIMD2(0.221, 0.814), SIMD2(0.068, -0.076))
        case .appleLog: // Rec. 2020
            return (SIMD2(0.708, 0.292), SIMD2(0.170, 0.797), SIMD2(0.131, 0.046))
        }
    }
}

/// Barevné údaje jednoho RAW snímku z metadat {DNG}.
struct RawColorInfo {
    var blackLevel: [Double] = [0, 0, 0, 0]  // pořadí (x,y): (0,0) (1,0) (0,1) (1,1)
    var whiteLevel: Double = 16383
    var neutral = SIMD3<Double>(1, 1, 1)
    var colorMatrix1: simd_double3x3?        // XYZ -> kamera
    var colorMatrix2: simd_double3x3?
    var temperature1: Double = 2856
    var temperature2: Double = 6504
    var baselineExposure: Double = 0
    var missing: [String] = []
}

enum ColorScience {
    static let d65 = SIMD2<Double>(0.3127, 0.3290)

    // MARK: Křivka Apple Log (Apple Log 2 používá tutéž)

    static func encodeAppleLog(_ r: Double) -> Double {
        let r0 = -0.05641088, rt = 0.01, c = 47.28711236
        let beta = 0.00964052, gamma = 0.08550479, delta = 0.69336945
        if r >= rt { return gamma * log2(r + beta) + delta }
        if r >= r0 { return c * (r - r0) * (r - r0) }
        return 0
    }

    static func decodeAppleLog(_ p: Double) -> Double {
        let r0 = -0.05641088, rt = 0.01, c = 47.28711236
        let beta = 0.00964052, gamma = 0.08550479, delta = 0.69336945
        if p >= c * (rt - r0) * (rt - r0) { return exp2((p - delta) / gamma) - beta }
        return (max(p, 0) / c).squareRoot() + r0
    }

    // MARK: Teplota barev

    /// Barva absolutně černého tělesa (aproximace Kim a kol., 1667 až 25000 K).
    static func xy(kelvin: Double) -> SIMD2<Double> {
        let t = min(max(kelvin, 1667), 25000)
        let x = t <= 4000
            ? -0.2661239e9 / (t * t * t) - 0.2343589e6 / (t * t) + 0.8776956e3 / t + 0.179910
            : -3.0258469e9 / (t * t * t) + 2.1070379e6 / (t * t) + 0.2226347e3 / t + 0.240390
        let y: Double
        if t <= 2222 {
            y = -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
        } else if t <= 4000 {
            y = -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
        } else {
            y = 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
        }
        return SIMD2(x, y)
    }

    /// Jak kamera vidí bílou dané teploty. Kladný odstín obraz posune do purpurové, záporný do zelené.
    static func neutral(kelvin: Double, tint: Double, info: RawColorInfo) -> SIMD3<Double>? {
        guard let first = info.colorMatrix1 ?? info.colorMatrix2 else { return nil }
        let second = info.colorMatrix2 ?? first
        let i1 = 1 / info.temperature1, i2 = 1 / info.temperature2
        let weight = abs(i1 - i2) > 1e-9 ? min(max((1 / kelvin - i1) / (i2 - i1), 0), 1) : 0
        var n = (first * (1 - weight) + second * weight) * xyToXYZ(xy(kelvin: kelvin))
        guard n.x > 0.01, n.y > 0.01, n.z > 0.01 else { return nil }
        n.y *= exp2(tint / 100)
        return n / n.y
    }

    /// Lineární RGB záznamu -> lineární Rec. 709, jen pro zobrazení.
    static func toRec709(_ target: LogTarget) -> simd_double3x3 {
        func xyz(_ x: Double, _ y: Double) -> SIMD3<Double> { SIMD3(x, y, 1 - x - y) }
        let m = simd_double3x3(columns: (xyz(0.64, 0.33), xyz(0.30, 0.60), xyz(0.15, 0.06)))
        let rec709 = m * simd_double3x3(diagonal: m.inverse * xyToXYZ(d65))
        return rec709.inverse * rgbToXYZ(target)
    }

    /// Řádky převodu z Rec. 709 do gamutu logu, pro shader.
    static func fromRec709Rows(_ target: LogTarget) -> [SIMD4<Float>] {
        let m = toRec709(target).inverse.transpose
        return [m.columns.0, m.columns.1, m.columns.2].map { SIMD4(Float($0.x), Float($0.y), Float($0.z), 0) }
    }

    // MARK: Matice

    static func xyToXYZ(_ p: SIMD2<Double>) -> SIMD3<Double> {
        SIMD3(p.x / p.y, 1, (1 - p.x - p.y) / p.y)
    }

    static func rgbToXYZ(_ target: LogTarget) -> simd_double3x3 {
        let (r, g, b) = target.primaries
        // Modrá může mít záporné y, proto se násobí přímo (x, y, z) bez dělení y.
        func xyz(_ p: SIMD2<Double>) -> SIMD3<Double> { SIMD3(p.x, p.y, 1 - p.x - p.y) }
        let m = simd_double3x3(columns: (xyz(r), xyz(g), xyz(b)))
        let s = m.inverse * xyToXYZ(d65)
        return m * simd_double3x3(diagonal: s)
    }

    /// Chromatická adaptace Bradford mezi dvěma bílými body.
    static func bradford(from: SIMD2<Double>, to: SIMD2<Double>) -> simd_double3x3 {
        let b = simd_double3x3(rows: [
            SIMD3(0.8951, 0.2664, -0.1614),
            SIMD3(-0.7502, 1.7135, 0.0367),
            SIMD3(0.0389, -0.0685, 1.0296),
        ])
        let s = b * xyToXYZ(from), d = b * xyToXYZ(to)
        return b.inverse * simd_double3x3(diagonal: d / s) * b
    }

    static func temperature(of xy: SIMD2<Double>) -> Double {
        let n = (xy.x - 0.3320) / (0.1858 - xy.y)
        return 449 * n * n * n + 3525 * n * n + 6823.3 * n + 5520.33
    }

    /// Najde bílý bod scény a k němu interpolovanou matici (postup ze specifikace DNG).
    static func solveWhite(_ info: RawColorInfo) -> (xy: SIMD2<Double>, matrix: simd_double3x3)? {
        guard let first = info.colorMatrix1 ?? info.colorMatrix2 else { return nil }
        let second = info.colorMatrix2 ?? first
        var xy = SIMD2<Double>(0.3457, 0.3585)
        var matrix = second
        for _ in 0..<40 {
            let t = temperature(of: xy)
            let i1 = 1 / info.temperature1, i2 = 1 / info.temperature2
            var weight = 0.0 // podíl druhé matice
            if abs(i1 - i2) > 1e-9, t.isFinite, t > 0 {
                weight = min(max((1 / t - i1) / (i2 - i1), 0), 1)
            }
            matrix = first * (1 - weight) + second * weight
            let xyz = matrix.inverse * info.neutral
            let sum = xyz.x + xyz.y + xyz.z
            guard sum.isFinite, sum > 1e-9 else { return nil }
            let next = SIMD2(xyz.x / sum, xyz.y / sum)
            let delta = abs(next.x - xy.x) + abs(next.y - xy.y)
            xy = next
            if delta < 1e-7 { break }
        }
        guard xy.y > 0.05, matrix.inverse.columns.0.x.isFinite else { return nil }
        return (xy, matrix)
    }

    /// Matice z kamerového RGB po vyvážení bílé do lineárního RGB cílového gamutu.
    /// Neutrální šedá (1,1,1) zůstane přesně (1,1,1).
    static func cameraToTarget(_ info: RawColorInfo, target: LogTarget) -> simd_double3x3? {
        guard let white = solveWhite(info) else { return nil }
        let m = rgbToXYZ(target).inverse
            * bradford(from: white.xy, to: d65)
            * white.matrix.inverse
            * simd_double3x3(diagonal: info.neutral)
        let w = m * SIMD3<Double>(1, 1, 1)
        guard w.x > 1e-6, w.y > 1e-6, w.z > 1e-6 else { return nil }
        return simd_double3x3(diagonal: 1 / w) * m
    }
}
