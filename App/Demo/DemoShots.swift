#if targetEnvironment(simulator)
import UIKit

/// Ukázkový projekt pro snímky obrazovky: -demo …-shot, …-board a …-shotlist.
enum DemoShots {
    private static let sample = """
        Scéna 12A
        - celek, Petr vchází do kuchyně
        - polodetail: Petr si sedá ke stolu
        detail ruky na hrnku
        12A/5 VD, oči
        Scéna 13
        - C, Jana odchází
        """

    static func prepare(_ name: String, engine: CameraEngine) {
        guard ["shot", "board", "shotlist"].contains(where: { name.hasSuffix($0) }) else { return }
        let store = ShotStore.shared
        let id = store.projects.first(where: { $0.name == "Ukázka" })?.id ?? store.addProject(named: "Ukázka")
        if store.project(id)?.shots.isEmpty ?? true { store.add(ShotParser.parse(sample), to: id) }
        guard let first = store.project(id)?.shots.first else { return }
        if first.picture == nil, let data = board().jpegData(compressionQuality: 0.9),
           let picture = ShotStore.storePicture(data) {
            store.setPicture(picture, for: first.id)
        }
        let mode = name.hasSuffix("board") ? BoardMode.over : BoardMode.corner
        UserDefaults.standard.set(mode.rawValue, forKey: "boardMode")
        if let project = store.project(id), let shot = project.shots.first { engine.film(shot, in: project) }
    }

    /// Jednoduchá kresba jako ze storyboardu: horizont, postava a dveře.
    private static func board() -> UIImage {
        let size = CGSize(width: 1600, height: 900)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let ink = context.cgContext
            ink.setStrokeColor(UIColor.black.cgColor)
            ink.setLineWidth(10)
            ink.stroke(CGRect(x: 30, y: 30, width: 1540, height: 840))
            ink.move(to: CGPoint(x: 30, y: 600))
            ink.addLine(to: CGPoint(x: 1570, y: 560))
            ink.strokePath()
            ink.stroke(CGRect(x: 220, y: 200, width: 260, height: 400))
            ink.strokeEllipse(in: CGRect(x: 1000, y: 200, width: 130, height: 130))
            for (from, to) in [((1065, 330), (1065, 560)), ((1065, 390), (960, 470)), ((1065, 390), (1170, 470)),
                               ((1065, 560), (990, 760)), ((1065, 560), (1140, 760))] {
                ink.move(to: CGPoint(x: from.0, y: from.1))
                ink.addLine(to: CGPoint(x: to.0, y: to.1))
            }
            ink.strokePath()
        }
    }
}
#endif
