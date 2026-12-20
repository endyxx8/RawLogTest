import Foundation
import simd

/// Graf v rohu obrazu.
enum ScopeKind: String, CaseIterable, Identifiable, Codable {
    case histogram = "Histogram"
    case waveform = "Waveform"
    case parade = "RGB parade"
    case vectorscope = "Vektorskop"

    var id: String { rawValue }

    /// Další graf v řadě, po posledním zase první.
    var next: ScopeKind {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

/// Převod napočítaných bodů na obrázek. Bez grafiky, aby šel vyzkoušet při sestavení.
enum ScopeMath {
    /// Sloupce waveformu. Musí jít dělit třemi, parade v nich má tři barvy vedle sebe.
    static let columns = 252
    static let levels = 160
    static let side = 160
    static var cells: Int { max(columns * levels, side * side) }

    /// Střední šedá a černá v log hodnotách.
    static let grey = ColorScience.encodeAppleLog(0.18)
    static let black = ColorScience.encodeAppleLog(0)

    /// Kde v Cb a Cr leží okraj vektorskopu. Vejdou se do něj základní barvy na 75 %.
    static let chromaEdge = 0.5
    /// Směr, kterým na vektorskopu leží pleť všech odstínů, proti směru hodin od vodorovné osy.
    static let skinAngle = 123.0

    /// Barva Rec.709 -> poloha na vektorskopu, okraj kruhu má vzdálenost 1. Kladné y je nahoře.
    static func chroma(_ rgb: SIMD3<Double>) -> SIMD2<Double> {
        let luma = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
        return SIMD2((rgb.z - luma) / 1.8556, (rgb.x - luma) / 1.5748) / chromaEdge
    }

    /// Základní a doplňkové barvy pro terčíky na vektorskopu.
    static let targets: [SIMD3<Double>] = [
        SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0), SIMD3(0, 1, 1), SIMD3(0, 0, 1), SIMD3(1, 0, 1),
    ]

    static func size(_ kind: ScopeKind) -> (width: Int, height: Int) {
        kind == .vectorscope ? (side, side) : (columns, levels)
    }

    /// RGBA s průhledností (barvy už jsou vynásobené), první řádek je nahoře. `samples` = kolik bodů se měřilo.
    static func pixels(_ kind: ScopeKind, bins: [UInt32], samples: Int) -> [UInt8] {
        let (width, height) = size(kind)
        guard kind != .histogram, samples > 0, bins.count >= width * height else { return [] }
        // Plná světlost: waveform podle bodů v jednom sloupci, vektorskop podle celého obrazu.
        let full: Float
        switch kind {
        case .vectorscope: full = Float(samples) * 0.0005
        case .parade: full = Float(samples) / Float(columns / 3) * 0.05
        default: full = Float(samples) / Float(columns) * 0.05
        }
        let scale = 1 / max(full, 1)
        var result = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = (height - 1 - y) * width
            for x in 0..<width {
                let count = bins[row + x]
                guard count > 0 else { continue }
                // Odmocnina ukáže i pár bodů, jinak by slabé stopy zmizely.
                let light = min((Float(count) * scale).squareRoot(), 1) * 0.88 + 0.12
                let color: SIMD3<Float>
                switch kind {
                case .vectorscope: color = wheel[row + x]
                case .parade: color = layers[min(x / (width / 3), 2)]
                default: color = SIMD3<Float>(0.85, 1, 0.90)
                }
                let i = (y * width + x) * 4
                result[i] = UInt8(color.x * light * 255)
                result[i + 1] = UInt8(color.y * light * 255)
                result[i + 2] = UInt8(color.z * light * 255)
                result[i + 3] = UInt8(light * 255)
            }
        }
        return result
    }

    private static let layers: [SIMD3<Float>] = [
        SIMD3<Float>(1, 0.35, 0.30), SIMD3<Float>(0.35, 1, 0.40), SIMD3<Float>(0.40, 0.60, 1),
    ]

    /// Každé políčko vektorskopu má barvu, kterou znamená.
    private static let wheel: [SIMD3<Float>] = {
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(side * side)
        for y in 0..<side {
            for x in 0..<side {
                let cb = ((Double(x) + 0.5) / Double(side) * 2 - 1) * chromaEdge
                let cr = ((Double(y) + 0.5) / Double(side) * 2 - 1) * chromaEdge
                let luma = 0.65
                let red = luma + 1.5748 * cr
                let blue = luma + 1.8556 * cb
                let green = (luma - 0.2126 * red - 0.0722 * blue) / 0.7152
                let color = SIMD3<Float>(Float(red), Float(green), Float(blue))
                result.append(simd_clamp(color, SIMD3<Float>(repeating: 0.15), SIMD3<Float>(repeating: 1)))
            }
        }
        return result
    }()
}
