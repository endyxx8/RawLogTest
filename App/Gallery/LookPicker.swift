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

    func make(_ image: CVPixelBuffer, clip: ClipSource, look: GalleryLook) -> CGImage? {
        renderer.thumbnail(image, clip: clip, look: look, width: 192, height: 120)
    }
}

@MainActor
private final class LookThumbs: ObservableObject {
    @Published private(set) var images: [String: CGImage] = [:]
    private var maker: ThumbMaker?

    func update(_ looks: [GalleryLook], canvas: GalleryCanvas, hasLUT: Bool) async {
        guard let image = canvas.image else { return }
        if maker == nil { maker = try? await ThumbMaker(hasLUT: hasLUT) }
        guard let maker else { return }
        for look in looks {
            if Task.isCancelled { return }
            if let small = await maker.make(image, clip: canvas.clip, look: look) { images[look.id] = small }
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

    @State private var group: LookGroup
    @StateObject private var thumbs = LookThumbs()

    init(canvas: GalleryCanvas?, hasLUT: Bool, moment: String, look: Binding<GalleryLook>) {
        self.canvas = canvas
        self.hasLUT = hasLUT
        self.moment = moment
        _look = look
        _group = State(initialValue: LookGroup(look.wrappedValue))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chips(values: Array(LookGroup.allCases), selected: group, label: { $0.title }, action: { group = $0 })
            ScrollViewReader { place in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(group.looks(lut: hasLUT)) { tile($0).id($0.id) }
                    }
                    .padding(2)
                }
                .onAppear { place.scrollTo(look.id, anchor: .center) }
                .onChange(of: look) { _, now in
                    group = LookGroup(now)
                    withAnimation { place.scrollTo(now.id, anchor: .center) }
                }
                .onChange(of: group) { _, now in
                    let first = now == LookGroup(look) ? look.id : now.looks(lut: hasLUT).first?.id
                    if let first { place.scrollTo(first, anchor: .center) }
                }
            }
        }
        .task(id: "\(group.title) \(moment)") {
            guard let canvas else { return }
            // Při tažení po časové ose se počká, až se prst zastaví.
            try? await Task.sleep(nanoseconds: 150_000_000)
            await thumbs.update(group.looks(lut: hasLUT), canvas: canvas, hasLUT: hasLUT)
        }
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
                .frame(width: 88, height: 55)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(chosen ? Color.accent : Color(white: 0.25), lineWidth: chosen ? 2.5 : 0.5))
                Text(item.title)
                    .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? Color.accent : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 94)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
