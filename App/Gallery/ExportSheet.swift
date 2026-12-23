import Photos
import SwiftUI

/// Stav jednoho exportu.
@MainActor
final class ExportModel: ObservableObject {
    enum Phase: Equatable {
        case setup
        case running(Double)
        case done(URL)
    }

    enum Saving { case idle, running, done }

    @Published private(set) var phase = Phase.setup
    @Published private(set) var saving = Saving.idle
    @Published private(set) var clip: ClipSource?
    @Published private(set) var canvas: GalleryCanvas?
    @Published var problem: String?

    private var task: Task<Void, Never>?
    private var leftScreen = false

    func open(_ url: URL, hasLUT: Bool, time: Double?) async {
        guard clip == nil else { return }
        do {
            let clip = try await ClipSource.load(url)
            self.clip = clip
            var lut: CubeLUT?
            if hasLUT { lut = try? await GalleryLUT.load() }
            let renderer = try GalleryRenderer(lut: lut)
            let canvas = GalleryCanvas(renderer: renderer, clip: clip)
            let moment = time ?? clip.duration / 2
            canvas.time = moment
            canvas.image = try await clip.still(at: moment)
            self.canvas = canvas
        } catch {
            problem = "Klip nejde otevřít: \(error.localizedDescription)"
        }
    }

    func start(_ url: URL, options: ExportOptions) {
        guard phase == .setup else { return }
        phase = .running(0)
        saving = .idle
        leftScreen = false
        let model = self
        task = Task {
            do {
                let result = try await VideoExporter.export(url, options: options, progress: { share in
                    Task { @MainActor in model.report(share) }
                })
                model.phase = .done(result)
            } catch {
                model.phase = .setup
                if !Task.isCancelled { model.failed(error) }
            }
        }
    }

    private func failed(_ error: Error) {
        problem = leftScreen
            ? "Export se přerušil, protože aplikace nebyla na displeji. Spusť ho znovu a nech ji otevřenou."
            : "Export se nepovedl: \(error.localizedDescription)"
    }

    private func report(_ share: Double) {
        if case .running(let old) = phase, share > old { phase = .running(share) }
    }

    func cancel() { task?.cancel() }

    /// V pozadí iOS nedovolí počítat na GPU, export tam skončí chybou.
    func wentToBackground() {
        if case .running = phase { leftScreen = true }
    }

    /// Zahodí hotový soubor a vrátí se k nastavení.
    func reset() {
        guard case .done(let file) = phase, saving != .running else { return }
        ExportFolder.remove(file)
        phase = .setup
    }

    func saveToPhotos() {
        guard case .done(let file) = phase, saving == .idle else { return }
        saving = .running
        Task {
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else {
                saving = .idle
                problem = "Přístup k Fotkám není povolený. Povol ho v Nastavení iPhonu."
                return
            }
            do {
                try await ExportPhotos.add(file)
                saving = .done
            } catch {
                saving = .idle
                problem = "Do Fotek to nešlo: \(error.localizedDescription)"
            }
        }
    }
}

/// Mimo hlavní vlákno schválně: Fotky volají blok změn na svém vlastním.
private enum ExportPhotos {
    static func add(_ file: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = file.lastPathComponent
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: options)
        }
    }
}

struct ExportSheet: View {
    let url: URL
    let hasLUT: Bool
    /// Z kterého místa klipu je náhled, nil = z poloviny.
    let time: Double?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @StateObject private var model = ExportModel()
    @State private var look: GalleryLook
    @State private var shape = 0
    @State private var position = 0.5
    @State private var longSide = 0
    @State private var cube: URL?
    @AppStorage(LookStrength.key) private var strength = 1.0
    @AppStorage("exportCodec") private var codec = ExportCodec.hevc
    @State private var burnIn = false
    private let note: ClipNote

    /// První je celý obraz.
    private static let shapes: [GuideAspect?] = [nil, .scope, .flat, .wide, .square, .social, .vertical]

    init(url: URL, hasLUT: Bool, look: GalleryLook = .rec709, time: Double? = nil) {
        self.url = url
        self.hasLUT = hasLUT
        self.time = time
        note = ClipNotes.shared[url.lastPathComponent]
        _look = State(initialValue: look)
        // Anamorfot se vyváží v širokém formátu, jak je vidět v přehrávači.
        _shape = State(initialValue: note.lens?.isWide == true ? 1 : 0)
    }

    private var options: ExportOptions {
        var options = ExportOptions(look: look, aspect: Self.shapes[shape], position: position,
                                    longSide: longSide == 0 ? nil : longSide, strength: strength)
        options.codec = codec
        options.take(note)
        if burnIn { options.burnIn = BurnIn(name: url.lastPathComponent, note: note, fps: model.clip?.fps ?? 24) }
        return options
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width > geo.size.height
                let layout = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 14))
                layout {
                    preview
                        .frame(maxWidth: wide ? geo.size.width * 0.5 : .infinity,
                               maxHeight: wide ? .infinity : geo.size.height * 0.42)
                    ScrollView { controls.padding(.bottom) }
                }
                .padding(.horizontal)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Exportovat video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Zavřít") {
                        model.reset()
                        dismiss()
                    }
                    .disabled(isBusy)
                }
            }
            .alert("Export videa", isPresented: Binding(
                get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.problem ?? "")
            }
        }
        // Přejetím dolů by se omylem zahodil běžící nebo ještě neuložený export.
        .interactiveDismissDisabled(model.phase != .setup)
        .task {
            await model.open(url, hasLUT: hasLUT, time: time)
            if let clip = model.clip, clip.uprightWidth < clip.uprightHeight, note.lens?.isWide == true, shape == 1 { shape = 0 }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { model.wentToBackground() }
            if phase == .active { model.canvas?.refresh() }
        }
    }

    private var isBusy: Bool {
        if case .running = model.phase { return true }
        return model.saving == .running
    }

    private var preview: some View {
        ZStack {
            Color.black
            if let canvas = model.canvas {
                GallerySurface(canvas: canvas, look: look, grade: note.grade ?? .none, strength: strength,
                               crop: ExportFrame(clip: canvas.clip, options: options).crop, recipe: LensRecipe(note))
            } else if model.problem == nil {
                ProgressView()
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Náhled exportu")
    }

    @ViewBuilder private var controls: some View {
        if let clip = model.clip {
            let frame = ExportFrame(clip: clip, options: options)
            switch model.phase {
            case .setup: setup(clip, frame)
            case .running(let share): running(share, frame)
            case .done(let file): finished(file, frame)
            }
        }
    }

    // MARK: Nastavení

    private func setup(_ clip: ClipSource, _ frame: ExportFrame) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            group("Vzhled") {
                LookPicker(canvas: model.canvas, hasLUT: hasLUT, moment: "\(model.canvas != nil)", look: $look)
                Text(lookNote).font(.caption).foregroundStyle(.secondary)
                if let cube {
                    ShareLink(item: cube) {
                        Label("LUT pro DaVinci (.cube)", systemImage: "square.and.arrow.up").font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
            }
            group("Výřez") {
                Chips(values: Array(Self.shapes.indices), selected: shape,
                      label: { Self.shapes[$0]?.rawValue ?? "Celý obraz" }, action: { shape = $0 })
                if frame.axis != .none {
                    LabeledSlider(title: frame.axis == .horizontal ? "Vodorovně" : "Svisle",
                                  text: "\(Int((position * 100).rounded())) %", value: $position, range: 0...1)
                }
            }
            group("Rozlišení") {
                sizeChips(Self.sizes(frame))
                Text(summary(clip, frame)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            group("Formát") {
                Chips(values: ExportCodec.allCases, selected: codec, label: { $0.rawValue }, action: { codec = $0 })
                Text(codec == .hevc ? "Malý soubor, hodí se na sdílení i do střihu."
                                    : "Velký soubor pro střih a barvení na počítači.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Vypálit název a časový kód", isOn: $burnIn).font(.subheadline)
            }
            if !extras.isEmpty {
                Label(extras.joined(separator: " · "), systemImage: "checkmark.circle")
                    .font(.footnote).foregroundStyle(Color.accent)
            }
            if options.lens != nil {
                Text("Objektiv se počítá snímek po snímku v plné kvalitě, export proto trvá výrazně déle než klip.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            mainButton("Exportovat") { model.start(url, options: options) }
        }
        .task(id: "\(look.title) \(strength)") {
            cube = nil
            guard let film = look.filmLook else { return }
            // Při tažení posuvníku se počká na konečnou hodnotu.
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            let file = await Self.writeCube(film, clip.profile, strength, note.grade ?? .none)
            if !Task.isCancelled { cube = file }
        }
    }

    /// Co se do exportu přenese z přehrávače.
    private var extras: [String] {
        var list: [String] = []
        let lens = note.lens ?? .off
        if lens.depth { list.append("Hloubka ostrosti") }
        if lens.anamorphic { list.append("Anamorfot") }
        if let film = note.film, film != FilmTexture.off.rawValue { list.append("Film \(film)") }
        if note.grade != nil, look != .log { list.append("Barevné korekce") }
        if note.trimStart != nil || note.trimEnd != nil { list.append("Vybraná část") }
        return list
    }

    private func sizeChips(_ sizes: [Int]) -> some View {
        Chips(values: sizes, selected: sizes.contains(longSide) ? longSide : 0,
              label: { $0 == 0 ? "Původní" : "\($0)" }, action: { longSide = $0 })
    }

    /// Vybraný vzhled jako soubor, aby šly stejné barvy nasadit na log v DaVinci.
    private nonisolated static func writeCube(_ film: FilmLook, _ profile: LogTarget, _ strength: Double,
                                              _ grade: ClipGrade) async -> URL? {
        let share = strength < 1 ? "_\(Int((strength * 100).rounded()))" : ""
        let name = "RawLog_\(film.fileTag)\(share)\(grade.changesColor ? "_korekce" : "")_\(profile == .appleLog ? "AppleLog" : "AppleLog2").cube"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        return await Task.detached(priority: .userInitiated) {
            do { try film.cubeText(profile, strength: strength, grade: grade).write(to: file, atomically: true, encoding: .utf8) } catch { return nil }
            return file
        }.value
    }

    private var lookNote: String {
        switch look {
        case .rec709: return "Hotové barvy jako v náhledu kamery, video jde rovnou sdílet."
        case .lut: return "Barvy podle LUT, který je nahraný v nastavení."
        case .film: return "Vzhled se zapeče jen do téhle kopie, klip v aplikaci zůstane v logu."
        case .log: return "Šedý obraz pro další úpravy, se značkou logu jako originál."
        }
    }

    /// Nabízí jen velikosti menší než výřez, zvětšování by kvalitu nepřidalo.
    private static func sizes(_ frame: ExportFrame) -> [Int] {
        let long = max(frame.cropWidth, frame.cropHeight)
        return [0] + [3840, 1920].filter { $0 < long }
    }

    private func summary(_ clip: ClipSource, _ frame: ExportFrame) -> String {
        let bytes = VideoExporter.estimatedBytes(clip: clip, frame: frame, options: options)
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(frame.width) × \(frame.height) · \(codec == .hevc ? "HEVC 10bit" : codec.rawValue) · asi \(size)"
    }

    // MARK: Průběh a výsledek

    private func running(_ share: Double, _ frame: ExportFrame) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text("Exportuje se \(frame.width) × \(frame.height)")
                Spacer()
                Text("\(Int(share * 100)) %")
            }
            .font(.subheadline.monospacedDigit())
            ProgressView(value: share).accessibilityLabel("Průběh exportu")
            Text("Nech aplikaci otevřenou, v pozadí se export zastaví.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Zrušit") { model.cancel() }.buttonStyle(.bordered)
        }
        .padding(.top, 8)
    }

    private func finished(_ file: URL, _ frame: ExportFrame) -> some View {
        VStack(spacing: 14) {
            Label("Hotovo · \(frame.width) × \(frame.height) · \(Self.fileSize(file))",
                  systemImage: "checkmark.circle.fill")
                .font(.subheadline.monospacedDigit()).foregroundStyle(.green)
            switch model.saving {
            case .idle:
                mainButton("Uložit do Fotek") { model.saveToPhotos() }
            case .running:
                ProgressView("Ukládá se do Fotek").frame(minHeight: 48)
            case .done:
                Label("Ve Fotkách", systemImage: "checkmark").foregroundStyle(.green).frame(minHeight: 48)
            }
            ShareLink(item: file) {
                Label("Sdílet", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.bordered)
            Button("Změnit nastavení") { model.reset() }
                .font(.footnote)
                .disabled(model.saving == .running)
            Text("Po zavření se tenhle export z aplikace smaže. Původní klip zůstane.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    private static func fileSize(_ file: URL) -> String {
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func mainButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.black)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.accent, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
}
