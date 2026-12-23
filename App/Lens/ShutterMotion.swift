import Foundation

/// Kam se body obrazu pohybují: posun za jeden snímek v podílu šířky a výšky obrazu.
struct MotionField {
    let width: Int
    let height: Int
    var x: [Float]
    var y: [Float]
}

/// Závěrka. Telefon na denním světle otevírá jen na zlomek času snímku a pohyb pak cuká jako ve hře. Filmová kamera
/// má otevřeno půl snímku (180°), tak se zbytek neostrosti dopočítá podle skutečného pohybu v záběru.
enum ShutterMath {
    /// Jaký podíl snímku ještě chybí do zvoleného úhlu závěrky. Co už rozmazala kamera, se nepřidává znovu.
    static func missing(angle: Double, exposure: Double, fps: Double) -> Double {
        guard angle > 0, fps > 0 else { return 0 }
        return max(min(angle, 360) / 360 - max(exposure, 0) * fps, 0)
    }

    /// Posun proti sousednímu snímku převedený na jeden snímek dopředu. `gap` = kolik snímků od sebe jsou, záporné = soused je starší.
    static func field(_ flow: (x: [Float], y: [Float]), width: Int, height: Int, gap: Double) -> MotionField {
        let scale = Float(1 / gap)
        return MotionField(width: width, height: height, x: flow.x.map { $0 * scale }, y: flow.y.map { $0 * scale })
    }

    /// Jak moc nesedí sousední snímek, když se podle posunu přiloží na tenhle. Vyhlazené, aby nerozhodoval šum.
    static func mismatch(_ now: [UInt8], _ other: [UInt8], _ flow: (x: [Float], y: [Float]), width w: Int, height h: Int) -> [Float] {
        var raw = [Float](repeating: 0, count: w * h)
        for j in 0..<h {
            for i in 0..<w {
                let k = j * w + i
                let u = min(max(Int((Float(i) + flow.x[k] * Float(w)).rounded()), 0), w - 1)
                let v = min(max(Int((Float(j) + flow.y[k] * Float(h)).rounded()), 0), h - 1)
                raw[k] = min(abs(Float(now[k]) - Float(other[v * w + u])), 60)
            }
        }
        return smooth(raw, w, h, radius: 4)
    }

    /// Co jeden soused zakrývá, druhý většinou ukazuje. V každém bodě platí ten posun, který líp sedí.
    static func join(_ a: MotionField, _ missA: [Float], _ b: MotionField, _ missB: [Float]) -> MotionField {
        var result = a
        for k in 0..<result.x.count where missB[k] < missA[k] {
            result.x[k] = b.x[k]
            result.y[k] = b.y[k]
        }
        return result
    }

    /// Průměr ve čtverci, dvakrát za sebou.
    static func smooth(_ values: [Float], _ w: Int, _ h: Int, radius r: Int) -> [Float] {
        var now = values, next = values
        for _ in 0..<2 {
            for y in 0..<h { line(now, &next, start: y * w, step: 1, count: w, radius: r) }
            for x in 0..<w { line(next, &now, start: x, step: w, count: h, radius: r) }
        }
        return now
    }

    private static func line(_ input: [Float], _ output: inout [Float], start: Int, step: Int, count: Int, radius r: Int) {
        func at(_ i: Int) -> Float { input[start + min(max(i, 0), count - 1) * step] }
        var sum: Float = 0
        for i in -r...r { sum += at(i) }
        for i in 0..<count {
            output[start + i * step] = sum / Float(2 * r + 1)
            sum += at(i + r + 1) - at(i - r)
        }
    }
}
