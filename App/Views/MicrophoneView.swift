import SwiftUI

/// Výběr mikrofonu a hlasitosti nahrávání. Otevírá se z Nastavení, při záznamu dostupné není.
struct MicrophoneView: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject var microphone: Microphone

    var body: some View {
        Form {
            Section {
                row("Automaticky", detail: "Vybere iPhone", on: engine.settings.mic == nil) { engine.settings.mic = nil }
                ForEach(microphone.state.options) { option in
                    row(option.title, detail: option.detail, on: option.id == selected) {
                        engine.settings.mic = option.choice
                    }
                }
                if let missing {
                    row(missing.name, detail: "Odpojený, po připojení se zase použije", on: true) {}
                }
                Toggle("Nabízet Bluetooth", isOn: $engine.settings.micBluetooth)
            } header: {
                Text("Vstup")
            } footer: {
                Text("Výběr zůstane uložený i po odpojení. Během záznamu se vstup nemění. Bluetooth mikrofony mívají kvalitu telefonního hovoru.")
            }
            Section {
                LabeledContent("Teď nahrává", value: microphone.state.name.isEmpty ? "–" : microphone.state.name)
                LabeledContent("Úroveň") { AudioMeter(level: engine.audioLevel, clipped: engine.audioClipped) }
                if microphone.state.canSetGain {
                    LabeledSlider(title: "Citlivost", text: "\(Int((gain.wrappedValue * 100).rounded())) %",
                                  value: gain, range: 0...1)
                }
            } header: {
                Text("Hlasitost")
            } footer: {
                Text(microphone.state.canSetGain
                     ? "Nastav ji tak, aby nejhlasitější místa nesvítila červeně."
                     : "Tenhle mikrofon nedovoluje měnit citlivost z aplikace.")
            }
        }
        .navigationTitle("Mikrofon")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { engine.refreshMicrophone() }
    }

    private func row(_ title: String, detail: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.white)
                    Text(detail).font(.footnote).foregroundStyle(Color(white: 0.65))
                }
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Color.accent) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    /// Řádek, který odpovídá uložené volbě. Stejný mikrofon může mít po připojení jiné uid.
    private var selected: String? {
        guard let choice = engine.settings.mic else { return nil }
        let options = microphone.state.options.filter { $0.choice.source == choice.source }
        let exact = options.first { $0.choice.uid == choice.uid }
        return (exact ?? options.first { $0.choice.port == choice.port && $0.choice.name == choice.name })?.id
    }

    private var missing: MicChoice? { selected == nil ? engine.settings.mic : nil }

    /// Citlivost se pamatuje pro každý mikrofon zvlášť.
    private var gain: Binding<Double> {
        let uid = microphone.state.uid
        return Binding(get: { Double(engine.settings.micGains[uid] ?? microphone.state.gain) },
                       set: { engine.settings.micGains[uid] = Float($0) })
    }
}
