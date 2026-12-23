import CoreGraphics
import Foundation

/// Obdélník čísel po řádcích.
struct Plane {
    var width: Int
    var height: Int
    var values: [Float]

    init(_ width: Int, _ height: Int, fill: Float = 0) {
        self.width = width
        self.height = height
        values = [Float](repeating: fill, count: width * height)
    }

    init(_ width: Int, _ height: Int, _ values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    subscript(x: Int, y: Int) -> Float {
        get { values[y * width + x] }
        set { values[y * width + x] = newValue }
    }

    /// Hodnota, pod kterou leží daný podíl bodů. Stačí z části bodů.
    func quantile(_ share: Double, step: Int = 7) -> Float {
        var some: [Float] = []
        some.reserveCapacity(values.count / step + 1)
        for i in stride(from: 0, to: values.count, by: step) { some.append(values[i]) }
        guard !some.isEmpty else { return 0 }
        some.sort()
        return some[min(Int(Double(some.count) * share), some.count - 1)]
    }

    /// Prostřední hodnota v okolí místa 0–1.
    func median(x: Double, y: Double, radius: Int) -> Float {
        let cx = min(max(Int(x * Double(width)), 0), width - 1), cy = min(max(Int(y * Double(height)), 0), height - 1)
        var some: [Float] = []
        for j in max(cy - radius, 0)...min(cy + radius, height - 1) {
            for i in max(cx - radius, 0)...min(cx + radius, width - 1) { some.append(self[i, j]) }
        }
        some.sort()
        return some[some.count / 2]
    }
}

/// Základní operace s maskami a hloubkou. Běží na procesoru v malém rozlišení hloubkové mapy.
enum PlaneMath {
    /// Největší (nebo nejmenší) hodnota ve čtverci o straně 2r + 1.
    static func spread(_ p: Plane, radius r: Int, largest: Bool) -> Plane {
        func line(_ input: UnsafePointer<Float>, _ output: UnsafeMutablePointer<Float>, _ count: Int, _ step: Int) {
            for i in 0..<count {
                var best = input[i * step]
                for k in max(i - r, 0)...min(i + r, count - 1) {
                    let v = input[k * step]
                    if largest ? v > best : v < best { best = v }
                }
                output[i * step] = best
            }
        }
        var middle = p, result = p
        p.values.withUnsafeBufferPointer { a in
            middle.values.withUnsafeMutableBufferPointer { b in
                for y in 0..<p.height { line(a.baseAddress! + y * p.width, b.baseAddress! + y * p.width, p.width, 1) }
            }
        }
        middle.values.withUnsafeBufferPointer { a in
            result.values.withUnsafeMutableBufferPointer { b in
                for x in 0..<p.width { line(a.baseAddress! + x, b.baseAddress! + x, p.height, p.width) }
            }
        }
        return result
    }

    /// Doplní místa s vahou 0 z okolí: zmenšuje, dokud nejsou díry pryč, a pak se vrací k jemnějšímu obrazu.
    static func fill(_ value: Plane, weight: Plane) -> Plane {
        var levels: [(value: Plane, weight: Plane)] = []
        var first = value
        for i in 0..<first.values.count { first.values[i] *= weight.values[i] }
        levels.append((first, weight))
        while let last = levels.last, min(last.weight.width, last.weight.height) > 2 {
            levels.append((half(last.value), half(last.weight)))
        }
        guard let top = levels.last else { return value }
        var current = top.value
        for i in 0..<current.values.count { current.values[i] /= max(top.weight.values[i], 1e-6) }
        for level in levels.dropLast().reversed() {
            let up = resized(current, level.weight.width, level.weight.height)
            var next = level.value
            for i in 0..<next.values.count {
                next.values[i] += up.values[i] * (1 - min(max(level.weight.values[i], 0), 1))
            }
            current = next
        }
        return current
    }

    private static func half(_ p: Plane) -> Plane {
        let w = max((p.width + 1) / 2, 1), h = max((p.height + 1) / 2, 1)
        var out = Plane(w, h)
        for y in 0..<h {
            let y0 = min(y * 2, p.height - 1), y1 = min(y * 2 + 1, p.height - 1)
            for x in 0..<w {
                let x0 = min(x * 2, p.width - 1), x1 = min(x * 2 + 1, p.width - 1)
                out[x, y] = 0.25 * (p[x0, y0] + p[x1, y0] + p[x0, y1] + p[x1, y1])
            }
        }
        return out
    }

    static func resized(_ p: Plane, _ w: Int, _ h: Int) -> Plane {
        if p.width == w, p.height == h { return p }
        var out = Plane(w, h)
        let kx = Float(p.width) / Float(w), ky = Float(p.height) / Float(h)
        for y in 0..<h {
            let fy = min(max((Float(y) + 0.5) * ky - 0.5, 0), Float(p.height - 1)), y0 = Int(fy), y1 = min(y0 + 1, p.height - 1)
            let ty = fy - Float(y0)
            for x in 0..<w {
                let fx = min(max((Float(x) + 0.5) * kx - 0.5, 0), Float(p.width - 1)), x0 = Int(fx), x1 = min(x0 + 1, p.width - 1)
                let tx = fx - Float(x0)
                out[x, y] = (p[x0, y0] * (1 - tx) + p[x1, y0] * tx) * (1 - ty) + (p[x0, y1] * (1 - tx) + p[x1, y1] * tx) * ty
            }
        }
        return out
    }

    /// Vzdálenost k nejbližšímu označenému bodu, přibližná (kroky 1 a √2).
    static func distance(to marked: [Bool], _ w: Int, _ h: Int) -> Plane {
        var d = Plane(w, h, fill: 1e6)
        let side: Float = 1, corner: Float = 1.41421356
        d.values.withUnsafeMutableBufferPointer { v in
            for i in 0..<v.count where marked[i] { v[i] = 0 }
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    var best = v[i]
                    if x > 0 { best = min(best, v[i - 1] + side) }
                    if y > 0 {
                        best = min(best, v[i - w] + side)
                        if x > 0 { best = min(best, v[i - w - 1] + corner) }
                        if x < w - 1 { best = min(best, v[i - w + 1] + corner) }
                    }
                    v[i] = best
                }
            }
            for y in stride(from: h - 1, through: 0, by: -1) {
                for x in stride(from: w - 1, through: 0, by: -1) {
                    let i = y * w + x
                    var best = v[i]
                    if x < w - 1 { best = min(best, v[i + 1] + side) }
                    if y < h - 1 {
                        best = min(best, v[i + w] + side)
                        if x < w - 1 { best = min(best, v[i + w + 1] + corner) }
                        if x > 0 { best = min(best, v[i + w - 1] + corner) }
                    }
                    v[i] = best
                }
            }
        }
        return d
    }

    /// Očísluje souvislé kusy masky, 0 = mimo masku.
    static func pieces(_ mask: [Bool], _ w: Int, _ h: Int) -> (labels: [Int32], count: Int) {
        var labels = [Int32](repeating: 0, count: w * h)
        var parent: [Int32] = [0]
        func root(_ i: Int32) -> Int32 {
            var r = i
            while parent[Int(r)] != r { parent[Int(r)] = parent[Int(parent[Int(r)])]; r = parent[Int(r)] }
            return r
        }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard mask[i] else { continue }
                let left = x > 0 ? labels[i - 1] : 0, up = y > 0 ? labels[i - w] : 0
                if left == 0, up == 0 {
                    labels[i] = Int32(parent.count)
                    parent.append(Int32(parent.count))
                } else if left != 0, up != 0 {
                    let a = root(left), b = root(up)
                    labels[i] = min(a, b)
                    if a != b { parent[Int(max(a, b))] = min(a, b) }
                } else {
                    labels[i] = max(left, up)
                }
            }
        }
        for i in 0..<labels.count where labels[i] != 0 { labels[i] = root(labels[i]) }
        return (labels, parent.count)
    }
}

/// Jedna vrstva scény: co do ní patří jistě, co jistě ne a kde rozhodne až jemný výřez.
struct LensLayer {
    /// 1 patří do vrstvy, 0 nepatří, 0,5 nejisté (vlasy a hrany).
    var trimap: Plane
    /// Vzdálenost bodů mimo vrstvu od její hrany, podíl šířky nejistého pásu. Uvnitř vrstvy 0.
    var away: Plane
    /// Poloměr rozostření vrstvy, protažený i za její okraj. Podíl K, tedy −1 až 1 a víc.
    var radius: Plane
}

/// Rozdělí obraz podle hloubky na vrstvy, které se rozmažou každá zvlášť. Dělí se jen tam, kde se rozostření láme,
/// takže natažená ruka zůstane souvislá, zatímco list před obličejem se oddělí.
struct LensSplit {
    /// Rozmazaná věc, která překrývá ostrou. Většinou žádná není.
    var overlay: LensLayer?
    /// Všechno vepředu proti pozadí. nil = v obrazu žádný zlom není.
    var front: LensLayer?
    /// Poloměr rozostření pozadí, doplněný i pod přední vrstvy.
    var back: Plane

    /// `depth` je převrácená vzdálenost (víc = blíž), `focus` ostrá rovina ve stejných jednotkách, `far` nekonečno.
    /// `hair` je šířka pásu kolem osoby, ve kterém můžou být vlasy, v podílu výšky.
    /// `span` je rozdíl blízkosti, který rozmaže přesně o jednotku, nil = tak, aby ji mělo nekonečno.
    /// `nearest` je největší povolené rozostření popředí ve stejných jednotkách.
    init(depth: Plane, focus: Float, far: Float, side: BlurSide, hair: Float = LensHead.usualHair, span wanted: Float? = nil,
         nearest: Float = 4) {
        let w = depth.width, h = depth.height
        let span = max(wanted ?? focus - far, 1e-3)
        func share(_ z: Float) -> Float {
            let r = (focus - z) / span
            switch side {
            case .both: return min(max(r, -nearest), 1.2)
            case .back: return min(max(r, 0), 1.2)
            case .front: return min(max(r, -nearest), 0)
            }
        }
        func ramp(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max((v - a) / (b - a), 0), 1) }
        var z = depth
        overlay = nil
        front = nil

        for over in [true, false] {
            // Hrana = místo, kde hloubka na pár bodech skočí. Plynulý svah není hrana.
            let r = max(Int(Double(h) * 0.006), 2)
            let high = PlaneMath.spread(z, radius: r, largest: true), low = PlaneMath.spread(z, radius: r, largest: false)
            let wideHigh = PlaneMath.spread(high, radius: 2 * r, largest: true)
            let wideLow = PlaneMath.spread(low, radius: 2 * r, largest: false)
            var middle = Plane(w, h), weight = Plane(w, h), start = [Bool](repeating: false, count: w * h)
            var nearShare = Plane(w, h)
            var strong = 0
            for i in 0..<w * h {
                let a = high.values[i], b = low.values[i], jump = a - b
                middle.values[i] = (a + b) / 2
                let ra = share(a), rb = share(b)
                nearShare.values[i] = min(max(-ra / 0.5, 0), 1)
                guard jump > 0.55 * (wideHigh.values[i] - wideLow.values[i]) else { continue }
                var v = ramp(jump / max(a, 1e-3), 0.2, 0.3) * min(max((rb - ra) / 0.25, 0), 1)
                v *= over ? ramp(-ra, 0.18, 0.28) : ramp(0.45 - ra, 0, 0.15)
                weight.values[i] = v
                let begins = over ? v * ramp(0.35 - rb, 0, 0.1) : v
                if begins > 0.3 { strong += 1 }
                start[i] = begins > 0.2
            }
            guard Double(strong) > 3e-4 * Double(w * h) else { continue }

            let limit = PlaneMath.fill(middle, weight: weight)
            var inside = [Bool](repeating: false, count: w * h)
            for i in 0..<w * h {
                let s = share(z.values[i])
                inside[i] = z.values[i] > limit.values[i] && (over ? s < -0.1 : s < 0.6 || side == .front)
            }
            // Kus, který se žádné hrany nedotýká, do vrstvy nepatří: strop, stůl, zeď v popředí.
            let (labels, count) = PlaneMath.pieces(inside, w, h)
            var area = [Int](repeating: 0, count: count), touch = area
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    guard labels[i] != 0 else { continue }
                    area[Int(labels[i])] += 1
                    var near = false
                    for j in max(y - 2, 0)...min(y + 2, h - 1) where !near {
                        for k in max(x - 2, 0)...min(x + 2, w - 1) where start[j * w + k] { near = true; break }
                    }
                    if near { touch[Int(labels[i])] += 1 }
                }
            }
            let least = max(w * h / 45_000, 6)
            for i in 0..<w * h where inside[i] {
                let n = Int(labels[i])
                inside[i] = touch[n] > least && Double(touch[n]) > 0.05 * Double(area[n]).squareRoot()
            }

            var contour = [Bool](repeating: false, count: w * h), any = false
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    guard weight.values[i] > 0.1 else { continue }
                    let own = inside[i]
                    let differs = (x > 0 && inside[i - 1] != own) || (x < w - 1 && inside[i + 1] != own)
                        || (y > 0 && inside[i - w] != own) || (y < h - 1 && inside[i + w] != own)
                    if differs { contour[i] = true; any = true }
                }
            }
            guard any else { continue }
            let away = PlaneMath.distance(to: contour, w, h)
            // Rozmazané popředí vlasy neukáže, tam stačí užší pás.
            let narrow = PlaneMath.fill(nearShare, weight: weight)
            var layer = LensLayer(trimap: Plane(w, h), away: Plane(w, h), radius: Plane(w, h))
            var sure = Plane(w, h), behind = Plane(w, h), blur = Plane(w, h)
            for i in 0..<w * h {
                let band = hair * Float(h) * (1 - 0.7 * narrow.values[i]), d = away.values[i]
                if inside[i] {
                    layer.trimap.values[i] = d > max(band / 3, 2) ? 1 : 0.5
                } else {
                    layer.trimap.values[i] = d > band ? 0 : 0.5
                    layer.away.values[i] = min(d / max(band, 1), 1)
                }
                sure.values[i] = inside[i] && layer.trimap.values[i] == 1 ? 1 : 0
                blur.values[i] = share(z.values[i])
            }
            // Pozadí těsně u hrany má hloubku smíchanou, proto se bere až o kousek dál.
            for i in 0..<w * h { behind.values[i] = !inside[i] && away.values[i] > 3 ? 1 : 0 }
            layer.radius = PlaneMath.fill(blur, weight: sure)
            for i in 0..<w * h where sure.values[i] == 1 { layer.radius.values[i] = blur.values[i] }
            z = PlaneMath.fill(z, weight: behind)
            if over { overlay = layer } else { front = layer }
        }
        back = Plane(w, h)
        for i in 0..<w * h { back.values[i] = share(z.values[i]) }
    }
}

/// Srovná hloubku mezi snímky. Síť dává jen poměrné hodnoty a jejich měřítko mezi snímky lehce kolísá.
enum DepthScale {
    /// Najde a, b tak, aby a · nová + b co nejlíp sedělo na předchozí. Odlehlé body (pohyb) se neberou.
    static func fit(_ new: [Float], to old: [Float]) -> (a: Float, b: Float) {
        guard new.count == old.count, new.count > 50 else { return (1, 0) }
        var weights = [Double](repeating: 1, count: new.count)
        var a = 1.0, b = 0.0
        for _ in 0..<6 {
            var s = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
            for i in 0..<new.count {
                let w = weights[i], x = Double(new[i]), y = Double(old[i])
                s += w; sx += w * x; sy += w * y; sxx += w * x * x; sxy += w * x * y
            }
            let det = s * sxx - sx * sx
            guard det > 1e-9 else { return (1, 0) }
            a = (s * sxy - sx * sy) / det
            b = (sy - a * sx) / s
            let size = max((sy / s).magnitude * 0.03, 1e-4)
            for i in 0..<new.count {
                let e = (a * Double(new[i]) + b - Double(old[i])) / size
                weights[i] = 1 / (1 + e * e)
            }
        }
        // Větší skok znamená střih nebo úplně jinou scénu.
        guard a > 0.6, a < 1.7 else { return (1, 0) }
        return (Float(a), Float(b))
    }
}

/// Kde kolem obličeje hledat vlasy v druhém, podrobnějším průchodu.
enum LensHead {
    /// Pás kolem hran, když obličej není vidět. Se širším se stromy a domy proti nebi rozplývaly do mlhy.
    static let usualHair: Float = 0.05

    /// Pás pro vlasy podle velikosti obličeje: asi půl jeho šířky. U vzdálené osoby pak nebere zbytečně pozadí.
    static func hair(_ faces: [CGRect], near place: CGPoint, shape: Double) -> Float {
        func gap(_ r: CGRect) -> CGFloat { hypot(r.midX - place.x, r.midY - place.y) }
        guard let face = faces.min(by: { gap($0) < gap($1) }), gap(face) < face.width + 0.05 else { return usualHair }
        let band: Double = 0.52 * Double(face.width) * shape
        return Float(min(max(band, 0.06), 0.2))
    }

    /// `faces` a `place` jsou v podílech obrazu. Výsledek x, y, šířka, výška taky, v pixelech má poměr stran 4 : 3 nebo 3 : 4.
    static func box(_ faces: [CGRect], near place: CGPoint, wide: Bool, width: Int, height: Int) -> SIMD4<Float>? {
        func gap(_ r: CGRect) -> CGFloat { hypot(r.midX - place.x, r.midY - place.y) }
        guard let face = faces.min(by: { gap($0) < gap($1) }), face.width > 0.01 else { return nil }
        let w = Double(width), h = Double(height), size = Double(face.width) * w
        // Dlouhé vlasy sahají do stran asi na šířku obličeje.
        let across = size * (wide ? 4.2 : 3.4), down = across * (wide ? 0.75 : 4.0 / 3)
        guard across < 0.85 * w, down < 0.85 * h else { return nil }
        let centre: Double = Double(face.midX) * w
        let x = min(max(centre - across / 2, 0), w - across)
        let middle: Double = (Double(face.midY) - 0.1 * Double(face.height)) * h
        let y = min(max(middle - down / 2, 0), h - down)
        return SIMD4(Float(x / w), Float(y / h), Float(across / w), Float(down / h))
    }
}
