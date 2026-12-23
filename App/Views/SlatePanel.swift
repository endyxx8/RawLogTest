import SwiftUI

/// Klapka v rohu obrazu. Vypnutá je to jen tlačítko, kterým se zapíná.
struct SlateButton: View {
    let slate: Slate
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(slate.on ? slate.text : "Klapka", systemImage: "movieclapper")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(slate.on ? Color.accent : Color.white)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.black.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Klapka, " + (slate.on ? slate.text : "vypnuto"))
    }
}

struct SlatePanel: View {
    @Binding var settings: CameraSettings
    /// Otevře projekty se seznamem záběrů.
    var openShots: (() -> Void)?
    @Environment(\.verticalSizeClass) private var height
    /// Klávesnice by lištu zakryla, proto se píše v okně.
    @State private var typing = false
    @State private var typesProject = false
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Chips(values: [false, true], selected: settings.slate.on, label: { $0 ? "S klapkou" : "Bez klapky" },
                      action: { settings.slate.on = $0 })
                if settings.slate.on { projectButton }
                // Na výšku by se se zapnutou klapkou nevešel, je proto pod volbami.
                if height == .compact || !settings.slate.on { shotsButton }
            }
            if height != .compact && settings.slate.on { shotsButton }
            if settings.slate.on {
                // Na šířku vedle sebe, aby lišta nezakryla celý obraz.
                if height == .compact {
                    HStack(spacing: 12) { steps }
                } else {
                    VStack(spacing: 8) { steps }
                }
            } else {
                Text("Klip ponese v názvu scénu, záběr a pokus. Pokus se po každém záznamu zvedne sám.")
                    .font(.system(size: 11)).foregroundStyle(Color(white: 0.65))
            }
        }
        .alert(typesProject ? "Projekt" : "Scéna", isPresented: $typing) {
            TextField(typesProject ? "Název projektu" : "Třeba 12A", text: $text)
            Button("Uložit") { saveText() }
            Button("Zrušit", role: .cancel) {}
        }
    }

    private var projectButton: some View {
        Button { type(project: true) } label: {
            Text(settings.slate.project.isEmpty ? "Projekt" : settings.slate.project)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(maxWidth: 140, minHeight: 34)
                .background(Color.tile, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Projekt " + settings.slate.project)
    }

    @ViewBuilder private var shotsButton: some View {
        if let openShots {
            Button(action: openShots) {
                Label("Záběry", systemImage: "list.clipboard")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .frame(minHeight: 34)
                    .background(Color.tile, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Seznam záběrů")
        }
    }

    @ViewBuilder private var steps: some View {
        SlateStep(title: "Scéna", value: settings.slate.scene, narrow: height == .compact,
                  edit: { type(project: false) }, step: { settings.slate.stepScene(by: $0) })
        SlateStep(title: "Záběr", value: "\(settings.slate.shot)", narrow: height == .compact,
                  edit: nil, step: { settings.slate.stepShot(by: $0) })
        SlateStep(title: "Pokus", value: "\(settings.slate.take)", narrow: height == .compact,
                  edit: nil, step: { settings.slate.stepTake(by: $0) })
    }

    private func type(project: Bool) {
        typesProject = project
        text = project ? settings.slate.project : settings.slate.scene
        typing = true
    }

    private func saveText() {
        if typesProject {
            settings.slate.project = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        } else {
            settings.slate.setScene(text)
        }
    }
}

/// Jeden údaj klapky s velkými tlačítky po stranách.
private struct SlateStep: View {
    let title: String
    let value: String
    let narrow: Bool
    /// Údaj, který jde i napsat.
    let edit: (() -> Void)?
    let step: (Int) -> Void

    var body: some View {
        if narrow {
            VStack(spacing: 3) { heading; controls }
        } else {
            HStack(spacing: 10) { heading.frame(width: 50, alignment: .leading); controls }
        }
    }

    private var heading: some View {
        Text(title).font(.system(size: 12)).foregroundStyle(Color(white: 0.7)).accessibilityHidden(true)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            button("minus", name: "\(title), ubrat") { step(-1) }
            middle.frame(maxWidth: .infinity)
            button("plus", name: "\(title), přidat") { step(1) }
        }
    }

    @ViewBuilder private var middle: some View {
        if let edit {
            Button(action: edit) {
                number
                    .underline(true, color: Color(white: 0.5))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) \(value)")
        } else {
            number.accessibilityLabel("\(title) \(value)")
        }
    }

    private var number: some View {
        Text(value)
            .font(.system(size: 19, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    private func button(_ icon: String, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: narrow ? 40 : 44, height: 44)
                .background(Color.tile, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}
