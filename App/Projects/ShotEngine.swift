import Foundation

/// Seznam záběrů při natáčení: výběr záběru nastaví klapku.
extension CameraEngine {
    /// Záběr, podle kterého je nastavená klapka. nil = točí se bez seznamu.
    var activeShot: (project: FilmProject, shot: Shot)? {
        guard settings.slate.on else { return nil }
        return ShotStore.shared.find(shot: settings.slate.shotID)
    }

    /// Klapka podle záběru: projekt, scéna, záběr a první volný pokus.
    func film(_ shot: Shot, in project: FilmProject) {
        guard !isRecording, !isSaving else { return }
        let take = ShotStore.nextTake(for: shot, in: project, notes: ClipNotes.shared.all)
        var slate = settings.slate
        slate.choose(project: project.name, scene: shot.scene, shot: shot.number, take: take, id: shot.id)
        settings.slate = slate
        ShotStore.shared.lastProject = project.id
    }

    /// Další nehotový záběr ze seznamu.
    func filmNextShot() {
        let store = ShotStore.shared
        let project: FilmProject
        let after: UUID?
        if let active = activeShot {
            project = active.project
            after = active.shot.id
        } else if let last = store.project(store.lastProject) {
            project = last
            after = nil
        } else {
            return
        }
        guard let next = project.next(after: after) else {
            say("Všechny záběry jsou hotové")
            return
        }
        film(next, in: project)
        say("Další záběr \(next.label)")
    }

    /// Po úpravě záběru srovná klapku, pokud se podle něj zrovna točí.
    func refreshShot(_ id: UUID) {
        guard settings.slate.on, settings.slate.shotID == id, let found = ShotStore.shared.find(shot: id) else { return }
        let slate = settings.slate
        guard slate.project != found.project.name || slate.scene != found.shot.scene
            || slate.shot != found.shot.number else { return }
        film(found.shot, in: found.project)
    }
}
