import Foundation
import simd

/// Barevné korekce klipu. Dělají se v logu ještě před vzhledem, takže vzhled dostane už srovnaný záběr.
/// Klip se nemění, korekce se zapečou jen do exportu a do souboru .cube.
struct ClipGrade: Codable, Equatable, Hashable {
    /// Expozice v clonách.
    var exposure = 0.0
    /// -1 až 1: studená až teplá, zelená až purpurová.
    var temperature = 0.0
    var tint = 0.0
    /// Strmost okolo střední šedé, 1 = beze změny.
    var contrast = 1.0
    /// Stíny a světla v clonách, -1 až 1. Černá ani střední šedá se tím nehnou.
    var shadows = 0.0
    var highlights = 0.0
    /// 1 = beze změny, 0 = černobílá.
    var saturation = 1.0
    /// Barevná kola: poloha puntíku, okraj kola má vzdálenost 1.
    var low = SIMD2<Double>()
    var mid = SIMD2<Double>()
    var high = SIMD2<Double>()
    /// Ztmavení okrajů, 0 až 1. Závisí na místě v obrazu, proto do .cube nejde.
    var vignette = 0.0

    static let none = ClipGrade()
    var isNeutral: Bool { self == .none }
    /// Barevná část, která se vejde do tabulky.
    var changesColor: Bool {
        var other = self
        other.vignette = 0
        return other != .none
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, temperature, tint, contrast, shadows, highlights, saturation, low, mid, high, vignette
    }

    init() {}

    // Co v uloženém souboru chybí, zůstane neutrální. Jinak by další verze nepřečetla starší korekce.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, _ other: Double) -> Double {
            let saved = (try? values.decodeIfPresent(Double.self, forKey: key)) ?? nil
            return saved ?? other
        }
        func place(_ key: CodingKeys) -> SIMD2<Double> {
            let saved = (try? values.decodeIfPresent(SIMD2<Double>.self, forKey: key)) ?? nil
            return saved ?? SIMD2<Double>()
        }
        exposure = number(.exposure, 0)
        temperature = number(.temperature, 0)
        tint = number(.tint, 0)
        contrast = number(.contrast, 1)
        shadows = number(.shadows, 0)
        highlights = number(.highlights, 0)
        saturation = number(.saturation, 1)
        low = place(.low)
        mid = place(.mid)
        high = place(.high)
        vignette = number(.vignette, 0)
    }

    // MARK: Výpočet, stejný je v Gallery.metal

    /// O kolik se v logu posune hodnota za jednu clonu.
    static let stop = 0.08550479
    static let grey = 0.48827245852686763
    /// Nejsilnější posun barevného kola v clonách.
    static let wheelReach = 0.7

    /// Vyvážení bílé a expozice v clonách pro červenou, zelenou a modrou. Jas šedé se vyvážením nemění.
    var gains: SIMD3<Double> {
        let heat = temperature * 0.6, pink = tint * 0.35
        let raw = SIMD3<Double>(heat + pink * 0.5, -pink, -heat + pink * 0.5)
        let level = 0.2627 * raw.x + 0.6780 * raw.y + 0.0593 * raw.z
        return raw - SIMD3<Double>(repeating: level) + SIMD3<Double>(repeating: exposure)
    }

    /// Poloha puntíku -> posun barev v clonách, v součtu nulový. Vpravo je červená, dál proti směru hodin
    /// žlutá, zelená, tyrkysová, modrá a purpurová.
    static func push(_ place: SIMD2<Double>) -> SIMD3<Double> {
        let side = 0.8660254037844386 // sin 60°
        let red = place.x
        let green = -0.5 * place.x + side * place.y
        let blue = -0.5 * place.x - side * place.y
        return SIMD3<Double>(red, green, blue) * wheelReach
    }

    private static func smooth(_ low: Double, _ high: Double, _ x: Double) -> Double {
        let t = min(max((x - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Log klipu -> log po korekci, oboje v gamutu klipu.
    func apply(_ code: SIMD3<Double>) -> SIMD3<Double> {
        let gain = gains
        var v = SIMD3<Double>()
        for i in 0..<3 {
            // Expozice a bílá násobí světlo, černá proto zůstane černá.
            let light = ColorScience.decodeAppleLog(code[i]) * exp2(gain[i])
            v[i] = Self.grey + (ColorScience.encodeAppleLog(light) - Self.grey) * contrast
        }
        let weights = SIMD3<Double>(0.2627, 0.6780, 0.0593)
        let level = simd_dot(v, weights)
        // Kolik clon je bod od střední šedé.
        let s = (level - Self.grey) / Self.stop
        let dark = 1 - Self.smooth(-3, 0, s), bright = Self.smooth(0, 3, s)
        let inDark = (1 - Self.smooth(-3.5, -0.5, s)) * Self.smooth(-8, -4.5, s)
        let inBright = Self.smooth(0.5, 3.5, s)
        let move = shadows * inDark + highlights * inBright
        let color = Self.push(low) * dark + Self.push(mid) * (1 - dark - bright) + Self.push(high) * bright
        v += (color + SIMD3<Double>(repeating: move)) * Self.stop
        let base = simd_dot(v, weights)
        v = SIMD3<Double>(repeating: base) + (v - base) * saturation
        return simd_clamp(v, SIMD3<Double>(repeating: 0), SIMD3<Double>(repeating: 1))
    }
}
