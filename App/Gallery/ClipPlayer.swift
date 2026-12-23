import AVFoundation
import Photos
import QuartzCore
import SwiftUI

/// Přehrávání klipu. Zvuk a čas řídí AVPlayer, obraz si bere a kreslí aplikace sama.
@MainActor
final class ClipPlayback: ObservableObject {
    @Published private(set) var canvas: GalleryCanvas?
    @Published private(set) var problem: String?
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var isPlaying = false

    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var scrubbing = false
    private var resumeAfterScrub = false
    private var seeking = false
    private var wanted: CMTime?
    /// Dorazil první snímek, jde z něj vyrobit náhledy.
    @Published private(set) var hasImage = false
    /// Kam napodobený objektiv ostří.
    @Published private(set) var readout: LensReadout?
    @Published private(set) var lensProblem: String?
    /// Vybraná část klipu, na jejím konci se přehrávání vrátí na začátek.
    var trim: ClosedRange<Double>?

    func open(_ url: URL, hasLUT: Bool) async {
        guard player == nil else { return }
        do {
            let clip = try await ClipSource.load(url)
            var lut: CubeLUT?
            if hasLUT { lut = try? await GalleryLUT.load() }
            let renderer = try GalleryRenderer(lut: lut)
            let canvas = GalleryCanvas(renderer: renderer, clip: clip)
            let output = AVPlayerItemVideoOutput(outputSettings: clip.pixelSettings)
            let item = AVPlayerItem(asset: AVURLAsset(url: url))
            item.add(output)
            let player = AVPlayer(playerItem: item)
            canvas.pull = { [weak self] in self?.nextImage() }
            canvas.isMoving = { [weak self] in self?.isPlaying ?? false }
            canvas.report = { [weak self] result in
                switch result {
                case .success(let readout):
                    if self?.readout != readout { self?.readout = readout }
                    if self?.lensProblem != nil { self?.lensProblem = nil }
                case .failure(let error):
                    self?.lensProblem = error.localizedDescription
                }
            }
            self.output = output
            self.player = player
            self.canvas = canvas
            duration = clip.duration
            if !Task.isCancelled { player.play() }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Volá se při každém překreslení displeje, proto tady zároveň běží i ukazatel času.
    private func nextImage() -> (image: CVPixelBuffer, time: Double)? {
        guard let player, let output else { return nil }
        let running = player.timeControlStatus != .paused
        if running != isPlaying { isPlaying = running }
        if !scrubbing, !seeking {
            let seconds = player.currentTime().seconds
            let now = seconds.isFinite ? min(max(seconds, 0), duration) : 0
            if abs(now - position) > 0.04 { position = now }
            if running, let trim, now >= trim.upperBound {
                player.pause()
                seek(to: trim.lowerBound)
            }
        }
        if problem == nil, let error = player.currentItem?.error { problem = error.localizedDescription }

        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        var shown = CMTime.invalid
        guard output.hasNewPixelBuffer(forItemTime: time),
              let image = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) else { return nil }
        if !hasImage {
            hasImage = true
            NSLog("RawLog prehravac: %@", ClipSource.describe(image))
            do { try ClipSource.checkColors(image) } catch { problem = error.localizedDescription }
        }
        return (image, shown.isNumeric ? shown.seconds : position)
    }

    func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
        } else {
            if position >= (trim?.upperBound ?? duration) - 0.1 { seek(to: trim?.lowerBound ?? 0) }
            player.play()
        }
    }

    func pause() { player?.pause() }

    func setScrubbing(_ on: Bool) {
        guard on != scrubbing else { return }
        scrubbing = on
        if on {
            resumeAfterScrub = isPlaying
            player?.pause()
        } else if resumeAfterScrub {
            player?.play()
        }
    }

    func seek(to seconds: Double) {
        position = seconds
        wanted = CMTime(seconds: seconds, preferredTimescale: 60000)
        guard let player, !seeking else { return }
        seeking = true
        // Dokončí se jeden skok a pak se jde rovnou na nejnovější místo, jinak by obraz za prstem zaostával.
        Task {
            while let goal = wanted {
                wanted = nil
                _ = await player.seek(to: goal, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            seeking = false
        }
    }
}

/// Co je pod obrazem otevřené.
enum PlayerTool: String, CaseIterable {
    case looks = "Vzhled"
    case grade = "Barvy"
    case lens = "Objektiv"
    case trim = "Střih"

    var icon: String {
        switch self {
        case .looks: return "camera.filters"
        case .grade: return "circle.hexagongrid"
        case .lens: return "camera.aperture"
        case .trim: return "scissors"
        }
    }
}

struct ClipPlayer: View {
    @ObservedObject var engine: CameraEngine
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @StateObject private var playback = ClipPlayback()
    @Environment(\.verticalSizeClass) private var height
    @AppStorage("galleryLook") private var lastLook = ""
    @State private var barHeight: CGFloat = 0
    @AppStorage("galleryLooksOpen") private var toolsOpen = true
    @AppStorage("galleryTool") private var tool = PlayerTool.looks
    /// Korekce, objektiv a střih. Ukládají se ke klipu po každé změně.
    @State private var note: ClipNote
    @State private var savingStill = false
    @State private var message: String?
    @State private var look: GalleryLook
    @State private var showControls = true
    /// Název vzhledu, který se na chvíli ukáže po přejetí prstem.
    @State private var announced: String?
    @State private var exporting = false
    @AppStorage(LookStrength.key) private var strength = 1.0
    @State private var comparing = false
    /// Kde v obrazu začíná vzhled při porovnání.
    @State private var split = 0.5

    init(engine: CameraEngine, url: URL) {
        self.engine = engine
        self.url = url
        _look = State(initialValue: .last(for: url, lut: engine.lutName != nil))
        _note = State(initialValue: ClipNotes.shared[url.lastPathComponent])
    }

    private var hasLUT: Bool { engine.lutName != nil }
    private var grade: Binding<ClipGrade> {
        Binding(get: { note.grade ?? .none }, set: { note.grade = $0.isNeutral ? nil : $0 })
    }
    private var lens: Binding<LensSettings> {
        Binding(get: { note.lens ?? .off }, set: { note.lens = $0 == .off ? nil : $0 })
    }
    /// Texturu jde vybírat jen u klipu natočeného načisto.
    private var film: Binding<FilmTexture>? {
        guard note.film != nil else { return nil }
        return Binding(get: { note.film.flatMap { FilmTexture(rawValue: $0) } ?? .off }, set: { note.film = $0.rawValue })
    }
    private var trim: ClosedRange<Double>? {
        guard note.trimStart != nil || note.trimEnd != nil else { return nil }
        let start = note.trimStart ?? 0
        return start...max(note.trimEnd ?? playback.duration, start)
    }
    /// S otevřeným objektivem se klepnutím ostří.
    private var picksFocus: Bool { toolsOpen && showControls && tool == .lens && lens.wrappedValue.depth }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            picture
            if let announced {
                Text(announced)
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let problem = playback.problem {
                Text("Klip nejde přehrát: \(problem)")
                    .font(.footnote).multilineTextAlignment(.center).padding(24)
            }
            if showControls || voiceOver {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                }
                .padding()
            }
        }
        .statusBarHidden(!showControls)
        .task { await playback.open(url, hasLUT: hasLUT) }
        .task(id: hideKey) {
            // Při přehrávání ovládání samo zmizí, aby nepřekáželo v obrazu.
            // S otevřenou nabídkou vzhledů zůstane, aby šlo v klidu vybírat.
            guard playback.isPlaying, showControls, !toolsOpen, !exporting else { return }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.3)) { showControls = false } }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { playback.canvas?.refresh() }
        }
        .onDisappear { playback.pause() }
        .onChange(of: note) { _, now in
            // Hvězdička a poznámka se mění i jinde, přepisuje se jen to, co patří přehrávači.
            var saved = ClipNotes.shared[url.lastPathComponent]
            saved.grade = now.grade
            saved.lens = now.lens
            saved.film = now.film
            saved.trimStart = now.trimStart
            saved.trimEnd = now.trimEnd
            ClipNotes.shared[url.lastPathComponent] = saved
            playback.trim = trim
        }
        .onChange(of: playback.duration) { _, _ in playback.trim = trim }
        .alert("Snímek", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
        .onChange(of: look) { _, now in
            lastLook = now.title
            // Klip si svůj vzhled pamatuje, ukáže se i v seznamu pro DaVinci.
            ClipNotes.shared[url.lastPathComponent].look = now.filmLook?.name
        }
        .task(id: announced) {
            guard announced != nil else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled { withAnimation { announced = nil } }
        }
        // Galerie je pod přehrávačem, její hlášení by odsud nebylo vidět.
        .alert("Uložení do Fotek", isPresented: Binding(
            get: { engine.photosError != nil }, set: { if !$0 { engine.photosError = nil } })) {
            Button("OK") {}
        } message: {
            Text(engine.photosError ?? "")
        }
        .sheet(isPresented: $exporting) {
            ExportSheet(url: url, hasLUT: hasLUT, look: look, time: playback.position)
        }
    }

    /// Každá změna spustí odpočet schování znovu.
    private var hideKey: String { "\(playback.isPlaying) \(showControls) \(toolsOpen) \(look.title)" }

    /// Při přehrávání by se náhledy měnily pořád, obnoví se proto až při zastavení nebo posunu.
    private var moment: String {
        "\(playback.hasImage) \(playback.isPlaying ? -1 : Int(playback.position * 4)) \(note.grade.hashValue)"
    }

    private func step(_ by: Int) {
        let all = GalleryLook.everything(lut: hasLUT)
        let now = all.firstIndex(of: look) ?? 0
        look = all[(now + by + all.count) % all.count]
        withAnimation { announced = look.title }
    }

    private var picture: some View {
        GeometryReader { geo in
            ZStack {
                if let canvas = playback.canvas {
                    GallerySurface(canvas: canvas, look: look, grade: grade.wrappedValue, strength: strength, split: comparing ? split : nil,
                                   crop: lens.wrappedValue.wideCrop(width: canvas.clip.uprightWidth, height: canvas.clip.uprightHeight),
                                   recipe: LensRecipe(note))
                    if picksFocus, let readout = playback.readout {
                        LensFocusMark(readout: readout, frame: imageFrame(in: geo.size))
                    }
                } else if playback.problem == nil {
                    ProgressView()
                }
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(LongPressGesture(minimumDuration: 0.45).sequenced(before: DragGesture(minimumDistance: 0))
                        .onEnded { value in
                            guard picksFocus, case .second(true, let drag) = value, let drag else { return }
                            focus(at: drag.location, in: geo.size, adding: true)
                        })
                    .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                        if picksFocus, shownFrame(in: geo.size).contains(tap.location) {
                            focus(at: tap.location, in: geo.size, adding: false)
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
                        }
                    })
                    // Přejetí do strany přepne na další nebo předchozí vzhled, i když je ovládání schované.
                    // Při porovnání se místo toho táhne hranicí mezi obrazem bez vzhledu a se vzhledem.
                    .simultaneousGesture(DragGesture(minimumDistance: comparing ? 2 : 30).onChanged { drag in
                        if comparing { split = place(drag.location.x, in: geo.size) }
                    }.onEnded { drag in
                        if comparing { return }
                        let move = drag.translation
                        if abs(move.width) > 50, abs(move.width) > abs(move.height) * 1.5 { step(move.width < 0 ? 1 : -1) }
                    })
            }
        }
        // Otevřená nabídka obraz nezakryje, posune ho nad sebe. Na šířku by na to nebylo místo.
        .padding(.bottom, toolsOpen && showControls && height != .compact ? barHeight + 40 : 0)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Kde na displeji leží obraz klipu, po stranách můžou být černé okraje.
    private func imageFrame(in size: CGSize) -> CGRect {
        let shown = shownFrame(in: size)
        guard let clip = playback.canvas?.clip,
              let crop = lens.wrappedValue.wideCrop(width: clip.uprightWidth, height: clip.uprightHeight) else { return shown }
        let scale = shown.width / crop.width
        return CGRect(x: shown.minX - crop.minX * scale, y: shown.minY - crop.minY * scale,
                      width: CGFloat(clip.uprightWidth) * scale, height: CGFloat(clip.uprightHeight) * scale)
    }

    /// Viditelná část obrazu, v širokém formátu je nižší než celý snímek.
    private func shownFrame(in size: CGSize) -> CGRect {
        guard let clip = playback.canvas?.clip, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let crop = lens.wrappedValue.wideCrop(width: clip.uprightWidth, height: clip.uprightHeight)
        let shape = (crop?.width ?? CGFloat(clip.uprightWidth)) / max(crop?.height ?? CGFloat(clip.uprightHeight), 1)
        let width = min(size.width, size.height * shape), height = width / max(shape, 0.01)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// Vodorovné místo prstu jako podíl šířky obrazu.
    private func place(_ x: CGFloat, in size: CGSize) -> Double {
        let frame = imageFrame(in: size)
        guard frame.width > 0 else { return split }
        return Double(min(max((x - frame.minX) / frame.width, 0.02), 0.98))
    }

    /// Ostří na místo pod prstem. Když je tam obličej, bude ho ostření sledovat.
    private func focus(at point: CGPoint, in size: CGSize, adding: Bool) {
        let frame = imageFrame(in: size)
        guard frame.width > 0, frame.height > 0, shownFrame(in: size).contains(point) else { return }
        let x = (point.x - frame.minX) / frame.width, y = (point.y - frame.minY) / frame.height
        let faces = playback.readout?.faces ?? []
        let onFace = faces.contains { $0.insetBy(dx: -$0.width * 0.25, dy: -$0.height * 0.35).contains(CGPoint(x: x, y: y)) }
        let now = playback.position
        var settings = lens.wrappedValue
        var key = FocusKey(time: now, x: Double(x), y: Double(y), face: onFace)
        if adding {
            settings.setFocus(key)
        } else {
            // Klepnutí přesune ostření, které tu platí, nové nepřidává.
            let current = settings.focus(at: now).to
            key.time = current.time
            key.pull = current.pull
            settings.keys = settings.focus.map { $0.time == current.time ? key : $0 }
        }
        lens.wrappedValue = settings
        if adding { withAnimation { announced = "Přeostření v \(Self.clock(now))" } }
    }

    /// Uloží zobrazený snímek do Fotek i s barvami, v plné velikosti klipu.
    private func saveStill() {
        guard let canvas = playback.canvas, !savingStill else { return }
        playback.pause()
        savingStill = true
        Task {
            defer { savingStill = false }
            do {
                let frame = try await canvas.fullFrame()
                let clip = canvas.clip
                let crop = lens.wrappedValue.wideCrop(width: clip.uprightWidth, height: clip.uprightHeight)
                guard let picture = canvas.renderer.thumbnail(frame, clip: clip, look: look, grade: grade.wrappedValue,
                                                              strength: strength, width: clip.uprightWidth, height: crop.map { Int($0.height) } ?? clip.uprightHeight)
                else { throw SimpleError("Snímek nejde vykreslit") }
                try await StillPhotos.save(picture)
                withAnimation { announced = "Snímek je ve Fotkách" }
            } catch {
                message = "Snímek se neuložil: \(error.localizedDescription)"
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                playback.pause()
                exporting = true
            } label: {
                Label("Exportovat video", systemImage: "film")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(Color.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(playback.canvas == nil)
            Spacer()
            Button { saveStill() } label: {
                Group {
                    if savingStill { ProgressView() } else { Image(systemName: "photo.badge.arrow.down").font(.headline) }
                }
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.6), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(playback.canvas == nil || savingStill)
            .accessibilityLabel("Uložit snímek do Fotek")
            SaveButton(engine: engine, url: url)
                .background(.black.opacity(0.6), in: Circle())
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.6), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zavřít")
        }
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            if toolsOpen { openTool }
            if height != .compact { toolButtons }
            HStack(spacing: 12) {
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playback.isPlaying ? "Pozastavit" : "Přehrát")
                Text(Self.clock(playback.position))
                timeline
                Text(Self.clock(playback.duration))
                if height == .compact { toolButtons }
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
        }
        .padding(10)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .disabled(playback.canvas == nil)
    }

    @ViewBuilder private var openTool: some View {
        switch tool {
        case .looks:
            LookPicker(canvas: playback.canvas, hasLUT: hasLUT, moment: moment, look: $look, compare: $comparing)
        case .grade:
            tall { GradePanel(grade: grade, look: look) { look = .film($0) } }
        case .lens:
            tall {
                LensPanel(lens: lens, film: film, time: playback.position, readout: playback.readout,
                          problem: playback.lensProblem)
            }
        case .trim:
            TrimPanel(start: $note.trimStart, end: $note.trimEnd, position: playback.position, duration: playback.duration,
                      seek: { playback.seek(to: $0) })
        }
    }

    /// Delší nabídka se posouvá, aby nezakryla celý obraz.
    private func tall<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { content().frame(maxWidth: .infinity, alignment: .leading) }
            .frame(maxHeight: height == .compact ? 130 : 250)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func isUsed(_ item: PlayerTool) -> Bool {
        switch item {
        case .looks: return false
        case .grade: return note.grade != nil
        case .lens: return lens.wrappedValue.isNeeded
        case .trim: return trim != nil
        }
    }

    private var toolButtons: some View {
        HStack(spacing: height == .compact ? 0 : 8) {
            ForEach(PlayerTool.allCases, id: \.self) { item in
                let open = toolsOpen && tool == item
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        if open { toolsOpen = false } else {
                            tool = item
                            toolsOpen = true
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon).font(.system(size: 18, weight: .medium))
                            .overlay(alignment: .topTrailing) {
                                if isUsed(item) { Circle().fill(Color.accent).frame(width: 7, height: 7).offset(x: 6, y: -3) }
                            }
                        if height != .compact { Text(item.rawValue).font(.system(size: 11, weight: .semibold)) }
                    }
                    .foregroundStyle(open ? Color.accent : Color.white)
                    .frame(maxWidth: height == .compact ? 44 : .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Skrýt \(item.rawValue.lowercased())" : item.rawValue)
            }
        }
    }

    private var timeline: some View {
        let place = Binding<Double>(get: { min(playback.position, playback.duration) },
                                    set: { playback.seek(to: $0) })
        return Slider(value: place, in: 0...max(playback.duration, 0.01),
                      onEditingChanged: { playback.setScrubbing($0) })
            .accessibilityLabel("Pozice v klipu")
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// Mimo hlavní vlákno schválně: Fotky volají blok změn na svém vlastním.
private enum StillPhotos {
    static func save(_ picture: CGImage) async throws {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            throw SimpleError("Přístup k Fotkám není povolený. Povol ho v Nastavení iPhonu.")
        }
        guard let data = UIImage(cgImage: picture).pngData() else { throw SimpleError("Obrázek nejde uložit") }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }
}
