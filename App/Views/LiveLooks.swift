import SwiftUI

/// Hvězdička, která vzhled přidá k oblíbeným nebo ho z nich odebere.
struct FavoriteButton: View {
    let name: String
    @AppStorage(FavoriteLooks.key) private var saved = ""

    var body: some View {
        let on = FavoriteLooks.names(saved).contains(name)
        Button { saved = FavoriteLooks.toggled(name, in: saved) } label: {
            Image(systemName: on ? "star.fill" : "star")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? Color.accent : Color.white)
                .frame(width: 36, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Odebrat z oblíbených" : "Přidat k oblíbeným")
    }
}

/// Výběr filmového vzhledu pro živý náhled. Záznam zůstává v logu.
struct LiveLooks: View {
    @Binding var settings: CameraSettings
    let close: () -> Void

    @State private var group: LookGroup
    @AppStorage(FavoriteLooks.key) private var saved = ""
    // Galerie se otevře se stejným vzhledem, jaký byl vidět při natáčení.
    @AppStorage("galleryLook") private var galleryLook = ""
    @AppStorage(LookStrength.key) private var galleryStrength = 1.0

    init(settings: Binding<CameraSettings>, close: @escaping () -> Void) {
        _settings = settings
        self.close = close
        let look = FilmLook.named(settings.wrappedValue.look)
        _group = State(initialValue: .film(look?.group ?? .modern))
    }

    private var groups: [LookGroup] {
        let films = FilmLook.Group.allCases.filter { $0 != .own || !OwnLooks.all.isEmpty }.map { LookGroup.film($0) }
        return favorites.isEmpty ? films : [.favorites] + films
    }

    private var favorites: [String] { FavoriteLooks.names(saved).filter { FilmLook.named($0) != nil } }

    var body: some View {
        // Po odebrání posledního oblíbeného by skupina zůstala prázdná.
        let shown = group == .favorites && favorites.isEmpty ? LookGroup.film(.modern) : group
        VStack(alignment: .leading, spacing: 8) {
            Chips(values: groups, selected: shown, label: { $0.title }, action: { group = $0 })
            Chips(values: shown.looks(lut: false, favorites: favorites).map { $0.title }, selected: settings.look,
                  label: { $0 }, action: { pick($0) })
                .id(shown) // nová skupina začíná od začátku, ne tam, kde skončila minulá
            LabeledSlider(title: "Síla", text: "\(Int((settings.lookStrength * 100).rounded())) %",
                          value: Binding(get: { settings.lookStrength }, set: {
                              settings.lookStrength = $0
                              galleryStrength = $0
                          }), range: 0...1, step: 0.05)
            HStack(spacing: 10) {
                Text("Jen v náhledu, nahrává se log.").font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
                Spacer(minLength: 0)
                FavoriteButton(name: settings.look)
                Button("Pomůcky", action: close).buttonStyle(.bordered).font(.system(size: 12)).fixedSize()
            }
        }
    }

    private func pick(_ name: String) {
        settings.look = name
        galleryLook = name
    }
}
