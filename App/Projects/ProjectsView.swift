import SwiftUI

/// Projekty a jejich seznamy záběrů. Otevírá se z klapky nebo z lišty záběru nad obrazem.
struct ProjectsView: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var store = ShotStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID]
    @State private var naming = false
    /// nil = zakládá se nový projekt.
    @State private var renamed: UUID?
    @State private var name = ""
    @State private var deleted: UUID?

    init(engine: CameraEngine) {
        self.engine = engine
        // Rovnou se otevře projekt, podle kterého se točí, nebo ten naposledy otevřený.
        let store = ShotStore.shared
        let open = engine.activeShot?.project.id ?? store.project(store.lastProject)?.id
        _path = State(initialValue: open.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            projectList
                .navigationTitle("Projekty")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(for: UUID.self) { id in
                    ShotListView(engine: engine, projectID: id) { dismiss() }
                }
        }
        .alert(renamed == nil ? "Nový projekt" : "Přejmenovat projekt", isPresented: $naming) {
            TextField("Název projektu", text: $name)
            Button("Uložit") { saveName() }
            Button("Zrušit", role: .cancel) {}
        }
        .confirmationDialog("Smazat projekt? Seznam záběrů i obrázky zmizí, natočené klipy zůstanou.",
                            isPresented: deleting, titleVisibility: .visible) {
            Button("Smazat projekt", role: .destructive) {
                if let deleted { store.deleteProject(deleted) }
                deleted = nil
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button("Hotovo") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
            Button { startNaming(nil) } label: { Label("Nový projekt", systemImage: "plus") }
        }
    }

    @ViewBuilder private var projectList: some View {
        if store.projects.isEmpty {
            ContentUnavailableView {
                Label("Žádný projekt", systemImage: "list.clipboard")
            } description: {
                Text("Projekt drží seznam záběrů. Při natáčení vybereš záběr a klapka se nastaví sama. Založíš ho tlačítkem plus nahoře.")
            }
        } else {
            List {
                ForEach(store.projects) { project in
                    NavigationLink(value: project.id) { ProjectRow(project: project) }
                        .swipeActions {
                            Button("Smazat", role: .destructive) { deleted = project.id }
                            Button("Přejmenovat") { startNaming(project) }.tint(.orange)
                        }
                        .contextMenu {
                            Button("Přejmenovat", systemImage: "pencil") { startNaming(project) }
                            Button("Smazat", systemImage: "trash", role: .destructive) { deleted = project.id }
                        }
                }
            }
        }
    }

    private var deleting: Binding<Bool> {
        Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } })
    }

    private func startNaming(_ project: FilmProject?) {
        renamed = project?.id
        name = project?.name ?? ""
        naming = true
    }

    private func saveName() {
        if let renamed {
            store.rename(renamed, to: name)
        } else {
            path = [store.addProject(named: name)]
        }
    }
}

private struct ProjectRow: View {
    let project: FilmProject

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(project.name).font(.headline)
            Text(project.progress).font(.subheadline).foregroundStyle(.secondary)
            if !project.shots.isEmpty {
                ProgressView(value: Double(project.doneCount), total: Double(project.shots.count))
                    .tint(Color.accent)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Seznam záběrů jednoho projektu. Klepnutím na záběr se podle něj nastaví klapka.
struct ShotListView: View {
    @ObservedObject var engine: CameraEngine
    let projectID: UUID
    let close: () -> Void
    @ObservedObject private var store = ShotStore.shared
    @ObservedObject private var notes = ClipNotes.shared
    @State private var draft = ""
    @FocusState private var typing: Bool
    @State private var editing: Shot?
    @State private var pasting = false
    @State private var reporting = false
    @State private var sorting = false
    @State private var deleted: Shot?

    private var project: FilmProject? { store.project(projectID) }

    var body: some View {
        content
            .navigationTitle(project?.name ?? "Projekt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { menu }
                ToolbarItem(placement: .topBarTrailing) { Button("Hotovo", action: close) }
            }
            .sheet(item: $editing) { ShotEditor(engine: engine, shotID: $0.id) }
            .sheet(isPresented: $pasting) { PasteShotsSheet(projectID: projectID) }
            .sheet(isPresented: $reporting) { CameraReportSheet(project: project?.name) }
            .confirmationDialog("Smazat záběr? Natočené klipy zůstanou.", isPresented: deleting,
                                titleVisibility: .visible) {
                Button("Smazat záběr", role: .destructive) {
                    if let deleted { store.deleteShot(deleted.id) }
                    deleted = nil
                }
            }
            .onAppear { store.lastProject = projectID }
    }

    @ViewBuilder private var content: some View {
        if let project {
            list(project)
        } else {
            ContentUnavailableView("Projekt už neexistuje", systemImage: "list.clipboard")
        }
    }

    private func list(_ project: FilmProject) -> some View {
        List {
            Section {
                addRow
            } footer: {
                Text(sorting ? "Záběry přesuneš za úchyt vpravo." : project.progress)
            }
            Section {
                ForEach(project.shots) { shot in row(shot, in: project) }
                    .onMove { from, to in store.moveShots(in: projectID, from: from, to: to) }
            }
            if project.shots.contains(where: { $0.picture != nil }) {
                Section("Při natáčení") { BoardSettings() }
            }
        }
        .environment(\.editMode, .constant(sorting ? EditMode.active : EditMode.inactive))
    }

    /// Záběry jdou psát jeden za druhým, klávesnice po přidání nezmizí.
    private var addRow: some View {
        HStack(spacing: 8) {
            TextField("Třeba 12A/3 celek, Petr vchází", text: $draft)
                .focused($typing)
                .submitLabel(.next)
                .onSubmit { addDraft() }
                .accessibilityLabel("Nový záběr")
            Button("Přidat") { addDraft() }
                .buttonStyle(.borderless)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func row(_ shot: Shot, in project: FilmProject) -> some View {
        let slate = engine.settings.slate
        return ShotRow(shot: shot, takes: ShotStore.takes(of: shot.id, in: notes.all),
                       active: slate.on && slate.shotID == shot.id, canFilm: !engine.isRecording && !engine.isSaving,
                       toggle: { store.setDone(shot.id, !shot.done) },
                       film: {
                           engine.film(shot, in: project)
                           close()
                       },
                       edit: { editing = shot })
            .swipeActions {
                Button("Smazat", role: .destructive) { deleted = shot }
                Button("Upravit") { editing = shot }.tint(.orange)
            }
    }

    private var menu: some View {
        Menu {
            Button("Vložit seznam záběrů", systemImage: "doc.on.clipboard") { pasting = true }
            Button(sorting ? "Konec řazení" : "Seřadit záběry", systemImage: "arrow.up.arrow.down") { sorting.toggle() }
            Button("Zpráva od kamery", systemImage: "doc.richtext") { reporting = true }
        } label: {
            Label("Další možnosti", systemImage: "ellipsis.circle")
        }
    }

    private var deleting: Binding<Bool> {
        Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } })
    }

    private func addDraft() {
        guard let project else { return }
        let shots = ShotParser.parse(draft, after: project.shots)
        guard !shots.isEmpty else { return }
        store.add(shots, to: projectID)
        draft = ""
        typing = true
    }
}

private struct ShotRow: View {
    let shot: Shot
    let takes: Int
    let active: Bool
    let canFilm: Bool
    let toggle: () -> Void
    let film: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            doneButton
            Button(action: film) { details }
                .buttonStyle(.borderless)
                .disabled(!canFilm)
                .accessibilityLabel("Točit záběr \(shot.label)")
                .accessibilityValue("\(shot.summary), \(Shot.takesText(takes))")
            Button(action: edit) {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Upravit záběr \(shot.label)")
        }
    }

    private var doneButton: some View {
        Button(action: toggle) {
            Image(systemName: shot.done ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(shot.done ? Color.accent : Color(white: 0.5))
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Hotovo, záběr \(shot.label)")
        .accessibilityAddTraits(shot.done ? .isSelected : [])
    }

    private var details: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(shot.label).font(.headline.monospacedDigit()).foregroundStyle(.white)
                    if active { Text("Točí se").font(.caption.weight(.semibold)).foregroundStyle(Color.accent) }
                }
                Text(shot.summary).font(.subheadline).foregroundStyle(Color(white: 0.85)).lineLimit(3)
                if let lens = shot.lens { Text(lens).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                Text(Shot.takesText(takes)).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let picture = shot.picture {
                ShotPicture(name: picture).frame(width: 64, height: 44).clipShape(RoundedRectangle(cornerRadius: 5))
            }
        }
        .contentShape(Rectangle())
    }
}

/// Obrázek ze storyboardu. Čte se mimo hlavní vlákno.
struct ShotPicture: View {
    let name: String
    var placeholder = true
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if placeholder {
                Color.tile
            }
        }
        .task(id: name) {
            let file = ShotStore.pictureURL(name)
            let data = await Task.detached { try? Data(contentsOf: file) }.value
            image = data.flatMap { UIImage(data: $0) }
        }
        .accessibilityHidden(true)
    }
}

/// Seznam záběrů vložený jako text.
struct PasteShotsSheet: View {
    let projectID: UUID
    @ObservedObject private var store = ShotStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private var shots: [Shot] { ShotParser.parse(text, after: store.project(projectID)?.shots ?? []) }

    var body: some View {
        let found = shots
        return NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 150)
                        .accessibilityLabel("Seznam záběrů")
                } header: {
                    Text("Jeden záběr na řádek")
                } footer: {
                    Text("Třeba „12A/3 celek, Petr vchází“, „Scéna 4, záběr 2 – detail ruky“ nebo jen popis. Řádek „Scéna 5“ platí pro všechny další řádky.")
                }
                if !found.isEmpty { preview(found) }
            }
            .navigationTitle("Vložit seznam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zrušit") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Přidat (\(found.count))") {
                        store.add(found, to: projectID)
                        dismiss()
                    }
                    .disabled(found.isEmpty)
                }
            }
        }
    }

    private func preview(_ found: [Shot]) -> some View {
        Section("Rozpoznané záběry") {
            ForEach(Array(found.prefix(100))) { shot in
                LabeledContent(shot.label, value: shot.summary)
            }
        }
    }
}
