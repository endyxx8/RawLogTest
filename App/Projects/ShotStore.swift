import Combine
import ImageIO
import SwiftUI
import UIKit

/// Projekty se seznamem záběrů. Leží v Application Support jako poznámky ke klipům, ne mezi klipy v Dokumentech.
/// Čte se a mění jen na hlavním vlákně.
final class ShotStore: ObservableObject {
    static let shared = ShotStore()

    @Published private(set) var projects: [FilmProject] = []

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    private static var file: URL { folder.appendingPathComponent("projekty.json") }
    static var pictures: URL { folder.appendingPathComponent("obrazky-zaberu", isDirectory: true) }

    private init() {
        guard let data = try? Data(contentsOf: Self.file) else { return }
        if let saved = try? JSONDecoder().decode([FilmProject].self, from: data) {
            projects = saved
        } else {
            // Nečitelný seznam se nepřepíše, zůstane vedle.
            let copy = Self.folder.appendingPathComponent("projekty-zaloha.json")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.moveItem(at: Self.file, to: copy)
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(projects) { try? data.write(to: Self.file, options: .atomic) }
    }

    /// Projekt, který byl otevřený naposledy.
    var lastProject: UUID? {
        get { UserDefaults.standard.string(forKey: "lastProject").flatMap { UUID(uuidString: $0) } }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "lastProject") }
    }

    func project(_ id: UUID?) -> FilmProject? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func find(shot id: UUID?) -> (project: FilmProject, shot: Shot)? {
        guard let id else { return nil }
        for project in projects {
            if let shot = project.shots.first(where: { $0.id == id }) { return (project, shot) }
        }
        return nil
    }

    private func change(_ id: UUID, _ action: (inout FilmProject) -> Void) {
        guard let place = projects.firstIndex(where: { $0.id == id }) else { return }
        var project = projects[place]
        action(&project)
        guard project != projects[place] else { return }
        projects[place] = project
        save()
    }

    private func changeShot(_ id: UUID, _ action: (inout Shot) -> Void) {
        guard let found = find(shot: id) else { return }
        change(found.project.id) { project in
            if let place = project.shots.firstIndex(where: { $0.id == id }) { action(&project.shots[place]) }
        }
    }

    // MARK: Projekty

    static func cleanName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    }

    @discardableResult func addProject(named name: String) -> UUID {
        var project = FilmProject()
        let clean = Self.cleanName(name)
        project.name = clean.isEmpty ? "Projekt \(projects.count + 1)" : clean
        projects.append(project)
        save()
        return project.id
    }

    func rename(_ id: UUID, to name: String) {
        let clean = Self.cleanName(name)
        guard !clean.isEmpty else { return }
        change(id) { $0.name = clean }
    }

    func deleteProject(_ id: UUID) {
        guard let project = project(id) else { return }
        project.shots.compactMap { $0.picture }.forEach { removePicture($0) }
        projects.removeAll { $0.id == id }
        if lastProject == id { lastProject = nil }
        save()
    }

    // MARK: Záběry

    static func cleaned(_ shot: Shot) -> Shot {
        var shot = shot
        let scene = String(shot.scene.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        shot.scene = scene.isEmpty ? "1" : scene
        shot.number = min(max(shot.number, 1), 999)
        return shot
    }

    func add(_ shots: [Shot], to id: UUID) {
        change(id) { $0.shots += shots.map { Self.cleaned($0) } }
    }

    /// Při psaní se text nečistí, jinak by prázdné pole hned skočilo na 1. Vyčistí se po zavření úprav.
    func update(_ shot: Shot) {
        changeShot(shot.id) { $0 = shot }
    }

    func deleteShot(_ id: UUID) {
        guard let found = find(shot: id) else { return }
        if let picture = found.shot.picture { removePicture(picture) }
        change(found.project.id) { project in project.shots.removeAll { $0.id == id } }
    }

    func moveShots(in id: UUID, from: IndexSet, to: Int) {
        change(id) { $0.shots.move(fromOffsets: from, toOffset: to) }
    }

    func setDone(_ id: UUID, _ done: Bool) { changeShot(id) { $0.done = done } }

    /// Natočený pokus. Pamatuje si nejvyšší číslo, aby se po smazání klipu neopakovalo.
    func took(_ id: UUID, take: Int) {
        changeShot(id) { $0.lastTake = max($0.lastTake ?? 0, take) }
    }

    /// Kolik klipů v galerii k záběru patří.
    static func takes(of id: UUID, in notes: [String: ClipNote]) -> Int {
        notes.values.filter { $0.shotID == id }.count
    }

    /// Číslo dalšího pokusu: za nejvyšším natočeným, i kdyby klip vznikl bez seznamu.
    static func nextTake(for shot: Shot, in project: FilmProject, notes: [String: ClipNote]) -> Int {
        let same = notes.values.filter { note in
            note.shotID == shot.id
                || (note.shotID == nil && note.scene == shot.scene && note.shot == shot.number
                    && (note.project ?? "") == project.name)
        }
        let highest = max(shot.lastTake ?? 0, same.compactMap { $0.take }.max() ?? 0)
        return min(highest + 1, 999)
    }

    /// Doplní k poznámce klipu popis záběru, ať zůstane i po smazání seznamu.
    func describe(_ note: ClipNote) -> ClipNote {
        guard let shot = find(shot: note.shotID)?.shot else { return note }
        var note = note
        note.shotText = shot.text.isEmpty ? nil : shot.text
        note.shotSize = shot.size?.title
        return note
    }

    // MARK: Obrázky

    static func pictureURL(_ name: String) -> URL { pictures.appendingPathComponent(name) }

    /// Zmenší obrázek a uloží ho jako JPEG. Volá se mimo hlavní vlákno, vrátí název souboru.
    static func storePicture(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
            try jpeg.write(to: pictureURL(name), options: .atomic)
        } catch {
            return nil
        }
        return name
    }

    func setPicture(_ name: String?, for id: UUID) {
        guard let shot = find(shot: id)?.shot else {
            if let name { removePicture(name) } // záběr mezitím zmizel
            return
        }
        if let old = shot.picture, old != name { removePicture(old) }
        changeShot(id) { $0.picture = name }
    }

    private func removePicture(_ name: String) { try? FileManager.default.removeItem(at: Self.pictureURL(name)) }
}
