import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var engine: CameraEngine
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var calibrating = LensCalibrationView.opensAtStart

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
                AnamorphicSection(settings: $engine.settings)
                Section {
                    Picker("Film", selection: $engine.settings.film) {
                        ForEach(FilmTexture.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Úsporný master", isOn: $engine.settings.grainLater)
                    if engine.settings.grainLater {
                        Text("Natočí se čistý obraz a zrno se dopočítá až v galerii při přehrávání a exportu. S HEVC na 200 Mb/s je soubor asi pětkrát menší než ProRes HQ, protože většinu místa jinak zabere zrno. Do DaVinci pak pošli export z galerie (Log), originál je bez zrna.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("Jemné odšumění", isOn: $engine.settings.denoise)
                    Toggle("Vyrovnat tmavé rohy", isOn: $engine.settings.fixCorners)
                    Button { calibrating = true } label: {
                        LabeledContent("Kalibrace objektivu", value: engine.lensFalloff == nil ? "Nezměřeno" : "Změřeno")
                    }
                    .foregroundStyle(.primary)
                } header: {
                    Text("Obraz")
                } footer: {
                    Text("8mm má nejhrubší zrno a nejměkčí kresbu, 70mm nejjemnější. Zrno vychází ze skutečného šumu senzoru a ze světla v obrazu. Profil také rozpije silná světla a zvedne černou, barvy zůstanou v logu. Zapisuje se přímo do záznamu a zpátky odstranit nejde. Rohy objektivu 1× srovná vestavěné měření, každý objektiv jde i zkalibrovat podle bílé zdi.")
                }
                Section("Při záznamu") {
                    Toggle("Nahrávat zvuk", isOn: $engine.settings.recordAudio)
                    NavigationLink { MicrophoneView(engine: engine, microphone: engine.microphone) } label: {
                        LabeledContent("Mikrofon", value: engine.settings.mic?.name ?? "Automaticky")
                    }
                    Toggle("Zamknout expozici", isOn: $engine.settings.lockExposureOnRecord)
                    Toggle("Zamknout bílou", isOn: $engine.settings.lockWhiteOnRecord)
                    Picker("Ukládat do", selection: $engine.settings.destination) {
                        ForEach(ClipDestination.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                GyroSection(settings: $engine.settings)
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
            .navigationDestination(isPresented: $calibrating) {
                LensCalibrationView(engine: engine, measuresAtOnce: LensCalibrationView.opensAtStart)
            }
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
