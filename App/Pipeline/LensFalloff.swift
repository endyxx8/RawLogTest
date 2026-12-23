import Foundation
import simd

/// Ztmavení rohů jednoho objektivu, zvlášť pro červenou, zelenou a modrou.
/// Koeficienty jsou zesvětlení v EV: a1·r² + a2·r⁴ + a3·r⁶, r = 1 v rohu senzoru.
struct LensFalloff: Codable, Equatable {
    var red: SIMD3<Double>
    var green: SIMD3<Double>
    var blue: SIMD3<Double>
    /// Posun optické osy od středu senzoru v půlkách úhlopříčky, x doprava a y dolů jako pixely.
    var center = SIMD2<Double>()
    var date = Date(timeIntervalSince1970: 0)
    var frames = 0

    /// Hlavní objektiv, změřený ze skutečného klipu: v rohu 1,9 EV, bez barevného posunu.
    static let curve = SIMD3<Double>(3.8659, -3.1997, 1.2333)
    static let builtIn = LensFalloff(red: curve, green: curve, blue: curve)

    /// Zesvětlení v EV pro R, G, B ve vzdálenosti r² od optické osy.
    func ev(r2: Double) -> SIMD3<Double> {
        func p(_ c: SIMD3<Double>) -> Double { r2 * (c.x + r2 * (c.y + r2 * c.z)) }
        return SIMD3(p(red), p(green), p(blue))
    }
}

/// Průměry bílé plochy v mřížce dílků přes celý RAW.
struct FalloffGrid {
    let columns: Int
    let rows: Int
    /// Rozměr RAW. Poloha dílků se počítá vůči jeho středu stejně jako v shaderu.
    let width: Int
    let height: Int
    /// R, G, B každého dílku po odečtení černé, 1 = bílá z metadat. Po řádcích.
    var values: [SIMD3<Double>]
    /// Podíl přepálených bodů.
    var clipped: Double

    /// Střed dílku v půlkách úhlopříčky od středu senzoru.
    func place(_ column: Int, _ row: Int) -> SIMD2<Double> {
        let half = Double(width * width + height * height).squareRoot() / 2
        let x = (Double(column) + 0.5) / Double(columns) * Double(width) - Double(width) / 2
        let y = (Double(row) + 0.5) / Double(rows) * Double(height) - Double(height) / 2
        return SIMD2(x / half, y / half)
    }

    /// Průměr několika snímků. Každý se nejdřív srovná na stejný jas, ať nevadí, když expozice cukne.
    static func average(_ grids: [FalloffGrid]) -> FalloffGrid? {
        guard let first = grids.first, first.values.count == first.columns * first.rows else { return nil }
        let usable = grids.filter {
            $0.columns == first.columns && $0.rows == first.rows && $0.values.count == first.values.count
        }
        var sum = [SIMD3<Double>](repeating: SIMD3<Double>(), count: first.values.count)
        var level = 0.0
        for grid in usable {
            let mean = grid.values.reduce(0.0) { $0 + $1.y } / Double(max(grid.values.count, 1))
            guard mean > 0 else { continue }
            level += mean
            for i in sum.indices { sum[i] += grid.values[i] / mean }
        }
        guard level > 0 else { return nil }
        let scale = level / Double(usable.count) / Double(usable.count)
        var result = first
        result.values = sum.map { $0 * scale }
        result.clipped = usable.map { $0.clipped }.max() ?? 0
        return result
    }
}

/// Výsledek kalibrace pro člověka. Ztmavení je v EV, kladné = roh je tmavší než střed.
struct FalloffResult {
    var falloff: LensFalloff?
    var problem: String?
    var cornerBefore = 0.0
    var cornerAfter = 0.0
    /// Červená a modrá proti zelené v rozích, v EV.
    var colorBefore = SIMD2<Double>()
    var colorAfter = SIMD2<Double>()
    /// Co po proložení zbylo, v EV.
    var roughness = 0.0
    /// Rozdíl světla přes plochu v EV, nepatří objektivu a zahodí se.
    var lighting = 0.0
}

enum FalloffFit {
    static let tooBright = "Plocha je místy přepálená. Uber světlo nebo expozici a zkus to znovu."
    static let tooDark = "Plocha je moc tmavá. Přidej světlo nebo expozici."
    static let notSmooth = "Plocha není hladká: je na ní stín, kresba nebo něco v záběru. Namiř na rovnou bílou zeď nebo papír a nehýbej telefonem."
    static let uneven = "Plocha je nerovnoměrně osvětlená. Postav se ke zdi kolmo, ať na ni světlo dopadá rovně."
    static let odd = "Výsledek nevypadá jako ztmavení objektivu. Zkus jinou plochu."

    /// Proloží plochu modelem: log2 jasu = úroveň + přímkový přechod světla − zesvětlení(r²) okolo osy.
    /// Přechod světla patří místnosti, ne objektivu, proto se do výsledku nedostane.
    static func fit(_ grid: FalloffGrid, frames: Int, date: Date = Date()) -> FalloffResult {
        var failed = FalloffResult()
        if grid.clipped > 0.002 {
            failed.problem = tooBright
            return failed
        }
        var cells: [(place: SIMD2<Double>, log: SIMD3<Double>)] = []
        var centre = 0.0, centreCount = 0.0
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let v = grid.values[row * grid.columns + column]
                let p = grid.place(column, row)
                if simd_length(p) < 0.15 {
                    centre += v.y
                    centreCount += 1
                }
                guard v.x > 1e-4, v.y > 1e-4, v.z > 1e-4 else { continue }
                cells.append((place: p, log: SIMD3<Double>(log2(v.x), log2(v.y), log2(v.z))))
            }
        }
        if centreCount == 0 || centre / centreCount < 0.04 || cells.count < grid.columns * grid.rows * 8 / 10 {
            failed.problem = tooDark
            return failed
        }

        var axis = search(cells, from: SIMD2<Double>())
        var solved = solve(cells, center: axis)
        guard var model = solved else {
            failed.problem = odd
            return failed
        }
        // Jedno kolo bez dílků, které do hladké plochy nepatří (vypínač, skvrna).
        let limit = max(4 * model.rms, 0.02)
        let kept = cells.filter { model.residual($0) <= limit }
        if kept.count < cells.count * 9 / 10 {
            failed.problem = notSmooth
            return failed
        }
        if kept.count < cells.count {
            cells = kept
            axis = search(cells, from: axis)
            solved = solve(cells, center: axis)
            guard let again = solved else {
                failed.problem = odd
                return failed
            }
            model = again
        }

        let falloff = LensFalloff(red: -model.shape(0), green: -model.shape(1), blue: -model.shape(2),
                                  center: axis, date: date, frames: frames)
        var result = FalloffResult()
        result.roughness = model.rms
        result.lighting = 2 * simd_length(model.gradient)
        let corner = falloff.ev(r2: 1)
        if model.rms > 0.03 {
            result.problem = notSmooth
        } else if result.lighting > 1.0 {
            result.problem = uneven
        } else if corner.y < -0.2 || corner.y > 4 || abs(corner.x - corner.y) > 1 || abs(corner.z - corner.y) > 1 {
            result.problem = odd
        }

        // Rohy: data bez úrovně a přechodu světla, před opravou a po ní.
        var before = SIMD3<Double>(), after = SIMD3<Double>(), count = 0.0
        for cell in cells where simd_length(cell.place) >= 0.88 {
            let flat = cell.log - model.base(cell.place)
            let d = cell.place - axis
            before += flat
            after += flat + falloff.ev(r2: simd_dot(d, d))
            count += 1
        }
        if count > 0 {
            before /= count
            after /= count
            result.cornerBefore = -before.y
            result.cornerAfter = -after.y
            result.colorBefore = SIMD2(before.x - before.y, before.z - before.y)
            result.colorAfter = SIMD2(after.x - after.y, after.z - after.y)
        }
        if result.problem == nil { result.falloff = falloff }
        return result
    }

    // MARK: Proložení

    struct Model {
        /// Šest čísel pro každou barvu: úroveň, přechod x, přechod y, r², r⁴, r⁶.
        var coefficients: [SIMD3<Double>]
        var center: SIMD2<Double>
        var rms: Double

        var gradient: SIMD2<Double> { SIMD2(coefficients[1].y, coefficients[2].y) }

        func shape(_ channel: Int) -> SIMD3<Double> {
            SIMD3(coefficients[3][channel], coefficients[4][channel], coefficients[5][channel])
        }

        func base(_ p: SIMD2<Double>) -> SIMD3<Double> {
            coefficients[0] + coefficients[1] * p.x + coefficients[2] * p.y
        }

        func predict(_ p: SIMD2<Double>) -> SIMD3<Double> {
            let d = p - center
            let r2 = simd_dot(d, d)
            return base(p) + coefficients[3] * r2 + coefficients[4] * (r2 * r2) + coefficients[5] * (r2 * r2 * r2)
        }

        func residual(_ cell: (place: SIMD2<Double>, log: SIMD3<Double>)) -> Double {
            let e = simd_abs(cell.log - predict(cell.place))
            return max(e.x, max(e.y, e.z))
        }
    }

    /// Nejmenší čtverce pro danou osu. Všechny tři barvy mají stejnou matici, liší se jen pravá strana.
    static func solve(_ cells: [(place: SIMD2<Double>, log: SIMD3<Double>)], center: SIMD2<Double>) -> Model? {
        let n = 6
        var a = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        var b = [[Double]](repeating: [Double](repeating: 0, count: 3), count: n)
        for cell in cells {
            let d = cell.place - center
            let r2 = simd_dot(d, d)
            let row: [Double] = [1, cell.place.x, cell.place.y, r2, r2 * r2, r2 * r2 * r2]
            for i in 0..<n {
                for j in 0..<n { a[i][j] += row[i] * row[j] }
                for c in 0..<3 { b[i][c] += row[i] * cell.log[c] }
            }
        }
        guard let x = gauss(a, b) else { return nil }
        let coefficients = (0..<n).map { SIMD3<Double>(x[$0][0], x[$0][1], x[$0][2]) }
        var model = Model(coefficients: coefficients, center: center, rms: 0)
        var sum = 0.0
        for cell in cells {
            let e = cell.log - model.predict(cell.place)
            sum += simd_dot(e, e)
        }
        model.rms = (sum / Double(max(cells.count * 3, 1))).squareRoot()
        return model
    }

    /// Hledá osu krokováním do čtyř stran, krok se půlí. Malá přirážka za vzdálenost
    /// od středu rozhodne, když data osu neurčí.
    static func search(_ cells: [(place: SIMD2<Double>, log: SIMD3<Double>)], from start: SIMD2<Double>) -> SIMD2<Double> {
        let reach = 0.08
        func cost(_ c: SIMD2<Double>) -> Double {
            guard let m = solve(cells, center: c) else { return .infinity }
            return m.rms * m.rms + 1e-3 * simd_dot(c, c)
        }
        var at = simd_clamp(start, SIMD2(repeating: -reach), SIMD2(repeating: reach))
        var best = cost(at)
        var step = 0.02
        var rounds = 0
        while step > 0.001 && rounds < 300 {
            rounds += 1
            var moved = false
            for d in [SIMD2<Double>(step, 0), SIMD2(-step, 0), SIMD2(0, step), SIMD2(0, -step)] {
                let next = simd_clamp(at + d, SIMD2(repeating: -reach), SIMD2(repeating: reach))
                let value = cost(next)
                if value < best - 1e-14 {
                    best = value
                    at = next
                    moved = true
                    break
                }
            }
            if !moved { step /= 2 }
        }
        return at
    }

    /// Gaussova eliminace s výběrem hlavního prvku, pro malé soustavy.
    static func gauss(_ matrix: [[Double]], _ right: [[Double]]) -> [[Double]]? {
        var a = matrix, b = right
        let n = a.count
        for col in 0..<n {
            var pivot = col
            for r in col..<n where abs(a[r][col]) > abs(a[pivot][col]) { pivot = r }
            guard abs(a[pivot][col]) > 1e-12 else { return nil }
            a.swapAt(col, pivot)
            b.swapAt(col, pivot)
            for r in 0..<n where r != col {
                let f = a[r][col] / a[col][col]
                guard f != 0 else { continue }
                for c in col..<n { a[r][c] -= f * a[col][c] }
                for c in 0..<b[r].count { b[r][c] -= f * b[col][c] }
            }
        }
        return (0..<n).map { r in b[r].map { $0 / a[r][r] } }
    }
}

/// Uložené kalibrace, zvlášť pro každý objektiv a model telefonu.
enum LensFalloffStore {
    static let key = "lensFalloff.v1"

    static func load(_ lens: String) -> LensFalloff? {
        guard let all = UserDefaults.standard.dictionary(forKey: key) as? [String: Data], let data = all[lens] else {
            return nil
        }
        return try? JSONDecoder().decode(LensFalloff.self, from: data)
    }

    static func save(_ falloff: LensFalloff?, for lens: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        all[lens] = falloff.flatMap { try? JSONEncoder().encode($0) }
        UserDefaults.standard.set(all, forKey: key)
    }
}
