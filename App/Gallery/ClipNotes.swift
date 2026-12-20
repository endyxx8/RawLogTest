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
            guard all[name] != next else { return }
            all[name] = next
            save()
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
        var rows: [[String]] = [["Production Name", "File Name", "Scene", "Shot", "Take", "Good Take", "Comments"]]
        for name in names.sorted(by: { ClipName.sortKey($0) < ClipName.sortKey($1) }) { rows.append(row(name)) }
        let lines = rows.map { row in row.map { Self.quoted($0) }.joined(separator: ",") }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    private func row(_ name: String) -> [String] {
        let clip = self[name]
        let shot = clip.shot.map { "\($0)" } ?? "", take = clip.take.map { "\($0)" } ?? ""
        let good = clip.rating == .good ? "1" : ""
        var comments: [String] = []
        if clip.rating == .bad { comments.append("Špatný záběr") }
        if let note = clip.note { comments.append(note) }
        if let look = clip.look { comments.append("Vzhled: \(look)") }
        return [clip.project ?? "", name, clip.scene ?? "", shot, take, good, comments.joined(separator: " · ")]
    }

    private static func quoted(_ text: String) -> String {
        // Nový řádek uvnitř pole zvládne málokterý program.
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        guard line.contains(",") || line.contains("\"") else { return line }
        return "\"" + line.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
