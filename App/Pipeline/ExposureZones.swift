import Foundation
import simd

/// Údaj bodového měření.
struct SpotReading: Equatable {
    /// O kolik EV je místo světlejší než střední šedá (18 %).
    var fromGrey: Double
    /// Kolik EV zbývá do přepalu senzoru. Nula a méně = přepáleno.
    var toClip: Double

    var text: String {
        let grey = ExposureZones.stops(fromGrey) + " od šedé"
        guard toClip > 0.05 else { return grey + " · přepal" }
        return grey + " · " + ExposureZones.stops(toClip, sign: false) + " do přepalu"
    }
}

/// EV zóny: jedna barva na každou clonu okolo střední šedé. Barvy musí sedět se Shaders.metal.
enum ExposureZones {
    static let grey = 0.18
    static let lowest = -6
    static let highest = 6
    /// Od −6 EV po +6 EV, prostřední je střední šedá.
    static let palette: [SIMD3<Double>] = [
        SIMD3(0.20, 0.05, 0.30), SIMD3(0.30, 0.10, 0.55), SIMD3(0.15, 0.20, 0.80), SIMD3(0.10, 0.45, 0.90),
        SIMD3(0.05, 0.65, 0.75), SIMD3(0.10, 0.60, 0.35), SIMD3(0.50, 0.50, 0.50), SIMD3(0.55, 0.80, 0.25),
        SIMD3(0.95, 0.90, 0.20), SIMD3(1.00, 0.70, 0.10), SIMD3(1.00, 0.45, 0.10), SIMD3(1.00, 0.60, 0.75),
        SIMD3(0.95, 0.95, 0.95),
    ]
    /// Přepálený senzor, stejně jako u klasického false color.
    static let clipped = SIMD3<Double>(1.00, 0.10, 0.10)

    /// Číslo zóny od −6 do +6. Nil = přepal. `exposure` je jas před zesvětlením rohů, ten rozhoduje o přepalu.
    static func zone(luminance: Double, exposure: Double, clip: Double) -> Int? {
        if exposure >= clip * 0.95 { return nil }
        let ev = log2(max(luminance, 1e-5) / grey)
        return min(max(Int(ev.rounded()), lowest), highest)
    }

    static func color(_ zone: Int?) -> SIMD3<Double> {
        guard let zone else { return clipped }
        return palette[min(max(zone, lowest), highest) - lowest]
    }

    // MARK: Bodové měření

    /// Stejná křivka jako appleLogInverse v shaderu.
    static func appleLogInverse(_ p: Double) -> Double {
        let r0 = -0.05641088, rt = 0.01, c = 47.28711236
        let beta = 0.00964052, gamma = 0.08550479, delta = 0.69336945
        if p >= c * (rt - r0) * (rt - r0) { return exp2((p - delta) / gamma) - beta }
        return (max(p, 0) / c).squareRoot() + r0
    }

    static func luma(_ c: SIMD3<Double>) -> Double { simd_dot(c, SIMD3(0.2627, 0.6780, 0.0593)) }

    /// Body z obrazu pro displej: xyz = log, w = převrácené zesvětlení rohu. Průměruje se světlo, ne log.
    static func spot(_ pixels: [SIMD4<Double>], clip: Double) -> SpotReading? {
        guard !pixels.isEmpty, clip > 0 else { return nil }
        var light = 0.0, exposure = 0.0
        for p in pixels {
            let lum = luma(SIMD3(appleLogInverse(p.x), appleLogInverse(p.y), appleLogInverse(p.z)))
            light += max(lum, 0)
            exposure += max(lum, 0) * p.w
        }
        light /= Double(pixels.count)
        exposure /= Double(pixels.count)
        return SpotReading(fromGrey: log2(max(light, 1e-5) / grey), toClip: log2(clip / max(exposure, 1e-6)))
    }

    static func stops(_ value: Double, sign: Bool = true) -> String {
        String(format: sign ? "%+.1f EV" : "%.1f EV", value).replacingOccurrences(of: ".", with: ",")
    }
}
