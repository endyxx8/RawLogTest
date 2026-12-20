import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var engine: CameraEngine
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Formát") {
                    Picker("Záznam", selection: $engine.settings.profile) {
                        ForEach(LogTarget.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Rozlišení", selection: $engine.settings.frame) {
                        ForEach(FrameSize.allCases) { Text(label($0)).tag($0) }
                    }
                    Picker("Snímky za sekundu", selection: $engine.settings.rate) {
                        ForEach(FrameRate.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Kodek", selection: $engine.settings.codec) {
                        ForEach(engine.codecs) { Text($0.rawValue).tag($0) }
                    }
                    if engine.settings.codec == .hevc {
                        Picker("Datový tok", selection: $engine.settings.megabits) {
                            ForEach(ClipCodec.hevcRates, id: \.self) { Text("\($0) Mb/s").tag($0) }
                        }
                    }
                    if !LogTags.canTag(engine.settings.profile) {
                        Text("Značku Apple Log 2 umí do souboru zapsat až iOS 26. Ve střihovém programu nastav barevný prostor klipu ručně.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Při záznamu") {
                    Toggle("Nahrávat zvuk", isOn: $engine.settings.recordAudio)
                    Toggle("Zamknout expozici", isOn: $engine.settings.lockExposureOnRecord)
                    Toggle("Zamknout bílou", isOn: $engine.settings.lockWhiteOnRecord)
                    Picker("Ukládat do", selection: $engine.settings.destination) {
                        ForEach(ClipDestination.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section {
                    Button(engine.lutName == nil ? "Nahrát LUT (.cube)" : "Vyměnit LUT: \(engine.lutName ?? "")") {
                        importing = true
                    }
                } header: {
                    Text("LUT pro náhled")
                } footer: {
                    Text("LUT se ukazuje jen v náhledu, do záznamu se nezapíše.")
                }
                Section {
                    LabeledContent("Změřená rychlost RAW",
                                   value: engine.measuredFPS > 0 ? String(format: "%.1f/s", engine.measuredFPS) : "–")
                    Button("Změřit znovu") {
                        dismiss()
                        engine.calibrate()
                    }
                    NavigationLink("Diagnostika") { DiagnosticsView(engine: engine) }
                } header: {
                    Text("Výkon")
                }
            }
            .navigationTitle("Nastavení")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Hotovo") { dismiss() } }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data]) { result in
                if case .success(let url) = result { engine.importLUT(url) }
            }
        }
    }

    private func label(_ frame: FrameSize) -> String {
        let size = frame.dimensions(rawWidth: engine.rawSize.width, rawHeight: engine.rawSize.height)
        return "\(frame.rawValue) (\(size.width) × \(size.height))"
    }
}

struct DiagnosticsView: View {
    @ObservedObject var engine: CameraEngine

    var body: some View {
        ScrollView {
            Text(engine.report.joined(separator: "\n"))
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Diagnostika")
        .toolbar { ShareLink(item: engine.reportURL) }
    }
}

struct LibraryView: View {
    @ObservedObject var engine: CameraEngine
    @Environment(\.dismiss) private var dismiss
    @State private var playing: PlayableClip?
    @State private var deleting: URL?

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
                } else {
                    List(engine.clips, id: \.self) { url in
                        HStack {
                            Button { playing = PlayableClip(url: url) } label: { ClipRow(url: url) }
                                .buttonStyle(.plain)
                            Spacer()
                            SaveButton(engine: engine, url: url)
                        }
                            .swipeActions {
                                Button("Smazat", role: .destructive) { deleting = url }
                                ShareLink(item: url).tint(.blue)
                            }
                            .contextMenu {
                                ShareLink(item: url)
                                Button("Smazat", systemImage: "trash", role: .destructive) { deleting = url }
                            }
                    }
                }
            }
            .navigationTitle("Klipy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    let unsaved = engine.clips.filter { !engine.savedClips.contains($0.lastPathComponent) }
                    if unsaved.count > 1 { Button("Uložit vše do Fotek") { engine.saveToPhotos(unsaved) } }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Hotovo") { dismiss() } }
            }
            .fullScreenCover(item: $playing) { ClipPlayer(engine: engine, url: $0.url) }
            .alert("Uložení do Fotek", isPresented: Binding(
                get: { engine.photosError != nil }, set: { if !$0 { engine.photosError = nil } })) {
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

/// Tlačítko, které ukazuje i stav: uložit, ukládá se, uloženo.
private struct SaveButton: View {
    @ObservedObject var engine: CameraEngine
    let url: URL

    var body: some View {
        if engine.savingClips.contains(url.lastPathComponent) {
            ProgressView().frame(minWidth: 44)
        } else if engine.savedClips.contains(url.lastPathComponent) {
            Label("Ve Fotkách", systemImage: "checkmark").font(.footnote).foregroundStyle(.green)
        } else {
            Button("Uložit do Fotek") { engine.saveToPhotos([url]) }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
        }
    }
}

private struct PlayableClip: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ClipRow: View {
    let url: URL
    @State private var image: UIImage?
    @State private var detail = ""
    @State private var format = " "

    /// Z názvu RawLog_2026-12-20_01-34-07_AppleLog2 udělá 20. 12. 01:34:07.
    private var title: String {
        let name = url.deletingPathExtension().lastPathComponent
        let p = name.split(whereSeparator: { "_-".contains($0) }).map(String.init)
        guard p.count >= 7, let month = Int(p[2]), let day = Int(p[3]) else { return name }
        return "\(day). \(month). \(p[4]):\(p[5]):\(p[6])"
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.tile
                if let image { Image(uiImage: image).resizable().scaledToFit() }
            }
            .frame(width: 96, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                Text(format).font(.caption).foregroundStyle(Color.accent).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .task {
            let asset = AVURLAsset(url: url)
            format = await ClipInfo.line(asset) ?? "Soubor nejde přečíst"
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

private struct ClipPlayer: View {
    @ObservedObject var engine: CameraEngine
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 12) {
                    SaveButton(engine: engine, url: url)
                        .padding(6)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).padding(12)
                            .background(.black.opacity(0.6), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Zavřít")
                }
                .padding()
            }
            .onAppear {
                player = AVPlayer(url: url)
                player?.play()
            }
            .onDisappear { player?.pause() }
    }
}
