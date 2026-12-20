import Foundation
import simd

/// Barevný vzhled pro zobrazení a export z galerie. Klip samotný zůstává v logu.
struct FilmLook: Identifiable, Equatable {
    enum Group: String, CaseIterable {
        case modern = "Moderní filmy"
        case classic = "Staré filmy"
        case materials = "Materiály"
        case youtube = "YouTube"
    }

    let group: Group
    let name: String
    /// Expozice v clonách a strmost křivky.
    let exposure: Double, contrast: Double
    let black: Double, white: Double
    /// Vyvážení červené a modré v clonách.
    let balance: (Double, Double)
    /// Sytost teplých barev, studených barev a osy zelená–purpurová.
    let warm: Double, cool: Double, green: Double
    /// Posun studených barev do tyrkysova a teplých do zlatova.
    let teal: Double, gold: Double
    /// Zabarvení stínů a světel: (teplé, zelené).
    let shadows: (Double, Double), lights: (Double, Double)

    init(_ group: Group, _ name: String, exposure: Double, contrast: Double, black: Double, white: Double,
         balance: (Double, Double), warm: Double, cool: Double, green: Double, teal: Double, gold: Double,
         shadows: (Double, Double), lights: (Double, Double)) {
        self.group = group
        self.name = name
        self.exposure = exposure
        self.contrast = contrast
        self.black = black
        self.white = white
        self.balance = balance
        self.warm = warm
        self.cool = cool
        self.green = green
        self.teal = teal
        self.gold = gold
        self.shadows = shadows
        self.lights = lights
    }

    var id: String { name }
    static func == (a: FilmLook, b: FilmLook) -> Bool { a.name == b.name }
    static func named(_ name: String) -> FilmLook? { all.first { $0.name == name } }

    private static let luma = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    private static func between(_ x: Double, _ low: Double, _ high: Double) -> Double { min(max(x, low), high) }

    /// Lineární barva v Rec. 709 -> hotová barva pro displej.
    func color(_ input: SIMD3<Double>) -> SIMD3<Double> {
        // Barvy mimo Rec. 709 se stáhnou k šedé, jinak by záporný kanál udělal tvrdou skvrnu.
        let light = max(simd_dot(input, Self.luma), 1e-5)
        let lowest = input.min()
        let inside = lowest < 0.04 * light ? Self.between(0.96 * light / max(light - lowest, 1e-6), 0, 1) : 1
        let linear = SIMD3(repeating: light) + (input - light) * inside

        let gain = SIMD3(balance.0, 0, balance.1)
        var v = SIMD3<Double>()
        for i in 0..<3 {
            let stops = log2(max(linear[i], 1e-6) / 0.18) + exposure + gain[i]
            v[i] = 1 / (1 + exp(0.36 - contrast * stops))
        }
        // Jas a dvě barevné osy: teplá–studená a zelená–purpurová.
        let y = simd_dot(v, Self.luma)
        let w = v.x - v.z, m = v.y - 0.5 * (v.x + v.z)
        let t = Self.between((y - 0.8) / 0.2, 0, 1)
        let calm = 1 - 0.6 * t * t * (3 - 2 * t) // nejsvětlejší místa ztrácejí barvu jako na filmu
        let warmth = max(w, 0), cold = max(-w, 0)
        let dark = y * (1 - y) * (1 - y) * 6.75, bright = y * y * (1 - y) * 6.75
        let hue = (m * green + teal * cold + gold * warmth) * calm + shadows.1 * dark + lights.1 * bright
        let heat = (warmth * warm - cold * cool) * calm + shadows.0 * dark + lights.0 * bright
        let base = y - 0.0702 * heat - 0.7152 * hue
        let mixed = SIMD3(base + heat / 2, base + hue, base - heat / 2)
        // Co se nevejde do rozsahu, se přiblíží šedé stejného jasu.
        let over = max((mixed - y).max() / max(1 - y, 1e-4), (y - mixed.min()) / max(y, 1e-4), 1)
        let fitted = SIMD3(repeating: y) + (mixed - y) / over
        return simd_clamp(black + (white - black) * fitted, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    /// Tabulka pro GPU, RGBA, červená běží nejrychleji. Vstupem je log klipu.
    /// Pod 65 bodů na stranu už je u sytých barev vidět odchylka od přesného výpočtu.
    func cube(_ profile: LogTarget, size: Int = 65) -> [Float] {
        let matrix = ColorScience.toRec709(profile)
        let axis = (0..<size).map { ColorScience.decodeAppleLog(Double($0) / Double(size - 1)) }
        let layer = size * size * 4
        return [Float](unsafeUninitializedCapacity: layer * size) { buffer, count in
            let out = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: size) { b in
                var place = out + b * layer
                for g in axis {
                    for r in axis {
                        let c = color(matrix * SIMD3(r, g, axis[b]))
                        place.initialize(to: Float(c.x))
                        (place + 1).initialize(to: Float(c.y))
                        (place + 2).initialize(to: Float(c.z))
                        (place + 3).initialize(to: 1)
                        place += 4
                    }
                }
            }
            count = layer * size
        }
    }

    /// Stejná tabulka jako soubor .cube pro DaVinci Resolve.
    func cubeText(_ profile: LogTarget) -> String {
        let size = 65, values = cube(profile, size: size)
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
