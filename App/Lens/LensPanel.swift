import SwiftUI

/// Nastavení napodobeného objektivu u klipu i před natáčením.
struct LensPanel: View {
    enum Page: String, CaseIterable {
        case depth = "Hloubka ostrosti"
        case anamorphic = "Anamorfot"
        case shutter = "Pohyb"
        case film = "Film"
    }

    @Binding var lens: LensSettings
    /// Textura filmu jde měnit, jen když klip není natočený rovnou s ní.
    var film: Binding<FilmTexture>?
    /// Čas v klipu, nil = nastavuje se před natáčením.
    var time: Double?
    var readout: LensReadout?
    var problem: String?
    @State private var page = Page.depth
    @State private var details = false

    private var pages: [Page] { film == nil ? [.depth, .anamorphic, .shutter] : Page.allCases }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chips(values: pages, selected: page, label: { title($0) }, action: { page = $0 })
            if let problem {
                Text("Objektiv nejde spočítat: \(problem)").font(.system(size: 12)).foregroundStyle(.red)
            }
            switch page {
            case .depth: depth
            case .anamorphic: anamorphic
            case .shutter: shutter
            case .film: texture
            }
        }
    }

    private func title(_ page: Page) -> String {
        let on = page == .depth ? lens.depth : page == .anamorphic ? lens.anamorphic : page == .shutter ? lens.shutter > 0 : false
        return on ? "● \(page.rawValue)" : page.rawValue
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded())) %" }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        Toggle(title, isOn: value).font(.system(size: 13, weight: .semibold)).tint(Color.accent)
    }

    // MARK: Hloubka ostrosti

    @ViewBuilder private var depth: some View {
        toggle("Rozostřovat jako velký objektiv", $lens.depth)
        if lens.depth {
            Chips(values: LensSettings.stops, selected: lens.aperture, label: { String(format: "f/%.1f", $0) },
                  action: { lens.aperture = $0 })
                .accessibilityLabel("Clona")
            HStack(spacing: 8) {
                Text("Jako").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                Chips(values: LensSettings.lenses, selected: lens.likeFocal, label: { $0 == 0 ? "Podle záběru" : "\(Int($0)) mm" },
                      action: { lens.likeFocal = $0 })
            }
            HStack(spacing: 8) {
                Text("Kde").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                Chips(values: BlurSide.allCases, selected: lens.side, label: { $0.rawValue }, action: { lens.side = $0 })
            }
            LabeledSlider(title: "Síla", text: percent(lens.boost), value: $lens.boost, range: 0.5...3, step: 0.05)
            if time != nil { focusRow }
            Button(details ? "Méně" : "Podrobnosti objektivu") { withAnimation { details.toggle() } }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accent)
            if details { more }
        } else {
            note("Osoba zůstane ostrá i s vlasy a zbytek se rozostří podle skutečné vzdálenosti. Klepnutím do obrazu vybereš, kam se ostří.")
        }
    }

    private var focusRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let readout {
                    Text(String(format: readout.face ? "Ostří na obličej · %.1f m" : "Ostří na místo · %.1f m", readout.distance))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
                Spacer(minLength: 0)
                if lens.keys.count > 1 {
                    Button("Jen jedno ostření") {
                        var key = lens.focus(at: time ?? 0).to
                        key.time = 0
                        lens.keys = [key]
                    }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accent)
                }
            }
            if lens.keys.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(lens.focus) { key in
                            Button {
                                lens.keys.removeAll { $0.time == key.time }
                            } label: {
                                Label(String(format: "%.1f s", key.time), systemImage: "xmark")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .padding(.horizontal, 10).frame(minHeight: 30)
                                    .background(Color.tile, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(format: "Smazat přeostření v čase %.1f sekundy", key.time))
                        }
                    }
                }
                LabeledSlider(title: "Přeostření", text: String(format: "%.1f s", pull.wrappedValue), value: pull,
                              range: 0.1...4, step: 0.1)
            }
            note("Klepni do obrazu, kam se má ostřit. Podržením přidáš přeostření od tohohle místa v klipu.")
        }
    }

    /// Délka přeostření, které zrovna platí.
    private var pull: Binding<Double> {
        Binding(get: { lens.focus(at: time ?? 0).to.pull }, set: { value in
            let now = lens.focus(at: time ?? 0).to.time
            for i in lens.keys.indices where lens.keys[i].time == now { lens.keys[i].pull = value }
        })
    }

    @ViewBuilder private var more: some View {
        HStack(spacing: 8) {
            Text("Políčko").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
            Chips(values: LensFormat.allCases, selected: lens.format, label: { $0.rawValue }, action: { lens.format = $0 })
        }
        HStack(spacing: 8) {
            Text("Clona").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
            Chips(values: [0, 5, 6, 7, 9, 11], selected: lens.blades, label: { $0 == 0 ? "Kulatá" : "\($0) lamel" },
                  action: { lens.blades = $0 })
        }
        LabeledSlider(title: "Kočičí oko", text: percent(lens.catEye), value: $lens.catEye, range: 0...1, step: 0.05)
        LabeledSlider(title: "Okraj", text: lens.ring == 0 ? "Rovný" : lens.ring < 0 ? "Měkký" : "Obroučka",
                      value: $lens.ring, range: -0.6...0.6, step: 0.1)
        LabeledSlider(title: "Lem barev", text: percent(lens.fringe), value: $lens.fringe, range: 0...1, step: 0.05)
        toggle("Dýchání při přeostření", $lens.breathing)
        toggle("Vzdálenost zadat ručně", Binding(get: { lens.distance != nil }, set: {
            lens.distance = $0 ? min(max(readout?.distance ?? 2, 0.3), 10) : nil
        }))
        if let distance = lens.distance {
            LabeledSlider(title: "Vzdálenost", text: String(format: "%.1f m", distance),
                          value: Binding(get: { distance }, set: { lens.distance = $0 }), range: 0.3...10, step: 0.1)
        }
    }

    // MARK: Anamorfot

    @ViewBuilder private var anamorphic: some View {
        toggle("Anamorfotický objektiv", $lens.anamorphic)
        if lens.anamorphic {
            Chips(values: AnamorphicKind.allCases, selected: lens.kind, label: { $0.rawValue }, action: { lens.kind = $0 })
            note(lens.kind.hint)
            toggle("Široký obraz 2,39:1", $lens.wide)
            if lens.wide { note("Formát z kina přes celou šířku. Pozadí se rozostří jako u skutečného anamorfotu, který vidí široko, ale kreslí jako delší objektiv.") }
            LabeledSlider(title: "Pruhy", text: percent(lens.streak), value: $lens.streak, range: 0...2, step: 0.05)
            LabeledSlider(title: "Odlesky", text: percent(lens.ghosts), value: $lens.ghosts, range: 0...2, step: 0.05)
            LabeledSlider(title: "Závoj", text: percent(lens.veil), value: $lens.veil, range: 0...2, step: 0.05)
            LabeledSlider(title: "Prohnutí", text: percent(lens.bend), value: $lens.bend, range: 0...2, step: 0.05)
            HStack(spacing: 8) {
                Text("Bokeh").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                Chips(values: [1.33, 1.5, 1.8, 2], selected: lens.squeeze, label: { String(format: "%g×", $0) },
                      action: { lens.squeeze = $0 })
            }
            if !lens.depth { note("Oválné rozostření se ukáže, když zapneš i hloubku ostrosti.") }
        } else {
            note("Silná světla rozzáří vodorovné pruhy a odlesky, rozostření je oválné a kraje se jemně prohnou.")
        }
    }

    // MARK: Závěrka

    @ViewBuilder private var shutter: some View {
        Chips(values: LensSettings.angles, selected: lens.shutter, label: { $0 == 0 ? "Vypnuto" : "\(Int($0))°" },
              action: { lens.shutter = $0 })
            .accessibilityLabel("Neostrost pohybem")
        note(lens.shutter == 0
             ? "Pohyb zůstane tak, jak ho zachytil telefon. Venku má každý snímek tvrdě ostrý, proto se seká."
             : "Pohyb se rozmaže jako z kamery se závěrkou \(Int(lens.shutter))°. Filmový standard je 180°. Co stojí, zůstane ostré.")
        toggle("Chvění filmu", $lens.weave)
        note("Obraz se nepatrně hýbe a jas dýchá jako z filmové kamery, nejvíc u 8mm, skoro vůbec u 70mm. Platí jen s vybraným filmem.")
    }

    // MARK: Film

    @ViewBuilder private var texture: some View {
        if let film {
            Chips(values: FilmTexture.allCases, selected: film.wrappedValue, label: { $0.rawValue }, action: { film.wrappedValue = $0 })
            note("Zrno a záře se počítají až z hotového obrazu, tedy po rozostření a odlescích. U tohohle klipu je proto jde změnit kdykoli.")
        }
    }
}

/// Rámeček místa, kam objektiv ostří, a slabé rámečky ostatních obličejů.
struct LensFocusMark: View {
    let readout: LensReadout
    /// Kde na displeji leží obraz klipu.
    let frame: CGRect

    var body: some View {
        ZStack {
            ForEach(Array(readout.faces.enumerated()), id: \.offset) { _, face in
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    .frame(width: face.width * frame.width, height: face.height * frame.height)
                    .position(x: frame.minX + face.midX * frame.width, y: frame.minY + face.midY * frame.height)
            }
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.accent, lineWidth: 1.5)
                .frame(width: 54, height: 54)
                .position(x: frame.minX + readout.place.x * frame.width, y: frame.minY + readout.place.y * frame.height)
        }
        .allowsHitTesting(false)
    }
}

/// Objektiv před natáčením. Do záznamu se nezapéká, jen se uloží ke klipu.
struct LiveLensPanel: View {
    @ObservedObject var engine: CameraEngine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LensPanel(lens: Binding(get: { engine.settings.lens }, set: { new in
                    let old = engine.settings.lens
                    engine.settings.lens = new
                    if new.isWide != old.isWide { engine.goWide(new.isWide) }
                    if new.isOn { engine.needsRawMonitor() }
                }))
                if engine.settings.lens.isWide, engine.lenses.count > 1 {
                    HStack(spacing: 8) {
                        Text("Úhel").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                        Chips(values: engine.lenses.map { $0.id }, selected: engine.lens?.id ?? "",
                              label: { id in engine.lenses.first { $0.id == id }?.label ?? "" },
                              action: { id in if let next = engine.lenses.first(where: { $0.id == id }) { engine.select(next) } })
                    }
                    Text("Široký záběr točí objektiv 0,5×. Ve tmě má o něco víc šumu než 1×.")
                        .font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                }
                Text("Náhled je přibližný a při záznamu se vypne. Klip se natočí čistý a ostrý, objektiv, závěrku i zrno filmu dopočítá galerie v plné kvalitě a dají se tam kdykoli změnit.")
                    .font(.system(size: 12)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 210)
        .fixedSize(horizontal: false, vertical: true)
    }
}
