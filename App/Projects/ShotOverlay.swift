import SwiftUI

/// Jak se při natáčení ukazuje obrázek ze storyboardu. Jen na displeji, do záznamu nejde.
enum BoardMode: String, CaseIterable {
    case corner = "V rohu"
    case over = "Přes obraz"
    case off = "Skrytý"

    var next: BoardMode {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

/// Průsvitný obrázek přes celý obraz, aby šlo srovnat kompozici.
struct BoardOverlay: View {
    let shotID: UUID?
    let width: Double
    let height: Double
    @ObservedObject private var store = ShotStore.shared
    @AppStorage("boardMode") private var mode = BoardMode.corner
    @AppStorage("boardOpacity") private var opacity = 0.35

    var body: some View {
        if mode == .over, let picture = store.find(shot: shotID)?.shot.picture {
            ShotPicture(name: picture, placeholder: false)
                .frame(width: width, height: height)
                .opacity(opacity)
        }
    }
}

/// Lišta nad tlačítky v obraze: který záběr se točí, kolikátý pokus a skok na další.
/// Bez vybraného záběru není vidět vůbec.
struct ActiveShotStrip: View {
    @ObservedObject var engine: CameraEngine
    let open: () -> Void
    @ObservedObject private var store = ShotStore.shared
    @ObservedObject private var notes = ClipNotes.shared
    @AppStorage("boardMode") private var mode = BoardMode.corner

    var body: some View {
        if let active = engine.activeShot {
            VStack(alignment: .leading, spacing: 6) {
                if mode == .corner, let picture = active.shot.picture {
                    ShotPicture(name: picture, placeholder: false)
                        .frame(maxWidth: 130, maxHeight: 90, alignment: .bottomLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
                HStack(spacing: 6) {
                    shotButton(active.shot)
                    if active.shot.picture != nil { pictureButton }
                    if !engine.isRecording && !engine.isSaving { nextButton }
                }
            }
        }
    }

    private func shotButton(_ shot: Shot) -> some View {
        let takes = Shot.takesText(ShotStore.takes(of: shot.id, in: notes.all))
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(shot.label) · \(takes)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.accent)
                Text(shot.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: 240, minHeight: 36, alignment: .leading)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(engine.isRecording)
        .accessibilityLabel("Záběr \(shot.label), \(shot.summary)")
        .accessibilityValue(takes)
    }

    private var pictureButton: some View {
        Button { mode = mode.next } label: {
            Image(systemName: mode == .off ? "photo" : "photo.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(mode == .off ? Color.white : Color.accent)
                .frame(width: 36, height: 36)
                .background(Color.black.opacity(0.6), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Obrázek záběru, \(mode.rawValue)")
    }

    private var nextButton: some View {
        Button { engine.filmNextShot() } label: {
            Image(systemName: "forward.end.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Color.black.opacity(0.6), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Další záběr")
    }
}

/// Nastavení obrázku ze storyboardu, ukazuje se v seznamu záběrů.
struct BoardSettings: View {
    @AppStorage("boardMode") private var mode = BoardMode.corner
    @AppStorage("boardOpacity") private var opacity = 0.35

    var body: some View {
        Picker("Obrázek při natáčení", selection: $mode) {
            ForEach(BoardMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if mode == .over {
            Slider(value: $opacity, in: 0.1...0.8) { Text("Průsvitnost") }
                .accessibilityValue("\(Int((opacity * 100).rounded())) %")
        }
    }
}
