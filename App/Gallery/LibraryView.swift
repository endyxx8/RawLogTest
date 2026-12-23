import AVFoundation
import SwiftUI

struct LibraryView: View {
    @ObservedObject var engine: CameraEngine
    @Environment(\.dismiss) private var dismiss
    @State private var playing: PlayableClip?
    @State private var exporting: PlayableClip?
    @State private var deleting: URL?
    @State private var describing: PlayableClip?
    @State private var inspecting: PlayableClip?
    @State private var onlyGood = false
    @State private var dailies = false
    @ObservedObject var notes = ClipNotes.shared

    private var shown: [URL] {
        onlyGood ? engine.clips.filter { notes[$0.lastPathComponent].rating == .good } : engine.clips
    }

    var body: some View {
        NavigationStack {
            Group {
                if engine.clips.isEmpty {
                    ContentUnavailableView {
                        Label("Žádné klipy v aplikaci", systemImage: "film.stack")
                    } description: {
                        Text(engine.settings.destination == .photos
                             ? "Klipy se ukládají rovnou do Fotek."
                             : "Natočené klipy se objeví tady. Odsud je uložíš do Fotek.")
                    }
                } else if shown.isEmpty {
                    ContentUnavailableView("Žádný klip nemá hvězdičku", systemImage: "star")
                } else {
                    List(shown, id: \.self) { url in
                        HStack(spacing: 4) {
                            Button { playing = PlayableClip(url: url) } label: {
                                ClipRow(url: url, note: notes[url.lastPathComponent])
                            }
                                .buttonStyle(.plain)
                            StarButton(name: url.lastPathComponent)
                            SaveButton(engine: engine, url: url)
                        }
                            .swipeActions {
                                Button("Smazat", role: .destructive) { deleting = url }
                                ShareLink(items: engine.files(of: url)).tint(.blue)
                            }
                            .swipeActions(edge: .leading) {
                                Button("Poznámka") { describing = PlayableClip(url: url) }.tint(.orange)
                                Button("Údaje") { inspecting = PlayableClip(url: url) }.tint(.gray)
                            }
                            .contextMenu {
                                Button("Hodnocení a poznámka", systemImage: "square.and.pencil") {
                                    describing = PlayableClip(url: url)
                                }
                                Button("Údaje o kameře", systemImage: "camera.badge.ellipsis") {
                                    inspecting = PlayableClip(url: url)
                                }
                                Button("Exportovat video", systemImage: "film") {
                                    exporting = PlayableClip(url: url)
                                }
                                if !engine.savedClips.contains(url.lastPathComponent) {
                                    Button("Uložit do Fotek", systemImage: "square.and.arrow.down") {
                                        engine.saveToPhotos([url])
                                    }
                                }
                                ShareLink(items: engine.files(of: url))
                                Button("Smazat", systemImage: "trash", role: .destructive) { deleting = url }
                            }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !engine.clips.isEmpty || !notes.all.isEmpty {
                    ClipListBar(onlyGood: $onlyGood, clips: engine.clips)
                }
            }
            .navigationTitle("Klipy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    let unsaved = engine.clips.filter { !engine.savedClips.contains($0.lastPathComponent) }
                    if engine.clips.count > 1 {
                        Menu {
                            if unsaved.count > 1 {
                                Button("Uložit vše do Fotek", systemImage: "square.and.arrow.down") { engine.saveToPhotos(unsaved) }
                            }
                            Button("Denní práce", systemImage: "film.stack") { dailies = true }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Hromadné akce")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Hotovo") { dismiss() } }
            }
            .fullScreenCover(item: $playing) { ClipPlayer(engine: engine, url: $0.url) }
            .sheet(isPresented: $dailies) { DailiesSheet(clips: engine.clips, hasLUT: engine.lutName != nil) }
            .sheet(item: $describing) { ClipNoteSheet(name: $0.url.lastPathComponent) }
            .sheet(item: $inspecting) { CameraFactsSheet(name: $0.url.lastPathComponent) }
            .sheet(item: $exporting) { ExportSheet(url: $0.url, hasLUT: engine.lutName != nil,
                                                                look: .last(for: $0.url, lut: engine.lutName != nil)) }
            .onAppear {
                // Dokud není otevřený přehrávač ani export, jde zbytky po minulých exportech bezpečně smazat.
                if playing == nil, exporting == nil { ExportFolder.clean() }
            }
            #if targetEnvironment(simulator)
            .task {
                let name = DemoScript.name ?? ""
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let clip = engine.clips.first.map({ PlayableClip(url: $0) }) else { return }
                if name.hasSuffix("player") { playing = clip }
                if name.hasSuffix("exportsheet") { exporting = clip }
            }
            #endif
            .alert("Uložení do Fotek", isPresented: Binding(
                get: { engine.photosError != nil && playing == nil }, set: { if !$0 { engine.photosError = nil } })) {
                Button("OK") {}
            } message: {
                Text(engine.photosError ?? "")
            }
            .confirmationDialog("Smazat klip? Nejde to vrátit.", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Smazat", role: .destructive) {
                    if let deleting { engine.delete(deleting) }
                    deleting = nil
                }
            }
        }
    }
}

/// Tlačítko, které ukazuje i stav: uložit, ukládá se, uloženo. Je to jen ikona,
/// aby na úzkém displeji zbylo místo na údaje o klipu.
struct SaveButton: View {
    @ObservedObject var engine: CameraEngine
    let url: URL

    var body: some View {
        if engine.savingClips.contains(url.lastPathComponent) {
            ProgressView()
                .frame(width: 44, height: 44)
                .accessibilityLabel("Ukládá se do Fotek")
        } else if engine.savedClips.contains(url.lastPathComponent) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .frame(width: 44, height: 44)
                .accessibilityLabel("Ve Fotkách")
        } else {
            Button { engine.saveToPhotos([url]) } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.title3)
                    .foregroundStyle(Color.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Uložit do Fotek")
        }
    }
}

private struct PlayableClip: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ClipRow: View {
    let url: URL
    let note: ClipNote
    @State private var image: UIImage?
    @State private var detail = ""
    @State private var curve = " "
    @State private var format = " "

    /// Z názvu RawLog_2026-12-20_01-34-07_AppleLog2 udělá 20. 12. 01:34:07.
    private var title: String {
        let name = url.deletingPathExtension().lastPathComponent
        guard let p = ClipName.time(name), p.count == 6, let month = Int(p[1]), let day = Int(p[2]) else { return name }
        return "\(day). \(month). \(p[3]):\(p[4]):\(p[5])"
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.tile
                if let image { Image(uiImage: image).resizable().scaledToFit() }
            }
            .frame(width: 84, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                if let slate = note.slateText {
                    Text(slate).font(.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
                // Údaje o záznamu se raději zalomí, než aby se uřízly.
                Text(curve).font(.caption.weight(.semibold)).foregroundStyle(Color.accent)
                Text(format).font(.caption).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if note.rating == .bad { Text("Špatný záběr").font(.caption).foregroundStyle(.red) }
                if let words = note.note { Text(words).font(.caption).italic().lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .task {
            let asset = AVURLAsset(url: url)
            if let info = await ClipInfo.read(asset) {
                curve = info.curve
                format = "\(info.codec) · \(info.size)"
            } else {
                curve = "Soubor nejde přečíst"
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 300, height: 300)
            if let frame = try? await generator.image(at: .zero).image { image = UIImage(cgImage: frame) }
            let seconds = (try? await asset.load(.duration).seconds) ?? 0
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            detail = String(format: "%d:%02d · ", Int(seconds) / 60, Int(seconds) % 60)
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }
}
