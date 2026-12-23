import SwiftUI

// MARK: Stavební kousky

struct Badge: View {
    let text: String
    let color: Color

    init(_ text: String, color: Color = .white) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct ParameterTile: View {
    let title: String
    let value: String
    let detail: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title).font(.system(size: 10)).foregroundStyle(Color(white: 0.65))
                Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(active ? Color.accent : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(detail).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color(white: 0.65))
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(active ? Color.accent : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value), \(detail)")
    }
}

struct ToolButton: View {
    let name: String
    let icon: String
    let on: Bool
    /// Podržení prstu otevře nastavení nástroje.
    let hold: (() -> Void)?
    let action: () -> Void

    init(_ name: String, icon: String, on: Bool, hold: (() -> Void)? = nil, action: @escaping () -> Void) {
        self.name = name
        self.icon = icon
        self.on = on
        self.hold = hold
        self.action = action
    }

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(on ? Color.black : Color.white)
            .frame(width: 44, height: 40)
            .background(on ? Color.accent : Color.tile, in: RoundedRectangle(cornerRadius: 9))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onLongPressGesture(minimumDuration: 0.35) {
                guard let hold else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                hold()
            }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
            .accessibilityAction(named: "Nastavit") { hold?() }
    }
}

struct RoundButton: View {
    let name: String
    let icon: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    init(_ name: String, icon: String, action: @escaping () -> Void) {
        self.name = name
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(Color.white.opacity(enabled ? 1 : 0.35))
                .frame(width: 46, height: 46)
                .background(Color.tile, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

struct AudioMeter: View {
    let level: Float // dBFS
    /// Zvuk před chvilkou narazil na strop. Zčervená celý ukazatel, jedna špička by se přehlédla.
    var clipped = false

    var body: some View {
        let filled = Int(((level + 60) / 60 * 12).rounded())
        HStack(spacing: 1.5) {
            ForEach(0..<12, id: \.self) { i in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(color(i, filled: filled))
                    .frame(width: 3, height: 10)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(clipped ? "Hlasitost mikrofonu, přebuzeno" : "Hlasitost mikrofonu")
    }

    private func color(_ i: Int, filled: Int) -> Color {
        if clipped { return .red }
        guard i < filled else { return Color(white: 0.25) }
        return i > 10 ? .red : i > 8 ? .yellow : .green
    }
}

/// Řada voleb, která se při nedostatku místa posouvá.
struct Chips<Value: Hashable>: View {
    let values: [Value]
    let selected: Value?
    let label: (Value) -> String
    let action: (Value) -> Void

    var body: some View {
        ScrollViewReader { place in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(values, id: \.self) { value in
                        Button(label(value)) { action(value) }
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(value == selected ? Color.black : Color.white)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(value == selected ? Color.accent : Color.tile, in: Capsule())
                            .buttonStyle(.plain)
                    }
                }
            }
            // Vybraná možnost nesmí zůstat schovaná za okrajem.
            .onAppear { if let selected { place.scrollTo(selected) } }
            .onChange(of: selected) { _, now in
                if let now { withAnimation { place.scrollTo(now) } }
            }
        }
    }
}

struct LabeledSlider: View {
    let title: String
    let text: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color(white: 0.7)).frame(width: 66, alignment: .leading)
            if let step {
                Slider(value: $value, in: range, step: step)
            } else {
                Slider(value: $value, in: range)
            }
            Text(text).font(.system(size: 13, weight: .semibold).monospacedDigit()).frame(width: 58, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Lišty s ovládáním

struct ShutterPanel: View {
    @ObservedObject var engine: CameraEngine

    private var selected: Double? {
        if case .angle(let a) = engine.shutter { return a }
        return 0
    }

    var body: some View {
        VStack(spacing: 8) {
            Chips(values: [0] + Shutter.angles, selected: selected,
                  label: { $0 == 0 ? "Auto" : $0 == $0.rounded() ? "\(Int($0))°" : String(format: "%.1f°", $0) },
                  action: { engine.setShutter($0 == 0 ? .auto : .angle($0)) })
            if engine.isoLocked == nil { BiasSlider(engine: engine) }
        }
    }
}

private struct BiasSlider: View {
    @ObservedObject var engine: CameraEngine

    var body: some View {
        LabeledSlider(title: "Korekce", text: String(format: "%+.1f EV", engine.bias),
                      value: Binding(get: { Double(engine.bias) }, set: { engine.setBias(Float($0)) }),
                      range: -3...3, step: 0.25)
    }
}

struct ISOPanel: View {
    @ObservedObject var engine: CameraEngine

    var body: some View {
        let range = engine.isoRange
        let current = engine.isoLocked ?? max(engine.liveISO, range.lowerBound)
        VStack(spacing: 8) {
            Chips(values: [true, false], selected: engine.isoLocked == nil, label: { $0 ? "Auto" : "Ručně" },
                  action: { engine.setISO($0 ? nil : min(max(engine.liveISO, range.lowerBound), range.upperBound)) })
            // Posuvník jde po clonách, ne po číslech.
            LabeledSlider(title: "ISO", text: "\(Int(current.rounded()))",
                          value: Binding(get: { log2(Double(min(max(current, range.lowerBound), range.upperBound))) },
                                         set: { engine.setISO(Float(exp2($0))) }),
                          range: log2(Double(range.lowerBound))...log2(Double(range.upperBound)))
            if engine.isoLocked == nil { BiasSlider(engine: engine) }
        }
    }
}

struct WhitePanel: View {
    @ObservedObject var engine: CameraEngine

    private var kelvin: Double {
        if case .manual(let k, _) = engine.white { return k }
        return 5600
    }
    private var tint: Double {
        if case .manual(_, let t) = engine.white { return t }
        return 0
    }
    private var selected: Double? {
        switch engine.white {
        case .auto: return 0
        case .locked: return 1
        case .manual(let k, _): return k
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            Chips(values: [0, 1, 3200, 4300, 5600, 6500], selected: selected,
                  label: { $0 == 0 ? "Auto" : $0 == 1 ? "Zámek" : "\(Int($0)) K" },
                  action: {
                      engine.setWhite($0 == 0 ? .auto : $0 == 1 ? .locked : .manual(kelvin: $0, tint: tint))
                  })
            LabeledSlider(title: "Teplota", text: "\(Int(kelvin)) K",
                          value: Binding(get: { kelvin }, set: { engine.setWhite(.manual(kelvin: $0, tint: tint)) }),
                          range: 2500...10000, step: 50)
            LabeledSlider(title: "Odstín", text: String(format: "%+.0f", tint),
                          value: Binding(get: { tint }, set: { engine.setWhite(.manual(kelvin: kelvin, tint: $0)) }),
                          range: -50...50, step: 1)
            HStack(spacing: 10) {
                GreyCardButton(busy: engine.measuringGrey) { engine.useGreyCard() }
                    .disabled(engine.isRecording || engine.isSaving || engine.measuringGrey)
                Text("Rámeček uprostřed vyplň šedou kartou. Nastaví se bílá i ISO.")
                    .font(.system(size: 11)).foregroundStyle(Color(white: 0.65))
                Spacer(minLength: 0)
            }
        }
    }
}

struct FocusPanel: View {
    static let secondsKey = "focusPullSeconds"

    @ObservedObject var engine: CameraEngine
    @Environment(\.verticalSizeClass) private var height
    @State private var renaming: FocusMark?
    @State private var newName = ""

    init(engine: CameraEngine) { self.engine = engine }

    private var selected: Int {
        switch engine.focus {
        case .auto: return 0
        case .locked: return 1
        case .manual: return 2
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            Chips(values: modes, selected: selected, label: { ["Průběžné AF", "Zámek", "Ručně"][$0] },
                  action: { engine.setFocus($0 == 0 ? .auto : $0 == 1 ? .locked : .manual(engine.liveLens)) })
            LabeledSlider(title: "Ostření", text: String(format: "%.2f", engine.liveLens),
                          value: Binding(get: { shownPosition }, set: { engine.setFocus(.manual(Float($0))) }),
                          range: 0...1)
                .disabled(!engine.canSetLens)
            // Na šířku se délka a průběh schovají do nabídek, ať lišta nezakryje obraz, na který se ostří.
            HStack(spacing: 6) {
                markTiles
                if height == .compact {
                    PullDurationMenu()
                    PullEasingMenu()
                    sequenceButton
                }
            }
            .disabled(!engine.canSetLens)
            .opacity(engine.canSetLens ? 1 : 0.4)
            if height != .compact, engine.canSetLens {
                PullDurationChips()
                HStack(spacing: 6) {
                    PullEasingChips()
                    sequenceButton
                }
            }
            if height != .compact || !engine.canSetLens { hint }
        }
        .alert("Název značky", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Třeba Herečka", text: $newName)
            Button("Uložit") {
                if let mark = renaming {
                    var style = engine.focusStyles[mark] ?? FocusStyle()
                    style.name = String(newName.prefix(16))
                    engine.setFocusStyle(style, for: mark)
                }
                renaming = nil
            }
            Button("Zrušit", role: .cancel) { renaming = nil }
        }
    }

    private var modes: [Int] { engine.canSetLens ? [0, 1, 2] : [0, 1] }

    /// Při přejezdu posuvník ukazuje, kde objektiv je, ne kam jede.
    private var shownPosition: Double {
        if engine.pulling == nil, case .manual(let p) = engine.focus { return Double(p) }
        return Double(engine.liveLens)
    }

    private var markTiles: some View {
        ForEach(FocusMark.allCases) { mark in
            FocusMarkTile(mark: mark, position: engine.focusMarks[mark],
                          style: engine.focusStyles[mark] ?? FocusStyle(), pulling: engine.pulling == mark) { action in
                handle(action, mark)
            }
            .equatable()
        }
    }

    private var sequenceButton: some View {
        FocusSequenceButton(next: FocusSequence.next(after: engine.focusAt, in: engine.sequenceMarks),
                            count: engine.sequenceMarks.count) { engine.stepSequence() }
            .equatable()
    }

    private func handle(_ action: FocusMarkAction, _ mark: FocusMark) {
        var style = engine.focusStyles[mark] ?? FocusStyle()
        switch action {
        case .primary:
            if engine.focusMarks[mark] == nil { engine.saveFocus(mark) } else { engine.pullFocus(to: mark) }
        case .save: engine.saveFocus(mark)
        case .rename:
            newName = style.name
            renaming = mark
        case .seconds(let value):
            style.seconds = value
            engine.setFocusStyle(style, for: mark)
        case .easing(let value):
            style.easing = value
            engine.setFocusStyle(style, for: mark)
        case .sequence(let on):
            style.inSequence = on
            engine.setFocusStyle(style, for: mark)
        case .clear: engine.clearFocus(mark)
        }
    }

    private var hint: some View {
        Text(engine.canSetLens
             ? "Vlevo blízko, vpravo nekonečno. Klepnutím ulož místo, dalším na něj přeostříš. Podržením značku přejmenuješ nebo jí dáš vlastní délku."
             : "Tenhle objektiv neumí ruční ostření.")
            .font(.system(size: 11)).foregroundStyle(Color(white: 0.65))
    }
}

func pullLabel(_ seconds: Double) -> String { seconds == 0.5 ? "0,5 s" : "\(Int(seconds)) s" }

private struct PullDurationChips: View {
    @AppStorage(FocusPanel.secondsKey) private var seconds = 2.0

    var body: some View {
        Chips(values: FocusPull.durations, selected: seconds, label: { pullLabel($0) }, action: { seconds = $0 })
    }
}

/// Nemá žádné vstupy, takže ji živé hodnoty v liště nepřekreslují a nabídka zůstane v klidu otevřená.
private struct PullDurationMenu: View {
    @AppStorage(FocusPanel.secondsKey) private var seconds = 2.0

    var body: some View {
        Menu {
            Picker("Délka přeostření", selection: $seconds) {
                ForEach(FocusPull.durations, id: \.self) { Text(pullLabel($0)).tag($0) }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "timer").font(.system(size: 12))
                Text(pullLabel(seconds)).font(.system(size: 13, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(.white)
            .frame(width: 62, height: 34)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityLabel("Délka přeostření, \(pullLabel(seconds))")
    }
}

struct GuidePanel: View {
    @Binding var settings: CameraSettings
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        VStack(spacing: 8) {
            Chips(values: GuideAspect.allCases, selected: settings.guideAspect, label: { $0.rawValue },
                  action: {
                      settings.guideAspect = $0
                      settings.guide = true
                  })
            // Na šířku jen jeden řádek, aby lišta nezakryla výřez, který se zrovna nastavuje.
            if height == .compact {
                HStack(spacing: 10) { slider; buttons }
            } else {
                slider
                HStack { buttons; Spacer() }
            }
        }
    }

    private var slider: some View {
        LabeledSlider(title: "Ztmavení", text: "\(Int((settings.guideDim * 100).rounded())) %",
                      value: $settings.guideDim, range: 0...1, step: 0.05)
    }

    private var buttons: some View {
        Group {
            Toggle("Rámeček", isOn: $settings.guideLine).toggleStyle(.button)
            Button("Černé pruhy") { settings.guideDim = settings.guideDim == 1 ? 0.65 : 1 }.buttonStyle(.bordered)
        }
        .font(.system(size: 12))
        .fixedSize()
    }
}

struct ViewPanel: View {
    @ObservedObject var engine: CameraEngine
    /// Výběr vzhledu nahradí ostatní pomůcky, naležato by se vedle sebe nevešly.
    @State private var showsAids = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chips(values: MonitorMode.allCases.filter { $0 != .lut || engine.lutName != nil },
                  selected: engine.settings.monitor, label: { $0.rawValue },
                  action: {
                      engine.settings.monitor = $0
                      engine.settings.falseColor = false
                      showsAids = false
                  })
            if engine.settings.monitor == .film, !showsAids {
                LiveLooks(settings: $engine.settings) { showsAids = true }
            } else {
                aids
            }
        }
    }

    private var aids: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                // Dva druhy false color, zapnutý je vždy nejvýš jeden.
                Toggle("False color", isOn: Binding(get: { engine.settings.falseColor && !engine.settings.zones }, set: {
                    engine.settings.falseColor = $0
                    engine.settings.zones = false
                    if $0 { engine.needsRawMonitor() }
                }))
                Toggle("EV zóny", isOn: Binding(get: { engine.settings.falseColor && engine.settings.zones }, set: {
                    engine.settings.falseColor = $0
                    engine.settings.zones = $0
                    if $0 { engine.needsRawMonitor() }
                }))
                Toggle("Střed", isOn: $engine.settings.centerCross)
            }
            .toggleStyle(.button)
            .font(.system(size: 13))
            Chips(values: ["Bez grafu"] + ScopeKind.allCases.map { $0.rawValue },
                  selected: engine.settings.scope?.rawValue ?? "Bez grafu", label: { $0 },
                  action: {
                      engine.settings.scope = ScopeKind(rawValue: $0)
                      if engine.settings.scope != nil { engine.needsRawMonitor() }
                  })
            Chips(values: GridStyle.allCases, selected: engine.settings.grid ? engine.settings.gridStyle : nil,
                  label: { $0.rawValue },
                  action: {
                      engine.settings.gridStyle = $0
                      engine.settings.grid = true
                  })
            Chips(values: ZebraLevel.allCases, selected: engine.settings.zebra ? engine.settings.zebraLevel : nil,
                  label: { "Zebra: \($0.rawValue)" },
                  action: {
                      engine.settings.zebraLevel = $0
                      engine.settings.zebra = true
                      engine.needsRawMonitor()
                  })
        }
    }
}
