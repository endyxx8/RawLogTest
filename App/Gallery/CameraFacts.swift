import Foundation

/// Nastavení kamery při záznamu jednoho klipu. Co se nezjistilo, zůstane prázdné.
/// Všechno je nepovinné, aby šel přečíst i seznam uložený jinou verzí.
struct CameraFacts: Codable, Equatable {
    /// Nejnižší a nejvyšší hodnota během záznamu.
    struct Span: Codable, Equatable {
        var low: Double
        var high: Double

        static func adding(_ value: Double, to span: Span?) -> Span {
            guard let span else { return Span(low: value, high: value) }
            return Span(low: min(span.low, value), high: max(span.high, value))
        }
    }

    var camera: String?
    var maker: String?
    /// Označení v aplikaci, třeba 1×.
    var lens: String?
    /// Název objektivu z údajů kamery.
    var lensModel: String?
    var focal35: Int?
    var iso: Span?
    /// Čas závěrky ve vteřinách.
    var shutter: Span?
    var kelvin: Span?
    /// Odstín známe jen u ručně nastavené bílé.
    var tint: Double?
    var fps: String?
    var width: Int?
    var height: Int?
    var codec: String?
    var profile: String?
    var film: String?
    var date: Date?
    var missing: Int?
    var timecode: String?

    mutating func add(iso value: Double) {
        if value.isFinite, value > 0 { iso = Span.adding(value, to: iso) }
    }

    mutating func add(shutter value: Double) {
        if value.isFinite, value > 0 { shutter = Span.adding(value, to: shutter) }
    }

    mutating func add(kelvin value: Double) {
        if value.isFinite, value > 1000, value < 30000 { kelvin = Span.adding(value, to: kelvin) }
    }

    // MARK: Texty

    /// Dvě stejně vypadající hodnoty se píšou jen jednou.
    private static func range(_ span: Span, _ dash: String, _ write: (Double) -> String) -> String {
        let low = write(span.low), high = write(span.high)
        return low == high ? low : low + dash + high
    }

    private static func isoNumber(_ value: Double) -> String { "\(Int(value.rounded()))" }
    /// Měřená teplota se stále trochu hýbe, desítky kelvinů stačí.
    private static func kelvinNumber(_ value: Double) -> String { "\(Int((value / 10).rounded()) * 10)" }
    private static func fraction(_ seconds: Double) -> String {
        seconds >= 1 ? String(format: "%.1f s", seconds) : "1/\(Int((1 / seconds).rounded()))"
    }

    private func angle(_ seconds: Double) -> String? {
        guard let fps, let rate = Double(fps) else { return nil }
        let degrees = (seconds * rate * 3600).rounded() / 10
        return degrees == degrees.rounded() ? "\(Int(degrees))" : String(format: "%.1f", degrees)
    }

    private func angles(_ dash: String) -> String? {
        guard let shutter, let low = angle(shutter.low), let high = angle(shutter.high) else { return nil }
        return low == high ? low : low + dash + high
    }

    var isoText: String? { iso.map { Self.range($0, "–") { Self.isoNumber($0) } } }

    var shutterText: String? {
        guard let shutter else { return nil }
        let time = Self.range(shutter, " až ") { Self.fraction($0) }
        guard let degrees = angles("–") else { return time }
        return "\(degrees)° (\(time))"
    }

    var whiteText: String? {
        guard let kelvin else { return nil }
        let text = Self.range(kelvin, "–") { Self.kelvinNumber($0) } + " K"
        guard let tint else { return text }
        return text + String(format: ", odstín %+.0f", tint)
    }

    var lensText: String? {
        let parts = [lens ?? "", lensModel ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var sizeText: String? {
        guard let width, let height else { return nil }
        return "\(width) × \(height)"
    }

    struct Row: Equatable, Identifiable {
        let title: String
        let value: String
        var id: String { title }
    }

    /// Všechno, co je známé, v pořadí pro obrazovku i zprávu od kamery.
    var rows: [Row] {
        let all: [(String, String?)] = [
            ("ISO", isoText),
            ("Závěrka", shutterText),
            ("Bílá", whiteText),
            ("Objektiv", lensText),
            ("Ohnisko (35mm)", focal35.map { "\($0) mm" }),
            ("Snímky za sekundu", fps),
            ("Rozměr obrazu", sizeText),
            ("Kodek", codec),
            ("Log", profile),
            ("Film", film),
            ("Vynechané snímky", missing.map { "\($0)" }),
            ("Začátek (časový kód)", timecode),
            ("Kamera", camera),
            ("Natočeno", date.map { Self.dateText($0) }),
        ]
        return all.compactMap { title, value in value.map { Row(title: title, value: $0) } }
    }

    static func dateText(_ date: Date, zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.timeZone = zone
        f.dateFormat = "d. M. yyyy H:mm:ss"
        return f.string(from: date)
    }

    // MARK: DaVinci Resolve

    /// Sloupce podle názvů polí v DaVinci Resolve 21.2. V tomto pořadí jdou i do tabulky.
    static let davinciColumns = [
        "Camera Type", "Camera Manufacturer", "Camera FPS", "Shutter Angle", "Shutter Speed", "ISO",
        "White Point (Kelvin)", "White Balance Tint", "Lens Type", "Focal Point (mm)", "Gamma Notes", "Camera Notes",
    ]

    var davinci: [String: String] {
        var result: [String: String] = [:]
        result["Camera Type"] = camera
        result["Camera Manufacturer"] = maker
        result["Camera FPS"] = fps
        result["Shutter Angle"] = angles("-")
        result["Shutter Speed"] = shutter.map { Self.range($0, " - ") { Self.fraction($0) } }
        result["ISO"] = iso.map { Self.range($0, "-") { Self.isoNumber($0) } }
        result["White Point (Kelvin)"] = kelvin.map { Self.range($0, "-") { Self.kelvinNumber($0) } }
        result["White Balance Tint"] = tint.map { String(format: "%.0f", $0) }
        result["Lens Type"] = lensText
        result["Focal Point (mm)"] = focal35.map { "\($0)" }
        result["Gamma Notes"] = profile
        var notes: [String] = []
        if focal35 != nil { notes.append("Ohnisko přepočtené na 35mm") }
        if let film { notes.append("Film: \(film)") }
        if let missing, missing > 0 { notes.append("Vynechané snímky: \(missing)") }
        if let timecode { notes.append("Začátek: \(timecode)") }
        if !notes.isEmpty { result["Camera Notes"] = notes.joined(separator: " · ") }
        return result
    }
}

/// Tabulka CSV pro DaVinci Resolve.
enum MetadataTable {
    /// Základní sloupce jsou v tabulce vždycky, ostatní jen když v nich aspoň jeden klip něco má.
    /// Resolve totiž při načtení přepíše každé pole, které v tabulce najde, i prázdným textem.
    static func csv(fixed: [String], optional: [String], rows: [[String: String]]) -> String {
        let used = optional.filter { name in rows.contains { !($0[name] ?? "").isEmpty } }
        let columns = fixed + used
        let lines = [columns] + rows.map { row in columns.map { row[$0] ?? "" } }
        return "\u{FEFF}" + lines.map { $0.map { quoted($0) }.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func quoted(_ text: String) -> String {
        // Nový řádek uvnitř pole zvládne málokterý program.
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        guard line.contains(",") || line.contains("\"") else { return line }
        return "\"" + line.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
