import Foundation

/// Vlastní vzhledy uložené v telefonu.
enum OwnLooks {
    /// Zápis vzhledu do souboru. Pole se doplňují tolerantně, aby šel přečíst i zápis jiné verze.
    private struct Saved: Codable {
        var name: String
        var exposure: Double, contrast: Double, toe: Double, shoulder: Double, black: Double, white: Double
        var balance: [Double], density: Double, richness: [Double], turn: [Double], shadows: [Double], lights: [Double]
        var grade: ClipGrade?

        init(_ look: FilmLook) {
            name = look.name
            exposure = look.exposure
            contrast = look.contrast
            toe = look.toe
            shoulder = look.shoulder
            black = look.black
            white = look.white
            balance = [look.balance.0, look.balance.1]
            density = look.density
            richness = look.richness
            turn = look.turn
            shadows = [look.shadows.0, look.shadows.1]
            lights = [look.lights.0, look.lights.1]
            grade = look.grade == .none ? nil : look.grade
        }

        var look: FilmLook? {
            guard balance.count == 2, richness.count == 7, turn.count == 7, shadows.count == 2, lights.count == 2 else { return nil }
            var look = FilmLook(.own, name, exposure: exposure, contrast: contrast, toe: toe, shoulder: shoulder, black: black,
                                white: white, balance: (balance[0], balance[1]), density: density, richness: richness, turn: turn,
                                shadows: (shadows[0], shadows[1]), lights: (lights[0], lights[1]))
            if let grade { look.grade = grade }
            return look
        }
    }

    private static let lock = NSLock()
    private static var loaded: [FilmLook]?

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("vzhledy.json")
    }

    static var all: [FilmLook] {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let data = (try? Data(contentsOf: file)) ?? Data()
        let looks = ((try? JSONDecoder().decode([Saved].self, from: data)) ?? []).compactMap(\.look)
        loaded = looks
        return looks
    }

    static func named(_ name: String) -> FilmLook? { all.first { $0.name == name } }

    /// Název, který ještě žádný vzhled nemá.
    static func freeName(_ wanted: String) -> String {
        let base = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = base.isEmpty ? "Můj vzhled" : base
        var name = first, n = 2
        while FilmLook.named(name) != nil || ["Rec.709", "LUT", "Log"].contains(name) {
            name = "\(first) \(n)"
            n += 1
        }
        return name
    }

    static func add(_ look: FilmLook) { change { $0.append(look) } }
    static func remove(_ name: String) { change { all in all.removeAll { $0.name == name } } }

    private static func change(_ work: (inout [FilmLook]) -> Void) {
        var looks = all
        work(&looks)
        lock.lock()
        defer { lock.unlock() }
        loaded = looks
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(looks.map { Saved($0) }) { try? data.write(to: file, options: .atomic) }
    }
}
