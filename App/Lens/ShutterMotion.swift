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
    static func smooth(_ values: [Float], _ w: Int, _ h: Int, radius r: Int, passes: Int = 2) -> [Float] {
        var now = values, next = values
        for _ in 0..<passes {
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

/// Film ve kameře i v projektoru sedí pokaždé trochu jinak a světlo na něj nedopadá úplně stejně. Pro promítání 35mm
/// kopií platí nejvýš 0,25 % do strany a 0,20 % na výšku (SMPTE RP 105), menší formáty se chvějí víc.
enum FilmWeave {
    /// Posun v podílu šířky a výšky obrazu a změna jasu. Stejný čas dá vždy stejný výsledek, i v exportu.
    static func at(time: Double, fps: Double, amount: SIMD3<Double>) -> SIMD3<Double> {
        let frame = Int((time * max(fps, 1)).rounded())
        // Do strany se film spíš plazí, na výšku ho každý snímek usadí zoubek znovu.
        let across = 0.8 * slow(frame, 7, seed: 1) + 0.6 * noise(frame, seed: 2)
        let down = 0.45 * slow(frame, 5, seed: 3) + 0.89 * noise(frame, seed: 4)
        let light = 0.7 * slow(frame, 9, seed: 5) + 0.7 * noise(frame, seed: 6)
        return SIMD3(across, down, light) * amount
    }

    private static func slow(_ frame: Int, _ step: Int, seed: UInt64) -> Double {
        let whole = Int((Double(frame) / Double(step)).rounded(.down))
        let t = Double(frame - whole * step) / Double(step), ease = t * t * (3 - 2 * t)
        return noise(whole, seed: seed) * (1 - ease) + noise(whole + 1, seed: seed) * ease
    }

    /// Náhodné číslo se střední hodnotou 0 a rozptylem kolem 1, nejvýš 2,4.
    private static func noise(_ index: Int, seed: UInt64) -> Double {
        var sum = 0.0
        var state = UInt64(bitPattern: Int64(index)) &* 0x9E37_79B9_7F4A_7C15 &+ seed &* 0xD1B5_4A32_D192_ED03
        for _ in 0..<2 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            sum += Double((z ^ (z >> 31)) >> 11) / Double(1 << 53) - 0.5
        }
        return sum * 6.0.squareRoot()
    }
}

/// Kam se body posunuly mezi dvěma šedými obrazy. Vlastní výpočet běží všude stejně a jde ověřit na počítači.
/// Hledá se od malého obrazu k velkému po dlaždicích 8 × 8 bodů, jako metoda DIS (Kroeger a kol., 2016).
enum FlowMath {
    typealias Flow = (x: [Float], y: [Float])

    struct Level {
        let w: Int
        let h: Int
        let now: [Float]
        let old: [Float]
    }

    private static let size = 8, step = 4

    /// Pro každý bod nového obrazu, kde ležel ve starém. V podílu šířky a výšky, stejně jako posun ze systému.
    static func flow(now: [UInt8], old: [UInt8], width: Int, height: Int) -> Flow? {
        guard min(width, height) >= 16, now.count == width * height, old.count == now.count else { return nil }
        var levels = [Level(w: width, h: height, now: now.map { Float($0) }, old: old.map { Float($0) })]
        while let last = levels.last, min(last.w, last.h) >= 40 {
            levels.append(Level(w: last.w / 2, h: last.h / 2, now: half(last.now, last.w, last.h), old: half(last.old, last.w, last.h)))
        }
        let camera = pan(levels)
        var result: Flow?, before = (w: 0, h: 0)
        for level in levels.reversed() {
            let start = result.map { grown($0, from: before, to: (w: level.w, h: level.h)) }
                ?? (x: [Float](repeating: 0, count: level.w * level.h), y: [Float](repeating: 0, count: level.w * level.h))
            result = refined(level, start: start, camera: (x: camera.x * Float(level.w), y: camera.y * Float(level.h)))
            before = (w: level.w, h: level.h)
        }
        return result.map { found in (x: found.x.map { $0 / Float(width) }, y: found.y.map { $0 / Float(height) }) }
    }

    private static func half(_ image: [Float], _ w: Int, _ h: Int) -> [Float] {
        let nw = w / 2, nh = h / 2
        var out = [Float](repeating: 0, count: nw * nh)
        for y in 0..<nh {
            for x in 0..<nw {
                let k = 2 * y * w + 2 * x
                out[y * nw + x] = (image[k] + image[k + 1] + image[k + w] + image[k + w + 1]) / 4
            }
        }
        return out
    }

    /// Posun celé kamery při švihu. Na malém obrazu se prostě vyzkouší všechny.
    private static func pan(_ levels: [Level]) -> (x: Float, y: Float) {
        guard let level = levels.min(by: { abs($0.w - 64) < abs($1.w - 64) }) else { return (0, 0) }
        let w = level.w, h = level.h
        func detail(_ image: [Float]) -> [Float] {
            let soft = ShutterMath.smooth(image, w, h, radius: 1, passes: 1)
            let wide = ShutterMath.smooth(soft, w, h, radius: 3, passes: 1)
            return zip(soft, wide).map { $0 - $1 }
        }
        let a = detail(level.now), b = detail(level.old)
        var best = Float.greatestFiniteMagnitude, found = (x: 0, y: 0)
        for v in -(h / 3)...(h / 3) {
            for u in -(w / 3)...(w / 3) {
                var sum: Float = 0
                let top = max(0, -v), bottom = h - max(0, v), left = max(0, -u), right = w - max(0, u)
                for y in top..<bottom {
                    let p = y * w, q = (y + v) * w + u
                    for x in left..<right { sum += min(abs(a[p + x] - b[q + x]), 20) }
                }
                // Při stejné shodě vyhraje menší posun.
                let miss = sum / Float((bottom - top) * (right - left)) + 0.01 * Float(abs(u) + abs(v)) / Float(w)
                if miss < best {
                    best = miss
                    found = (x: u, y: v)
                }
            }
        }
        return (x: Float(found.x) / Float(w), y: Float(found.y) / Float(h))
    }

    private static func grown(_ flow: Flow, from: (w: Int, h: Int), to: (w: Int, h: Int)) -> Flow {
        let sx = Float(to.w) / Float(from.w), sy = Float(to.h) / Float(from.h)
        var x = [Float](repeating: 0, count: to.w * to.h), y = x
        flow.x.withUnsafeBufferPointer { fx in
            flow.y.withUnsafeBufferPointer { fy in
                guard let px = fx.baseAddress, let py = fy.baseAddress else { return }
                for j in 0..<to.h {
                    for i in 0..<to.w {
                        let u = (Float(i) + 0.5) / sx - 0.5, v = (Float(j) + 0.5) / sy - 0.5
                        x[j * to.w + i] = value(px, from.w, from.h, u, v) * sx
                        y[j * to.w + i] = value(py, from.w, from.h, u, v) * sy
                    }
                }
            }
        }
        return (x: x, y: y)
    }

    @inline(__always)
    private static func value(_ image: UnsafePointer<Float>, _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> Float {
        let u = min(max(x, 0), Float(w) - 1.001), v = min(max(y, 0), Float(h) - 1.001)
        let i = Int(u), j = Int(v), a = u - Float(i), b = v - Float(j), k = j * w + i
        let top = image[k] + (image[k + 1] - image[k]) * a
        let bottom = image[k + w] + (image[k + w + 1] - image[k + w]) * a
        return top + (bottom - top) * b
    }

    private static func corners(_ n: Int) -> [Int] {
        var all = Array(stride(from: 0, through: n - size, by: step))
        if all.last != n - size { all.append(n - size) }
        return all
    }

    private static func refined(_ level: Level, start: Flow, camera: (x: Float, y: Float)) -> Flow {
        let w = level.w, h = level.h, columns = corners(w), rows = corners(h)
        let tiles = columns.count * rows.count, area = size * size
        // Pro každou dlaždici posun a pro každý její bod, jak moc mu věřit.
        var foundX = [Float](repeating: 0, count: tiles), foundY = foundX
        var trust = [Float](repeating: 0, count: tiles * area)
        level.now.withUnsafeBufferPointer { nowBuffer in
            level.old.withUnsafeBufferPointer { oldBuffer in
                foundX.withUnsafeMutableBufferPointer { outX in
                    foundY.withUnsafeMutableBufferPointer { outY in
                        trust.withUnsafeMutableBufferPointer { outTrust in
                            guard let now = nowBuffer.baseAddress, let old = oldBuffer.baseAddress, let tx = outX.baseAddress,
                                  let ty = outY.baseAddress, let tt = outTrust.baseAddress else { return }
                            DispatchQueue.concurrentPerform(iterations: rows.count) { row in
                                tileRow(row, rows, columns, now, old, w, h, start, camera, tx, ty, tt)
                            }
                        }
                    }
                }
            }
        }
        var x = [Float](repeating: 0, count: w * h), y = x, weight = x
        for row in 0..<rows.count {
            for column in 0..<columns.count {
                let tile = row * columns.count + column
                for j in 0..<size {
                    for i in 0..<size {
                        let k = (rows[row] + j) * w + columns[column] + i, t = trust[tile * area + j * size + i]
                        x[k] += foundX[tile] * t
                        y[k] += foundY[tile] * t
                        weight[k] += t
                    }
                }
            }
        }
        // Vyhladí se podle toho, jak dobře posun v daném bodě sedí.
        level.old.withUnsafeBufferPointer { buffer in
            guard let old = buffer.baseAddress else { return }
            for j in 0..<h {
                for i in 0..<w {
                    let k = j * w + i, total = max(weight[k], 1e-9), u = x[k] / total, v = y[k] / total
                    let t = 1 / (1 + abs(value(old, w, h, Float(i) + u, Float(j) + v) - level.now[k]))
                    x[k] = u * t
                    y[k] = v * t
                    weight[k] = t
                }
            }
        }
        let share = ShutterMath.smooth(weight, w, h, radius: 2, passes: 1)
        x = ShutterMath.smooth(x, w, h, radius: 2, passes: 1)
        y = ShutterMath.smooth(y, w, h, radius: 2, passes: 1)
        for k in 0..<w * h {
            x[k] /= share[k]
            y[k] /= share[k]
        }
        return (x: x, y: y)
    }

    private static func tileRow(_ row: Int, _ rows: [Int], _ columns: [Int], _ now: UnsafePointer<Float>, _ old: UnsafePointer<Float>,
                                _ w: Int, _ h: Int, _ start: Flow, _ camera: (x: Float, y: Float), _ outX: UnsafeMutablePointer<Float>,
                                _ outY: UnsafeMutablePointer<Float>, _ outTrust: UnsafeMutablePointer<Float>) {
        let area = size * size, count = Float(area), top = rows[row]
        var patch = [Float](repeating: 0, count: area), dx = patch, dy = patch, moved = patch
        for column in 0..<columns.count {
            let left = columns[column]
            var mean: Float = 0, meanX: Float = 0, meanY: Float = 0
            for j in 0..<size {
                for i in 0..<size {
                    let x = left + i, y = top + j, k = y * w + x, n = j * size + i
                    patch[n] = now[k]
                    dx[n] = x > 0 && x < w - 1 ? (now[k + 1] - now[k - 1]) / 2 : 0
                    dy[n] = y > 0 && y < h - 1 ? (now[k + w] - now[k - w]) / 2 : 0
                    mean += patch[n]
                    meanX += dx[n]
                    meanY += dy[n]
                }
            }
            mean /= count
            meanX /= count
            meanY /= count
            var a = count * 0.25, b: Float = 0, c = count * 0.25
            for n in 0..<area {
                patch[n] -= mean
                dx[n] -= meanX
                dy[n] -= meanY
                a += dx[n] * dx[n]
                b += dx[n] * dy[n]
                c += dy[n] * dy[n]
            }
            let det = a * c - b * b

            /// Neshoda dlaždice při daném posunu, bez vlivu celkového jasu. V `moved` zůstane posunutý obraz bez průměru.
            func miss(_ u: Float, _ v: Float) -> Float {
                var sum: Float = 0
                for j in 0..<size {
                    for i in 0..<size {
                        let s = value(old, w, h, Float(left + i) + u, Float(top + j) + v)
                        moved[j * size + i] = s
                        sum += s
                    }
                }
                sum /= count
                var error: Float = 0
                for n in 0..<area {
                    moved[n] -= sum
                    let d = moved[n] - patch[n]
                    error += d * d
                }
                return error / count
            }
            /// Počáteční posun v dlaždici o kus vedle.
            func seed(_ down: Int, _ right: Int) -> (x: Float, y: Float) {
                let r = min(max(row + down, 0), rows.count - 1), q = min(max(column + right, 0), columns.count - 1)
                let k = (rows[r] + size / 2) * w + columns[q] + size / 2
                return (x: start.x[k], y: start.y[k])
            }
            var best = Float.greatestFiniteMagnitude, u: Float = 0, v: Float = 0
            for guess in [seed(0, 0), seed(2, 0), seed(-2, 0), seed(0, 2), seed(0, -2), (x: Float(0), y: Float(0)), camera] {
                let error = miss(guess.x, guess.y)
                if error < best {
                    best = error
                    u = guess.x
                    v = guess.y
                }
            }
            let firstU = u, firstV = v
            var bestU = u, bestV = v
            for turn in 0...12 {
                let error = miss(u, v)
                if error < best {
                    best = error
                    bestU = u
                    bestV = v
                }
                if turn == 12 { break }
                var gx: Float = 0, gy: Float = 0
                for n in 0..<area {
                    let d = moved[n] - patch[n]
                    gx += dx[n] * d
                    gy += dy[n] * d
                }
                let stepU = (c * gx - b * gy) / det, stepV = (a * gy - b * gx) / det
                u -= stepU
                v -= stepV
                if stepU * stepU + stepV * stepV < 0.0004 { break }
            }
            if hypotf(bestU - firstU, bestV - firstV) > Float(size) {
                bestU = firstU
                bestV = firstV
            }
            let tile = row * columns.count + column
            outX[tile] = bestU
            outY[tile] = bestV
            for j in 0..<size {
                for i in 0..<size {
                    let s = value(old, w, h, Float(left + i) + bestU, Float(top + j) + bestV)
                    outTrust[tile * area + j * size + i] = 1 / max(abs(s - now[(top + j) * w + left + i]), 1)
                }
            }
        }
    }
}
