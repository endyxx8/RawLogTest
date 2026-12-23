import SwiftUI

/// Hvězdička u klipu: jedním klepnutím dobrý záběr.
struct StarButton: View {
    let name: String
    @ObservedObject var notes = ClipNotes.shared

    var body: some View {
        let good = notes[name].rating == .good
        Button { notes[name].rating = good ? nil : .good } label: {
            Image(systemName: good ? "star.fill" : "star")
                .font(.title3)
                .foregroundStyle(good ? Color.accent : Color(white: 0.5))
                .frame(width: 38, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dobrý záběr")
        .accessibilityAddTraits(good ? .isSelected : [])
    }
}

/// Hodnocení, poznámka a oprava údajů z klapky. Ukládá se průběžně.
struct ClipNoteSheet: View {
    let name: String
    @ObservedObject var notes = ClipNotes.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Hodnocení") {
                    Picker("Hodnocení", selection: rating) {
                        ForEach(ClipNote.Rating.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Section("Poznámka") {
                    TextField("Co si o záběru pamatovat", text: words(\.note), axis: .vertical)
                        .lineLimit(3...8)
                }
                Section {
                    TextField("Projekt", text: words(\.project))
                    TextField("Scéna", text: words(\.scene))
                    stepper("Záběr", number(\.shot))
                    stepper("Pokus", number(\.take))
                } header: {
                    Text("Klapka")
                } footer: {
                    Text("Název souboru zůstane, jak byl při natočení. Opravené údaje jsou v galerii a v seznamu pro DaVinci.")
                }
                Section {
                    NavigationLink("Údaje o kameře") { CameraFactsView(name: name) }
                }
            }
            .navigationTitle("O klipu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Hotovo") { dismiss() } }
        }
    }

    private func stepper(_ title: String, _ value: Binding<Int>) -> some View {
        let text = value.wrappedValue == 0 ? "–" : "\(value.wrappedValue)"
        return Stepper("\(title) \(text)", value: value, in: 0...999)
    }

    private var rating: Binding<ClipNote.Rating> {
        Binding(get: { notes[name].rating ?? .neutral }, set: { notes[name].rating = $0 == .neutral ? nil : $0 })
    }

    /// Prázdné pole znamená, že údaj chybí.
    private func words(_ field: WritableKeyPath<ClipNote, String?>) -> Binding<String> {
        Binding(get: { notes[name][keyPath: field] ?? "" },
                set: { notes[name][keyPath: field] = $0.isEmpty ? nil : $0 })
    }

    private func number(_ field: WritableKeyPath<ClipNote, Int?>) -> Binding<Int> {
        Binding(get: { notes[name][keyPath: field] ?? 0 },
                set: { notes[name][keyPath: field] = $0 == 0 ? nil : $0 })
    }
}

/// Spodní lišta galerie: jen dobré záběry a seznam pro střih.
struct ClipListBar: View {
    @Binding var onlyGood: Bool
    let clips: [URL]
    @ObservedObject var notes = ClipNotes.shared
    @State private var file: URL?
    @State private var reporting = false

    /// Živý náhled překresluje galerii pořád dokola, seznam se proto skládá, až když se změní jeho obsah.
    private struct Content: Equatable {
        let clips: [URL]
        let notes: [String: ClipNote]
    }

    var body: some View {
        HStack(spacing: 8) {
            Chips(values: [false, true], selected: onlyGood, label: { $0 ? "Jen dobré" : "Všechny" },
                  action: { onlyGood = $0 })
            if let file {
                ShareLink(item: file) {
                    Label("Seznam pro DaVinci", systemImage: "list.bullet.rectangle")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Button { reporting = true } label: {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Zpráva od kamery")
        }
        .sheet(isPresented: $reporting) { CameraReportSheet(project: nil) }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .task(id: Content(clips: clips, notes: notes.all)) { file = Self.write(notes.davinciList(clips)) }
    }

    private static func write(_ list: String) -> URL? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("RawLog-seznam.csv")
        do { try list.write(to: file, atomically: true, encoding: .utf8) } catch { return nil }
        return file
    }
}
