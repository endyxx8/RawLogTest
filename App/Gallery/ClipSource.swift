import AVFoundation

/// V jakých barvách se hotový klip ukazuje a exportuje.
enum GalleryLook: Hashable, Identifiable {
    case rec709
    case lut
    case log
    case film(FilmLook)

    var id: String { title }

    var title: String {
        switch self {
        case .rec709: return "Rec.709"
        case .lut: return "LUT"
        case .log: return "Log"
        case .film(let look): return look.name
        }
    }

    /// Číslo režimu v Gallery.metal.
    var code: UInt32 {
        switch self {
        case .log: return 0
        case .rec709: return 1
        case .lut, .film: return 2
        }
    }

    var filmLook: FilmLook? {
        if case .film(let look) = self { return look }
        return nil
    }

    func hash(into hasher: inout Hasher) { hasher.combine(title) }

    static func available(lut: Bool) -> [GalleryLook] { lut ? [.rec709, .lut, .log] : [.rec709, .log] }

    /// Všechno za sebou, tak jak se přepíná přejetím prstu po obrazu.
    static func everything(lut: Bool) -> [GalleryLook] {
        LookGroup.complete.flatMap { $0.looks(lut: lut) }
    }

    /// Naposledy vybraný vzhled.
    static func last(lut: Bool) -> GalleryLook {
        titled(UserDefaults.standard.string(forKey: "galleryLook") ?? "", lut: lut) ?? .rec709
    }

    /// Vzhled uložený u klipu, jinak naposledy vybraný.
    static func last(for url: URL, lut: Bool) -> GalleryLook {
        #if targetEnvironment(simulator)
        // Zkoušky si vzhled určují samy.
        if ProcessInfo.processInfo.arguments.contains("-galleryLook") { return last(lut: lut) }
        #endif
        if let name = ClipNotes.shared[url.lastPathComponent].look, let film = FilmLook.named(name) { return .film(film) }
        return last(lut: lut)
    }

    static func titled(_ title: String, lut: Bool) -> GalleryLook? { everything(lut: lut).first { $0.title == title } }
}

/// Skupiny vzhledů v galerii.
enum LookGroup: Hashable {
    case favorites
    case basic
    case film(FilmLook.Group)

    /// Každý vzhled je právě v jedné z těchto skupin, oblíbené jsou jen výběr z nich.
    /// Vlastní vzhledy jsou mezi nimi vždycky, protože se tam nové i vyrábějí.
    static var complete: [LookGroup] { [.basic] + FilmLook.Group.allCases.map { .film($0) } }

    var title: String {
        switch self {
        case .favorites: return "Oblíbené"
        case .basic: return "Základ"
        case .film(let group): return group.rawValue
        }
    }

    func looks(lut: Bool, favorites: [String] = []) -> [GalleryLook] {
        switch self {
        case .favorites: return favorites.compactMap { GalleryLook.titled($0, lut: lut) }
        case .basic: return GalleryLook.available(lut: lut)
        case .film(.own): return OwnLooks.all.map { .film($0) }
        case .film(let group): return FilmLook.all.filter { $0.group == group }.map { .film($0) }
        }
    }

    init(_ look: GalleryLook) {
        if let film = look.filmLook { self = .film(film.group) } else { self = .basic }
    }
}

/// Oblíbené vzhledy, uložené jako názvy pod sebou.
enum FavoriteLooks {
    static let key = "favoriteLooks"

    static func names(_ saved: String) -> [String] { saved.split(separator: "\n").map(String.init) }

    static func toggled(_ name: String, in saved: String) -> String {
        var all = names(saved)
        if all.contains(name) { all.removeAll { $0 == name } } else { all.append(name) }
        return all.joined(separator: "\n")
    }
}

/// Síla vzhledu je společná pro náhled, galerii i export.
enum LookStrength {
    static let key = "lookStrength"
}

/// LUT, který už je v aplikaci nahraný pro náhled kamery.
enum GalleryLUT {
    /// Stejná cesta jako `lutFile` v CameraEngine.
    private static var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("nahled.cube")
    }

    /// Velký LUT se čte znatelnou dobu, proto mimo hlavní vlákno.
    static func load() async throws -> CubeLUT {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw SimpleError("V aplikaci není nahraný žádný LUT")
        }
        return try CubeLUT(text: text)
    }
}

/// Vlastnosti klipu potřebné k správnému zobrazení.
struct ClipSource {
    let url: URL
    let profile: LogTarget
    /// Rozměr uloženého snímku, ještě před otočením.
    let width: Int
    let height: Int
    /// Kolikrát se má snímek otočit o 90° po směru hodin.
    let quarterTurns: Int
    let is420: Bool
    let fps: Double
    let duration: Double
    /// Kolikrát je obraz stlačený anamorfotem, 1 = běžný objektiv.
    var squeeze = 1.0

    /// Výška po narovnání anamorfotu. Zmenšuje se výška místo zvětšování šířky, aby se nic nedopočítávalo.
    private var shownHeight: Int { squeeze == 1 ? height : max(Int((Double(height) / squeeze / 2).rounded()) * 2, 2) }
    /// Rozměr tak, jak klip vidí divák.
    var uprightWidth: Int { quarterTurns % 2 == 1 ? shownHeight : width }
    var uprightHeight: Int { quarterTurns % 2 == 1 ? width : shownHeight }

    /// Pixely přesně tak, jak jsou v souboru. Bez povolení širokého gamutu by je systém
    /// potichu převedl do Rec. 709, což by u logu znamenalo špatné barvy.
    var pixelSettings: [String: any Sendable] {
        let format = is420 ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                           : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        return [
            kCVPixelBufferPixelFormatTypeKey as String: Int(format),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
            AVVideoAllowWideColorKey: true,
        ]
    }

    static func load(_ url: URL) async throws -> ClipSource {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first else {
            throw SimpleError("V souboru není obraz")
        }
        let transform = try await track.load(.preferredTransform)
        let rate = try await track.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        let size = CMVideoFormatDescriptionGetDimensions(format)
        return ClipSource(
            url: url, profile: profile(format, name: url.lastPathComponent),
            width: Int(size.width), height: Int(size.height), quarterTurns: turns(transform),
            is420: CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC,
            fps: rate > 0 ? Double(rate) : 24, duration: max(duration.seconds, 0), squeeze: squeeze(format))
    }

    /// Tvar pixelu zapsaný v souboru, stejnou značku čte i DaVinci.
    private static func squeeze(_ format: CMFormatDescription) -> Double {
        guard let shape = CMFormatDescriptionGetExtension(
                format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Any],
              let across = shape[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber,
              let down = shape[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber,
              across.doubleValue > 0, down.doubleValue > 0 else { return 1 }
        let ratio = across.doubleValue / down.doubleValue
        return ratio >= 1 && ratio <= 3 ? ratio : 1
    }

    static func turns(_ transform: CGAffineTransform) -> Int {
        let angle = atan2(Double(transform.b), Double(transform.a))
        let quarters = Int((angle / (Double.pi / 2)).rounded())
        return ((quarters % 4) + 4) % 4
    }

    /// Značka v souboru, když chybí, tak název, nakonec Apple Log 2.
    private static func profile(_ format: CMFormatDescription, name: String) -> LogTarget {
        let curve = CMFormatDescriptionGetExtension(
            format, extensionKey: kCVImageBufferLogTransferFunctionKey) as? String ?? ""
        if curve == kCVImageBufferLogTransferFunction_AppleLog as String { return .appleLog }
        if #available(iOS 26.0, *), curve == kCVImageBufferLogTransferFunction_AppleLog2 as String {
            return .appleLog2
        }
        if name.contains("_AppleLog2") { return .appleLog2 }
        if name.contains("_AppleLog") { return .appleLog }
        return .appleLog2
    }

    /// Jeden snímek v původních pixelech, pro náhled exportu.
    func still(at seconds: Double) async throws -> CVPixelBuffer {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw SimpleError("V souboru není obraz")
        }
        // Na úplném konci už žádný snímek nezačíná.
        let time = min(max(seconds, 0), max(duration - 2 / fps, 0))
        let reader = try AVAssetReader(asset: asset)
        let output = try ClipSource.readerOutput(track, settings: pixelSettings)
        guard reader.canAdd(output) else { throw SimpleError("Klip nejde přečíst") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: time, preferredTimescale: 60000),
                                       duration: .positiveInfinity)
        guard reader.startReading() else { throw reader.error ?? SimpleError("Klip nejde přečíst") }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            if let image = CMSampleBufferGetImageBuffer(sample) {
                try ClipSource.checkColors(image)
                return image
            }
        }
        throw reader.error ?? SimpleError("Klip nejde přečíst")
    }

    /// Nepodporované nastavení hlásí AVFoundation výjimkou, která by aplikaci shodila.
    static func readerOutput(_ track: AVAssetTrack, settings: [String: any Sendable]?) throws -> AVAssetReaderTrackOutput {
        var output: AVAssetReaderTrackOutput!
        try ObjCTry.run { output = AVAssetReaderTrackOutput(track: track, outputSettings: settings) }
        return output
    }

    /// Pojistka: kdyby systém pixely přece jen převedl, změnil by i značku matice.
    static func checkColors(_ buffer: CVPixelBuffer) throws {
        let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        guard let matrix else { return }
        guard matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String else {
            throw SimpleError("Systém změnil barvy klipu (matice \(matrix))")
        }
    }

    /// Co systém o dodaném snímku tvrdí, pro kontrolu v logu.
    static func describe(_ buffer: CVPixelBuffer) -> String {
        func tag(_ key: CFString) -> String { CVBufferCopyAttachment(buffer, key, nil) as? String ?? "-" }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var letters = ""
        for shift: UInt32 in [24, 16, 8, 0] {
            letters.unicodeScalars.append(UnicodeScalar(UInt8((format >> shift) & 255)))
        }
        return "format \(letters), matice \(tag(kCVImageBufferYCbCrMatrixKey)), "
            + "primarni \(tag(kCVImageBufferColorPrimariesKey)), prenos \(tag(kCVImageBufferTransferFunctionKey)), "
            + "log \(tag(kCVImageBufferLogTransferFunctionKey))"
    }
}
