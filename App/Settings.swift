import CoreMedia
import Foundation

struct SimpleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum FrameSize: String, CaseIterable, Identifiable, Codable {
    case openGate = "Open Gate 4K"
    case uhd = "4K 16:9"
    case openGate2K = "Open Gate 2K"
    case hd = "Full HD"

    var id: String { rawValue }
    /// 2 = ze čtyř bodů senzoru vznikne jeden pixel.
    var scale: Int { self == .hd || self == .openGate2K ? 2 : 1 }
    var isOpenGate: Bool { self == .openGate || self == .openGate2K }

    /// Výsledný rozměr pro daný RAW. Vždy sudý a nikdy větší než senzor.
    func dimensions(rawWidth: Int, rawHeight: Int) -> (width: Int, height: Int) {
        func even(_ v: Int) -> Int { v & ~1 }
        switch self {
        case .openGate: return (even(rawWidth), even(rawHeight))
        case .uhd: return (even(min(3840, rawWidth)), even(min(2160, rawHeight)))
        case .openGate2K: return (even(rawWidth / 2), even(rawHeight / 2))
        case .hd: return (even(min(1920, rawWidth / 2)), even(min(1080, rawHeight / 2)))
        }
    }
}

enum FrameRate: String, CaseIterable, Identifiable, Codable {
    case f23976 = "23.976"
    case f24 = "24"
    case f25 = "25"
    case f2997 = "29.97"
    case f30 = "30"

    var id: String { rawValue }
    /// Přesná délka jednoho snímku.
    var duration: CMTime {
        switch self {
        case .f23976: return CMTime(value: 1001, timescale: 24000)
        case .f24: return CMTime(value: 1000, timescale: 24000)
        case .f25: return CMTime(value: 1000, timescale: 25000)
        case .f2997: return CMTime(value: 1001, timescale: 30000)
        case .f30: return CMTime(value: 1000, timescale: 30000)
        }
    }
    var value: Double { 1 / duration.seconds }
    /// Počet snímků v jedné sekundě časového kódu.
    var base: Int { Int(value.rounded()) }
}

enum MonitorMode: String, CaseIterable, Identifiable, Codable {
    case rec709 = "Rec.709"
    case log = "Log"
    case lut = "LUT"
    case camera = "Kamera"

    var id: String { rawValue }
}

enum GridStyle: String, CaseIterable, Identifiable, Codable {
    case thirds = "Třetiny"
    case golden = "Zlatý řez"
    case quarters = "4 × 4"
    case diagonals = "Úhlopříčky"

    var id: String { rawValue }
}

enum GuideAspect: String, CaseIterable, Identifiable, Codable {
    case scope = "2.39:1"
    case univisium = "2:1"
    case flat = "1.85:1"
    case wide = "16:9"
    case square = "1:1"
    case social = "4:5"
    case vertical = "9:16"

    var id: String { rawValue }
    var ratio: Double {
        switch self {
        case .scope: return 2.39
        case .univisium: return 2
        case .flat: return 1.85
        case .wide: return 16.0 / 9
        case .square: return 1
        case .social: return 4.0 / 5
        case .vertical: return 9.0 / 16
        }
    }

    /// Největší výřez tohoto poměru, který se vejde do obrazu.
    func fit(width: Double, height: Double) -> (width: Double, height: Double) {
        width / height > ratio ? (height * ratio, height) : (width, width / ratio)
    }
}

enum ZebraLevel: String, CaseIterable, Identifiable, Codable {
    case clip = "Přepal"
    case half = "½ EV před"
    case one = "1 EV před"

    var id: String { rawValue }
    var stopsBelowClip: Double {
        switch self {
        case .clip: return 0.07
        case .half: return 0.5
        case .one: return 1
        }
    }
}

enum ClipDestination: String, CaseIterable, Identifiable, Codable {
    case app = "Galerie v aplikaci"
    case photos = "Rovnou do Fotek"

    var id: String { rawValue }
}

/// Textura filmu zapsaná přímo do záznamu. Barvy zůstávají v logu.
enum FilmTexture: String, CaseIterable, Identifiable, Codable {
    case off = "Vypnutá"
    case light = "Jemná"
    case medium = "Střední"
    case strong = "Výrazná"

    var id: String { rawValue }

    private func pick(_ light: Float, _ medium: Float, _ strong: Float) -> Float {
        switch self {
        case .off: return 0
        case .light: return light
        case .medium: return medium
        case .strong: return strong
        }
    }

    /// Síla zrna v hodnotách logu.
    var grain: Float { pick(0.006, 0.011, 0.016) }
    /// Kolik silného světla se rozpije do okolí.
    var glow: Float { pick(0.035, 0.06, 0.1) }
    /// O kolik se lineárně zvedne černá.
    var fog: Float { pick(0.003, 0.007, 0.012) }
    /// Kolik zbude z kresby, od nejjemnější po nejhrubší.
    var softness: [Float] {
        switch self {
        case .off: return [1, 1, 1, 1]
        case .light: return [0.55, 0.85, 1, 1]
        case .medium: return [0.25, 0.6, 0.92, 1]
        case .strong: return [0.1, 0.35, 0.75, 0.96]
        }
    }
}

struct CameraSettings: Codable, Equatable {
    // Záznam
    var frame = FrameSize.openGate
    var rate = FrameRate.f24
    var codec = ClipCodec.hevc
    var megabits = 200
    var profile = LogTarget.appleLog2
    var recordAudio = true
    var lockExposureOnRecord = true
    var lockWhiteOnRecord = true
    var destination = ClipDestination.app

    // Náhled
    var monitor = MonitorMode.rec709
    var grid = false
    var gridStyle = GridStyle.thirds
    var centerCross = false
    var guide = false
    var guideAspect = GuideAspect.scope
    var guideDim = 0.65
    var guideLine = true
    var level = false
    var zebra = false
    var zebraLevel = ZebraLevel.clip
    var peaking = false
    var falseColor = false
    var histogram = true

    // Úpravy obrazu. Nastavení uložené starší verzí je nemá, proto jsou nepovinné.
    private var filmChoice: FilmTexture?
    private var denoiseChoice: Bool?
    private var cornersChoice: Bool?
    var film: FilmTexture {
        get { filmChoice ?? .medium }
        set { filmChoice = newValue }
    }
    var denoise: Bool {
        get { denoiseChoice ?? true }
        set { denoiseChoice = newValue }
    }
    var fixCorners: Bool {
        get { cornersChoice ?? true }
        set { cornersChoice = newValue }
    }

    init() {}

    private static let key = "settings.v1"

    static func load() -> CameraSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(CameraSettings.self, from: data) else {
            return CameraSettings()
        }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: Ruční ovládání

enum Shutter: Equatable {
    case auto
    case angle(Double)

    static let angles: [Double] = [45, 90, 144, 172.8, 180, 270, 360]

    func seconds(rate: FrameRate) -> Double? {
        guard case .angle(let degrees) = self else { return nil }
        return degrees / 360 * rate.duration.seconds
    }
}

enum WhiteBalance: Equatable {
    case auto
    case locked
    case manual(kelvin: Double, tint: Double)
}

enum Focus: Equatable {
    case auto
    case locked
    case manual(Float)
}

/// Zachycený RAW snímek bez ohledu na to, odkud přišel.
struct RawFrame {
    let pixels: CVPixelBuffer
    let time: CMTime
    let metadata: [String: Any]
}
