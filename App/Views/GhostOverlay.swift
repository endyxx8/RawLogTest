import CoreVideo
import SwiftUI

/// Který snímek minulého klipu se ukazuje přes obraz.
enum GhostMoment: String, CaseIterable {
    case last = "Poslední snímek"
    case first = "První snímek"
}

struct GhostPicture {
    let image: CGImage
    let clip: ClipSource
}

/// Čte klip mimo hlavní vlákno, stejnou cestou jako galerie.
private actor GhostMaker {
    private var renderer: GalleryRenderer?

    func make(_ url: URL, _ moment: GhostMoment) async throws -> GhostPicture {
        let clip = try await ClipSource.load(url)
        let frame = try await still(clip, moment)
        let ready = try renderer ?? GalleryRenderer(lut: nil)
        renderer = ready
        // Na průsvitný obraz v náhledu to stačí a nezabere to moc paměti.
        let longest = max(clip.uprightWidth, clip.uprightHeight, 1)
        let width = max(clip.uprightWidth * 1000 / longest, 1)
        let height = max(clip.uprightHeight * 1000 / longest, 1)
        guard let image = ready.thumbnail(frame, clip: clip, look: .rec709, width: width, height: height) else {
            throw SimpleError("Snímek nejde vykreslit")
        }
        return GhostPicture(image: image, clip: clip)
    }

    private func still(_ clip: ClipSource, _ moment: GhostMoment) async throws -> CVPixelBuffer {
        if moment == .first { return try await clip.still(at: 0) }
        do {
            return try await clip.still(at: clip.duration)
        } catch {
            // Zvuk může být o kousek delší než obraz, pak se vezme snímek o chvilku dřív.
            return try await clip.still(at: max(clip.duration - 0.5, 0))
        }
    }
}

/// Návaznost: průsvitný snímek z minulého klipu přes živý obraz. Jen na displeji, do záznamu nejde.
@MainActor
final class Ghost: ObservableObject {
    /// Po spuštění aplikace je vždycky vypnutá, zapomenutá by mátla.
    @Published var on = false
    @Published var moment: GhostMoment {
        didSet { UserDefaults.standard.set(moment.rawValue, forKey: "ghostMoment") }
    }
    @Published var opacity: Double {
        didSet { UserDefaults.standard.set(opacity, forKey: "ghostOpacity") }
    }
    @Published private(set) var picture: GhostPicture?

    private let maker = GhostMaker()
    private var loaded = ""

    init() {
        moment = GhostMoment(rawValue: UserDefaults.standard.string(forKey: "ghostMoment") ?? "") ?? .last
        opacity = (UserDefaults.standard.object(forKey: "ghostOpacity") as? Double) ?? 0.4
    }

    /// Vrátí zprávu pro člověka, když není co ukázat.
    func load(_ url: URL?, recording: Bool) async -> String? {
        guard let url else {
            picture = nil
            loaded = ""
            return "Návaznost potřebuje klip v galerii aplikace"
        }
        let wanted = "\(url.lastPathComponent) \(moment.rawValue)"
        guard wanted != loaded else { return nil }
        // Čtení klipu by při natáčení bralo výkon záznamu.
        if recording { return picture == nil ? "Snímek pro návaznost se načte po záznamu" : nil }
        do {
            let fresh = try await maker.make(url, moment)
            guard !Task.isCancelled else { return nil }
            picture = fresh
            loaded = wanted
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            picture = nil
            loaded = ""
            return "Návaznost: \(error.localizedDescription)"
        }
    }
}

struct GhostOverlay: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject var ghost: Ghost
    /// Rozměr náhledu na displeji.
    let width: Double
    let height: Double

    var body: some View {
        let clip = engine.clips.first
        ZStack {
            Color.clear
            // Lupa zvětšuje jen živý obraz, snímek by s ním neseděl.
            if let picture = ghost.picture, !engine.loupe {
                let size = shownSize(picture.clip)
                Image(decorative: picture.image, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .opacity(ghost.opacity)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: "\(clip?.lastPathComponent ?? "") \(ghost.moment.rawValue) \(engine.isRecording)") {
            if let problem = await ghost.load(clip, recording: engine.isRecording) { engine.say(problem) }
        }
    }

    /// Klip se klade přes obraz v měřítku senzoru, takže sedí i s jiným rozlišením nebo otočením telefonu.
    private func shownSize(_ clip: ClipSource) -> CGSize {
        let raw = engine.rawSize, now = engine.settings.frame
        let size = now.dimensions(rawWidth: raw.width, rawHeight: raw.height)
        let wide = Double(clip.uprightWidth), tall = Double(clip.uprightHeight)
        let made = FrameSize.allCases.first { frame in
            let d = frame.dimensions(rawWidth: raw.width, rawHeight: raw.height)
            return d.width == clip.width && d.height == clip.height
        }
        let points: Double // kolik bodů displeje zabere jeden pixel klipu
        if let made {
            // Měří se podél výšky senzoru, tu nasazený anamorfot neroztahuje.
            let across = Double(size.height) * Double(now.scale)
            let shown = height > width ? width : height
            points = shown / max(across, 1) * Double(made.scale)
        } else { // klip z jiného senzoru, aspoň se vejde celý
            points = min(width / max(wide, 1), height / max(tall, 1))
            return CGSize(width: wide * points, height: tall * points)
        }
        // Minulý klip je stažený stejně jako ten, co se točí, roztáhne se tedy podél šířky senzoru.
        let squeeze = engine.settings.squeeze.factor
        let rotated = clip.quarterTurns % 2 == 1
        return CGSize(width: wide * points * (rotated ? 1 : squeeze), height: tall * points * (rotated ? squeeze : 1))
    }
}

struct GhostPanel: View {
    @ObservedObject var ghost: Ghost

    var body: some View {
        VStack(spacing: 8) {
            Chips(values: GhostMoment.allCases, selected: ghost.on ? ghost.moment : nil, label: { $0.rawValue },
                  action: {
                      ghost.moment = $0
                      ghost.on = true
                  })
            LabeledSlider(title: "Síla", text: "\(Int((ghost.opacity * 100).rounded())) %",
                          value: $ghost.opacity, range: 0.1...0.9, step: 0.05)
        }
    }
}
