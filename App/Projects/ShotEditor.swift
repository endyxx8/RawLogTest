import PhotosUI
import SwiftUI

/// Úprava jednoho záběru. Ukládá se průběžně.
struct ShotEditor: View {
    @ObservedObject var engine: CameraEngine
    let shotID: UUID
    @ObservedObject private var store = ShotStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: PhotosPickerItem?
    @State private var loading = false
    @State private var deleting = false

    private var shot: Shot? { store.find(shot: shotID)?.shot }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(shot.map { "Záběr \($0.label)" } ?? "Záběr")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Hotovo") { dismiss() } }
        }
        .onChange(of: picked) { _, item in load(item) }
        .onDisappear(perform: finish)
        .confirmationDialog("Smazat záběr? Natočené klipy zůstanou.", isPresented: $deleting,
                            titleVisibility: .visible) {
            Button("Smazat záběr", role: .destructive) {
                store.deleteShot(shotID)
                dismiss()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let shot {
            form(shot)
        } else {
            ContentUnavailableView("Záběr už neexistuje", systemImage: "film")
        }
    }

    private func form(_ shot: Shot) -> some View {
        Form {
            Section("Záběr") {
                LabeledContent("Scéna") {
                    TextField("Scéna", text: field(\.scene, ""))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.characters)
                }
                Stepper("Číslo záběru \(shot.number)", value: field(\.number, 1), in: 1...999)
                TextField("Co se v záběru děje", text: field(\.text, ""), axis: .vertical)
                    .lineLimit(2...6)
                Toggle("Hotovo", isOn: field(\.done, false))
            }
            Section {
                Picker("Velikost záběru", selection: field(\.size, nil)) {
                    Text("Neurčeno").tag(ShotSize?.none)
                    ForEach(ShotSize.allCases) { size in
                        Text("\(size.rawValue) · \(size.title)").tag(ShotSize?.some(size))
                    }
                }
            } header: {
                Text("Velikost")
            } footer: {
                Text(shot.size.map { "\($0.title): \($0.hint)." } ?? "Jak velkou část scény záběr ukazuje.")
            }
            Section("Objektiv a pohyb kamery") {
                TextField("Třeba 2×, pomalá jízda vpřed", text: words(\.lens), axis: .vertical)
            }
            Section {
                pictureRows(shot)
            } header: {
                Text("Obrázek ze storyboardu")
            } footer: {
                Text("Při natáčení se ukáže v rohu nebo průsvitně přes obraz. Do záznamu nejde.")
            }
            Section {
                Button("Smazat záběr", role: .destructive) { deleting = true }
            }
        }
    }

    @ViewBuilder private func pictureRows(_ shot: Shot) -> some View {
        if let name = shot.picture {
            ShotPicture(name: name).frame(maxWidth: .infinity).frame(height: 160)
        }
        PhotosPicker(selection: $picked, matching: .images) {
            Label(shot.picture == nil ? "Vybrat obrázek" : "Vyměnit obrázek", systemImage: "photo")
        }
        .disabled(loading)
        if loading { ProgressView() }
        if shot.picture != nil {
            Button("Odebrat obrázek", role: .destructive) { store.setPicture(nil, for: shotID) }
        }
    }

    private func field<T>(_ path: WritableKeyPath<Shot, T>, _ fallback: T) -> Binding<T> {
        let id = shotID, store = store
        return Binding(get: { store.find(shot: id)?.shot[keyPath: path] ?? fallback },
                       set: { value in
                           guard var shot = store.find(shot: id)?.shot else { return }
                           shot[keyPath: path] = value
                           store.update(shot)
                       })
    }

    /// Prázdné pole znamená, že údaj chybí.
    private func words(_ path: WritableKeyPath<Shot, String?>) -> Binding<String> {
        let inner = field(path, nil)
        return Binding(get: { inner.wrappedValue ?? "" }, set: { inner.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func load(_ item: PhotosPickerItem?) {
        guard let item else { return }
        loading = true
        let id = shotID
        Task {
            var name: String?
            if let data = try? await item.loadTransferable(type: Data.self) {
                name = await Task.detached { ShotStore.storePicture(data) }.value
            }
            loading = false
            picked = nil
            if let name {
                store.setPicture(name, for: id)
            } else {
                engine.say("Obrázek nejde načíst")
            }
        }
    }

    /// Po zavření se údaje srovnají a klapka se přizpůsobí, pokud se podle záběru točí.
    private func finish() {
        if let shot { store.update(ShotStore.cleaned(shot)) }
        engine.refreshShot(shotID)
    }
}
