import Foundation
import simd

/// Barevný vzhled pro zobrazení a export. Klip samotný zůstává v logu.
struct FilmLook: Identifiable, Equatable {
    enum Group: String, CaseIterable {
        case own = "Moje"
        case modern = "Moderní filmy"
        case nineties = "80. a 90. léta"
        case classic = "Klasika"
        case materials = "Materiály"
        case youtube = "YouTube"
    }

    let group: Group
    let name: String
    /// Expozice v clonách a strmost křivky.
    let exposure: Double, contrast: Double
    /// Ohyb křivky dole (hlubší stíny) a nahoře (měkčí světla).
    let toe: Double, shoulder: Double
    let black: Double, white: Double
    /// Vyvážení červené a modré v clonách.
    let balance: (Double, Double)
    /// O kolik jsou syté barvy tmavší. Na filmu sytost vzniká hustotou barviva, ne jasem.
    let density: Double
    /// Sytost a pootočení odstínu ve stupních: červená, pleť, žlutá, zelená, tyrkysová, modrá, purpurová.
    let richness: [Double], turn: [Double]
    /// Zabarvení stínů a světel: (teplé, zelené).
    let shadows: (Double, Double), lights: (Double, Double)
    /// Korekce uložená uvnitř vlastního vzhledu, dělá se před ním.
    var grade = ClipGrade.none

    init(_ group: Group, _ name: String, exposure: Double, contrast: Double, toe: Double, shoulder: Double,
         black: Double, white: Double, balance: (Double, Double), density: Double, richness: [Double], turn: [Double],
         shadows: (Double, Double), lights: (Double, Double)) {
        self.group = group
        self.name = name
        self.exposure = exposure
        self.contrast = contrast
        self.toe = toe
        self.shoulder = shoulder
        self.black = black
        self.white = white
        self.balance = balance
        self.density = density
        self.richness = richness
        self.turn = turn
        self.shadows = shadows
        self.lights = lights
    }

    var id: String { name }
    static func == (a: FilmLook, b: FilmLook) -> Bool { a.name == b.name }
    static func named(_ name: String) -> FilmLook? { all.first { $0.name == name } ?? OwnLooks.named(name) }

    private static let luma = SIMD3<Double>(0.2126, 0.7152, 0.0722)
    /// Kde na barevném kruhu leží sedm nastavovaných barev, poslední uzavírá kruh.
    private static let angles: [Double] = [-26.565, -7.125, 26.565, 90, 153.435, 206.565, 270, 333.435]

    private static func between(_ x: Double, _ low: Double, _ high: Double) -> Double { min(max(x, low), high) }

    /// Plynulý ohyb: pro záporné hodnoty nula, pro kladné přímka.
    private static func bend(_ x: Double) -> Double { x > 30 ? x : log1p(exp(x)) }

    /// Světlo v clonách od střední šedé -> 0 až 1.
    private func tone(_ stops: Double) -> Double {
        let low = toe * Self.bend(-(stops + 1.5) * 1.5) / 1.5
        let high = shoulder * Self.bend((stops - 1.5) * 1.5) / 1.5
        return 1 / (1 + exp(0.36 - contrast * (stops - low - high)))
    }

    /// Sytost a pootočení pro daný směr barvy, mezi sousedními barvami hladce.
    private func hue(_ heat: Double, _ green: Double) -> (gain: Double, turn: Double) {
        var degrees = atan2(green, heat) * 180 / .pi
        if degrees < Self.angles[0] { degrees += 360 }
        var i = 0
        while i < 6, degrees >= Self.angles[i + 1] { i += 1 }
        let next = (i + 1) % 7
        var t = Self.between((degrees - Self.angles[i]) / (Self.angles[i + 1] - Self.angles[i]), 0, 1)
        t = t * t * (3 - 2 * t)
        return (richness[i] * (1 - t) + richness[next] * t, (turn[i] * (1 - t) + turn[next] * t) * .pi / 180)
    }

    /// Lineární barva v Rec. 709 -> hotová barva pro displej.
    func color(_ input: SIMD3<Double>) -> SIMD3<Double> {
        // Barvy mimo Rec. 709 se stáhnou k šedé, jinak by záporný kanál udělal tvrdou skvrnu.
        let light = max(simd_dot(input, Self.luma), 1e-5)
        let lowest = input.min()
        let inside = lowest < 0.04 * light ? Self.between(0.96 * light / max(light - lowest, 1e-6), 0, 1) : 1
        let linear = SIMD3(repeating: light) + (input - light) * inside

        let gain = SIMD3(balance.0, 0, balance.1)
        var v = SIMD3<Double>()
        for i in 0..<3 { v[i] = tone(log2(max(linear[i], 1e-6) / 0.18) + exposure + gain[i]) }

        // Jas a dvě barevné osy: teplá–studená a zelená–purpurová.
        let bright = simd_dot(v, Self.luma)
        let w = v.x - v.z, m = v.y - 0.5 * (v.x + v.z)
        let at = hue(w, m)
        let t = Self.between((bright - 0.8) / 0.2, 0, 1)
        let rich = at.gain * (1 - 0.6 * t * t * (3 - 2 * t)) // nejsvětlejší místa ztrácejí barvu jako na filmu
        var heat = rich * (w * cos(at.turn) - m * sin(at.turn))
        var green = rich * (w * sin(at.turn) + m * cos(at.turn))
        let y = bright * (1 - density * min((heat * heat + green * green).squareRoot(), 1))

        let dark = y * (1 - y) * (1 - y) * 6.75, high = y * y * (1 - y) * 6.75
        heat += shadows.0 * dark + lights.0 * high
        green += shadows.1 * dark + lights.1 * high
        let base = y - 0.0702 * heat - 0.7152 * green
        let mixed = SIMD3(base + heat / 2, base + green, base - heat / 2)
        // Co se nevejde do rozsahu, se přiblíží šedé stejného jasu.
        let over = max((mixed - y).max() / max(1 - y, 1e-4), (y - mixed.min()) / max(y, 1e-4), 1)
        let fitted = SIMD3(repeating: y) + (mixed - y) / over
        return simd_clamp(black + (white - black) * fitted, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    /// Základní Rec. 709 jako v náhledu kamery, stejný výpočet je v Gallery.metal a Shaders.metal.
    static func standard(_ linear: SIMD3<Double>) -> SIMD3<Double> {
        var out = SIMD3<Double>()
        for i in 0..<3 {
            let x = max(linear[i], 0) * 1.2
            let s = min(x * (1 + x / 36) / (1 + x), 1)
            out[i] = min(max(s < 0.018 ? 4.5 * s : 1.099 * pow(s, 0.45) - 0.099, 0), 1)
        }
        return out
    }

    /// Tabulka pro GPU, RGBA, červená běží nejrychleji. Vstupem je log klipu.
    /// Pod 65 bodů na stranu už je u sytých barev vidět odchylka od přesného výpočtu.
    /// Při natáčení se počítá na jednom jádře (`parallel: false`), aby nebrala výkon záznamu.
    /// `grade` je korekce klipu, počítá se úplně první.
    func cube(_ profile: LogTarget, size: Int = 65, strength: Double = 1, grade clip: ClipGrade = .none,
              parallel: Bool = true) -> [Float] {
        let matrix = ColorScience.toRec709(profile)
        let first = clip.changesColor, second = grade.changesColor
        let axis = (0..<size).map { ColorScience.decodeAppleLog(Double($0) / Double(size - 1)) }
        let layer = size * size * 4
        return [Float](unsafeUninitializedCapacity: layer * size) { buffer, count in
            let out = buffer.baseAddress!
            func fill(_ b: Int) {
                var place = out + b * layer
                for g in axis {
                    for r in axis {
                        var light = SIMD3<Double>(r, g, axis[b])
                        if first { light = Self.corrected(light, clip) }
                        var plain = matrix * light
                        var c = color(second ? matrix * Self.corrected(light, grade) : plain)
                        if strength < 1 {
                            plain = Self.standard(plain)
                            c = plain + (c - plain) * strength
                        }
                        place.initialize(to: Float(c.x))
                        (place + 1).initialize(to: Float(c.y))
                        (place + 2).initialize(to: Float(c.z))
                        (place + 3).initialize(to: 1)
                        place += 4
                    }
                }
            }
            if parallel {
                DispatchQueue.concurrentPerform(iterations: size) { fill($0) }
            } else {
                for b in 0..<size { fill(b) }
            }
            count = layer * size
        }
    }

    /// Korekce pracuje s logem, tabulka se světlem.
    private static func corrected(_ light: SIMD3<Double>, _ grade: ClipGrade) -> SIMD3<Double> {
        var code = SIMD3<Double>()
        for i in 0..<3 { code[i] = ColorScience.encodeAppleLog(light[i]) }
        code = grade.apply(code)
        for i in 0..<3 { code[i] = ColorScience.decodeAppleLog(code[i]) }
        return code
    }

    /// Stejná tabulka jako soubor .cube pro DaVinci Resolve.
    func cubeText(_ profile: LogTarget, strength: Double = 1, grade clip: ClipGrade = .none) -> String {
        let size = 65, values = cube(profile, size: size, strength: strength, grade: clip)
        var text = "TITLE \"RawLog \(Self.plain(name))\"\n# \(profile.rawValue) -> Rec.709\nLUT_3D_SIZE \(size)\n"
        for i in stride(from: 0, to: values.count, by: 4) {
            text += String(format: "%.6f %.6f %.6f\n", values[i], values[i + 1], values[i + 2])
        }
        return text
    }

    /// Název bez diakritiky a mezer, hodí se do jména souboru.
    var fileTag: String { Self.plain(name).filter { $0.isLetter || $0.isNumber } }

    private static func plain(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
    }
}
