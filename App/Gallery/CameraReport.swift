import Foundation

/// Jeden klip ve zprávě od kamery.
struct ReportClip {
    var name: String
    var project: String?
    var scene: String?
    var shot: Int?
    var take: Int?
    var good = false
    var bad = false
    var note: String?
    var shotText: String?
    var shotSize: String?
    var facts: CameraFacts?
}

/// Zpráva od kamery: klipy podle projektu, scény, záběru a pokusu. Stejné řádky jdou do textu i do PDF.
enum CameraReport {
    enum Kind { case title, info, project, scene, shot, take, detail }

    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    static func lines(_ clips: [ReportClip], title: String, date: Date, zone: TimeZone = .current) -> [Line] {
        var result = [Line(kind: .title, text: "Zpráva od kamery: \(title)"),
                      Line(kind: .info, text: "\(CameraFacts.dateText(date, zone: zone)), klipů: \(clips.count)")]
        let projects = Dictionary(grouping: clips) { $0.project ?? "" }
        for project in projects.keys.sorted(by: before) {
            result.append(Line(kind: .project, text: project.isEmpty ? "Bez projektu" : "Projekt \(project)"))
            let scenes = Dictionary(grouping: projects[project] ?? []) { $0.scene ?? "" }
            for scene in scenes.keys.sorted(by: before) {
                result.append(Line(kind: .scene, text: scene.isEmpty ? "Bez klapky" : "Scéna \(scene)"))
                let shots = Dictionary(grouping: scenes[scene] ?? []) { $0.shot ?? 0 }
                for shot in shots.keys.sorted() {
                    let takes = (shots[shot] ?? []).sorted { ($0.take ?? 0, $0.name) < ($1.take ?? 0, $1.name) }
                    if shot > 0 { result.append(Line(kind: .shot, text: shotTitle(shot, takes))) }
                    for clip in takes { result += clipLines(clip) }
                }
            }
        }
        return result
    }

    /// Prázdná skupina (bez projektu, bez klapky) patří na konec, čísla se řadí jako čísla: 2 před 10.
    private static func before(_ a: String, _ b: String) -> Bool {
        if a.isEmpty != b.isEmpty { return !a.isEmpty }
        return a.localizedStandardCompare(b) == .orderedAscending
    }

    private static func shotTitle(_ number: Int, _ takes: [ReportClip]) -> String {
        let size = takes.compactMap { $0.shotSize }.first, text = takes.compactMap { $0.shotText }.first
        return (["Záběr \(number)"] + [size, text].compactMap { $0 }).joined(separator: " · ")
    }

    private static func clipLines(_ clip: ReportClip) -> [Line] {
        var head = [clip.take.map { "Pokus \($0)" } ?? "Klip"]
        if clip.good { head.append("dobrý") }
        if clip.bad { head.append("špatný") }
        head.append(clip.name)
        var result = [Line(kind: .take, text: head.joined(separator: " · "))]
        if let summary = clip.facts?.summary { result.append(Line(kind: .detail, text: summary)) }
        if let note = clip.note { result.append(Line(kind: .detail, text: "Poznámka: \(note)")) }
        return result
    }

    static func text(_ lines: [Line]) -> String {
        lines.map { line in
            switch line.kind {
            case .title: return line.text + "\n" + String(repeating: "=", count: line.text.count)
            case .info: return line.text
            case .project: return "\n" + line.text.uppercased()
            case .scene: return "\n  " + line.text
            case .shot: return "    " + line.text
            case .take: return "      - " + line.text
            case .detail: return "        " + line.text
            }
        }.joined(separator: "\n") + "\n"
    }
}

extension CameraFacts {
    /// Všechno podstatné na jeden řádek.
    var summary: String? {
        var parts: [String] = []
        if let isoText { parts.append("ISO \(isoText)") }
        if let shutterText { parts.append(shutterText) }
        if let whiteText { parts.append(whiteText) }
        if let lensText { parts.append(lensText) }
        if let focal35 { parts.append("\(focal35) mm") }
        if let fps { parts.append("\(fps) fps") }
        if let sizeText { parts.append(sizeText) }
        if let codec { parts.append(codec) }
        if let profile { parts.append(profile) }
        if let film { parts.append(film) }
        if let timecode { parts.append("TC \(timecode)") }
        if let missing, missing > 0 { parts.append("vynechané snímky: \(missing)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
