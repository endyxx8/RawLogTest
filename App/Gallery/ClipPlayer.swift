import AVFoundation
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
    private func nextImage() -> CVPixelBuffer? {
        guard let player, let output else { return nil }
        let running = player.timeControlStatus != .paused
        if running != isPlaying { isPlaying = running }
        if !scrubbing, !seeking {
            let seconds = player.currentTime().seconds
            let now = seconds.isFinite ? min(max(seconds, 0), duration) : 0
            if abs(now - position) > 0.04 { position = now }
        }
        if problem == nil, let error = player.currentItem?.error { problem = error.localizedDescription }

        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let image = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        if !hasImage {
            hasImage = true
            NSLog("RawLog prehravac: %@", ClipSource.describe(image))
            do { try ClipSource.checkColors(image) } catch { problem = error.localizedDescription }
        }
        return image
    }

    func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
        } else {
            if position >= duration - 0.1 { seek(to: 0) }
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

struct ClipPlayer: View {
    @ObservedObject var engine: CameraEngine
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @StateObject private var playback = ClipPlayback()
    @Environment(\.verticalSizeClass) private var height
    @AppStorage("galleryLook") private var lastLook = ""
    @AppStorage("galleryLooksOpen") private var looksOpen = true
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
    }

    private var hasLUT: Bool { engine.lutName != nil }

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
                }
                .padding()
            }
        }
        .statusBarHidden(!showControls)
        .task { await playback.open(url, hasLUT: hasLUT) }
        .task(id: hideKey) {
            // Při přehrávání ovládání samo zmizí, aby nepřekáželo v obrazu.
            // S otevřenou nabídkou vzhledů zůstane, aby šlo v klidu vybírat.
            guard playback.isPlaying, showControls, !looksOpen, !exporting else { return }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.3)) { showControls = false } }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { playback.canvas?.refresh() }
        }
        .onDisappear { playback.pause() }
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
    private var hideKey: String { "\(playback.isPlaying) \(showControls) \(looksOpen) \(look.title)" }

    /// Při přehrávání by se náhledy měnily pořád, obnoví se proto až při zastavení nebo posunu.
    private var moment: String {
        "\(playback.hasImage) \(playback.isPlaying ? -1 : Int(playback.position * 4))"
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
                    GallerySurface(canvas: canvas, look: look, strength: strength, split: comparing ? split : nil)
                } else if playback.problem == nil {
                    ProgressView()
                }
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() } }
                    // Přejetí do strany přepne na další nebo předchozí vzhled, i když je ovládání schované.
                    // Při porovnání se místo toho táhne hranicí mezi obrazem bez vzhledu a se vzhledem.
                    .gesture(DragGesture(minimumDistance: comparing ? 2 : 30).onChanged { drag in
                        if comparing { split = place(drag.location.x, in: geo.size) }
                    }.onEnded { drag in
                        if comparing { return }
                        let move = drag.translation
                        if abs(move.width) > 50, abs(move.width) > abs(move.height) * 1.5 { step(move.width < 0 ? 1 : -1) }
                    })
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Vodorovné místo prstu jako podíl šířky obrazu, po stranách můžou být černé okraje.
    private func place(_ x: CGFloat, in size: CGSize) -> Double {
        guard let clip = playback.canvas?.clip, size.height > 0 else { return split }
        let shape = CGFloat(clip.uprightWidth) / CGFloat(max(clip.uprightHeight, 1))
        let width = min(size.width, size.height * shape)
        guard width > 0 else { return split }
        return Double(min(max((x - (size.width - width) / 2) / width, 0.02), 0.98))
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
            if looksOpen {
                LookPicker(canvas: playback.canvas, hasLUT: hasLUT, moment: moment, look: $look,
                           compare: $comparing)
            }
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
                Button { withAnimation(.easeOut(duration: 0.2)) { looksOpen.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "camera.filters").font(.title3)
                        if height == .compact { Text(look.title).lineLimit(1) }
                    }
                    .foregroundStyle(looksOpen ? Color.accent : Color.white)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(looksOpen ? "Skrýt vzhledy" : "Zobrazit vzhledy")
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
        }
        .padding(10)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .disabled(playback.canvas == nil)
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
