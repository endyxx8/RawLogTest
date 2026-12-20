import SwiftUI

/// Lišta s předvolbami: jedním klepnutím se nastaví celá kamera.
struct PresetsPanel: View {
    @ObservedObject var engine: CameraEngine
    let onApply: () -> Void

    @StateObject private var store = PresetStore()
    @State private var naming = false
    /// nil = ukládá se nová předvolba.
    @State private var renamed: Preset?
    @State private var name = ""
    @State private var deleted: Preset?

    init(engine: CameraEngine, onApply: @escaping () -> Void) {
        self.engine = engine
        self.onApply = onApply
    }

    private var ready: Bool { engine.phase == .ready && !engine.isRecording && !engine.isSaving }

    private var namingTitle: String { renamed == nil ? "Nová předvolba" : "Přejmenovat předvolbu" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            cards
            saveButton
        }
        .alert(namingTitle, isPresented: $naming) {
            TextField("Název", text: $name)
            Button("Uložit") { saveName() }
            Button("Zrušit", role: .cancel) {}
        } message: {
            if renamed == nil { Text("Uloží se formát, závěrka, ISO, bílá a pomůcky náhledu.") }
        }
        .confirmationDialog("Smazat předvolbu? Nejde to vrátit.", isPresented: deleting, titleVisibility: .visible) {
            Button("Smazat", role: .destructive) {
                if let deleted { store.delete(deleted) }
                deleted = nil
            }
        }
    }

    private var deleting: Binding<Bool> {
        Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } })
    }

    private var cards: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Preset.builtIn) { card($0, own: false) }
                    ForEach(store.presets) { card($0, own: true) }
                }
            }
            // Nová předvolba přibude na konci, kam nemusí být vidět.
            .onChange(of: store.presets.count) { old, new in
                guard new > old, let last = store.presets.last else { return }
                withAnimation { scroll.scrollTo(last.id, anchor: .trailing) }
            }
        }
        .disabled(!ready)
        .opacity(ready ? 1 : 0.4)
    }

    private func card(_ preset: Preset, own: Bool) -> some View {
        PresetCard(preset: preset, active: engine.matches(preset), own: own, apply: {
            engine.apply(preset)
            onApply()
        }, rename: {
            renamed = preset
            name = preset.name
            naming = true
        }, delete: {
            deleted = preset
        })
        .equatable()
    }

    private var saveButton: some View {
        Button {
            renamed = nil
            name = ""
            naming = true
        } label: {
            Label("Uložit současné nastavení", systemImage: "plus")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(minHeight: 34)
                .background(Color.tile, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func saveName() {
        if let renamed {
            store.rename(renamed, to: name)
        } else {
            store.add(engine.preset(named: name))
        }
    }
}

/// Živé hodnoty překreslují lištu desetkrát za sekundu. Porovnání bez akcí drží kartičku
/// a její otevřenou nabídku v klidu.
private struct PresetCard: View, Equatable {
    let preset: Preset
    /// Kamera je právě nastavená přesně takhle.
    let active: Bool
    let own: Bool
    let apply: () -> Void
    let rename: () -> Void
    let delete: () -> Void

    nonisolated static func == (a: PresetCard, b: PresetCard) -> Bool {
        a.preset == b.preset && a.active == b.active && a.own == b.own
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: apply) { title }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
            if own { menu }
        }
        .background(active ? Color.accent : Color.tile, in: RoundedRectangle(cornerRadius: 9))
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(preset.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white)
            Text(preset.summary)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(active ? Color.black.opacity(0.7) : Color(white: 0.65))
        }
        .lineLimit(1)
        .padding(.horizontal, 11)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private var menu: some View {
        Menu {
            Button("Přejmenovat", systemImage: "pencil", action: rename)
            Button("Smazat", systemImage: "trash", role: .destructive, action: delete)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(active ? Color.black : Color.white)
                .frame(width: 36, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Upravit předvolbu \(preset.name)")
    }
}
