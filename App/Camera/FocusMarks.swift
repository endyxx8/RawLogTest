import Foundation

/// Uložená místa ostrosti, mezi kterými se plynule přeostřuje.
enum FocusMark: String, CaseIterable, Identifiable {
    case a = "A"
    case b = "B"
    case c = "C"
    case d = "D"
    case e = "E"

    var id: String { rawValue }
}

/// Jak se objektiv po cestě rozjíždí a dojíždí.
enum FocusEasing: String, CaseIterable, Identifiable, Codable {
    case smooth = "Plynule"
    case linear = "Rovnoměrně"
    case fastEnd = "Rychlý konec"

    var id: String { rawValue }
    static let key = "focusPullEasing"

    /// Ujetý díl cesty pro díl času. Krajní hodnoty vyjdou přesně 0 a 1, objektiv tak skončí přesně v cíli.
    func value(_ time: Double) -> Double {
        let t = min(max(time, 0), 1)
        switch self {
        case .smooth: return t * t * (3 - 2 * t)
        case .linear: return t
        // Pomalý rozjezd, do cíle dorazí v plné rychlosti, jako když asistent dotočí kolečko.
        case .fastEnd: return t * t
        }
    }

    static var stored: FocusEasing {
        FocusEasing(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .smooth
    }
}

/// Co si člověk ke značce nastaví. Platí pro všechny objektivy, poloha ne.
struct FocusStyle: Equatable {
    var name = ""
    /// Nil = jako ostatní přejezdy.
    var seconds: Double?
    var easing: FocusEasing?
    var inSequence = true

    func title(_ mark: FocusMark) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? mark.rawValue : "\(mark.rawValue) \(trimmed)"
    }
}

enum FocusSequence {
    /// Značky, které se v sekvenci střídají, v pořadí A až E.
    static func marks(saved: Set<FocusMark>, styles: [FocusMark: FocusStyle]) -> [FocusMark] {
        FocusMark.allCases.filter { saved.contains($0) && (styles[$0]?.inSequence ?? true) }
    }

    /// Další značka po té, na které objektiv stojí. Za poslední se začíná znovu od první.
    static func next(after current: FocusMark?, in marks: [FocusMark]) -> FocusMark? {
        guard let first = marks.first else { return nil }
        guard let current else { return first }
        let order = FocusMark.allCases
        guard let at = order.firstIndex(of: current) else { return first }
        return marks.first { order.firstIndex(of: $0).map { $0 > at } ?? false } ?? first
    }
}
