import SwiftUI

/// Hromadný export denních prací: každý klip se svým vzhledem, korekcemi, objektivem a střihem.
@MainActor
final class DailiesModel: ObservableObject {
    enum Phase: Equatable { case setup, running(Int, Double), done }

    @Published private(set) var phase = Phase.setup
    @Published private(set) var files: [URL] = []
    @Published private(set) var problems: [String] = []
    private var task: Task<Void, Never>?

    struct Setup {
        var hasLUT = false
        var longSide = 1920
        var burnIn = true
        var lens = true
        var strength = 1.0
    }

    func start(_ clips: [URL], setup: Setup) {
        guard phase == .setup, !clips.isEmpty else { return }
        files = []
        problems = []
        phase = .running(0, 0)
        let model = self
        task = Task {
            for (i, url) in clips.enumerated() {
                if Task.isCancelled { break }
                model.phase = .running(i, 0)
                do {
                    let note = ClipNotes.shared[url.lastPathComponent]
                    var options = ExportOptions(look: .last(for: url, lut: setup.hasLUT), longSide: setup.longSide,
                                                strength: setup.strength)
                    // Šedý log se na denní práce nehodí.
                    if options.look == .log { options.look = .rec709 }
                    options.take(note)
                    if !setup.lens {
                        options.lens = nil
                    } else if note.lens?.isWide == true {
                        let clip = try await ClipSource.load(url)
                        if clip.uprightWidth > clip.uprightHeight { options.aspect = .scope }
                    }
                    if setup.burnIn {
                        let clip = try await ClipSource.load(url)
                        options.burnIn = BurnIn(name: url.lastPathComponent, note: note, fps: clip.fps)
                    }
                    let file = try await VideoExporter.export(url, options: options, progress: { share in
                        Task { @MainActor in
                            if case .running(let now, let old) = model.phase, now == i, share > old { model.phase = .running(i, share) }
                        }
                    })
                    model.files.append(file)
                } catch {
                    if !Task.isCancelled { model.problems.append("\(url.lastPathComponent): \(error.localizedDescription)") }
                }
            }
            model.phase = Task.isCancelled && model.files.isEmpty ? .setup : .done
        }
    }

    func cancel() { task?.cancel() }

    func clean() {
        files.forEach { ExportFolder.remove($0) }
        files = []
    }
}

struct DailiesSheet: View {
    let clips: [URL]
    let hasLUT: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var notes = ClipNotes.shared
    @StateObject private var model = DailiesModel()
    @State private var picked: Set<URL> = []
    @State private var size = 1920
    @State private var burnIn = true
    @State private var lens = false
    @AppStorage(LookStrength.key) private var strength = 1.0

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .setup: setup
                case .running(let index, let share): running(index, share)
                case .done: finished
                }
            }
            .navigationTitle("Denní práce")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Zavřít") {
                        model.clean()
                        dismiss()
                    }
                    .disabled(isRunning)
                }
            }
        }
        .interactiveDismissDisabled(model.phase != .setup)
        .onAppear {
            guard picked.isEmpty else { return }
            let good = clips.filter { notes[$0.lastPathComponent].rating == .good }
            picked = Set(good.isEmpty ? clips.filter { notes[$0.lastPathComponent].rating != .bad } : good)
        }
    }

    private var isRunning: Bool {
        if case .running = model.phase { return true }
        return false
    }

    private var setup: some View {
        List {
            Section {
                Picker("Velikost", selection: $size) {
                    Text("Full HD").tag(1920)
                    Text("4K").tag(3840)
                }
                Toggle("Vypálit název a časový kód", isOn: $burnIn)
                Toggle("Počítat objektiv (pomalé)", isOn: $lens)
            } footer: {
                Text("Každý klip se vyexportuje se svým vzhledem, korekcemi a střihem jako HEVC.")
            }
            Section("Klipy (\(picked.count))") {
                ForEach(clips, id: \.self) { url in
                    let note = notes[url.lastPathComponent]
                    Button {
                        if picked.contains(url) { picked.remove(url) } else { picked.insert(url) }
                    } label: {
                        HStack {
                            Image(systemName: picked.contains(url) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(picked.contains(url) ? Color.accent : Color.secondary)
                            VStack(alignment: .leading) {
                                Text(url.deletingPathExtension().lastPathComponent).font(.subheadline).lineLimit(1)
                                if let slate = note.slateText { Text(slate).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if note.rating == .good { Image(systemName: "star.fill").foregroundStyle(Color.accent) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                model.start(clips.filter { picked.contains($0) },
                            setup: .init(hasLUT: hasLUT, longSide: size, burnIn: burnIn, lens: lens, strength: strength))
            } label: {
                Text("Exportovat \(picked.count)").font(.headline).foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(picked.isEmpty)
            .padding()
        }
    }

    private func running(_ index: Int, _ share: Double) -> some View {
        VStack(spacing: 14) {
            Text("Klip \(index + 1) z \(picked.count)").font(.headline.monospacedDigit())
            ProgressView(value: (Double(index) + share) / Double(max(picked.count, 1)))
            Text("Nech aplikaci otevřenou, v pozadí se export zastaví.").font(.caption).foregroundStyle(.secondary)
            Button("Zrušit") { model.cancel() }.buttonStyle(.bordered)
        }
        .padding()
    }

    private var finished: some View {
        VStack(spacing: 14) {
            Label("Hotovo, souborů: \(model.files.count)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            if !model.files.isEmpty {
                ShareLink(items: model.files) {
                    Label("Uložit nebo poslat", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
            }
            ForEach(model.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
            Text("Po zavření se tyhle exporty z aplikace smažou.").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }
}
