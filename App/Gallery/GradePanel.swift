import SwiftUI

/// Barevné korekce klipu: posuvníky a tři barevná kola.
struct GradePanel: View {
    enum Page: String, CaseIterable {
        case light = "Světlo"
        case color = "Barva"
        case wheels = "Kola"
    }

    @Binding var grade: ClipGrade
    let look: GalleryLook
    /// Zavolá se s názvem nového vlastního vzhledu.
    let made: (FilmLook) -> Void
    @State private var page = Page.light
    @State private var naming = false
    @State private var name = ""
    @AppStorage("copiedGrade") private var copied = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Chips(values: Page.allCases, selected: page, label: { $0.rawValue }, action: { page = $0 })
                Menu {
                    Button("Zkopírovat korekce", systemImage: "doc.on.doc") { copy() }.disabled(grade.isNeutral)
                    Button("Vložit korekce", systemImage: "doc.on.clipboard") { paste() }.disabled(copied.isEmpty)
                    Button("Uložit jako vlastní vzhled", systemImage: "square.and.arrow.down") {
                        name = OwnLooks.freeName(look.filmLook.map { "\($0.name) upravený" } ?? "Můj vzhled")
                        naming = true
                    }
                    .disabled(base == nil || !grade.changesColor)
                    Button("Vrátit všechno", systemImage: "arrow.counterclockwise", role: .destructive) { grade = .none }
                        .disabled(grade.isNeutral)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 34)
                }
                .accessibilityLabel("Další možnosti korekcí")
            }
            if look == .log {
                Text("Log zůstává beze změny, korekce uvidíš v ostatních vzhledech.")
                    .font(.system(size: 12)).foregroundStyle(Color(white: 0.7))
            }
            switch page {
            case .light:
                slider("Expozice", String(format: "%+.2f", grade.exposure), $grade.exposure, -3...3, 0.05)
                slider("Kontrast", percent(grade.contrast - 1), $grade.contrast, 0.5...1.6, 0.01)
                slider("Stíny", percent(grade.shadows), $grade.shadows, -1...1, 0.02)
                slider("Světla", percent(grade.highlights), $grade.highlights, -1...1, 0.02)
                slider("Okraje", percent(-grade.vignette), $grade.vignette, 0...1, 0.02)
            case .color:
                slider("Teplota", percent(grade.temperature), $grade.temperature, -1...1, 0.02)
                slider("Odstín", percent(grade.tint), $grade.tint, -1...1, 0.02)
                slider("Sytost", percent(grade.saturation - 1), $grade.saturation, 0...2, 0.02)
            case .wheels:
                HStack(spacing: 14) {
                    ColorWheel(title: "Stíny", place: $grade.low)
                    ColorWheel(title: "Střed", place: $grade.mid)
                    ColorWheel(title: "Světla", place: $grade.high)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .alert("Nový vzhled", isPresented: $naming) {
            TextField("Název", text: $name)
            Button("Uložit") { save() }
            Button("Zrušit", role: .cancel) {}
        } message: {
            Text("Bude mezi vzhledy ve skupině Moje, i při natáčení.")
        }
    }

    /// Vzhled, do kterého jde korekce uložit. Vlastní vzhled už jednu v sobě mít může a dvě se do něj nevejdou.
    private var base: FilmLook? {
        guard let film = look.filmLook, film.grade == .none else { return nil }
        return film
    }

    private func percent(_ value: Double) -> String {
        let whole = Int((value * 100).rounded())
        return whole > 0 ? "+\(whole)" : "\(whole)"
    }

    private func slider(_ title: String, _ text: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ step: Double) -> some View {
        LabeledSlider(title: title, text: text, value: value, range: range, step: step)
    }

    private func copy() {
        if let data = try? JSONEncoder().encode(grade) { copied = String(decoding: data, as: UTF8.self) }
    }

    private func paste() {
        if let saved = try? JSONDecoder().decode(ClipGrade.self, from: Data(copied.utf8)) { grade = saved }
    }

    private func save() {
        guard let base else { return }
        var inner = grade
        inner.vignette = 0
        var look = FilmLook(.own, OwnLooks.freeName(name), exposure: base.exposure, contrast: base.contrast, toe: base.toe,
                            shoulder: base.shoulder, black: base.black, white: base.white, balance: base.balance,
                            density: base.density, richness: base.richness, turn: base.turn, shadows: base.shadows,
                            lights: base.lights)
        look.grade = inner
        OwnLooks.add(look)
        // Barvy jsou teď uvnitř vzhledu, jinak by se počítaly dvakrát.
        let edge = grade.vignette
        grade = .none
        grade.vignette = edge
        made(look)
    }
}

/// Barevné kolo: puntík se táhne k barvě, která se má přidat. Dvojí klepnutí ho vrátí doprostřed.
struct ColorWheel: View {
    let title: String
    @Binding var place: SIMD2<Double>

    private static let colors: [Color] = [.red, .yellow, .green, .cyan, .blue, .purple, .red]

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let size = min(geo.size.width, geo.size.height), radius = size / 2
                ZStack {
                    Circle().fill(AngularGradient(colors: Self.colors.reversed(), center: .center))
                    Circle().fill(RadialGradient(colors: [Color(white: 0.16), Color(white: 0.16).opacity(0.25)], center: .center,
                                                 startRadius: 0, endRadius: radius))
                    Circle().strokeBorder(Color(white: 0.35), lineWidth: 1)
                    Circle().fill(.white).frame(width: 14, height: 14).shadow(radius: 2)
                        .offset(x: place.x * radius * 0.9, y: -place.y * radius * 0.9)
                }
                .frame(width: size, height: size)
                .contentShape(Circle())
                .onTapGesture(count: 2) { place = SIMD2() }
                .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                    // Puntík se hýbe pomaleji než prst, aby šel nastavit jemně.
                    let start = moving ?? place
                    if moving == nil { moving = place }
                    var next = start + SIMD2(Double(drag.translation.width), Double(-drag.translation.height)) / (Double(radius) * 2.2)
                    let length = (next.x * next.x + next.y * next.y).squareRoot()
                    if length > 1 { next /= length }
                    place = next
                }.onEnded { _ in moving = nil })
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .frame(height: 92)
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(place == SIMD2() ? Color.white : Color.accent)
        }
        .frame(maxWidth: 130)
        .accessibilityElement()
        .accessibilityLabel("Barevné kolo, \(title)")
        .accessibilityValue(place == SIMD2() ? "bez úpravy" : "upraveno")
    }

    @State private var moving: SIMD2<Double>?
}
