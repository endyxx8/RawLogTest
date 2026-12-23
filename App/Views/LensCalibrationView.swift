import SwiftUI

/// Kalibrace ztmavení rohů pro objektiv, který je právě nasazený.
struct LensCalibrationView: View {
    @ObservedObject var engine: CameraEngine
    /// Ukázka v simulátoru měří hned po otevření.
    var measuresAtOnce = false
    @State private var result: FalloffResult?

    /// Ukázka v simulátoru otevře kalibraci rovnou z nastavení.
    static var opensAtStart: Bool {
        #if targetEnvironment(simulator)
        return DemoScript.name?.hasSuffix("calibration") ?? false
        #else
        return false
        #endif
    }

    var body: some View {
        Form {
            Section {
                Text("Namiř telefon na rovnou bílou zeď nebo velký papír tak, aby plocha vyplnila celý obraz.")
                Text("Světlo ať na ni dopadá rovnoměrně, bez stínu a odlesku. Na ostrosti nezáleží.")
                Text("Drž telefon kolmo a v klidu. Měření trvá asi dvě vteřiny.")
            } header: {
                Text("Postup")
            }
            Section {
                LabeledContent("Objektiv", value: engine.lens?.label ?? "Ukázka")
                LabeledContent("Teď platí", value: state)
                Button(engine.calibratingLens ? "Měřím…" : "Změřit") { Task { await measure() } }
                    .disabled(engine.calibratingLens || engine.isRecording || engine.phase != .ready)
            }
            if let result { ResultSection(result: result) }
            if engine.lensFalloff != nil {
                Section {
                    Button("Smazat kalibraci", role: .destructive) {
                        engine.resetLensFalloff()
                        result = nil
                    }
                } footer: {
                    Text(engine.cornersKnown
                         ? "Hlavní objektiv se pak vrátí k vestavěnému měření."
                         : "Tenhle objektiv pak rohy srovnávat nebude.")
                }
            }
        }
        .navigationTitle("Kalibrace objektivu")
        .task {
            guard measuresAtOnce else { return }
            // Kamera v ukázce chvíli startuje a první snímky se teprve vyvolávají.
            for _ in 0..<60 where engine.phase != .ready {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await measure()
        }
    }

    private var state: String {
        if let falloff = engine.lensFalloff {
            return "Vlastní, " + falloff.date.formatted(date: .numeric, time: .shortened)
        }
        return engine.cornersKnown ? "Vestavěné měření" : "Bez kalibrace"
    }

    @MainActor private func measure() async {
        guard let fresh = await engine.calibrateLens() else { return }
        withAnimation { result = fresh }
    }
}

private struct ResultSection: View {
    let result: FalloffResult

    var body: some View {
        Section {
            if let problem = result.problem {
                Text(problem).foregroundStyle(.orange)
            } else {
                LabeledContent("Ztmavení rohů", value: "\(ev(-result.cornerBefore)) → \(ev(-result.cornerAfter))")
                LabeledContent("Červená v rozích", value: "\(ev(result.colorBefore.x)) → \(ev(result.colorAfter.x))")
                LabeledContent("Modrá v rozích", value: "\(ev(result.colorBefore.y)) → \(ev(result.colorAfter.y))")
                if let falloff = result.falloff {
                    let shift = (falloff.center.x * falloff.center.x + falloff.center.y * falloff.center.y).squareRoot()
                    LabeledContent("Osa objektivu", value: shift < 0.005 ? "uprostřed" : percent(shift) + " mimo střed")
                }
                LabeledContent("Nerovnost plochy", value: ev(result.roughness, sign: false))
            }
        } header: {
            Text("Výsledek")
        } footer: {
            if result.problem == nil {
                Text("Hodnoty jsou proti středu obrazu, před opravou a po ní. Kalibrace platí pro tenhle objektiv a zapnulo se srovnání tmavých rohů.")
            }
        }
    }

    private func ev(_ value: Double, sign: Bool = true) -> String {
        String(format: sign ? "%+.2f EV" : "%.3f EV", value).replacingOccurrences(of: ".", with: ",")
    }

    private func percent(_ share: Double) -> String {
        String(format: "%.1f %%", share * 100).replacingOccurrences(of: ".", with: ",")
    }
}
