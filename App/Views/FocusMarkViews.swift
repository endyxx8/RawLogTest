import SwiftUI

enum FocusMarkAction {
    case primary
    case save
    case rename
    case seconds(Double?)
    case easing(FocusEasing?)
    case sequence(Bool)
    case clear
}

/// Jedna značka ostření. Klepnutí uloží místo nebo na něj přeostří, podržení otevře nabídku.
/// Porovnává se jen podle hodnot, aby živá data v liště nabídku nezavírala.
struct FocusMarkTile: View, Equatable {
    let mark: FocusMark
    let position: Float?
    let style: FocusStyle
    let pulling: Bool
    let action: (FocusMarkAction) -> Void
    @Environment(\.isEnabled) private var enabled

    static func == (a: FocusMarkTile, b: FocusMarkTile) -> Bool {
        a.mark == b.mark && a.position == b.position && a.style == b.style && a.pulling == b.pulling
    }

    /// Prázdná značka nabízí uložení, uložená přeostření. Názvy zůstaly z doby dvou značek.
    private var title: String {
        guard position != nil else { return "Uložit \(mark.rawValue)" }
        let name = style.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Na \(mark.rawValue)" : name
    }

    private var detail: String? {
        guard let position else { return nil }
        var parts = [String(format: "%.2f", position)]
        if let seconds = style.seconds { parts.append(pullLabel(seconds)) }
        if !style.inSequence { parts.append("mimo") }
        return parts.joined(separator: " · ")
    }

    private var color: Color {
        if pulling { return .black }
        return position == nil ? .white : .accent
    }

    var body: some View {
        Menu {
            menuItems
        } label: {
            VStack(spacing: 0) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let detail { Text(detail).font(.system(size: 9).monospacedDigit()) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(color.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(pulling ? Color.accent : Color.tile, in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .topLeading) {
                // Pojmenovaná značka by jinak nebylo poznat, které písmeno je.
                if position != nil, !style.name.isEmpty {
                    Text(mark.rawValue).font(.system(size: 8, weight: .bold)).foregroundStyle(color).padding(3)
                }
            }
            .contentShape(Rectangle())
        } primaryAction: {
            action(.primary)
        }
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityHint("Podržením otevřeš nastavení značky \(mark.rawValue)")
    }

    @ViewBuilder private var menuItems: some View {
        Button("Uložit polohu do \(mark.rawValue)", systemImage: "scope") { action(.save) }
        if position != nil {
            Button("Přejmenovat", systemImage: "pencil") { action(.rename) }
            Menu("Délka: \(style.seconds.map { pullLabel($0) } ?? "jako ostatní")") {
                Button("Jako ostatní") { action(.seconds(nil)) }
                ForEach(FocusPull.durations, id: \.self) { value in
                    Button(pullLabel(value)) { action(.seconds(value)) }
                }
            }
            Menu("Průběh: \(style.easing?.rawValue ?? "jako ostatní")") {
                Button("Jako ostatní") { action(.easing(nil)) }
                ForEach(FocusEasing.allCases) { value in
                    Button(value.rawValue) { action(.easing(value)) }
                }
            }
            Button(style.inSequence ? "Vyřadit ze sekvence" : "Zařadit do sekvence",
                   systemImage: "list.number") { action(.sequence(!style.inSequence)) }
            Button("Smazat \(mark.rawValue)", systemImage: "trash", role: .destructive) { action(.clear) }
        }
    }
}

/// Jeden krok sekvence značek. Ukazuje, kam se přeostří příště.
struct FocusSequenceButton: View, Equatable {
    let next: FocusMark?
    let count: Int
    let action: () -> Void

    static func == (a: FocusSequenceButton, b: FocusSequenceButton) -> Bool {
        a.next == b.next && a.count == b.count
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "forward.end.fill").font(.system(size: 11))
                Text(next?.rawValue ?? "–").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(count >= 2 ? Color.white : Color(white: 0.4))
            .frame(width: 52, height: 34)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(count < 2)
        .accessibilityLabel("Sekvence ostření")
        .accessibilityValue(next.map { "další \($0.rawValue)" } ?? "žádná značka")
    }
}

/// Stejný krok sekvence na obraze, když je lišta zavřená. Hodí se hlavně při natáčení.
struct SequenceOverlayButton: View {
    @ObservedObject var engine: CameraEngine

    var body: some View {
        let next = FocusSequence.next(after: engine.focusAt, in: engine.sequenceMarks)
        ToolButton("Sekvence ostření, další \(next?.rawValue ?? "")", icon: "forward.end.fill", on: engine.pulling != nil) {
            engine.stepSequence()
        }
        .overlay(alignment: .bottomTrailing) {
            Text(next?.rawValue ?? "").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).padding(3)
                .allowsHitTesting(false)
        }
        .fixedSize()
    }
}

struct PullEasingChips: View {
    @AppStorage(FocusEasing.key) private var easing = FocusEasing.smooth.rawValue

    var body: some View {
        Chips(values: FocusEasing.allCases, selected: FocusEasing(rawValue: easing) ?? .smooth,
              label: { $0.rawValue }, action: { easing = $0.rawValue })
    }
}

/// Bez vstupů, aby ji živé hodnoty nepřekreslovaly, stejně jako nabídka délky.
struct PullEasingMenu: View {
    @AppStorage(FocusEasing.key) private var easing = FocusEasing.smooth.rawValue

    var body: some View {
        Menu {
            Picker("Průběh přeostření", selection: $easing) {
                ForEach(FocusEasing.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
        } label: {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .frame(width: 40, height: 34)
                .background(Color.tile, in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityLabel("Průběh přeostření, \(easing)")
    }
}
