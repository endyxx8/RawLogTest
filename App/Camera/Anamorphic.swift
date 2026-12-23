import Foundation

/// Skutečný anamorfotický nástavec nasazený na objektiv telefonu. Stlačuje obraz do šířky senzoru,
/// náhled se proto roztáhne zpátky. Záznam zůstává stažený a soubor nese poměr pixelu.
/// Nejde o simulaci anamorfotu, ta je jinde a nic nestahuje.
enum AnamorphicSqueeze: String, CaseIterable, Identifiable, Codable {
    case off = "Bez nástavce"
    case x133 = "1,33×"
    case x150 = "1,5×"
    case x155 = "1,55×"
    case x160 = "1,6×"
    case x180 = "1,8×"
    case x200 = "2×"

    var id: String { rawValue }

    /// Poměr pixelu v celých číslech, tak ho ukládá QuickTime (pasp). 1,33× je ve skutečnosti 4:3.
    var pixelAspect: (horizontal: Int, vertical: Int) {
        switch self {
        case .off: return (1, 1)
        case .x133: return (4, 3)
        case .x150: return (3, 2)
        case .x155: return (31, 20)
        case .x160: return (8, 5)
        case .x180: return (9, 5)
        case .x200: return (2, 1)
        }
    }

    /// Kolikrát se roztáhne šířka senzoru.
    var factor: Double {
        let p = pixelAspect
        return Double(p.horizontal) / Double(p.vertical)
    }

    var isOn: Bool { self != .off }

    /// Rozměr narovnaného obrazu. Stažená je vždycky dlouhá strana senzoru, tedy šířka naležato.
    func unsqueezed(width: Int, height: Int) -> (width: Int, height: Int) {
        (Int((Double(width) * factor).rounded()) & ~1, height)
    }

    /// Poměr šířky k výšce obrazu na displeji. `upright` = telefon na výšku, šířka senzoru je pak svisle.
    func shownRatio(width: Int, height: Int, upright: Bool) -> Double {
        let wide = Double(width) * factor, tall = Double(height)
        return upright ? tall / max(wide, 1) : wide / max(tall, 1)
    }
}
