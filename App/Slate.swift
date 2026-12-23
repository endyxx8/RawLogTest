import Foundation

/// Klapka: který záběr se zrovna točí. Vypnutá nemění názvy souborů ani nic jiného.
struct Slate: Codable, Equatable {
    var on = false
    var project = "" {
        didSet { if project != oldValue { shotID = nil } }
    }
    private(set) var scene = "1"
    private(set) var shot = 1
    private(set) var take = 1
    /// Záběr ze seznamu. Ruční změna scény, záběru nebo projektu ho odpojí.
    private(set) var shotID: UUID?

    var text: String { "Scéna \(scene) · záběr \(shot) · pokus \(take)" }

    // Nová scéna nebo záběr začíná zase prvním pokusem.
    mutating func setScene(_ value: String) {
        let next = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        guard !next.isEmpty, next != scene else { return }
        scene = next
        take = 1
        shotID = nil
    }

    /// Posune číslo scény, písmeno za ním zmizí: po 12A jde 13.
    mutating func stepScene(by step: Int) {
        guard let digits = scene.range(of: "[0-9]+", options: .regularExpression),
              let number = Int(scene[digits]) else {
            if step > 0 { setScene("\(scene) 2") }
            return
        }
        let start = String(scene[..<digits.lowerBound])
        setScene("\(start)\(max(number + step, 1))")
    }

    mutating func stepShot(by step: Int) {
        let next = min(max(shot + step, 1), 999)
        guard next != shot else { return }
        shot = next
        take = 1
        shotID = nil
    }

    /// Klapka podle záběru ze seznamu. Rovnou se zapne.
    mutating func choose(project name: String, scene: String, shot number: Int, take next: Int, id: UUID) {
        on = true
        project = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let clean = String(scene.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        self.scene = clean.isEmpty ? "1" : clean
        shot = min(max(number, 1), 999)
        take = min(max(next, 1), 999)
        shotID = id
    }

    mutating func stepTake(by step: Int) { take = min(max(take + step, 1), 999) }

    /// Po natočeném klipu přijde na řadu další pokus. Když mezitím člověk klapku přepsal, platí jeho hodnoty.
    mutating func advance(past clip: ClipNote) {
        guard clip.scene == scene, clip.shot == shot, clip.take == take else { return }
        stepTake(by: 1)
    }

    /// Údaje, které si klip ponese v galerii.
    var note: ClipNote {
        var note = ClipNote(project: project.isEmpty ? nil : project, scene: scene, shot: shot, take: take)
        note.shotID = shotID
        return note
    }

    /// Do názvu souboru jen písmena a číslice bez háčků, ostatní by mohlo jinde dělat potíže.
    var fileTag: String {
        let plain = scene.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let safe = plain.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return "\(safe.isEmpty ? "0" : safe)-\(shot)-\(take)"
    }
}

/// Názvy klipů: RawLog_2026-12-20_01-34-07_AppleLog2.mov,
/// s klapkou RawLog_12A-3-2_2026-12-20_01-34-07_AppleLog2.mov.
enum ClipName {
    /// Značka logu zůstává na konci, podle ní se pozná klip bez značky v souboru.
    static func make(stamp: String, slate: Slate, profile: LogTarget) -> String {
        let tag = slate.on ? slate.fileTag + "_" : ""
        return "RawLog_\(tag)\(stamp)_\(profile.fileTag).mov"
    }

    private static func stampRange(_ name: String) -> Range<String.Index>? {
        name.range(of: "[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}", options: .regularExpression)
    }

    /// Rok, měsíc, den, hodina, minuta a sekunda natočení.
    static func time(_ name: String) -> [String]? {
        guard let range = stampRange(name) else { return nil }
        return name[range].split(whereSeparator: { "_-".contains($0) }).map(String.init)
    }

    /// Název bez klapky, podle kterého se klipy řadí v čase.
    static func sortKey(_ name: String) -> String {
        guard let range = stampRange(name) else { return name }
        return "RawLog_\(name[range.lowerBound...])"
    }
}
