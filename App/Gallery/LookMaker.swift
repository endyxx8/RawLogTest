import Foundation
import simd

/// Vyrobí vzhled podle barev z obrázků. Změří gradaci, zabarvení stínů a světel a sytost sedmi barev
/// a najde nastavení, které je napodobí. Z jednoho obrázku nejde poznat, co je barva filmu a co barva scény,
/// proto se s málo obrázky drží blíž běžnému filmu.
enum LookMaker {
    /// Body jednoho obrázku v Lab.
    typealias Picture = [SIMD3<Double>]

    // Průměr naměřený z 57 filmů: jas v kvantilech, zabarvení čtyř pásem, sytost a odstín sedmi barev.
    private static let usualLight = [0.8, 4.21, 16.99, 37.04, 71.38]
    private static let usualTint: [SIMD2<Double>] = [SIMD2(0.85, 2.05), SIMD2(2.27, 6.93), SIMD2(2.85, 8.19), SIMD2(1.34, 7.83)]
    private static let usualChroma = [21.833, 21.444, 19.394, 13.728, 15.38, 24.617, 12.657]
    private static let usualHue = [5.184, 1.316, -12.442, -2.559, 29.107, -20.005, 0.27]
    private static let hues = [36.49, 52.17, 97.27, 137.89, 202.11, 299.31, 329.97]
    /// Jas běžné scény v clonách od střední šedé, ve stejných kvantilech.
    private static let scene = [-5.448, -3.146, -1.716, -0.337, 2.04]
    private static let bands = [(3.0, 16.0), (16, 34), (34, 58), (58, 92)]
    private static let centres = [10.0, 24, 45, 74]

    struct Recipe {
        var exposure = 0.1, contrast = 0.74, toe = 0.25, shoulder = 0.10, black = 0.008, white = 0.965
        var balance = (0.0, 0.0), density = 0.10
        var richness = [Double](repeating: 1.36, count: 7), turn = [Double](repeating: 0, count: 7)
        var shadows = (0.0, 0.0), lights = (0.0, 0.0)

        func look(_ name: String) -> FilmLook {
            FilmLook(.own, name, exposure: exposure, contrast: contrast, toe: toe, shoulder: shoulder, black: black, white: white,
                     balance: balance, density: density, richness: richness, turn: turn, shadows: shadows, lights: lights)
        }
    }

    /// Barva displeje 0–1 (sRGB) -> Lab.
    static func lab(_ color: SIMD3<Double>) -> SIMD3<Double> {
        var l = SIMD3<Double>()
        for i in 0..<3 {
            let c = min(max(color[i], 0), 1)
            l[i] = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let x = (0.4124564 * l.x + 0.3575761 * l.y + 0.1804375 * l.z) / 0.950456
        let y = 0.2126729 * l.x + 0.7151522 * l.y + 0.0721750 * l.z
        let z = (0.0193339 * l.x + 0.1191920 * l.y + 0.9503041 * l.z) / 1.088754
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        return SIMD3(y > 0.008856 ? 116 * f(y) - 16 : 903.3 * y, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    static func make(_ pictures: [Picture], name: String) -> FilmLook { recipe(pictures).look(name) }

    static func recipe(_ pictures: [Picture]) -> Recipe {
        var q = Recipe()
        let shown = pictures.filter { $0.count > 200 }
        guard !shown.isEmpty else { return q }
        let n = Double(shown.count)
        let trust = 0.95 * (n / (n + 12)).squareRoot()
        let points = shown.flatMap { $0 }
        let measured = measure(shown, points)

        var chroma = points.map { ($0.y * $0.y + $0.z * $0.z).squareRoot() }
        chroma.sort()
        let mono = chroma[chroma.count / 2] < 2.2 && quantile(chroma, 0.95) < 5
        if mono {
            q.richness = [Double](repeating: 0, count: 7)
            q.density = 0
        }

        // Gradace: jas běžné scény se má po úpravě rozložit jako na obrázcích.
        let goal = (0..<5).map { usualLight[$0] + 0.6 * trust / 0.95 * (measured.light[$0] - usualLight[$0]) }
        let weights = [1.2, 1.2, 1, 1, 0.8]
        let tone = least({ x in
            var r = q
            (r.exposure, r.contrast, r.toe, r.shoulder) = (x[0], x[1], x[2], x[3])
            let look = r.look("")
            var sum = 0.0
            for i in 0..<5 {
                let light = 0.18 * exp2(scene[i])
                let d = (lab(look.color(SIMD3(repeating: light))).x - goal[i]) * weights[i]
                sum += d * d
            }
            sum += 40 * pow(x[0] - 0.1, 2) + 60 * pow(x[1] - 0.74, 2) + 25 * pow(x[2] - 0.25, 2)
            return sum + 25 * pow(x[3] - 0.1, 2)
        }, from: [0.1, 0.74, 0.25, 0.1], step: [0.15, 0.08, 0.15, 0.1], low: [-0.45, 0.55, 0, -0.3], high: [0.5, 1, 0.9, 0.5],
           rounds: 300).x
        (q.exposure, q.contrast, q.toe, q.shoulder) = (tone[0], tone[1], tone[2], tone[3])
        q.black = min(max(0.002 + 0.005 * measured.light[0], 0.002), 0.03)

        if !mono {
            let ratios = (0..<7).compactMap { i in measured.chroma[i].map { $0 / usualChroma[i] } }.sorted()
            let overall = ratios.isEmpty ? 1 : median(ratios)
            for i in 0..<7 {
                let w = measured.chroma[i] == nil ? 0 : min(max(measured.share[i] / 0.012, 0), 1)
                let own = (measured.chroma[i] ?? usualChroma[i] * overall) / usualChroma[i]
                var gain = exp(log(max(overall, 1e-3)) * (1 - w) + log(max(own, 1e-3)) * w)
                gain = min(max(pow(gain, 0.8 * trust / 0.95), 0.45), 1.45)
                if i == 1 { gain = min(max(gain, 0.6), 1.15) } // pleť se nesmí rozjet
                q.richness[i] = 1.36 * gain
                let limit = i == 0 ? 9.0 : i == 1 ? 5 : 16
                q.turn[i] = min(max(((measured.hue[i] ?? usualHue[i]) - usualHue[i]) * w * 0.7 * trust, -limit), limit)
            }
            q.density = min(max(0.10 + 0.12 * (overall - 1), 0.04), 0.18)
        }

        // Zabarvení: šedý klín má dostat stejný nádech jako obrázky, pleť má zůstat pletí.
        let wanted = (0..<4).map { i -> SIMD2<Double> in
            let s = (measured.tint[i] - 0.55 * usualTint[i]) * trust
            let size = simd_length(s)
            return size > 30 ? s * (30 / size) : s
        }
        let greys = (0..<24).map { SIMD3<Double>(repeating: 0.18 * exp2(-6 + 11.5 * Double($0) / 23)) }
        let skins = [0.3, 0.65, 1.2].map { SIMD3<Double>(0.42, 0.26, 0.185) * $0 }
        func with(_ x: [Double]) -> Recipe {
            var r = q
            r.balance = (x[0], x[1])
            r.shadows = (x[2], x[3])
            r.lights = (x[4], x[5])
            return r
        }
        func miss(_ x: [Double]) -> Double {
            let look = with(x).look("")
            let wedge = greys.map { lab(look.color($0)) }
            var sum = 0.0
            for (i, weight) in [0.6, 1, 1, 0.7].enumerated() {
                let a = between(centres[i], wedge.map(\.x), wedge.map(\.y)), b = between(centres[i], wedge.map(\.x), wedge.map(\.z))
                sum += weight * weight * (pow(a - wanted[i].x, 2) + pow(b - wanted[i].y, 2))
            }
            for (i, weight) in [4.0, 4, 9, 9, 9, 9].enumerated() { sum += pow(x[i] * weight, 2) }
            if !mono {
                for skin in skins {
                    let c = lab(look.color(skin))
                    sum += 0.35 * pow(max(abs(atan2(c.z, c.y) * 180 / .pi - 58) - 18, 0), 2)
                }
            }
            return sum
        }
        let warm = wanted[2].y * 0.02
        let starts: [[Double]] = [[0, 0, 0, 0, 0, 0], [warm, -warm, 0, 0, 0, 0], [-0.15, -0.1, 0, 0.01, 0, 0.01]]
        let results = starts.map {
            least(miss, from: $0, step: [0.12, 0.12, 0.04, 0.04, 0.04, 0.04], low: [-0.5, -0.5, -0.14, -0.14, -0.14, -0.14],
                  high: [0.5, 0.5, 0.14, 0.14, 0.14, 0.14], rounds: 400)
        }
        return with(results.min { $0.value < $1.value }!.x)
    }

    // MARK: Měření

    private struct Measure {
        var light: [Double]
        var tint: [SIMD2<Double>]
        var share: [Double]
        var chroma: [Double?]
        var hue: [Double?]
    }

    private static func measure(_ pictures: [Picture], _ points: Picture) -> Measure {
        let lights = points.map(\.x).sorted()
        var tints = [SIMD2<Double>?](repeating: nil, count: 4)
        for (j, band) in bands.enumerated() {
            var means: [SIMD2<Double>] = []
            for picture in pictures {
                var sum = SIMD2<Double>(), count = 0
                for p in picture where p.x >= band.0 && p.x < band.1 {
                    sum += SIMD2(p.y, p.z)
                    count += 1
                }
                if Double(count) >= 0.02 * Double(pictures[0].count), count > 0 { means.append(sum / Double(count)) }
            }
            if !means.isEmpty { tints[j] = SIMD2(median(means.map(\.x).sorted()), median(means.map(\.y).sorted())) }
        }
        let known = (0..<4).filter { tints[$0] != nil }
        let tint = (0..<4).map { i -> SIMD2<Double> in
            guard !known.isEmpty else { return SIMD2() }
            let at = known.map { centres[$0] }
            return SIMD2(between(centres[i], at, known.map { tints[$0]!.x }), between(centres[i], at, known.map { tints[$0]!.y }))
        }

        // Odstín a sytost barev až po odečtení celkového nádechu.
        var total = 0
        var groups = [[(chroma: Double, turn: Double)]](repeating: [], count: 7)
        let limits = hues.enumerated().map { i, c in
            hues.enumerated().filter { $0.offset != i }.map { abs(turned($0.element - c)) }.min()! * 0.75 + 8
        }
        for p in points where p.x > 8 && p.x < 92 {
            total += 1
            let fade = min(max((100 - p.x) / 20, 0), 1)
            let a = p.y - fade * between(p.x, centres, tint.map(\.x)), b = p.z - fade * between(p.x, centres, tint.map(\.y))
            let c = (a * a + b * b).squareRoot()
            guard c > 5 else { continue }
            let h = atan2(b, a) * 180 / .pi
            for i in 0..<7 {
                let d = turned(h - hues[i])
                if abs(d) < limits[i] { groups[i].append((c, d)) }
            }
        }
        var share = [Double](), chroma = [Double?](), hue = [Double?]()
        for group in groups {
            share.append(Double(group.count) / Double(max(total, 1)))
            chroma.append(group.count > 120 ? quantile(group.map(\.chroma).sorted(), 0.75) : nil)
            hue.append(group.count > 120 ? median(group.map(\.turn).sorted()) : nil)
        }
        return Measure(light: [0.05, 0.25, 0.5, 0.75, 0.95].map { quantile(lights, $0) }, tint: tint, share: share,
                       chroma: chroma, hue: hue)
    }

    private static func turned(_ d: Double) -> Double {
        let r = (d + 180).truncatingRemainder(dividingBy: 360)
        return (r < 0 ? r + 360 : r) - 180
    }

    private static func median(_ sorted: [Double]) -> Double { quantile(sorted, 0.5) }

    private static func quantile(_ sorted: [Double], _ share: Double) -> Double {
        guard let last = sorted.last else { return 0 }
        let place = share * Double(sorted.count - 1), i = Int(place)
        return i + 1 < sorted.count ? sorted[i] + (sorted[i + 1] - sorted[i]) * (place - Double(i)) : last
    }

    /// Přímky mezi body, za kraji zůstane krajní hodnota.
    private static func between(_ x: Double, _ xs: [Double], _ ys: [Double]) -> Double {
        guard let first = xs.first, let last = xs.last else { return 0 }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var i = 0
        while i + 2 < xs.count, xs[i + 1] < x { i += 1 }
        return ys[i] + (ys[i + 1] - ys[i]) * (x - xs[i]) / max(xs[i + 1] - xs[i], 1e-9)
    }

    /// Hledání minima bez derivací (Nelder–Mead) uvnitř mezí.
    private static func least(_ function: ([Double]) -> Double, from start: [Double], step: [Double], low: [Double],
                              high: [Double], rounds: Int) -> (x: [Double], value: Double) {
        let n = start.count
        func inside(_ x: [Double]) -> [Double] { (0..<n).map { min(max(x[$0], low[$0]), high[$0]) } }
        func value(_ x: [Double]) -> Double { function(inside(x)) }
        func mix(_ a: [Double], _ b: [Double], _ t: Double) -> [Double] { (0..<n).map { a[$0] + t * (b[$0] - a[$0]) } }
        var simplex = [(x: start, value: value(start))]
        for i in 0..<n {
            var x = start
            x[i] += step[i]
            simplex.append((x, value(x)))
        }
        for _ in 0..<rounds {
            simplex.sort { $0.value < $1.value }
            if simplex[n].value - simplex[0].value < 1e-5 { break }
            let centre = (0..<n).map { j in simplex.dropLast().reduce(0) { $0 + $1.x[j] } / Double(n) }
            let worst = simplex[n], mirrored = mix(centre, worst.x, -1), m = value(mirrored)
            if m < simplex[0].value {
                let far = mix(centre, worst.x, -2), f = value(far)
                simplex[n] = f < m ? (far, f) : (mirrored, m)
            } else if m < simplex[n - 1].value {
                simplex[n] = (mirrored, m)
            } else {
                let near = mix(centre, m < worst.value ? mirrored : worst.x, 0.5), v = value(near)
                if v < min(m, worst.value) {
                    simplex[n] = (near, v)
                } else {
                    for i in 1...n {
                        let x = mix(simplex[0].x, simplex[i].x, 0.5)
                        simplex[i] = (x, value(x))
                    }
                }
            }
        }
        let best = simplex.min { $0.value < $1.value }!
        return (inside(best.x), best.value)
    }
}
