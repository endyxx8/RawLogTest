import Foundation
import simd

/// Co RAW data říkají o šedé kartě uprostřed obrazu.
struct GreyReading {
    /// Průměrná červená, zelená a modrá jako podíl rozsahu senzoru, ještě bez vyvážení bílé.
    var mean = SIMD3<Double>()
    /// Podíl přepálených bodů.
    var clipped = 0.0
    /// Rozdíl nejsvětlejšího a nejtmavšího místa v clonách a největší rozdíl barvy, také v clonách.
    var unevenLight = 0.0
    var unevenColor = 0.0
    /// Expozice, se kterou snímek vznikl. Nula = v metadatech chyběla.
    var iso = 0.0
    var seconds = 0.0
    /// Údaje o barvách senzoru z téhož snímku.
    var info = RawColorInfo()

    /// Jas karty v záznamu. Po vyvážení bílé je šedá ve všech barvách stejná jako zelená.
    var light: Double { mean.y * exp2(info.baselineExposure) }
    /// O kolik clon je karta světlejší než 18% šedá.
    var stopsOver: Double { log2(max(light, 1e-9) / GreyCard.target) }
}

/// Výpočty pro šedou kartu. Bez kamery, aby šly vyzkoušet při sestavení.
enum GreyCard {
    static let target = 0.18
    /// Jak velkou část šířky a výšky snímače měření pokrývá.
    static let area = 0.18
    /// Na kolik dílků se plocha dělí kvůli kontrole, že je stejnoměrná.
    static let blocks = 6
    /// S touhle odchylkou v clonách je expozice hotová.
    static let tolerance = 0.08

    /// Složí měření jednoho snímku z průměrů jednotlivých dílků.
    static func reading(blocks: [SIMD3<Double>], clipped: Double) -> GreyReading {
        var reading = GreyReading()
        guard !blocks.isEmpty else { return reading }
        reading.clipped = clipped
        var sum = SIMD3<Double>()
        var light: [Double] = [], red: [Double] = [], blue: [Double] = []
        for block in blocks {
            sum += block
            // Šum kolem nuly nesmí dát záporné číslo do logaritmu.
            let safe = simd_max(block, SIMD3<Double>(repeating: 1e-5))
            light.append(log2(safe.y))
            red.append(log2(safe.x / safe.y))
            blue.append(log2(safe.z / safe.y))
        }
        reading.mean = sum / Double(blocks.count)
        reading.unevenLight = spread(light)
        reading.unevenColor = max(spread(red), spread(blue))
        return reading
    }

    private static func spread(_ values: [Double]) -> Double { (values.max() ?? 0) - (values.min() ?? 0) }

    /// Průměr několika snímků po sobě. Expozice a údaje o barvách zůstanou z posledního.
    static func average(_ readings: [GreyReading]) -> GreyReading? {
        guard var result = readings.last else { return nil }
        let count = Double(readings.count)
        // Automatika může expozici mezi snímky měnit, proto se všechny převedou na tu poslední.
        var sum = SIMD3<Double>()
        for r in readings {
            let known = r.iso > 0 && r.seconds > 0 && result.iso > 0 && result.seconds > 0
            let same = known ? result.iso * result.seconds / (r.iso * r.seconds) : 1
            sum += r.mean * (same * exp2(r.info.baselineExposure - result.info.baselineExposure))
        }
        result.mean = sum / count
        result.clipped = readings.map { $0.clipped }.max() ?? 0
        result.unevenLight = readings.map { $0.unevenLight }.reduce(0, +) / count
        result.unevenColor = readings.map { $0.unevenColor }.reduce(0, +) / count
        return result
    }

    /// Proč se podle plochy nedá nastavit kamera, nil = je v pořádku.
    static func problem(_ r: GreyReading) -> String? {
        if r.clipped > 0.005 { return "Šedá karta je přepálená, uber světlo nebo expozici" }
        if r.mean.y < 0.004 || r.mean.x < 0.0008 || r.mean.z < 0.0008 {
            return "Šedá karta je moc tmavá, přidej světlo nebo expozici"
        }
        if r.unevenLight > 0.5 || r.unevenColor > 0.25 {
            return "Plocha uprostřed není jednolitá, vyplň rámeček kartou bez stínů"
        }
        return nil
    }

    /// Teplota a odstín, se kterými bude změřená plocha přesně šedá. Opačný výpočet k ColorScience.neutral.
    static func white(_ r: GreyReading) -> (kelvin: Double, tint: Double)? {
        guard r.mean.x > 0, r.mean.y > 0, r.mean.z > 0 else { return nil }
        let wanted = r.mean.x / r.mean.z
        // Poměr červené a modré závisí jen na teplotě a s teplotou klesá.
        func ratio(_ kelvin: Double) -> Double? {
            ColorScience.neutral(kelvin: kelvin, tint: 0, info: r.info).map { $0.x / $0.z }
        }
        var warm = 2000.0, cold = 15000.0
        guard let top = ratio(warm), let bottom = ratio(cold), wanted <= top, wanted >= bottom else { return nil }
        for _ in 0..<50 {
            let middle = (warm + cold) / 2
            guard let value = ratio(middle) else { return nil }
            if value > wanted { warm = middle } else { cold = middle }
        }
        let kelvin = (warm + cold) / 2
        guard let model = ColorScience.neutral(kelvin: kelvin, tint: 0, info: r.info) else { return nil }
        let tint = 100 * log2(model.x / (r.mean.x / r.mean.y))
        guard tint.isFinite, abs(tint) <= 100 else { return nil }
        return (kelvin, tint)
    }

    /// ISO, se kterým při dané závěrce vyjde karta na 18 %. Ještě bez ohledu na meze kamery.
    static func iso(_ r: GreyReading, seconds: Double) -> Double {
        r.iso * r.seconds / seconds * target / max(r.light, 1e-9)
    }
}
