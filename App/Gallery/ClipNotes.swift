import Combine
import Foundation

/// Co o klipu víme navíc. Všechno je nepovinné, aby šel přečíst i seznam uložený jinou verzí.
struct ClipNote: Codable, Equatable {
    enum Rating: String, Codable, CaseIterable {
        case good, neutral, bad

        var title: String {
            switch self {
            case .good: return "Dobrý"
            case .neutral: return "Neutrální"
            case .bad: return "Špatný"
            }
        }
    }

    var project: String?
    var scene: String?
    var shot: Int?
    var take: Int?
    /// nil = neutrální.
    var rating: Rating?
    var note: String?
    /// Název vzhledu vybraného pro klip.
    var look: String?
    /// Klip šel rovnou do Fotek, v aplikaci soubor není.
    var inPhotos: Bool?
    /// Záběr ze seznamu, ke kterému klip patří.
    var shotID: UUID?
    /// Popis a velikost záběru v době natočení. Zůstanou, i když se seznam později smaže.
    var shotText: String?
    var shotSize: String?
    /// Nastavení kamery při záznamu.
    var camera: CameraFacts?
    /// Barevné korekce, napodobený objektiv a střih. Klip samotný se nemění.
    var grade: ClipGrade?
    var lens: LensSettings?
    var trimStart: Double?
    var trimEnd: Double?
    /// Textura filmu, která se má dopočítat až na hotový obraz. Nil = je už v záznamu.
    var film: String?

    /// Údaje z klapky na jeden řádek, nil = klip se točil bez ní.
    var slateText: String? {
        var parts: [String] = []
        if let scene { parts.append("Scéna \(scene)") }
        if let shot { parts.append("záběr \(shot)") }
        if let take { parts.append("pokus \(take)") }
        if let project { parts.append(project) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Poznámky ke klipům podle názvu souboru. Leží mimo Dokumenty, aby mezi klipy nepřibývaly další soubory.
/// Čtou se a mění jen na hlavním vlákně, třeba `ClipNotes.shared[url.lastPathComponent].look = "Matrix"`.
final class ClipNotes: ObservableObject {
    static let shared = ClipNotes()

    @Published private(set) var all: [String: ClipNote] = [:]

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("klipy.json")
    }

    private init() {
        guard let data = try? Data(contentsOf: Self.file) else { return }
        if let saved = try? JSONDecoder().decode([String: ClipNote].self, from: data) {
            all = saved
        } else {
            // Nečitelný seznam se nepřepíše, zůstane vedle.
            let copy = Self.file.deletingLastPathComponent().appendingPathComponent("klipy-zaloha.json")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.moveItem(at: Self.file, to: copy)
        }
    }

    /// Klip bez údajů vrátí prázdnou poznámku, prázdná se neukládá.
    subscript(name: String) -> ClipNote {
        get { all[name] ?? ClipNote() }
        set {
            let next: ClipNote? = newValue == ClipNote() ? nil : newValue
            let old = all[name]
            guard old != next else { return }
            all[name] = next
            save()
            // Dobrý pokus znamená hotový záběr, ať se hvězdička dá kdekoli.
            if let id = next?.shotID, next?.rating == .good, old?.rating != .good { ShotStore.shared.setDone(id, true) }
        }
    }

    func remove(_ name: String) { self[name] = ClipNote() }

    private func save() {
        let folder = Self.file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: Self.file, options: .atomic) }
    }

    // MARK: Seznam pro DaVinci

    /// Tabulka pro File > Import Metadata To > Media Pool. Názvy sloupců jsou pole z DaVinci Resolve.
    func davinciList(_ clips: [URL]) -> String {
        // Klipy poslané rovnou do Fotek v galerii nejsou, do střihu ale přijdou taky.
        let elsewhere = all.filter { $0.value.inPhotos == true }.map { $0.key }
        let names = Set(clips.map { $0.lastPathComponent } + elsewhere)
        // První sloupec je schválně nejméně důležitý: kdyby si program neporadil se značkou UTF-8
        // na začátku souboru, nepozná jen jeho, a názvy souborů budou v pořádku.
        let fixed = ["Production Name", "File Name", "Scene", "Shot", "Take", "Good Take", "Comments"]
        let rows = names.sorted(by: { ClipName.sortKey($0) < ClipName.sortKey($1) }).map { row($0) }
        return MetadataTable.csv(fixed: fixed, optional: ["Description", "Keywords"] + CameraFacts.davinciColumns,
                                 rows: rows)
    }

    private func row(_ name: String) -> [String: String] {
        let clip = self[name]
        var comments: [String] = []
        if clip.rating == .bad { comments.append("Špatný záběr") }
        if let note = clip.note { comments.append(note) }
        if let look = clip.look { comments.append("Vzhled: \(look)") }
        var row = clip.camera?.davinci ?? [:]
        row["Production Name"] = clip.project
        row["File Name"] = name
        row["Scene"] = clip.scene
        row["Shot"] = clip.shot.map { "\($0)" }
        row["Take"] = clip.take.map { "\($0)" }
        row["Good Take"] = clip.rating == .good ? "1" : nil
        row["Comments"] = comments.joined(separator: " · ")
        row["Description"] = clip.shotText
        row["Keywords"] = clip.shotSize
        return row
    }
}
