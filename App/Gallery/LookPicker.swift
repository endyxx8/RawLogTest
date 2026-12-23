import CoreVideo
import SwiftUI

/// Vyrábí malé náhledy klipu. Má vlastní vykreslovač, aby nezdržoval přehrávání.
private actor ThumbMaker {
    private let renderer: GalleryRenderer

    init(hasLUT: Bool) async throws {
        var lut: CubeLUT?
        if hasLUT { lut = try? await GalleryLUT.load() }
        renderer = try GalleryRenderer(lut: lut, cubeSize: 33)
    }

    func make(_ image: CVPixelBuffer, clip: ClipSource, look: GalleryLook, grade: ClipGrade) -> CGImage? {
        renderer.thumbnail(image, clip: clip, look: look, grade: grade, width: 192, height: 120)
    }
}

@MainActor
private final class LookThumbs: ObservableObject {
    @Published private(set) var images: [String: CGImage] = [:]
    private var maker: ThumbMaker?

    func update(_ looks: [GalleryLook], canvas: GalleryCanvas, hasLUT: Bool) async {
        guard let image = canvas.shown else { return }
        if maker == nil { maker = try? await ThumbMaker(hasLUT: hasLUT) }
        guard let maker else { return }
        for look in looks {
            if Task.isCancelled { return }
            if let small = await maker.make(image, clip: canvas.clip, look: look, grade: canvas.grade) { images[look.id] = small }
        }
    }
}

/// Skupiny vzhledů a pod nimi pás s náhledy právě zobrazeného místa klipu.
struct LookPicker: View {
    let canvas: GalleryCanvas?
    let hasLUT: Bool
    /// Když se změní, náhledy se vyrobí znovu.
    let moment: String
    @Binding var look: GalleryLook
    /// Porovnání s obrazem bez vzhledu, nil = tlačítko se neukáže.
    let compare: Binding<Bool>?

    @State private var group: LookGroup
    @AppStorage(FavoriteLooks.key) private var saved = ""
    @AppStorage(LookStrength.key) private var strength = 1.0
    @Environment(\.verticalSizeClass) private var height
    @StateObject private var thumbs = LookThumbs()
    @State private var making = false
    /// Přidání a smazání vlastního vzhledu překreslí nabídku.
    @State private var ownVersion = 0

    init(canvas: GalleryCanvas?, hasLUT: Bool, moment: String, look: Binding<GalleryLook>,
         compare: Binding<Bool>? = nil) {
        self.canvas = canvas
        self.hasLUT = hasLUT
        self.moment = moment
        _look = look
        self.compare = compare
        _group = State(initialValue: LookGroup(look.wrappedValue))
    }

    private var groups: [LookGroup] {
        shownLooks(.favorites).isEmpty ? LookGroup.complete : [.favorites] + LookGroup.complete
    }

    private func shownLooks(_ group: LookGroup) -> [GalleryLook] {
        group.looks(lut: hasLUT, favorites: FavoriteLooks.names(saved))
    }

    /// Naležato je málo výšky, skupiny a síla tam jsou vedle sebe.
    private var low: Bool { height == .compact }

    var body: some View {
        VStack(alignment: .leading, spacing: low ? 6 : 8) {
            if low {
                HStack(spacing: 14) {
                    groupChips
                    tuning.frame(width: 260)
                }
            } else {
                groupChips
            }
            ScrollViewReader { place in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shownLooks(group)) { item in
                            if group == .film(.own) {
                                tile(item).id(item.id).contextMenu {
                                    Button("Smazat vzhled", systemImage: "trash", role: .destructive) { remove(item) }
                                }
                            } else {
                                tile(item).id(item.id)
                            }
                        }
                        if group == .film(.own) { newTile }
                    }
                    .padding(2)
                }
                .onAppear { place.scrollTo(look.id, anchor: .center) }
                .onChange(of: look) { _, now in
                    if !shownLooks(group).contains(now) { group = LookGroup(now) }
                    withAnimation { place.scrollTo(now.id, anchor: .center) }
                }
                .onChange(of: group) { _, now in
                    let looks = shownLooks(now)
                    let first = looks.contains(look) ? look.id : looks.first?.id
                    if let first { place.scrollTo(first, anchor: .center) }
                }
            }
            if !low { tuning }
        }
        .onChange(of: saved) { _, _ in
            // Po odebrání posledního oblíbeného by skupina zůstala prázdná.
            if shownLooks(group).isEmpty { group = LookGroup(look) }
        }
        .sheet(isPresented: $making) {
            OwnLookMaker { new in
                ownVersion += 1
                look = .film(new)
            }
        }
        .task(id: "\(group.title) \(moment) \(ownVersion)") {
            guard let canvas else { return }
            // Při tažení po časové ose se počká, až se prst zastaví.
            try? await Task.sleep(nanoseconds: 150_000_000)
            await thumbs.update(shownLooks(group), canvas: canvas, hasLUT: hasLUT)
        }
    }

    private var groupChips: some View {
        Chips(values: groups, selected: group, label: { $0.title }, action: { group = $0 })
    }

    /// Oblíbené, síla a porovnání právě vybraného vzhledu.
    private var tuning: some View {
        HStack(spacing: 8) {
            FavoriteButton(name: look.title)
            if look.code == 2 {
                Slider(value: $strength, in: 0...1).accessibilityLabel("Síla vzhledu")
                Text("\(Int((strength * 100).rounded())) %")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .frame(width: 48, alignment: .trailing)
            } else {
                Spacer(minLength: 0)
            }
            if let compare {
                Button { compare.wrappedValue.toggle() } label: {
                    Image(systemName: "square.split.2x1")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(compare.wrappedValue ? Color.accent : Color.white)
                        .frame(width: 40, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Porovnat s obrazem bez vzhledu")
                .accessibilityAddTraits(compare.wrappedValue ? .isSelected : [])
            }
        }
    }

    private func remove(_ item: GalleryLook) {
        if look == item { look = .rec709 }
        OwnLooks.remove(item.title)
        ownVersion += 1
        group = .film(.own)
    }

    private var newTile: some View {
        Button { making = true } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus").font(.title2)
                    .frame(width: low ? 70 : 88, height: low ? 42 : 55)
                    .background(Color.tile, in: RoundedRectangle(cornerRadius: 7))
                Text("Z obrázků").font(.system(size: 11)).frame(width: low ? 78 : 94)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Nový vzhled z obrázků")
    }

    private func tile(_ item: GalleryLook) -> some View {
        let chosen = item == look
        return Button { look = item } label: {
            VStack(spacing: 4) {
                ZStack {
                    Color.tile
                    if let image = thumbs.images[item.id] {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    }
                }
                .frame(width: low ? 70 : 88, height: low ? 42 : 55)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(chosen ? Color.accent : Color(white: 0.25), lineWidth: chosen ? 2.5 : 0.5))
                Text(item.title)
                    .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? Color.accent : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: low ? 78 : 94)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
