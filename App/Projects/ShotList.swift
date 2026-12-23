import Foundation

/// Velikost záběru. Zkratky jsou filmařské, vysvětlení je pro toho, kdo je nezná.
enum ShotSize: String, Codable, CaseIterable, Identifiable {
    case vc = "VC", c = "C", pc = "PC", p = "P", pd = "PD", d = "D", vd = "VD"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vc: return "Velký celek"
        case .c: return "Celek"
        case .pc: return "Polocelek"
        case .p: return "Americký plán"
        case .pd: return "Polodetail"
        case .d: return "Detail"
        case .vd: return "Velký detail"
        }
    }

    var hint: String {
        switch self {
        case .vc: return "celé místo z dálky"
        case .c: return "postava i s okolím"
        case .pc: return "celá postava vyplní obraz"
        case .p: return "postava od kolen nahoru"
        case .pd: return "postava od pasu nahoru"
        case .d: return "obličej nebo ruce"
        case .vd: return "jen oči nebo malá věc"
        }
    }
}

struct Shot: Codable, Equatable, Identifiable {
    var id = UUID()
    var scene = "1"
    var number = 1
    var text = ""
    var size: ShotSize?
    /// Objektiv a pohyb kamery, volný text.
    var lens: String?
    /// Název souboru s obrázkem ve složce vedle seznamu.
    var picture: String?
    var done = false
    /// Nejvyšší natočený pokus. Pamatuje se, i když se klip smaže.
    var lastTake: Int?

    var label: String { "\(scene)/\(number)" }

    /// Česky: 1 pokus, 2 až 4 pokusy, 5 pokusů.
    static func takesText(_ count: Int) -> String {
        switch count {
        case 0: return "Zatím bez pokusu"
        case 1: return "1 pokus"
        case 2...4: return "\(count) pokusy"
        default: return "\(count) pokusů"
        }
    }

    /// Velikost a popis na jeden řádek.
    var summary: String {
        let parts = [size?.title ?? "", text].filter { !$0.isEmpty }
        return parts.isEmpty ? "Bez popisu" : parts.joined(separator: ", ")
    }
}

struct FilmProject: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var shots: [Shot] = []

    var doneCount: Int { shots.filter { $0.done }.count }
    var progress: String { shots.isEmpty ? "Zatím bez záběrů" : "\(doneCount) z \(shots.count) hotovo" }

    /// Další nehotový záběr v pořadí seznamu. Po konci se hledá znovu od začátku.
    func next(after id: UUID?) -> Shot? {
        guard let id, let place = shots.firstIndex(where: { $0.id == id }) else { return shots.first { !$0.done } }
        let order = Array(shots[(place + 1)...]) + Array(shots[..<place])
        return order.first { !$0.done }
    }
}

/// Seznam záběrů z obyčejného textu, jeden řádek = jeden záběr. Co nepozná, nechá jako popis.
enum ShotParser {
    /// Scéna musí mít číslo, jinak by se za ni vzalo kdejaké slovo.
    private static let scene = "([a-z]{0,2}[0-9]{1,4}[a-z]{0,2})"
    private static let sceneWord = "(?:scéna|scena|sc\\.?)"
    private static let shotWord = "(?:záběr|zaber|záb\\.?|zab\\.?)"
    private static let gap = "[\\s.:,;)–—-]*"

    /// `existing` jsou záběry, které už v projektu jsou. Podle nich pokračuje číslování.
    static func parse(_ text: String, after existing: [Shot] = []) -> [Shot] {
        var result: [Shot] = []
        var current = existing.last?.scene ?? "1"
        for raw in text.components(separatedBy: .newlines) {
            let line = clean(raw)
            guard !line.isEmpty else { continue }
            if let found = match("^\(sceneWord)\\s*\(scene)\\s*[.:]?$", line) {
                current = found[0].uppercased() // nadpis, platí pro další řádky
                continue
            }
            var number: Int?
            var rest = line
            if let found = numbered(line) {
                current = found.scene.uppercased()
                number = found.number
                rest = found.rest
            } else if let found = match("^\(sceneWord)\\s*\(scene)\\b[\\s.:,;–—-]+(.+)$", line) {
                current = found[0].uppercased()
                rest = found[1]
            } else if let found = match("^(?:\(shotWord)\\s*)?([0-9]{1,3})\\s*[.):]\\s+(.+)$", line) {
                number = Int(found[0])
                rest = found[1]
            }
            var shot = Shot()
            shot.scene = current
            shot.number = min(max(number ?? nextNumber(in: current, existing + result), 1), 999)
            let (size, words) = splitSize(rest)
            shot.size = size
            shot.text = words
            result.append(shot)
        }
        return result
    }

    static func nextNumber(in scene: String, _ shots: [Shot]) -> Int {
        min((shots.filter { $0.scene == scene }.map { $0.number }.max() ?? 0) + 1, 999)
    }

    /// Zápisy „Scéna 12A, záběr 3 …“, „12A/3 …“, a když má scéna písmeno, i „12A-3 …“ a „12A 3 …“.
    private static func numbered(_ line: String) -> (scene: String, number: Int, rest: String)? {
        let shapes = [
            "^\(sceneWord)\\s*\(scene)\(gap)\(shotWord)\\s*([0-9]{1,3})\\b\(gap)(.*)$",
            "^\(scene)\\s*/\\s*([0-9]{1,3})\\b\(gap)(.*)$",
            // Bez písmene by se chytlo i „8-10 lidí v baru“.
            "^([0-9]{1,4}[a-z])\\s*[-–. ]\\s*([0-9]{1,3})\\b\(gap)(.*)$",
        ]
        for shape in shapes {
            if let found = match(shape, line), let number = Int(found[1]) { return (found[0], number, found[2]) }
        }
        return nil
    }

    /// Pozná velikost záběru na začátku textu. Když je to jen slovo ve větě („detail ruky“), zůstane i v popisu.
    static func splitSize(_ text: String) -> (ShotSize?, String) {
        // Delší názvy napřed, „velký celek“ by se jinak bral jako celek.
        let names: [(String, ShotSize)] = [
            ("velký celek", .vc), ("velky celek", .vc), ("velký detail", .vd), ("velky detail", .vd),
            ("makrodetail", .vd), ("americký plán", .p), ("americky plan", .p), ("polocelek", .pc),
            ("polodetail", .pd), ("celek", .c), ("detail", .d),
        ]
        for (name, size) in names {
            if let found = match("^\(name)(?:\\s*[,:;.–—-]\\s*(.*))?$", text) { return (size, found[0]) }
            if match("^(\(name))\\b.*$", text) != nil { return (size, text) }
        }
        // Zkratky jen velkými písmeny, samotné písmeno navíc musí něco oddělovat od popisu.
        if let found = match("^(VC|PC|PD|VD)\\b\(gap)(.*)$", text, exact: true), let size = ShotSize(rawValue: found[0]) {
            return (size, found[1])
        }
        if let found = match("^(C|P|D)(?:\\s*[,:;–—-]\\s*(.*))?$", text, exact: true),
           let size = ShotSize(rawValue: found[0]) {
            return (size, found[1])
        }
        return (nil, text)
    }

    /// Odrážky ze seznamu nepatří do popisu.
    private static func clean(_ line: String) -> String {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bullet = text.range(of: "^[-–—*•·▪☐]+\\s+", options: .regularExpression) else { return text }
        return String(text[bullet.upperBound...])
    }

    /// Vrátí obsah závorek vzoru, nezachycená závorka je prázdný text.
    private static func match(_ pattern: String, _ text: String, exact: Bool = false) -> [String]? {
        let options: NSRegularExpression.Options = exact ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options),
              let found = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        return (1..<max(found.numberOfRanges, 1)).map { index in
            guard let range = Range(found.range(at: index), in: text) else { return "" }
            return String(text[range]).trimmingCharacters(in: .whitespaces)
        }
    }
}
