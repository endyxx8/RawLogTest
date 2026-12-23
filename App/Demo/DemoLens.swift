#if targetEnvironment(simulator)
import Foundation

/// Zkouška napodobeného objektivu na vyrenderované scéně, u které známe přesný výsledek skutečné optiky.
enum DemoLens {
    private static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Kde má figurína obličej. Vision ji za člověka nepovažuje, výřez hlavy by se jinak nevyzkoušel.
    static var face: CGRect?

    /// Scéna: ohnisko 50 mm na kinofilmu, ostří na osobu ve vzdálenosti 2 m.
    static var scene: LensSettings {
        var lens = LensSettings()
        lens.depth = true
        lens.wide = false // předlohy z Blenderu mají stejné ohnisko jako obyčejný objektiv
        lens.aperture = 1.4
        lens.distance = 2
        lens.blades = 0
        lens.catEye = 0
        lens.fringe = 0
        lens.breathing = false
        lens.keys = [FocusKey(x: 0.5, y: 0.39, face: false)]
        return lens
    }

    static func prepare(_ name: String, _ settings: inout CameraSettings) {
        if name.hasSuffix("lens") {
            settings.guide = false
            settings.grid = false
            settings.film = .mm35
            settings.lens = scene
            settings.lens.distance = nil
            settings.lens.anamorphic = name.contains("ana")
        }
        guard name.hasSuffix("lensplayer") else { return }
        let clips = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
        for clip in clips where clip.pathExtension == "mov" {
            var note = ClipNote()
            note.lens = scene
            note.lens?.anamorphic = name.contains("ana")
            note.lens?.wide = true
            note.film = FilmTexture.mm35.rawValue
            ClipNotes.shared[clip.lastPathComponent] = note
        }
    }

    static func run() async {
        let files = FileManager.default, folder = documents.appendingPathComponent("vysledky")
        try? files.removeItem(at: folder)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines: [String] = []
        let clips = ((try? files.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "mov" }.sorted { $0.path < $1.path }
        func job(_ name: String, seconds: Double, clip day: String = "2026-01-01", film: FilmTexture = .off, _ change: (inout LensSettings) -> Void) async {
            guard let clip = clips.first(where: { $0.lastPathComponent.contains(day) }) else { return lines.append("CHYBA: chybí klip") }
            var recipe = LensRecipe(), options = ExportOptions(look: .log)
            recipe.settings = scene
            recipe.equivalent = 50
            recipe.texture = LensTexture(film: film, baked: false)
            change(&recipe.settings)
            options.lens = recipe
            options.codec = .hevc
            options.range = 0...seconds
            do {
                let start = Date(), made = try await VideoExporter.export(clip, options: options)
                try files.moveItem(at: made, to: folder.appendingPathComponent(name + ".mov"))
                lines.append(String(format: "%@ za %.1f s", name, Date().timeIntervalSince(start)))
            } catch {
                lines.append("\(name): CHYBA: \(error.localizedDescription)")
            }
        }
        await job("hloubka", seconds: 0.09) { _ in }
        face = CGRect(x: 0.485, y: 0.246, width: 0.143, height: 0.349)
        await job("hlava", seconds: 0.04) { _ in }
        await job("pozadi", seconds: 0.04) { $0.side = .back }
        await job("anamorfot_hloubka", seconds: 0.04) {
            $0.anamorphic = true
            // Předloha z Blenderu kotouček jen zúží, skutečný objektiv ho svisle protáhne.
            $0.boost = 0.5
            $0.kind = .clean
            $0.streak = 0
            $0.ghosts = 0
            $0.veil = 0
            $0.bend = 0
        }
        for kind in AnamorphicKind.allCases {
            await job("anamorfot_\(kind.rawValue)", seconds: 0.04) {
                $0.depth = false
                $0.anamorphic = true
                $0.kind = kind
            }
        }
        await job("slunce", seconds: 0.04, clip: "2026-01-02") {
            $0.depth = false
            $0.anamorphic = true
        }
        // Kotoučky tak velké, jaké bývají ve 4K.
        await job("velke", seconds: 0.04) {
            $0.side = .back
            $0.boost = 3
        }
        // Tři snímky švihu za osobou a tři s osobou, která jde přes stojící záběr. Prostřední má předlohu se skutečnou závěrkou.
        await job("zaverka", seconds: 0.24, clip: "2025-12-31") {
            $0.depth = false
            $0.shutter = 180
        }
        lines += LensRenderer.motionNotes
        await job("vse", seconds: 0.04, film: .mm35) { $0.anamorphic = true }
        await job("film", seconds: 0.04, film: .mm35) {
            $0.depth = false
            $0.weave = true
        }
        face = nil
        lines.append("KONEC ZKOUŠKY")
        try? lines.joined(separator: "\n").write(to: documents.appendingPathComponent("objektiv.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
